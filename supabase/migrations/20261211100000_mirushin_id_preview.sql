begin;

-- Finite slots let the operator grant short preview access without opening
-- database admission to every account. Addresses are never stored in this table.
create table mirushin_private.preview_invitation (
  slot smallint primary key check (slot between 1 and 8),
  email_digest bytea not null unique check (octet_length(email_digest) = 32),
  expires_at timestamptz not null,
  redeemed_at timestamptz
);

alter table mirushin_private.preview_invitation enable row level security;
revoke all on table mirushin_private.preview_invitation from public, anon, authenticated;

create or replace function mirushin_private.before_signup(event jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  today date := (statement_timestamp() at time zone 'UTC')::date;
  address text := lower(btrim(event #>> '{user,email}'));
  invitation_slot smallint;
begin
  if coalesce(length(address), 0) not between 3 and 254 then
    return '{"error":{"http_code":403,"message":"Registration is unavailable."}}';
  end if;

  select slot into invitation_slot
  from mirushin_private.preview_invitation
  where email_digest = sha256(convert_to(address, 'UTF8'))
    and redeemed_at is null
    and expires_at > statement_timestamp()
  for update;

  update mirushin_private.admission
  set day_utc = today,
      daily_admitted = case when day_utc = today then daily_admitted + 1 else 1 end,
      lifetime_admitted = lifetime_admitted + 1
  where singleton and (registration_open or invitation_slot is not null)
    and lifetime_admitted < 2500
    and (day_utc <> today or daily_admitted < 20);
  if not found then
    return '{"error":{"http_code":429,"message":"Registration is temporarily unavailable."}}';
  end if;

  if invitation_slot is not null then
    update mirushin_private.preview_invitation
    set redeemed_at = statement_timestamp()
    where slot = invitation_slot;
  end if;
  return '{}'::jsonb;
end;
$$;

revoke all on function mirushin_private.before_signup(jsonb) from public, anon, authenticated;
grant execute on function mirushin_private.before_signup(jsonb) to supabase_auth_admin;

commit;
