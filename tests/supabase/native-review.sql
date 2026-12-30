-- Created by Cory McCabe
begin;
do $$
begin
  assert not has_function_privilege('anon','public.followthrough_review_owner(text)','execute');
  assert not has_function_privilege('authenticated','public.followthrough_review_owner(text)','execute');
end $$;
set local role service_role;
do $$
declare
  a text := public.followthrough_review_owner('ft-apple-review');
  b text := public.followthrough_review_owner('ft-deletion-test');
begin
  assert a <> b and a like 'app_review_%' and b like 'app_review_%';
  assert public.followthrough_review_owner('ft-apple-review')=a;
  assert public.followthrough_apple_checkout(a,'Sandbox','offer')->>'status'='available';
  perform public.followthrough_begin_account_deletion(b);
  assert public.followthrough_review_owner('ft-deletion-test') is null;
  delete from public.account_sign_ins where owner_id=b and deletion_pending;
  assert public.followthrough_review_owner('ft-deletion-test')<>b;
  assert public.followthrough_review_owner('ft-apple-review')=a;
  begin
    perform public.followthrough_review_owner('customer');
    raise exception 'unexpected access';
  exception when raise_exception then
    assert sqlerrm='Invalid review identity';
  end;
end $$;
rollback;
