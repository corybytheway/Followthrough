-- Created by Cory McCabe
revoke all on public.account_sign_ins, public.account_sessions from service_role;
grant select, insert, update, delete on public.account_sign_ins to service_role;
grant select, insert, delete on public.account_sessions to service_role;

-- Linking locks the existing session until the identity is attached.
grant update (token_hash) on public.account_sessions to service_role;
