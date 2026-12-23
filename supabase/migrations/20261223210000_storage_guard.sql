begin;

-- Every account is limited on its own, but thousands of them filled on purpose
-- would still not fit into the 500 MB of the free plan. Past that size the whole
-- database turns read-only and nobody can sign in. Refuse new data before that:
-- sign-in, reading, clearing and deleting go on.
create function mirushin_private.storage_guard() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if pg_database_size(current_database()) > 450 * 1024 * 1024
      and (tg_op = 'INSERT' or octet_length(new::text) > octet_length(old::text)) then
    raise sqlstate 'PT503' using message = 'Cloud sync paused';
  end if;
  return new;
end;
$$;
revoke all on function mirushin_private.storage_guard() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['settings','portable','reader','sealed_connections',
      'party_connections','web_push_connections','discord_connections'] loop
    -- An upsert fires "before insert" for a row that exists. Only a row that was
    -- really added counts, or a full database could not be cleared any more.
    execute format('create trigger storage_guard_insert after insert on mirushin_private.%I
      for each row execute function mirushin_private.storage_guard()', t);
    execute format('create trigger storage_guard_update before update on mirushin_private.%I
      for each row execute function mirushin_private.storage_guard()', t);
  end loop;
end;
$$;

commit;
