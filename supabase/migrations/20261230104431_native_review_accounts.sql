-- Created by Cory McCabe
-- Two dedicated native review identities. No browser provider, email,
-- customer workspace selector or elevated billing privileges.
alter table public.account_sign_ins drop constraint account_sign_ins_provider_check,
  add constraint account_sign_ins_provider_check check (
    provider in ('google','apple','chatgpt') or
    (provider='review' and subject in ('ft-apple-review','ft-deletion-test')
      and owner_id ~ '^app_review_[0-9a-f-]{36}$'
      and email is null and encrypted_credential is null)
  );

create function public.followthrough_review_owner(p_subject text)
returns text language plpgsql security invoker set search_path = ''
as $$
declare
  v_owner text;
begin
  if p_subject is null or p_subject not in ('ft-apple-review','ft-deletion-test') then
    raise exception 'Invalid review identity';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_subject, 88561));
  insert into public.account_sign_ins(provider,subject,owner_id,name,created_at)
    values ('review',p_subject,'app_review_'||gen_random_uuid()::text,
      'Followthrough Review',floor(extract(epoch from clock_timestamp())*1000)::bigint)
    on conflict (provider,subject) do nothing;
  select owner_id into v_owner from public.account_sign_ins
    where provider='review' and subject=p_subject and not deletion_pending for key share;
  return v_owner;
end;
$$;
revoke all on function public.followthrough_review_owner(text) from public, anon, authenticated;
grant execute on function public.followthrough_review_owner(text) to service_role;
