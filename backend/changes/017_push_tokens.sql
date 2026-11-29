begin;

-- Firebase Cloud Messaging device tokens, so the backend can send push
-- notifications (dose reminders, SOS updates, announcements) to a user's phones.
-- Clients never read this table; they only register or remove their own token
-- through the functions below. The backend reads it with the service role.
create table public.push_tokens (
  token text primary key check (length(token) between 20 and 4096),
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null check (platform in ('android', 'ios')),
  updated_at timestamptz not null default now()
);
create index nova_push_tokens_user on public.push_tokens (user_id);

alter table public.push_tokens enable row level security;
revoke all on public.push_tokens from public, anon, authenticated;

create function public.register_push_token(push_token text, device_platform text)
returns void language plpgsql security definer set search_path = pg_catalog
as $$
declare
  account_id uuid := auth.uid();
begin
  if account_id is null then
    raise insufficient_privilege using message = 'Sign in to register this device';
  end if;
  if push_token is null or length(push_token) not between 20 and 4096
     or device_platform is null or device_platform not in ('android', 'ios') then
    raise invalid_parameter_value using message = 'Invalid push token';
  end if;
  -- A phone that changes account moves its token to the new account.
  insert into public.push_tokens as tokens (token, user_id, platform, updated_at)
  values (push_token, account_id, device_platform, statement_timestamp())
  on conflict (token) do update
    set user_id = excluded.user_id, platform = excluded.platform, updated_at = excluded.updated_at;
end
$$;

create function public.forget_push_token(push_token text)
returns void language plpgsql security definer set search_path = pg_catalog
as $$
begin
  if auth.uid() is null then
    raise insufficient_privilege using message = 'Sign in to remove this device';
  end if;
  delete from public.push_tokens where token = push_token and user_id = auth.uid();
end
$$;

revoke all on function public.register_push_token(text, text) from public, anon;
revoke all on function public.forget_push_token(text) from public, anon;
grant execute on function public.register_push_token(text, text) to authenticated;
grant execute on function public.forget_push_token(text) to authenticated;

commit;
