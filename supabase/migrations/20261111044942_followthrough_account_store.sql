-- Created by Cory McCabe
create table public.account_sign_ins (
  provider text not null check (provider in ('google', 'apple', 'chatgpt')),
  subject text not null,
  owner_id text not null,
  email text,
  name text,
  encrypted_credential text,
  created_at bigint not null,
  deletion_pending boolean not null default false,
  primary key (provider, subject),
  unique (provider, subject, owner_id)
);

create index account_sign_ins_owner on public.account_sign_ins (owner_id);

create table public.account_sessions (
  token_hash text primary key,
  provider text not null,
  subject text not null,
  owner_id text not null,
  created_at bigint not null,
  expires_at bigint not null check (expires_at > created_at),
  foreign key (provider, subject, owner_id)
    references public.account_sign_ins (provider, subject, owner_id) on delete cascade
);

create index account_sessions_identity on public.account_sessions (provider, subject, owner_id);
create index account_sessions_expiry on public.account_sessions (expires_at);

alter table public.account_sign_ins enable row level security;
alter table public.account_sessions enable row level security;
revoke all on public.account_sign_ins, public.account_sessions from public, anon, authenticated;
grant select, insert, update, delete on public.account_sign_ins to service_role;
grant select, insert, delete on public.account_sessions to service_role;

create function public.followthrough_add_sign_in(
  p_provider text, p_subject text, p_owner_id text, p_email text, p_name text,
  p_credential text, p_session_hash text, p_now bigint
) returns table (provider text, subject text, owner_id text, email text, name text)
language plpgsql security invoker set search_path = ''
as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_owner_id, 41));
  if p_session_hash is not null then
    perform 1
    from public.account_sessions s
    join public.account_sign_ins i
      on (i.provider, i.subject, i.owner_id) = (s.provider, s.subject, s.owner_id)
    where s.token_hash = p_session_hash and s.owner_id = p_owner_id
      and s.expires_at > p_now and not i.deletion_pending
    for key share of s;
    if not found then return; end if;
  end if;
  if exists (select 1 from public.account_sign_ins i where i.owner_id = p_owner_id and i.deletion_pending) then
    return;
  end if;

  insert into public.account_sign_ins
    (provider, subject, owner_id, email, name, encrypted_credential, created_at)
  values (p_provider, p_subject, p_owner_id, p_email, p_name, p_credential, p_now)
  on conflict on constraint account_sign_ins_pkey do nothing;

  return query select i.provider, i.subject, i.owner_id, i.email, i.name
  from public.account_sign_ins i where i.provider = p_provider and i.subject = p_subject;
end;
$$;

create function public.followthrough_create_account_session(
  p_token_hash text, p_provider text, p_subject text, p_owner_id text, p_now bigint, p_expires_at bigint
) returns boolean
language plpgsql security invoker set search_path = ''
as $$
begin
  delete from public.account_sessions where expires_at <= p_now;
  insert into public.account_sessions (token_hash, provider, subject, owner_id, created_at, expires_at)
  select p_token_hash, i.provider, i.subject, i.owner_id, p_now, p_expires_at
  from public.account_sign_ins i
  where i.provider = p_provider and i.subject = p_subject and i.owner_id = p_owner_id
  for key share of i;
  return found;
end;
$$;

create function public.followthrough_begin_account_deletion(p_owner_id text)
returns table (subject text, encrypted_credential text)
language plpgsql security invoker set search_path = ''
as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_owner_id, 41));
  update public.account_sign_ins i set deletion_pending = true where i.owner_id = p_owner_id;
  return query select i.subject, i.encrypted_credential from public.account_sign_ins i
  where i.owner_id = p_owner_id and i.provider = 'apple' and i.encrypted_credential is not null;
end;
$$;

revoke execute on function public.followthrough_add_sign_in(text, text, text, text, text, text, text, bigint)
  from public, anon, authenticated;
revoke execute on function public.followthrough_create_account_session(text, text, text, text, bigint, bigint)
  from public, anon, authenticated;
revoke execute on function public.followthrough_begin_account_deletion(text)
  from public, anon, authenticated;
grant execute on function public.followthrough_add_sign_in(text, text, text, text, text, text, text, bigint)
  to service_role;
grant execute on function public.followthrough_create_account_session(text, text, text, text, bigint, bigint)
  to service_role;
grant execute on function public.followthrough_begin_account_deletion(text)
  to service_role;
