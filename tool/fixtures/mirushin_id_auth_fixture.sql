create role anon;
create role authenticated;
create role supabase_auth_admin;
create schema auth;

create table auth.users (
  id uuid primary key, email text, email_confirmed_at timestamptz,
  created_at timestamptz default now(), banned_until timestamptz
);
create table auth.sessions (
  id uuid primary key, user_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(), not_after timestamptz
);
create table auth.identities (
  user_id uuid references auth.users(id) on delete cascade, provider text
);
create function auth.jwt() returns jsonb language sql stable
as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable
as $$ select (auth.jwt()->>'sub')::uuid $$;
