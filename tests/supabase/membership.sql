-- Created by Cory McCabe
-- Run against a migrated local database. Nothing survives the transaction.
begin;
set local time zone 'America/Chicago';
do $test$
declare
  a text := 'membership-test-' || gen_random_uuid();
  b text := 'membership-test-' || gen_random_uuid();
  t timestamptz := statement_timestamp();
  m jsonb;
  id uuid;
  role_name text;
  table_name text;
begin
  foreach role_name in array array['anon','authenticated'] loop
    foreach table_name in array array['account_memberships','membership_usage','membership_purchases'] loop
      if has_table_privilege(role_name, 'public.' || table_name, 'SELECT,INSERT,UPDATE,DELETE')
         or not (select relrowsecurity from pg_class where oid = ('public.' || table_name)::regclass) then
        raise exception 'Exposed membership table %', table_name;
      end if;
    end loop;
    if has_function_privilege(role_name,'public.followthrough_membership(text,timestamptz,text)','EXECUTE')
       or has_function_privilege(role_name,'public.followthrough_consume_free_use(text,text,text,text)','EXECUTE') then
      raise exception 'Exposed membership RPC';
    end if;
  end loop;
  if has_table_privilege('service_role','public.membership_purchases','INSERT,UPDATE,DELETE')
    then raise exception 'The runtime cannot mint purchases'; end if;

  set local role service_role;
  if public.followthrough_membership(a, t) is not null then raise exception 'Unknown account'; end if;
  insert into public.account_sign_ins (provider, subject, owner_id, created_at)
    values ('apple', a, a, 0), ('google', a, a, 0), ('apple', b, b, 0);
  if (public.followthrough_membership(a)->>'status') is distinct from 'eligible'
     or exists (select 1 from public.account_memberships where owner_id = a) then
    raise exception 'Sign-in started a trial';
  end if;
  m := public.followthrough_membership(a, t - interval '719 hours');
  if m->>'status' is distinct from 'trial'
     or (m->>'trialEndsAt')::timestamptz is distinct from t + interval '1 hour' then
    raise exception 'Wrong trial duration';
  end if;
  select app_account_token into strict id from public.account_memberships where owner_id = a;
  delete from public.account_sign_ins where provider = 'google' and subject = a;
  if public.followthrough_membership(a, t) is distinct from m
     or public.followthrough_membership(a) is distinct from m or
     (select app_account_token from public.account_memberships where owner_id = a) is distinct from id then
    raise exception 'Duplicate activation or unlink reset an existing trial';
  end if;
  if not public.followthrough_consume_free_use(a, 'handoff', repeat('a',64), 'UTC')
    or not public.followthrough_consume_free_use(a, 'ai_capture', repeat('b',64), 'UTC')
    or exists (select 1 from public.membership_usage where owner_id = a) then
    raise exception 'Trial used a Free allowance';
  end if;
  m := public.followthrough_membership(b, t - interval '720 hours');
  if m->>'status' is distinct from 'free' or m->>'handoffsUsed' is distinct from '0'
     or m->>'aiCapturesUsed' is distinct from '0' or public.followthrough_membership(b,t) is distinct from m then
    raise exception 'Exact expiry, isolation or trial reset failed';
  end if;

  if not public.followthrough_consume_free_use(b,'handoff',repeat('a',64),'America/Chicago')
     or not public.followthrough_consume_free_use(b,'handoff',repeat('a',64),'America/Chicago')
     or public.followthrough_consume_free_use(b,'handoff',repeat('b',64),'America/Chicago') then
    raise exception 'Handoff limit or retry failed';
  end if;
  if m->>'aiCapturesPerWeek' is distinct from '7' then
    raise exception 'Missing weekly allowance';
  end if;
  for i in 1..7 loop
    if not public.followthrough_consume_free_use(b,'ai_capture',lpad(to_hex(i),64,'0'),'America/Chicago') then
      raise exception 'Capture % rejected', i;
    end if;
  end loop;
  if public.followthrough_consume_free_use(b,'ai_capture',repeat('c',64),'America/Chicago')
    or not public.followthrough_consume_free_use(b,'ai_capture',lpad('1',64,'0'),'America/Chicago')
    or public.followthrough_membership(b,null,'America/Chicago')->>'aiCapturesUsed' is distinct from '7' then
    raise exception 'Capture limit or retry failed';
  end if;
  if (select period_start from public.membership_usage where owner_id = b and feature = 'ai_capture')
     is distinct from (t at time zone 'America/Chicago')::date - (extract(isodow from t at time zone 'America/Chicago')::int - 1) then
    raise exception 'AI period did not start on local Monday';
  end if;
  update public.membership_usage set period_start = period_start - 1 where owner_id = b and feature = 'handoff';
  if not public.followthrough_consume_free_use(b,'handoff',repeat('b',64),'America/Chicago')
     or public.followthrough_membership(b,null,'America/Chicago')->>'aiCapturesUsed' is distinct from '7' then
    raise exception 'Daily handoff reset affected weekly captures';
  end if;
  update public.membership_usage set period_start = period_start - 7 where owner_id = b and feature = 'ai_capture';
  if public.followthrough_membership(b,null,'America/Chicago')->>'aiCapturesUsed' is distinct from '0'
     or not public.followthrough_consume_free_use(b,'ai_capture',repeat('c',64),'America/Chicago')
     or public.followthrough_membership(b,null,'America/Chicago')->>'aiCapturesUsed' is distinct from '1'
     or public.followthrough_membership(b,null,'America/Chicago')->>'handoffsUsed' is distinct from '1' then
    raise exception 'Weekly capture reset failed';
  end if;

  reset role;
  insert into public.membership_purchases
    (provider,original_transaction_id,owner_id,plan,starts_at,expires_at,grace_until)
    values ('app_store',a,a,'monthly',t-interval '1 day',t+interval '1 day',null),
           ('app_store',b,b,'annual',t-interval '1 year',t-interval '1 hour',t+interval '1 hour');
  if public.followthrough_membership(a)->>'status' is distinct from 'paid'
     or public.followthrough_membership(b)->>'status' is distinct from 'grace' then
    raise exception 'Paid or grace precedence failed';
  end if;
  insert into public.membership_purchases(provider,original_transaction_id,owner_id,plan,starts_at)
    values ('app_store',b || '-life',b,'lifetime',t);
  if public.followthrough_membership(b)->>'plan' is distinct from 'lifetime' then
    raise exception 'Lifetime precedence failed';
  end if;
  update public.membership_purchases set revoked_at = t where owner_id = b;
  if public.followthrough_membership(b,t)->>'status' is distinct from 'free' then
    raise exception 'Revocation restarted trial';
  end if;
  -- An account that paid before capturing cannot earn another 30 days on lapse.
  update public.account_memberships set trial_started_at = null where owner_id = a;
  update public.membership_purchases set expires_at = t where owner_id = a;
  if public.followthrough_membership(a,t)->>'status' is distinct from 'free' then
    raise exception 'Expired subscription stacked with a trial';
  end if;
  set local role service_role;
  perform public.followthrough_begin_account_deletion(b);
  if public.followthrough_membership(b,t) is not null then raise exception 'Pending deletion'; end if;
  delete from public.account_sign_ins where owner_id in (a,b);
  if exists (select 1 from public.account_memberships where owner_id in (a,b))
     or exists (select 1 from public.membership_purchases where owner_id in (a,b))
     or exists (select 1 from public.membership_usage where owner_id in (a,b)) then
    raise exception 'Last sign-in did not clean up membership data';
  end if;
end;
$test$;
rollback;
