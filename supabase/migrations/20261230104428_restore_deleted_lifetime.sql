-- Created by Cory McCabe
-- A sold spot stays sold when an account is deleted. Retain an Apple chain,
-- the spot and its refund state, never a workspace ID, account token or JWS.
create table ft_billing.lifetime_receipts (
  environment text not null,
  original_id text not null,
  slot smallint not null,
  signed_at timestamptz not null,
  revoked_at timestamptz,
  primary key (environment, original_id),
  foreign key (environment, slot) references ft_billing.lifetime_slots(environment, slot)
);
alter table ft_billing.lifetime_receipts enable row level security;
revoke all on ft_billing.lifetime_receipts from public, anon, authenticated, service_role;
insert into ft_billing.lifetime_receipts (environment,original_id,slot,signed_at,revoked_at)
select p.environment,p.original_id,s.slot,p.signed_at,p.revoked_at
from ft_billing.apple_purchases p
join ft_billing.lifetime_slots s on s.environment=p.environment and s.owner_id=p.owner_id
where p.plan='lifetime' and s.state='sold';

create or replace function ft_billing.apply_apple(p_owner_id text, p_event jsonb)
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
  receipt ft_billing.lifetime_receipts%rowtype;
  reclaim boolean := false;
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
  select * into receipt from ft_billing.lifetime_receipts
    where environment = e and original_id = orig;
  if receipt.slot is not null then
    if v_plan <> 'lifetime' then return jsonb_build_object('status','review'); end if;
    if v_prior.owner_id is not null then
      -- Notifications still carry the original token after a restore.
      v_owner := v_prior.owner_id;
    else
      -- Refunds and reversals can arrive between deletion and restore.
      if signed < receipt.signed_at then
        return jsonb_build_object('status',case when p_owner_id is null then 'stale' else 'review' end);
      end if;
      if p_owner_id is null then
        if revoked is not null or kind = 'REFUND_REVERSED' then
          update ft_billing.lifetime_receipts set signed_at=signed, revoked_at=revoked
            where environment=e and original_id=orig;
          return jsonb_build_object('status','recorded');
        end if;
        return jsonb_build_object('status','stale');
      end if;
      -- Only the private verifier can assert a matching signed AppTransaction
      -- and a current entitlement submitted by Restore Purchases.
      if kind is distinct from 'RESTORE_LIFETIME' then
        return jsonb_build_object('status','account_mismatch');
      end if;
      if receipt.revoked_at is not null or revoked is not null then
        return jsonb_build_object('status','review');
      end if;
      v_owner := p_owner_id;
      reclaim := true;
    end if;
  elsif token is not null then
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
        where owner_id = v_owner and (receipt.slot is not null or token is null or app_account_token = token)) then
      v_issue := 'account_deleted';
    end if;
  end if;
  if v_issue is not null then
    v_pending_review := true;
  elsif reclaim then
    perform pg_advisory_xact_lock(hashtextextended(e, 5531));
    if exists (select 1 from ft_billing.lifetime_slots where environment=e and owner_id=v_owner) then
      return jsonb_build_object('status','review');
    end if;
    update ft_billing.lifetime_slots set owner_id=v_owner, changed_at=clock_timestamp()
      where environment=e and slot=receipt.slot and state='sold' and owner_id is null;
    if not found then return jsonb_build_object('status','account_mismatch'); end if;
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
  if v_plan = 'lifetime' then
    insert into ft_billing.lifetime_receipts(environment, original_id, slot, signed_at, revoked_at)
      values (e, orig, coalesce(receipt.slot, v_slot.slot), signed, revoked)
      on conflict (environment,original_id) do update set
        signed_at=excluded.signed_at, revoked_at=excluded.revoked_at;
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
