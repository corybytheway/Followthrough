-- Created by Cory McCabe
-- Run against a disposable local database only.
begin;
do $$
declare r text;
begin
  foreach r in array array['anon','authenticated'] loop
    assert not has_function_privilege(r,'public.followthrough_testflight_membership(text,text,timestamptz,text,text)','execute');
    assert not has_table_privilege(r,'ft_billing.sandbox_memberships','select,insert,update,delete');
  end loop;
  assert not has_table_privilege('service_role','ft_billing.sandbox_memberships','select,insert,update,delete');
end $$;
insert into public.account_sign_ins(provider,subject,owner_id,created_at)
  select 'apple', 'flight-'||i, 'flight-'||i, 0 from generate_series(1,5) i;
set local role service_role;
do $$
declare
  t timestamptz := statement_timestamp();
  m jsonb;
  evt jsonb;
  tz text := 'America/Chicago';
  token text;
  i int;
begin
  assert public.followthrough_testflight_membership('unknown') is null;
  assert public.followthrough_testflight_membership('flight-1')->>'status' = 'eligible';
  m := public.followthrough_testflight_membership('flight-1',tz,t - interval '719 hours');
  assert m->>'status' = 'trial' and (m->>'trialEndsAt')::timestamptz = t + interval '1 hour';
  assert public.followthrough_testflight_membership('flight-1',tz,t) = m;
  assert public.followthrough_membership('flight-1')->>'status' = 'eligible';
  assert public.followthrough_membership('flight-2', t - interval '1 hour')->>'status' = 'trial';
  assert public.followthrough_testflight_membership('flight-2')->>'status' = 'eligible';
  assert public.followthrough_testflight_membership('flight-2',tz,t-interval '720 hours')->>'status' = 'free';
  for i in 1..7 loop
    assert public.followthrough_testflight_membership('flight-2',tz,null,'ai_capture',repeat(i::text,64)) = 'true'::jsonb;
  end loop;
  assert public.followthrough_testflight_membership('flight-2',tz,null,'ai_capture',repeat('1',64)) = 'true'::jsonb;
  assert public.followthrough_testflight_membership('flight-2',tz,null,'ai_capture',repeat('8',64)) = 'false'::jsonb;
  assert public.followthrough_testflight_membership('flight-2',tz,null,'handoff',repeat('a',64)) = 'true'::jsonb;
  assert public.followthrough_testflight_membership('flight-2',tz,null,'handoff',repeat('a',64)) = 'true'::jsonb;
  assert public.followthrough_testflight_membership('flight-2',tz,null,'handoff',repeat('b',64)) = 'false'::jsonb;
  assert public.followthrough_testflight_membership('flight-2',tz)->>'aiCapturesUsed' = '7';
  assert public.followthrough_membership('flight-2')->>'status' = 'trial';
  assert not exists(select 1 from public.membership_usage where owner_id like 'flight-%');

  token := public.followthrough_apple_checkout('flight-3','Sandbox','offer')->>'appAccountToken';
  evt := jsonb_build_object('environment','Sandbox','event','transaction','appAccountToken',token,
    'productId','com.ethos.followthrough.pro.monthly','originalId','991','transactionId','991',
    'purchasedAt',t-interval '10 hours','signedAt',t-interval '10 hours','expiresAt',t+interval '1 hour');
  assert public.followthrough_apply_apple('flight-3',evt)->>'status' = 'recorded';
  assert public.followthrough_apply_apple('flight-3',evt)->>'status' = 'duplicate';
  assert public.followthrough_testflight_membership('flight-3')->>'plan' = 'monthly';
  assert public.followthrough_membership('flight-3')->>'status' = 'eligible';
  evt := evt || jsonb_build_object('event','DID_RENEW','transactionId','992',
      'productId','com.ethos.followthrough.pro.annual','purchasedAt',t-interval '4 hours',
      'signedAt',t-interval '4 hours','expiresAt', t+interval '4 hours');
  assert public.followthrough_apply_apple(null,evt)->>'status' = 'recorded';
  assert public.followthrough_testflight_membership('flight-3')->>'plan' = 'annual';
  assert public.followthrough_apply_apple(null,evt || jsonb_build_object('event','DID_CHANGE_RENEWAL_STATUS',
    'signedAt',t-interval '3 hours'))->>'status' = 'recorded';
  assert public.followthrough_testflight_membership('flight-3')->>'status' = 'paid';
  assert public.followthrough_apply_apple(null,evt || jsonb_build_object('event','REFUND',
    'signedAt',t-interval '1 hour','revokedAt',t-interval '1 hour'))->>'status' = 'recorded';
  assert public.followthrough_testflight_membership('flight-3',tz,t)->>'status' = 'free';
  assert public.followthrough_membership('flight-3')->>'status' = 'eligible';

  token := public.followthrough_apple_checkout('flight-4','Sandbox','offer')->>'appAccountToken';
  evt := evt || jsonb_build_object('event','DID_FAIL_TO_RENEW','originalId','993','transactionId','993',
    'appAccountToken',token,'signedAt',t-interval '1 hour','expiresAt',t-interval '1 hour','graceUntil',t+interval '1 hour');
  assert public.followthrough_apply_apple(null,evt)->>'status' = 'recorded';
  assert public.followthrough_testflight_membership('flight-4')->>'status' = 'grace';
  assert public.followthrough_apply_apple(null,(evt-'graceUntil')||jsonb_build_object('event','EXPIRED','signedAt',t))->>'status' = 'recorded';
  assert public.followthrough_testflight_membership('flight-4')->>'status' = 'free';
  assert public.followthrough_membership('flight-4')->>'status' = 'eligible';
  assert public.followthrough_apply_apple(null,(evt-'graceUntil')||jsonb_build_object('environment','Production',
    'event','transaction','signedAt',t,'expiresAt',t+interval '90 days'))->>'status' = 'recorded';
  assert public.followthrough_membership('flight-4')->>'status' = 'paid';
  assert public.followthrough_testflight_membership('flight-4')->>'status' = 'free';
end $$;
reset role;
update ft_billing.sandbox_memberships set ai_week = ai_week-7, handoff_day = handoff_day-1 where owner_id = 'flight-2';
do $$ begin
  assert public.followthrough_testflight_membership('flight-2','America/Chicago')->>'aiCapturesUsed' = '0';
  assert public.followthrough_testflight_membership('flight-2','America/Chicago')->>'handoffsUsed' = '0';
end $$;
delete from public.account_sign_ins where owner_id like 'flight-%';
do $$ begin
  assert not exists (select 1 from ft_billing.sandbox_memberships where owner_id like 'flight-%');
end $$;
rollback;
