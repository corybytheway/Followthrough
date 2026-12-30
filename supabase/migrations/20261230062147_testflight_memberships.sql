-- Created by Cory McCabe
-- Keep beta entitlement dates and usage independent of public membership.
-- The account token and account deletion lifecycle are shared across devices.
create table ft_billing.sandbox_memberships (
  owner_id text primary key references public.account_memberships on delete cascade,
  trial_started_at timestamptz check (isfinite(trial_started_at)),
  ai_week date check (extract(isodow from ai_week) = 1),
  ai_keys text[] not null default '{}' check (cardinality(ai_keys) <= 7),
  handoff_day date,
  handoff_key text
);
alter table ft_billing.sandbox_memberships enable row level security;
revoke all on ft_billing.sandbox_memberships from public, anon, authenticated, service_role;

-- Same owner lock, absolute 720-hour trial, local Monday and daily handoff as
-- production. Only the server can pass a persisted successful capture marker.
create function ft_billing.testflight_membership(
  p_owner_id text, p_time_zone text, p_first_capture_at timestamptz,
  p_feature text, p_use_key text
) returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_now timestamptz := statement_timestamp();
  v_today date := (v_now at time zone p_time_zone)::date;
  v_week date := date_trunc('week', v_today::timestamp)::date;
  v_beta ft_billing.sandbox_memberships%rowtype;
  v_purchase ft_billing.apple_purchases%rowtype;
  v_end timestamptz;
  v_status text;
  v_history boolean;
  v_ai text[] := '{}';
  v_handoff text;
begin
  if p_time_zone is null or (p_first_capture_at is not null and
     (not isfinite(p_first_capture_at) or p_first_capture_at > v_now + interval '1 minute')) or
     (p_feature is null) <> (p_use_key is null) or (p_feature is not null and
     (p_feature not in ('ai_capture', 'handoff') or p_use_key !~ '^[a-f0-9]{64}$'
       or p_first_capture_at is not null)) then
    raise exception 'Invalid TestFlight membership request';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_owner_id, 41));
  perform 1 from public.account_sign_ins
    where owner_id = p_owner_id and not deletion_pending for key share;
  if not found then
    if p_feature is not null then return 'false'::jsonb; end if;
    return null;
  end if;

  select * into v_beta from ft_billing.sandbox_memberships where owner_id = p_owner_id;
  select exists(select 1 from ft_billing.apple_purchases
      where owner_id = p_owner_id and environment = 'Sandbox') into v_history;
  if v_beta.trial_started_at is null and p_first_capture_at is not null and not v_history then
    insert into public.account_memberships(owner_id) values (p_owner_id) on conflict do nothing;
    insert into ft_billing.sandbox_memberships(owner_id, trial_started_at)
      values (p_owner_id, least(p_first_capture_at, v_now))
      on conflict (owner_id) do update set trial_started_at = excluded.trial_started_at
      returning * into v_beta;
  end if;
  v_end := v_beta.trial_started_at + interval '720 hours';
  select * into v_purchase from ft_billing.apple_purchases
    where environment = 'Sandbox' and owner_id = p_owner_id and purchased_at <= v_now
      and revoked_at is null and (expires_at is null or coalesce(grace_until, expires_at) > v_now)
    order by coalesce(grace_until, expires_at) desc nulls first, original_id limit 1;
  if found then
    v_status := case when v_purchase.expires_at <= v_now then 'grace' else 'paid' end;
  elsif v_end > v_now then v_status := 'trial';
  elsif v_beta.trial_started_at is null and not v_history then v_status := 'eligible';
  else v_status := 'free';
  end if;

  if v_beta.ai_week >= v_week then v_ai := v_beta.ai_keys; end if;
  if v_beta.handoff_day >= v_today then v_handoff := v_beta.handoff_key; end if;
  if p_feature is null then
    return jsonb_build_object(
      'status', v_status, 'plan', v_purchase.plan, 'trialStartedAt', v_beta.trial_started_at,
      'trialEndsAt', v_end, 'paidThrough', coalesce(v_purchase.grace_until, v_purchase.expires_at),
      'aiCapturesUsed', cardinality(v_ai), 'aiCapturesPerWeek', 7,
      'handoffsUsed', case when v_handoff is null then 0 else 1 end
    );
  end if;
  if v_status <> 'free' then return to_jsonb(v_status <> 'eligible'); end if;
  if p_feature = 'ai_capture' then
    if p_use_key = any(v_ai) then return 'true'::jsonb; end if;
    if cardinality(v_ai) >= 7 then return 'false'::jsonb; end if;
    insert into ft_billing.sandbox_memberships(owner_id, ai_week, ai_keys)
      values(p_owner_id, greatest(v_week, v_beta.ai_week), array_append(v_ai, p_use_key))
      on conflict (owner_id) do update set ai_week = excluded.ai_week, ai_keys = excluded.ai_keys;
  else
    if v_handoff is not null then return to_jsonb(v_handoff = p_use_key); end if;
    insert into ft_billing.sandbox_memberships(owner_id, handoff_day, handoff_key)
      values(p_owner_id, v_today, p_use_key)
      on conflict (owner_id) do update set handoff_day = excluded.handoff_day, handoff_key = excluded.handoff_key;
  end if;
  return 'true'::jsonb;
end;
$$;

create function public.followthrough_testflight_membership(
  p_owner_id text, p_time_zone text default 'UTC', p_first_capture_at timestamptz default null,
  p_feature text default null, p_use_key text default null
) returns jsonb language sql security invoker set search_path = ''
as $$ select ft_billing.testflight_membership(p_owner_id,p_time_zone,p_first_capture_at,p_feature,p_use_key) $$;
revoke all on function ft_billing.testflight_membership(text,text,timestamptz,text,text),
  public.followthrough_testflight_membership(text,text,timestamptz,text,text) from public, anon, authenticated;
grant execute on function ft_billing.testflight_membership(text,text,timestamptz,text,text),
  public.followthrough_testflight_membership(text,text,timestamptz,text,text) to service_role;
