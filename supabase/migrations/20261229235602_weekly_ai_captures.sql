-- Created by Cory McCabe
-- Membership is still disabled. A calendar-month count cannot be attributed
-- to particular weeks, so stop if metering has begun since the preflight.
lock table public.membership_usage in access exclusive mode;
do $preflight$
begin
  if exists (select 1 from public.membership_usage where feature = 'ai_capture') then
    raise exception 'Reconcile monthly AI usage before switching to weekly metering';
  end if;
end;
$preflight$;

-- AI periods start on local Mondays. Handoff periods remain local days.
alter table public.membership_usage
  drop constraint membership_usage_check,
  add constraint membership_usage_window check (
    case feature
      when 'ai_capture' then extract(isodow from period_start) = 1 and cardinality(use_keys) between 1 and 7
      when 'handoff' then cardinality(use_keys) = 1
      else false
    end
  );

-- The Worker supplies ONLY the timestamp persisted with the first successful
-- capture. A read without that marker never starts a trial or creates a row.
create or replace function public.followthrough_membership(
  p_owner_id text, p_first_capture_at timestamptz default null, p_time_zone text default 'UTC'
) returns jsonb language plpgsql security invoker set search_path = ''
as $$
declare
  v_now timestamptz := statement_timestamp();
  v_today date := (v_now at time zone p_time_zone)::date;
  v_week date := date_trunc('week', v_today::timestamp)::date;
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
    select coalesce(max(cardinality(use_keys)) filter (where feature = 'ai_capture' and period_start >= v_week), 0),
           coalesce(max(cardinality(use_keys)) filter (where feature = 'handoff' and period_start >= v_today), 0)
      into v_ai, v_handoffs from public.membership_usage where owner_id = p_owner_id;
  end if;
  return jsonb_build_object(
    'status', v_status, 'plan', v_purchase.plan, 'trialStartedAt', v_start,
    'trialEndsAt', v_end, 'paidThrough', coalesce(v_purchase.grace_until, v_purchase.expires_at),
    'aiCapturesUsed', v_ai, 'aiCapturesPerWeek', 7, 'handoffsUsed', v_handoffs
  );
end;
$$;

-- Server-only check and consume, serialized with membership reads and trial
-- activation. The caller passes a stable capture-group key or handoff task key.
create or replace function public.followthrough_consume_free_use(
  p_owner_id text, p_feature text, p_use_key text, p_time_zone text
) returns boolean language plpgsql security invoker set search_path = ''
as $$
declare
  v_access jsonb;
  v_status text;
  v_period date := (statement_timestamp() at time zone p_time_zone)::date;
  v_limit integer;
  v_previous public.membership_usage%rowtype;
begin
  if p_feature is null or p_feature not in ('ai_capture', 'handoff')
     or p_use_key is null or p_use_key !~ '^[a-f0-9]{64}$' or p_time_zone is null then
    raise exception 'Invalid usage parameters';
  end if;
  v_access := public.followthrough_membership(p_owner_id, null, p_time_zone);
  v_status := v_access->>'status';
  if v_status is null then return false; end if;
  if v_status in ('trial', 'paid', 'grace') then return true; end if;
  -- Eligible accounts start with a capture, never a metered free use.
  if v_status <> 'free' then return false; end if;
  if p_feature = 'ai_capture' then
    v_period := date_trunc('week', v_period::timestamp)::date;
    v_limit := (v_access->>'aiCapturesPerWeek')::integer;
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
