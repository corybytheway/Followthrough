-- Created by Cory McCabe
-- Disposable database only. No live credentials or transactions.
begin;
insert into public.account_sign_ins(provider,subject,owner_id,created_at)
  select 'apple', 'restore-'||i, 'restore-'||i, 0 from generate_series(1,7) as i;
do $$
declare
  e text;
  t timestamptz := now() - interval '10 minutes';
  sale jsonb;
  first_owner text;
  next_owner text;
  last_owner text;
  held uuid;
  spot smallint;
  claim jsonb;
begin
  assert not has_table_privilege('service_role','ft_billing.lifetime_receipts','select,update,delete,insert');
  foreach e in array array['Sandbox','Production'] loop
    first_owner := case when e='Sandbox' then 'restore-1' else 'restore-4' end;
    next_owner := case when e='Sandbox' then 'restore-2' else 'restore-5' end;
    last_owner := case when e='Sandbox' then 'restore-3' else 'restore-6' end;
    held := gen_random_uuid();
    sale := jsonb_build_object('environment',e,'event','transaction',
      'originalId','4100','transactionId','4100','purchasedAt',t,'signedAt',t,
      'productId','com.ethos.followthrough.pro.lifetime',
      'appAccountToken',public.followthrough_apple_checkout(first_owner,e,'reserve',held)->>'appAccountToken');
    assert public.followthrough_apple_checkout(first_owner,e,'begin',held)->>'status'='ready';
    assert public.followthrough_apply_apple(first_owner,sale)->>'status'='recorded';
    select slot into strict spot from ft_billing.lifetime_slots where owner_id=first_owner and environment=e;
    update ft_billing.lifetime_slots set state='sold' where state='available' and environment=e;
    perform public.followthrough_apple_checkout(next_owner,e,'offer');
    perform public.followthrough_apple_checkout(last_owner,e,'offer');
    claim := sale || jsonb_build_object('event','RESTORE_LIFETIME','signedAt',t+interval '4 minutes');
    assert public.followthrough_apply_apple(next_owner,claim)->>'status'='account_mismatch';
    delete from public.account_sign_ins where owner_id=first_owner;
    assert not exists(select 1 from ft_billing.apple_purchases where owner_id=first_owner);
    assert public.followthrough_apply_apple(next_owner,sale)->>'status'='account_mismatch';
    assert public.followthrough_apply_apple(null,sale)->>'status'='stale';
    assert public.followthrough_apply_apple(null,sale||jsonb_build_object('event','REFUND','signedAt',t+interval '1 minute','revokedAt',t+interval '1 minute'))->>'status'='recorded';
    assert public.followthrough_apply_apple(next_owner,claim)->>'status'='review';
    assert public.followthrough_apply_apple(null,sale||jsonb_build_object('event','REFUND_REVERSED','signedAt',t+interval '2 minutes'))->>'status'='recorded';
    assert public.followthrough_apply_apple(next_owner,claim)->>'status'='recorded';
    assert public.followthrough_apply_apple(next_owner,claim)->>'status'='duplicate';
    assert public.followthrough_apply_apple(last_owner,claim)->>'status'='account_mismatch';
    assert public.followthrough_apple_checkout(next_owner,e,'offer')->>'status'='owned';
    assert (select owner_id=next_owner from ft_billing.lifetime_slots where environment=e and slot=spot);
    assert (select count(*) from ft_billing.lifetime_slots where state='sold' and environment=e)=100;
    assert not exists(select 1 from public.account_memberships where owner_id=first_owner);
    assert (public.followthrough_membership(next_owner)->>'plan'='lifetime') is not distinct from
      (case when e='Production' then true else null end);
    delete from public.account_sign_ins where owner_id=next_owner;
    assert public.followthrough_apply_apple(last_owner,claim)->>'status'='recorded';
    assert public.followthrough_apply_apple(null,sale||jsonb_build_object('event','REFUND','signedAt',t+interval '5 minutes','revokedAt',t+interval '5 minutes'))->>'status'='recorded';
    assert public.followthrough_apple_checkout(last_owner,e,'offer')->>'status'<>'owned';
  end loop;
end $$;
rollback;
