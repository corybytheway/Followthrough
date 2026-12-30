-- Created by Cory McCabe
-- Private storage. Only authenticated server code can use the two RPCs below.
-- Never put the service key in a device build.
create schema ft_billing;
revoke all on schema ft_billing from public, anon, authenticated, service_role;
grant usage on schema ft_billing to service_role;

-- One current event per subscription chain or non-consumable. The existing
-- public.membership_purchases projection is exclusively for production.
create table ft_billing.apple_purchases (
  environment text not null check (environment in ('Production', 'Sandbox')),
  original_id text not null,
  transaction_id text not null,
  owner_id text not null references public.account_memberships on delete cascade,
  plan text not null check (plan in ('monthly', 'annual', 'lifetime')),
  purchased_at timestamptz not null,
  expires_at timestamptz,
  grace_until timestamptz,
  revoked_at timestamptz,
  signed_at timestamptz not null,
  primary key (environment, original_id),
  unique (environment, transaction_id),
  check ((expires_at is null) = (plan = 'lifetime')),
  check (expires_at > purchased_at),
  check (grace_until is null or (expires_at is not null and grace_until > expires_at))
);
create index apple_purchases_owner on ft_billing.apple_purchases (owner_id, environment);

-- A fixed pool makes the ceiling a database constraint. Deleting the last
-- login unlinks sold seats without putting them back on sale. Only preflight
-- holds expire. An unresolved Apple payment never times out here.
create table ft_billing.lifetime_slots (
  environment text not null check (environment in ('Production', 'Sandbox')),
  slot smallint not null check (slot between 1 and 100),
  state text not null default 'available'
    check (state in ('available', 'held', 'pending', 'sold')),
  owner_id text references public.account_memberships on delete set null,
  attempt_id uuid,
  hold_until timestamptz,
  changed_at timestamptz not null default now(),
  primary key (environment, slot),
  unique (owner_id, environment),
  unique (environment, attempt_id),
  check ((state in ('held', 'pending')) = (attempt_id is not null)),
  check ((state = 'held') = (hold_until is not null)),
  check (state <> 'available' or owner_id is null)
);
insert into ft_billing.lifetime_slots (environment, slot)
select env, n from (values ('Production'), ('Sandbox')) as e(env)
cross join generate_series(1, 100) as seats(n);

-- A genuine Apple transaction may arrive without a live checkout, or after
-- account deletion. Keep a minimal reconciliation record, never a raw JWS.
create table ft_billing.apple_review (
  environment text not null check (environment in ('Production', 'Sandbox')),
  transaction_id text not null,
  original_id text not null,
  reason text not null,
  received_at timestamptz not null default now(),
  resolved_at timestamptz,
  primary key (environment, transaction_id)
);
alter table ft_billing.apple_purchases enable row level security;
alter table ft_billing.lifetime_slots enable row level security;
alter table ft_billing.apple_review enable row level security;
revoke all on all tables in schema ft_billing from public, anon, authenticated, service_role;

-- Serialize per account against first capture, sign-in linking and deletion,
-- then lock the one inventory shared by the two platforms for this environment.
create function ft_billing.checkout(
  p_owner_id text, p_environment text, p_action text, p_attempt_id uuid
) returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_now timestamptz;
  v_token uuid;
  v_slot ft_billing.lifetime_slots%rowtype;
  v_plan text;
  v_next smallint;
  v_status text;
begin
  if p_environment is null or p_environment not in ('Production', 'Sandbox')
     or p_action is null or p_action not in ('offer', 'reserve', 'begin', 'cancel')
     or (p_action <> 'offer' and p_attempt_id is null) then
    raise exception 'Invalid checkout request';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_owner_id, 41));
  perform 1 from public.account_sign_ins
    where owner_id = p_owner_id and not deletion_pending for key share;
  if not found then return null; end if;
  insert into public.account_memberships (owner_id) values (p_owner_id) on conflict do nothing;
  select app_account_token into strict v_token
    from public.account_memberships where owner_id = p_owner_id;

  perform pg_advisory_xact_lock(hashtextextended(p_environment, 5531));
  v_now := clock_timestamp();
  select plan into v_plan from ft_billing.apple_purchases
    where owner_id = p_owner_id and environment = p_environment and revoked_at is null
      and purchased_at <= v_now and (expires_at is null or coalesce(grace_until, expires_at) > v_now)
    order by coalesce(grace_until, expires_at) desc nulls first limit 1;
  select * into v_slot from ft_billing.lifetime_slots
    where environment = p_environment and owner_id = p_owner_id
      and (hold_until is null or hold_until > v_now);
  if p_action = 'cancel' then
    -- Only the same attempt may report StoreKit userCancelled. Never use
    -- this for a timeout, interruption, Ask to Buy, or a verification error.
    update ft_billing.lifetime_slots
      set state = 'available', owner_id = null, attempt_id = null, hold_until = null, changed_at = v_now
      where environment = p_environment and owner_id = p_owner_id
        and attempt_id = p_attempt_id and state in ('held', 'pending');
    return jsonb_build_object('status', case when found then 'cancelled' else 'unchanged' end);
  end if;
  if v_slot.state = 'sold' or v_plan = 'lifetime' then
    v_status := case when v_plan = 'lifetime' then 'owned' else 'review' end;
  elsif v_plan is not null then
    v_status := 'subscribed';
  elsif v_slot.state = 'pending' then
    v_status := 'pending';
  elsif p_action = 'begin' then
    -- This is the only transition that authorizes opening StoreKit. Retries
    -- see pending, even if another device is signed into the same workspace.
    if v_slot.state = 'held' and v_slot.attempt_id = p_attempt_id then
      update ft_billing.lifetime_slots set state = 'pending', hold_until = null, changed_at = v_now
        where environment = p_environment and slot = v_slot.slot;
      v_status := 'ready';
    else
      v_status := 'unavailable';
    end if;
  elsif v_slot.state = 'held' then
    v_status := case when p_action = 'reserve' and v_slot.attempt_id = p_attempt_id
      then 'reserved' else 'held' end;
  else
    select slot into v_next from ft_billing.lifetime_slots
      where environment = p_environment and (state = 'available' or hold_until <= v_now)
      order by (owner_id is not distinct from p_owner_id) desc, slot limit 1;
    if v_next is null then
      v_status := 'sold_out';
    elsif p_action = 'offer' then
      v_status := 'available';
    else
      update ft_billing.lifetime_slots
        set state = 'held', owner_id = p_owner_id, attempt_id = p_attempt_id,
            hold_until = v_now + interval '5 minutes', changed_at = v_now
        where environment = p_environment and slot = v_next
        returning hold_until into v_slot.hold_until;
      v_status := 'reserved';
    end if;
  end if;
  return jsonb_build_object('status', v_status, 'appAccountToken', v_token,
    'activePlan', v_plan, 'holdUntil', case when v_status = 'reserved' then v_slot.hold_until end);
end;
$$;

-- Only the Apple verifier supplies p_event. The authenticated owner is
-- required for device submissions. Apple notifications resolve it from an
-- existing chain or Apple's signed appAccountToken, never from an email.
create function ft_billing.apply_apple(p_owner_id text, p_event jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  e text := p_event->>'environment';
  orig text := p_event->>'originalId';
  tx text := p_event->>'transactionId';
  token uuid := (p_event->>'appAccountToken')::uuid;
  product text := p_event->>'productId';
  kind text := p_event->>'event';
  bought timestamptz := (p_event->>'purchasedAt')::timestamptz;
  signed timestamptz := (p_event->>'signedAt')::timestamptz;
  expiry timestamptz := (p_event->>'expiresAt')::timestamptz;
  grace timestamptz := (p_event->>'graceUntil')::timestamptz;
  revoked timestamptz := (p_event->>'revokedAt')::timestamptz;
  v_plan text;
  v_owner text;
  v_prior ft_billing.apple_purchases%rowtype;
  v_slot ft_billing.lifetime_slots%rowtype;
  v_now timestamptz;
  v_issue text;
  v_pending_review boolean := false;
begin
  v_plan := case product
    when 'com.ethos.followthrough.pro.monthly' then 'monthly'
    when 'com.ethos.followthrough.pro.annual' then 'annual'
    when 'com.ethos.followthrough.pro.lifetime' then 'lifetime' end;
  if e is null or e not in ('Production', 'Sandbox') or v_plan is null
     or coalesce(orig, '') !~ '^[0-9]{1,40}$' or coalesce(tx, '') !~ '^[0-9]{1,40}$'
     or bought is null or signed is null or not isfinite(bought) or not isfinite(signed)
     or signed > clock_timestamp() + interval '5 minutes' or bought > signed + interval '5 minutes'
     or (v_plan = 'lifetime') <> (expiry is null)
     or (expiry is not null and (not isfinite(expiry) or expiry <= bought))
     or (grace is not null and (not isfinite(grace) or expiry is null or grace <= expiry))
     or (revoked is not null and not isfinite(revoked)) then
    raise exception 'Invalid verified event';
  end if;
  -- A transaction chain has exactly one owner, even across simultaneous restores.
  perform pg_advisory_xact_lock(hashtextextended(e || ':' || orig, 5532));
  select * into v_prior from ft_billing.apple_purchases where environment = e and original_id = orig;
  if token is not null then
    select owner_id into v_owner from public.account_memberships where app_account_token = token;
  else
    v_owner := v_prior.owner_id;
  end if;
  if p_owner_id is not null and v_owner is distinct from p_owner_id then
    return jsonb_build_object('status', 'account_mismatch');
  end if;
  if v_owner is null then
    v_issue := 'missing_account';
  elsif v_prior.owner_id is not null and v_owner <> v_prior.owner_id then
    v_issue := 'different_account';
  elsif v_prior.plan is not null and (v_plan = 'lifetime') <> (v_prior.plan = 'lifetime') then
    v_issue := 'product_type_changed';
  else
    perform pg_advisory_xact_lock(hashtextextended(v_owner, 41));
    perform 1 from public.account_sign_ins where owner_id = v_owner and not deletion_pending for key share;
    if not found or not exists (select 1 from public.account_memberships
        where owner_id = v_owner and (token is null or app_account_token = token)) then
      v_issue := 'account_deleted';
    end if;
  end if;
  if v_issue is not null then
    v_pending_review := true;
  elsif v_prior.owner_id is not null and (
      bought < v_prior.purchased_at or
      (bought = v_prior.purchased_at and signed < v_prior.signed_at) or
      (tx = v_prior.transaction_id and v_prior.revoked_at is not null
        and revoked is null and kind is distinct from 'REFUND_REVERSED')) then
    return jsonb_build_object('status', 'stale');
  elsif v_prior.transaction_id = tx and signed = v_prior.signed_at
    and revoked is not distinct from v_prior.revoked_at
    and (grace is not distinct from v_prior.grace_until or kind = 'transaction') then
    return jsonb_build_object('status', 'duplicate');
  elsif v_plan = 'lifetime' and v_prior.owner_id is null then
    perform pg_advisory_xact_lock(hashtextextended(e, 5531));
    v_now := clock_timestamp();
    select * into v_slot from ft_billing.lifetime_slots
      where environment = e and owner_id = v_owner;
    if v_slot.state is distinct from 'pending' then
      -- Interrupted or out-of-band sale. Honor a verified payment when
      -- capacity permits, and never displace somebody else's pending payment.
      v_issue := 'no_pending_checkout';
      if v_slot.slot is null then
        select * into v_slot from ft_billing.lifetime_slots where environment = e
          and (state = 'available' or hold_until <= v_now) order by slot limit 1;
      end if;
    end if;
    if v_slot.slot is null then
      v_issue := 'inventory_exhausted';
      v_pending_review := true;
    else
      -- A second Apple ID on one workspace must not consume a second seat.
      if v_slot.state = 'sold' then v_issue := 'additional_purchase'; end if;
      if exists (select 1 from ft_billing.apple_purchases where owner_id = v_owner
         and environment = e and revoked_at is null and coalesce(grace_until, expires_at) > v_now)
      then v_issue := 'subscription_overlap'; end if;
      update ft_billing.lifetime_slots set state = 'sold', owner_id = v_owner,
        attempt_id = null, hold_until = null, changed_at = v_now
        where environment = e and slot = v_slot.slot;
    end if;
  end if;
  if v_issue is not null then
    insert into ft_billing.apple_review (environment, transaction_id, original_id, reason)
      values (e, tx, orig, v_issue) on conflict do nothing;
    if v_pending_review then return jsonb_build_object('status','review'); end if;
  end if;
  -- A client restore carries no renewal info. Preserve Apple's grace decision
  -- for the same billing period, but never carry it to a later renewal.
  if tx = v_prior.transaction_id and kind = 'transaction' and revoked is null then
    grace := v_prior.grace_until;
  end if;
  insert into ft_billing.apple_purchases
    (environment, original_id, transaction_id, owner_id, plan, purchased_at,
     expires_at, grace_until, revoked_at, signed_at)
  values (e, orig, tx, v_owner, v_plan, bought, expiry, grace, revoked, signed)
  on conflict (environment, original_id) do update set
    transaction_id = excluded.transaction_id, plan = excluded.plan, purchased_at = excluded.purchased_at,
    expires_at = excluded.expires_at, grace_until = excluded.grace_until,
    revoked_at = excluded.revoked_at, signed_at = excluded.signed_at;
  if e = 'Production' then
    insert into public.membership_purchases as entitlement
      (provider, original_transaction_id, owner_id, plan, starts_at, expires_at, grace_until, revoked_at)
    values ('app_store', orig, v_owner, v_plan, bought, expiry, grace, revoked)
    on conflict (provider, original_transaction_id) do update set
      plan = excluded.plan, starts_at = excluded.starts_at, expires_at = excluded.expires_at,
      grace_until = excluded.grace_until, revoked_at = excluded.revoked_at
      where entitlement.owner_id = excluded.owner_id;
    if not found then raise exception 'Conflicting purchase owner'; end if;
  end if;
  return jsonb_build_object('status', 'recorded');
end;
$$;

-- Keep privileged functions out of the API schema. Expose only invoker
-- wrappers. Do not give the service role direct INSERT/UPDATE on purchases.
revoke all on all functions in schema ft_billing from public, anon, authenticated, service_role;
grant execute on function ft_billing.checkout(text,text,text,uuid),
  ft_billing.apply_apple(text,jsonb) to service_role;

create function public.followthrough_apple_checkout(
  p_owner_id text, p_environment text, p_action text, p_attempt_id uuid default null
) returns jsonb language sql security invoker set search_path = ''
as $$ select ft_billing.checkout(p_owner_id, p_environment, p_action, p_attempt_id) $$;
create function public.followthrough_apply_apple(p_owner_id text, p_event jsonb)
returns jsonb language sql security invoker set search_path = ''
as $$ select ft_billing.apply_apple(p_owner_id, p_event) $$;

revoke all on function public.followthrough_apple_checkout(text,text,text,uuid),
  public.followthrough_apply_apple(text,jsonb) from public, anon, authenticated, service_role;
grant execute on function public.followthrough_apple_checkout(text,text,text,uuid),
  public.followthrough_apply_apple(text,jsonb) to service_role;
