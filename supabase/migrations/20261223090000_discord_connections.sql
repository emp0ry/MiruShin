-- Client-encrypted Discord sign-in only. MiruShin ID never sees the tokens and takes no part in Rich Presence. Do not add to settings,
-- positions, or public exports. A null row is a revision tombstone.
begin;
create table mirushin_private.discord_connections (
  user_id uuid primary key references auth.users(id) on delete cascade,
  revision integer not null check (revision > 0),
  envelope text check (
    octet_length(envelope) between 60 and 65536
    and envelope ~ '^v1[.][A-Za-z0-9_-]+$'
  )
);
alter table mirushin_private.discord_connections enable row level security;
revoke all on mirushin_private.discord_connections from public, anon, authenticated;

-- Only authenticated owners can read. Writes explicitly specify a revision,
-- including the first write (0). Clearing still works during a global pause.
create function public.mirushin_discord_connections_v1(
  subject uuid, expected integer default null, sealed text default null,
  erase boolean default false
) returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  account uuid := mirushin_private.require_account();
  rev integer;
  item text;
begin
  if account is null or subject is distinct from account then
    raise insufficient_privilege using message = 'Account changed';
  end if;
  if erase is null or (erase and sealed is not null)
     or ((erase or sealed is not null) <> (expected is not null))
     or expected < 0 then
    raise invalid_parameter_value using message = 'Invalid operation';
  end if;
  if not erase and not exists (
    select from mirushin_private.admission where singleton and sync_open
  ) then
    raise sqlstate 'PT503' using message = 'Cloud sync paused';
  end if;
  if expected is not null then
    -- Locks the profile until commit, including when no snapshot exists.
    perform mirushin_private.consume_write(account);
  end if;
  select revision, envelope into rev, item
    from mirushin_private.discord_connections where user_id = account;
  rev := coalesce(rev,0);
  if expected is not null then
    if expected <> rev then
      raise sqlstate 'PT409' using message = 'Snapshot changed';
    end if;
    rev := rev + 1;
    item := sealed;
    insert into mirushin_private.discord_connections(user_id,revision,envelope)
    values (account, rev, item)
    on conflict (user_id) do update
      set revision = excluded.revision, envelope = excluded.envelope;
  end if;
  return jsonb_build_object('revision',rev,'sealed',item);
end;
$$;
revoke all on function public.mirushin_discord_connections_v1(uuid,integer,text,boolean)
  from public, anon, authenticated;
grant execute on function public.mirushin_discord_connections_v1(uuid,integer,text,boolean)
  to authenticated;
notify pgrst, 'reload schema';
commit;
