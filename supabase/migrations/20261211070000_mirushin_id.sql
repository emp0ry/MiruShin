begin;

create schema mirushin_private;
revoke all on schema mirushin_private from public, anon, authenticated;

create table mirushin_private.admission (
  singleton boolean primary key default true check (singleton),
  registration_open boolean not null default false,
  sync_open boolean not null default true,
  day_utc date not null default (now() at time zone 'UTC')::date,
  daily_admitted integer not null default 0 check (daily_admitted between 0 and 20),
  lifetime_admitted integer not null default 0 check (lifetime_admitted between 0 and 2500)
);
insert into mirushin_private.admission default values;

create table mirushin_private.profile (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text check (username ~ '^[A-Za-z0-9_]{3,24}$'),
  suspended boolean not null default false,
  created_at timestamptz not null default now(),
  write_window timestamptz not null default date_trunc('hour', now()),
  writes integer not null default 0 check (writes between 0 and 20)
);

-- A fixed, flat schema keeps the stored representation and validation bounded.
create function mirushin_private.valid_settings(value jsonb, is_delta boolean)
returns boolean
language plpgsql immutable strict set search_path = ''
as $$
declare field record;
begin
  if jsonb_typeof(value) <> 'object' or octet_length(value::text) > 512 then
    return false;
  end if;
  for field in select * from jsonb_each(value) loop
    if field.key not in ('theme', 'startup', 'compact', 'cards', 'accent') then
      return false;
    end if;
    if field.value = 'null'::jsonb and is_delta then continue; end if;
    if not (case field.key
      when 'theme' then field.value in ('"dark"', '"light"', '"oled"')
      when 'startup' then field.value in ('"discovery"', '"library"', '"calendar"', '"addons"')
      when 'compact' then jsonb_typeof(field.value) = 'boolean' and field.value = 'true'::jsonb
      when 'cards' then jsonb_typeof(field.value) = 'boolean' and field.value = 'true'::jsonb
      when 'accent' then jsonb_typeof(field.value) = 'string' and (field.value #>> '{}') ~ '^ff[0-9a-f]{6}$'
      else false end)
    then return false; end if;
  end loop;
  return true;
end;
$$;

create table mirushin_private.settings (
  user_id uuid primary key references mirushin_private.profile(user_id) on delete cascade,
  revision integer not null check (revision > 0),
  values jsonb not null check (mirushin_private.valid_settings(values, false)),
  updated_at timestamptz not null default now()
);

create table mirushin_private.age (
  user_id uuid primary key references mirushin_private.profile(user_id) on delete cascade,
  category text not null check (category in ('underage', 'adult_self_attested')),
  method text not null default 'self_attestation' check (method = 'self_attestation'),
  policy_version integer not null default 1 check (policy_version = 1),
  recorded_at timestamptz not null default now()
);

alter table mirushin_private.admission enable row level security;
alter table mirushin_private.profile enable row level security;
alter table mirushin_private.settings enable row level security;
alter table mirushin_private.age enable row level security;
revoke all on all tables in schema mirushin_private from public, anon, authenticated;

-- Supabase Auth calls this hook before email and OAuth account creation.
create function mirushin_private.before_signup(event jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare today date := (statement_timestamp() at time zone 'UTC')::date;
begin
  if coalesce(length(event #>> '{user,email}'), 0) not between 3 and 254 then
    return '{"error":{"http_code":403,"message":"Registration is unavailable."}}';
  end if;
  update mirushin_private.admission
  set day_utc = today,
      daily_admitted = case when day_utc = today then daily_admitted + 1 else 1 end,
      lifetime_admitted = lifetime_admitted + 1
  where singleton and registration_open and lifetime_admitted < 2500
    and (day_utc <> today or daily_admitted < 20);
  if not found then
    return '{"error":{"http_code":429,"message":"Registration is temporarily unavailable."}}';
  end if;
  return '{}'::jsonb;
end;
$$;

revoke all on all functions in schema mirushin_private from public, anon, authenticated;
grant usage on schema mirushin_private to supabase_auth_admin;
grant execute on function mirushin_private.before_signup(jsonb) to supabase_auth_admin;

create function mirushin_private.require_account(recent boolean default false)
returns uuid
language plpgsql stable set search_path = ''
as $$
declare account uuid := auth.uid();
declare sid text := auth.jwt()->>'session_id';
begin
  if account is null or sid is null or sid !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or not exists (
    select 1
    from auth.sessions s join auth.users u on u.id = s.user_id
    where s.id = case when sid ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then sid::uuid end and s.user_id = account
      and u.email_confirmed_at is not null
      and (u.banned_until is null or u.banned_until <= statement_timestamp())
      and (s.not_after is null or s.not_after > statement_timestamp())
      and (not recent or s.created_at > statement_timestamp() - interval '5 minutes')
  ) or exists (
    select 1 from mirushin_private.profile where user_id = account and suspended
  ) then
    raise exception using errcode = '42501', message = 'Account access unavailable';
  end if;
  return account;
end;
$$;

create function mirushin_private.consume_write(account uuid) returns void
language plpgsql set search_path = ''
as $$
declare window_start timestamptz := date_trunc('hour', statement_timestamp());
begin
  insert into mirushin_private.profile (user_id) values (account)
  on conflict (user_id) do nothing;

  update mirushin_private.profile
  set write_window = window_start,
      writes = case when write_window = window_start then writes + 1 else 1 end
  where user_id = account and not suspended
    and (write_window <> window_start or writes < 20);
  if not found then
    raise sqlstate 'PT429' using message = 'Write quota reached';
  end if;
end;
$$;

create function public.mirushin_account_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  return (
    select jsonb_build_object(
      'username', p.username,
      'settings', coalesce(s.values, '{}'::jsonb),
      'revision', coalesce(s.revision, 0),
      'age', coalesce(a.category, 'unknown'),
      'settings_enabled', (select sync_open from mirushin_private.admission where singleton)
    )
    from (select account as user_id) as owner_row
    left join mirushin_private.profile p using (user_id)
    left join mirushin_private.settings s using (user_id)
    left join mirushin_private.age a using (user_id)
  );
end;
$$;

create function public.mirushin_update_settings_v1(subject uuid, expected integer, changes jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
declare current_revision integer;
declare updated jsonb;
begin
  if subject is distinct from account then
    raise exception using errcode = '42501', message = 'Account changed';
  end if;
  if expected is null or expected < 0 or changes is null or changes = '{}'::jsonb
    or not mirushin_private.valid_settings(changes, true) then
    raise exception using errcode = '22023', message = 'Invalid settings';
  end if;
  if not exists (select 1 from mirushin_private.admission where singleton and sync_open) then
    raise sqlstate 'PT503' using message = 'Settings sync paused';
  end if;

  -- The profile write serializes settings updates from all devices for this account.
  perform mirushin_private.consume_write(account);
  select revision, values into current_revision, updated
  from mirushin_private.settings where user_id = account;
  current_revision := coalesce(current_revision, 0);
  if current_revision <> expected then
    raise sqlstate 'PT409' using message = 'Settings revision changed';
  end if;
  updated := jsonb_strip_nulls(coalesce(updated, '{}'::jsonb) || changes);
  insert into mirushin_private.settings (user_id, revision, values)
  values (account, current_revision + 1, updated)
  on conflict (user_id) do update
  set revision = excluded.revision, values = excluded.values, updated_at = statement_timestamp();
  return jsonb_build_object('settings', updated, 'revision', current_revision + 1);
end;
$$;

create function public.mirushin_update_username_v1(value text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  if value is not null and (length(value) not between 3 and 24 or value !~ '^[A-Za-z0-9_]+$') then
    raise exception using errcode = '22023', message = 'Invalid username';
  end if;
  perform mirushin_private.consume_write(account);
  update mirushin_private.profile set username = value where user_id = account;
end;
$$;

create function public.mirushin_record_age_v1(adult boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  if adult is null then raise exception using errcode = '22023', message = 'Invalid age declaration'; end if;
  perform mirushin_private.consume_write(account);
  insert into mirushin_private.age (user_id, category)
  values (account, case when adult then 'adult_self_attested' else 'underage' end)
  on conflict (user_id) do nothing;
end;
$$;

create function public.mirushin_export_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account(true);
begin
  return (
    select jsonb_build_object(
      'version', 1,
      'account_id', u.id,
      'email', u.email,
      'email_confirmed_at', u.email_confirmed_at,
      'created_at', u.created_at,
      'profile', jsonb_build_object('username', p.username, 'created_at', p.created_at),
      'settings', coalesce(s.values, '{}'::jsonb),
      'settings_updated_at', s.updated_at,
      'age_declaration', case when a.user_id is not null then to_jsonb(a) - 'user_id' end,
      'providers', coalesce((select jsonb_agg(distinct provider) from auth.identities where user_id = account), '[]'::jsonb)
    )
    from auth.users u
    left join mirushin_private.profile p on p.user_id = u.id
    left join mirushin_private.settings s on s.user_id = u.id
    left join mirushin_private.age a on a.user_id = u.id
    where u.id = account
  );
end;
$$;

create function public.mirushin_delete_v1() returns void
language plpgsql security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account(true);
begin
  -- The Auth schema and our account data reference the user with ON DELETE CASCADE.
  delete from auth.users where id = account;
end;
$$;

revoke all on all functions in schema mirushin_private from public, anon, authenticated;
revoke all on function public.mirushin_account_v1() from public, anon, authenticated;
revoke all on function public.mirushin_update_settings_v1(uuid, integer, jsonb) from public, anon, authenticated;
revoke all on function public.mirushin_update_username_v1(text) from public, anon, authenticated;
revoke all on function public.mirushin_record_age_v1(boolean) from public, anon, authenticated;
revoke all on function public.mirushin_export_v1() from public, anon, authenticated;
revoke all on function public.mirushin_delete_v1() from public, anon, authenticated;

grant execute on function public.mirushin_account_v1() to authenticated;
grant execute on function public.mirushin_update_settings_v1(uuid, integer, jsonb) to authenticated;
grant execute on function public.mirushin_update_username_v1(text) to authenticated;
grant execute on function public.mirushin_record_age_v1(boolean) to authenticated;
grant execute on function public.mirushin_export_v1() to authenticated;
grant execute on function public.mirushin_delete_v1() to authenticated;

commit;
