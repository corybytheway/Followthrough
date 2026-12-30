-- Created by Cory McCabe
-- Run only against a fresh local database after all migrations.
begin;
do $$
declare r text;
begin
  foreach r in array array['anon','authenticated'] loop
    assert not has_function_privilege(r,'public.followthrough_apply_apple(text,jsonb)','execute');
    assert not has_function_privilege(r,'public.followthrough_apple_checkout(text,text,text,uuid)','execute');
    assert not has_schema_privilege(r,'ft_billing','usage');
  end loop;
  assert not has_table_privilege('service_role','public.membership_purchases','insert,update,delete');
  assert not has_table_privilege('service_role','ft_billing.lifetime_slots','insert,update,delete');
end $$;

insert into public.account_sign_ins(provider,subject,owner_id,created_at)
  select 'apple', 'test-'||i, 'test-'||i, 0 from generate_series(1,105) as i;
set local role service_role;
do $$
declare
  t timestamptz := statement_timestamp() - interval '1 hour';
  a uuid := gen_random_uuid();
  b uuid := gen_random_uuid();
  m jsonb;
  token_a text;
  token_b text;
  evt jsonb;
  renewal jsonb;
  sale jsonb;
  env text := 'Production';
  i integer;
begin
  assert public.followthrough_apple_checkout('unknown',env,'offer') is null;
  m := public.followthrough_apple_checkout('test-1',env,'offer');
  token_a := m->>'appAccountToken';
  token_b := public.followthrough_apple_checkout('test-2',env,'offer')->>'appAccountToken';
  assert m->>'status' = 'available' and token_a <> token_b;
  assert public.followthrough_membership('test-1')->>'status' = 'eligible';
  evt := jsonb_build_object('environment', env, 'event', 'transaction', 'appAccountToken', token_a,
    'productId','com.ethos.followthrough.pro.monthly','originalId','1001','transactionId','1001',
    'purchasedAt', t - interval '30 days','signedAt',t,'expiresAt',t+interval '1 day');
  assert public.followthrough_apply_apple('test-2',evt)->>'status' = 'account_mismatch';
  assert public.followthrough_apply_apple('test-1',evt)->>'status' = 'recorded';
  assert public.followthrough_apply_apple(null,evt)->>'status' = 'duplicate';
  assert public.followthrough_apply_apple('test-2',evt-'appAccountToken')->>'status' = 'account_mismatch';
  assert public.followthrough_apply_apple('test-1',evt-'appAccountToken')->>'status' = 'duplicate';
  assert public.followthrough_membership('test-1')->>'plan' = 'monthly';
  assert public.followthrough_apple_checkout('test-1',env,'reserve',a)->>'status' = 'subscribed';
  renewal := evt || jsonb_build_object('event','DID_RENEW', 'transactionId','1002',
    'productId','com.ethos.followthrough.pro.annual','purchasedAt',t-interval '29 days',
    'signedAt',t+interval '1 minute','expiresAt', t + interval '330 days');
  assert public.followthrough_apply_apple(null,renewal)->>'status' = 'recorded';
  assert public.followthrough_apply_apple(null,evt||jsonb_build_object('signedAt',t+interval '2 minutes'))->>'status' = 'stale';
  assert public.followthrough_membership('test-1')->>'plan' = 'annual';
  assert public.followthrough_apply_apple(null,renewal||jsonb_build_object('event','REFUND',
    'signedAt',t+interval '3 minutes','revokedAt',t+interval '3 minutes'))->>'status' = 'recorded';
  assert public.followthrough_apply_apple('test-1',renewal||jsonb_build_object('signedAt',t+interval '4 minutes'))->>'status' = 'stale';
  assert public.followthrough_membership('test-1')->>'status' = 'free';

  evt := evt || jsonb_build_object('appAccountToken',token_b,'originalId','2001','transactionId','2001',
    'expiresAt',t,'event','DID_FAIL_TO_RENEW','graceUntil',t+interval '1 day');
  assert public.followthrough_apply_apple(null,evt)->>'status' = 'recorded';
  assert public.followthrough_membership('test-2')->>'status' = 'grace';
  assert public.followthrough_apple_checkout('test-2',env,'reserve',a)->>'status' = 'subscribed';
  assert public.followthrough_apply_apple('test-2',(evt-'graceUntil') ||
    jsonb_build_object('event','transaction','signedAt',t+interval '5 minutes'))->>'status' = 'recorded';
  assert public.followthrough_membership('test-2')->>'status' = 'grace';
  assert public.followthrough_apply_apple(null,(evt-'graceUntil') ||
    jsonb_build_object('event','GRACE_PERIOD_EXPIRED','signedAt',t+interval '10 minutes'))->>'status' = 'recorded';
  assert public.followthrough_membership('test-2')->>'status' = 'free';

  sale := jsonb_build_object('environment','Sandbox','appAccountToken',token_a,'event','transaction',
    'productId','com.ethos.followthrough.pro.lifetime','originalId','3001','transactionId','3001',
    'purchasedAt',t,'signedAt',t);
  assert public.followthrough_apple_checkout('test-1','Sandbox','reserve',a)->>'status' = 'reserved';
  assert public.followthrough_apple_checkout('test-1','Sandbox','begin',a)->>'status' = 'ready';
  assert public.followthrough_apply_apple('test-1',sale)->>'status' = 'recorded';
  assert public.followthrough_membership('test-1')->>'status' = 'free';
  assert public.followthrough_apple_checkout('test-1','Sandbox','offer')->>'status' = 'owned';

  assert public.followthrough_apple_checkout('test-1',env,'begin',a)->>'status' = 'unavailable';
  assert public.followthrough_apple_checkout('test-1',env,'reserve',a)->>'status' = 'reserved';
  assert public.followthrough_apple_checkout('test-1',env,'reserve',a)->>'status' = 'reserved';
  assert public.followthrough_apple_checkout('test-1',env,'reserve',b)->>'status' = 'held';
  assert public.followthrough_apple_checkout('test-1',env,'begin',b)->>'status' = 'unavailable';
  assert public.followthrough_apple_checkout('test-1',env,'begin',a)->>'status' = 'ready';
  assert public.followthrough_apple_checkout('test-1',env,'begin',a)->>'status' = 'pending';
  assert public.followthrough_apple_checkout('test-2',env,'cancel',a)->>'status' = 'unchanged';
  assert public.followthrough_apple_checkout('test-1',env,'cancel',a)->>'status' = 'cancelled';
  assert public.followthrough_apple_checkout('test-1',env,'reserve',b)->>'status' = 'reserved';
  assert public.followthrough_apple_checkout('test-1',env,'begin',b)->>'status' = 'ready';
  sale := sale||jsonb_build_object('environment',env);
  assert public.followthrough_apply_apple(null,sale)->>'status' = 'recorded';
  assert public.followthrough_apply_apple('test-1',sale)->>'status' = 'duplicate';
  assert public.followthrough_apple_checkout('test-1',env,'cancel',b)->>'status' = 'unchanged';
  assert public.followthrough_membership('test-1')->>'plan' = 'lifetime';
  for i in 2..100 loop
    a := gen_random_uuid();
    m := public.followthrough_apple_checkout('test-'||i,env,'reserve',a);
    assert m->>'status' = 'reserved';
    assert public.followthrough_apple_checkout('test-'||i,env,'begin',a)->>'status' = 'ready';
    assert public.followthrough_apply_apple('test-'||i,sale||jsonb_build_object(
      'appAccountToken',m->>'appAccountToken','transactionId',(3000+i)::text,
      'originalId',(3000+i)::text))->>'status' = 'recorded';
  end loop;
  m := public.followthrough_apple_checkout('test-101',env,'reserve',gen_random_uuid());
  assert m->>'status' = 'sold_out';
  assert public.followthrough_apply_apple(null,sale||jsonb_build_object('appAccountToken',m->>'appAccountToken',
    'originalId','3101','transactionId','3101'))->>'status' = 'review';
  assert public.followthrough_membership('test-101')->>'status' = 'eligible';
  assert public.followthrough_apply_apple(null,sale||jsonb_build_object('event','REFUND',
    'signedAt',t+interval '4 minutes','revokedAt',t+interval '4 minutes'))->>'status' = 'recorded';
  assert public.followthrough_membership('test-1')->>'status' = 'free';
  assert public.followthrough_apple_checkout('test-101',env,'offer')->>'status' = 'sold_out';
  assert public.followthrough_apply_apple(null,sale||jsonb_build_object('event','REFUND_REVERSED',
    'signedAt',t+interval '5 minutes'))->>'status' = 'recorded';
  assert public.followthrough_membership('test-1')->>'plan' = 'lifetime';
  delete from public.account_sign_ins where owner_id = 'test-1';
  assert public.followthrough_apple_checkout('test-101',env,'offer')->>'status' = 'sold_out';
  assert public.followthrough_apple_checkout('test-101','Sandbox','offer')->>'status' = 'available';
end $$;
reset role;
do $$
begin
  assert (select count(*) from ft_billing.lifetime_slots where state='sold' and environment='Production') = 100;
  assert (select count(*) from ft_billing.lifetime_slots where state='sold' and owner_id is null) = 2;
  assert (select count(*) from ft_billing.apple_review where reason='inventory_exhausted') = 1;
end $$;
rollback;
