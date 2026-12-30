-- Created by Cory McCabe
-- Several sign-ins can share an owner. A trial belongs to that owner and
-- never to a device, email address, sign-in provider or billing provider.
create table public.account_memberships (
  owner_id text primary key,
  app_account_token uuid not null unique default gen_random_uuid(),
  trial_started_at timestamptz check (isfinite(trial_started_at))
);

-- Only a future verified App Store event handler may populate this table.
-- A subscription renewal updates the same original transaction.
create table public.membership_purchases (
  provider text not null check (provider = 'app_store'),
  original_transaction_id text not null check (length(original_transaction_id) > 0),
  owner_id text not null references public.account_memberships on delete cascade,
  plan text not null check (plan in ('monthly', 'annual', 'lifetime')),
  starts_at timestamptz not null check (isfinite(starts_at)),
  expires_at timestamptz,
  grace_until timestamptz,
  revoked_at timestamptz,
  primary key (provider, original_transaction_id),
  check ((plan = 'lifetime') = (expires_at is null)),
  check (expires_at is null or (isfinite(expires_at) and expires_at > starts_at)),
  check (grace_until is null or
    (expires_at is not null and isfinite(grace_until) and grace_until > expires_at))
);
create index membership_purchases_owner on public.membership_purchases (owner_id);

-- Keep only the current window of opaque retry keys. No tasks or email text.
create table public.membership_usage (
  owner_id text not null references public.account_memberships on delete cascade,
  feature text not null check (feature in ('ai_capture', 'handoff')),
  period_start date not null,
  use_keys text[] not null,
  primary key (owner_id, feature),
  check (cardinality(use_keys) between 1 and
    case feature when 'handoff' then 1 else 90 end)
);

alter table public.account_memberships enable row level security;
alter table public.membership_purchases enable row level security;
alter table public.membership_usage enable row level security;
revoke all on public.account_memberships, public.membership_purchases, public.membership_usage
  from public, anon, authenticated, service_role;
grant select, insert, delete on public.account_memberships to service_role;
grant update (trial_started_at) on public.account_memberships to service_role;
grant select on public.membership_purchases to service_role;
grant select, insert, update on public.membership_usage to service_role;

-- Account deletion already removes every sign-in after disconnecting providers.
-- Removing one linked method must preserve the membership of the others.
create function public.followthrough_remove_membership()
returns trigger language plpgsql security invoker set search_path = ''
as $$
begin
  if not exists (select 1 from public.account_sign_ins where owner_id = old.owner_id) then
    delete from public.account_memberships where owner_id = old.owner_id;
  end if;
  return old;
end;
$$;
revoke all on function public.followthrough_remove_membership() from public, anon, authenticated;
create trigger remove_last_sign_in_membership after delete on public.account_sign_ins
  for each row execute function public.followthrough_remove_membership();

-- The Worker supplies ONLY the timestamp persisted with the first successful
-- capture. A read without that marker never starts a trial or creates a row.
create function public.followthrough_membership(
  p_owner_id text, p_first_capture_at timestamptz default null, p_time_zone text default 'UTC'
) returns jsonb language plpgsql security invoker set search_path = ''
as $$
declare
  v_now timestamptz := statement_timestamp();
  v_today date := (v_now at time zone p_time_zone)::date;
  v_month date := date_trunc('month', v_today::timestamp)::date;
  v_start timestamptz;
  v_end timestamptz;
  v_purchase public.membership_purchases%rowtype;
  v_status text;
  v_ai integer := 0;
  v_handoffs integer := 0;
begin
  if p_first_capture_at is not null and
     (not isfinite(p_first_capture_at) or p_first_capture_at > v_now + interval '1 minute') then
    raise exception 'Invalid capture timestamp';
  end if;
  -- Same per-owner lock as sign-in linking and account deletion.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_owner_id, 41));
  perform 1 from public.account_sign_ins
    where owner_id = p_owner_id and not deletion_pending for key share;
  if not found then return null; end if;

  select trial_started_at into v_start from public.account_memberships where owner_id = p_owner_id;
  if v_start is null and p_first_capture_at is not null and
     not exists (select 1 from public.membership_purchases where owner_id = p_owner_id) then
    insert into public.account_memberships (owner_id, trial_started_at)
      values (p_owner_id, least(p_first_capture_at, v_now))
      on conflict (owner_id) do update set trial_started_at = excluded.trial_started_at
        where public.account_memberships.trial_started_at is null;
    select trial_started_at into v_start from public.account_memberships where owner_id = p_owner_id;
  end if;
  -- An absolute duration, including across daylight-saving changes.
  v_end := v_start + interval '720 hours';

  select * into v_purchase from public.membership_purchases
    where owner_id = p_owner_id and starts_at <= v_now and revoked_at is null
      and (expires_at is null or coalesce(grace_until, expires_at) > v_now)
    order by coalesce(grace_until, expires_at) desc nulls first, original_transaction_id
    limit 1;
  if found then
    v_status := case when v_purchase.expires_at <= v_now then 'grace' else 'paid' end;
  elsif v_end > v_now then
    v_status := 'trial';
  elsif v_start is null and not exists (
    select 1 from public.membership_purchases where owner_id = p_owner_id
  ) then
    v_status := 'eligible';
  else
    v_status := 'free';
    select coalesce(max(cardinality(use_keys)) filter (where feature = 'ai_capture' and period_start >= v_month), 0),
           coalesce(max(cardinality(use_keys)) filter (where feature = 'handoff' and period_start >= v_today), 0)
      into v_ai, v_handoffs from public.membership_usage where owner_id = p_owner_id;
  end if;
  return jsonb_build_object(
    'status', v_status, 'plan', v_purchase.plan, 'trialStartedAt', v_start,
    'trialEndsAt', v_end, 'paidThrough', coalesce(v_purchase.grace_until, v_purchase.expires_at),
    'aiCapturesUsed', v_ai, 'handoffsUsed', v_handoffs
  );
end;
$$;

-- Server-only check and consume, serialized with membership reads and trial
-- activation. The caller passes a stable capture-group key or handoff task key.
create function public.followthrough_consume_free_use(
  p_owner_id text, p_feature text, p_use_key text, p_time_zone text
) returns boolean language plpgsql security invoker set search_path = ''
as $$
declare
  v_status text;
  v_period date := (statement_timestamp() at time zone p_time_zone)::date;
  v_limit integer;
  v_previous public.membership_usage%rowtype;
begin
  if p_feature is null or p_feature not in ('ai_capture', 'handoff')
     or p_use_key is null or p_use_key !~ '^[a-f0-9]{64}$' or p_time_zone is null then
    raise exception 'Invalid usage parameters';
  end if;
  v_status := public.followthrough_membership(p_owner_id, null, p_time_zone)->>'status';
  if v_status is null then return false; end if;
  if v_status in ('trial', 'paid', 'grace') then return true; end if;
  -- Eligible accounts start with a capture, never a metered free use.
  if v_status <> 'free' then return false; end if;
  if p_feature = 'ai_capture' then
    v_period := date_trunc('month', v_period::timestamp)::date;
    v_limit := 90;
  else
    v_limit := 1;
  end if;
  select * into v_previous from public.membership_usage
    where owner_id = p_owner_id and feature = p_feature;
  if found and v_previous.period_start >= v_period then
    if p_use_key = any(v_previous.use_keys) then return true; end if;
    if cardinality(v_previous.use_keys) >= v_limit then return false; end if;
    update public.membership_usage set use_keys = array_append(use_keys, p_use_key)
      where owner_id = p_owner_id and feature = p_feature;
  else
    insert into public.membership_usage (owner_id, feature, period_start, use_keys)
      values (p_owner_id, p_feature, v_period, array[p_use_key])
      on conflict (owner_id, feature) do update
        set period_start = excluded.period_start, use_keys = excluded.use_keys;
  end if;
  return true;
end;
$$;
revoke all on function public.followthrough_membership(text, timestamptz, text)
  from public, anon, authenticated;
revoke all on function public.followthrough_consume_free_use(text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.followthrough_membership(text, timestamptz, text)
  to service_role;
grant execute on function public.followthrough_consume_free_use(text, text, text, text)
  to service_role;
