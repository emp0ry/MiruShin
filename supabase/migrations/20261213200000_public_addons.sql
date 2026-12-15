begin;

-- Public manifest snapshots are optional. All remaining fields still
-- have to satisfy the original v2 limits, including its 8 KiB document.
create or replace function mirushin_private.valid_portable_v2(doc jsonb, recent text[])
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare keys text[]; k text; hosts text[];
begin
  if jsonb_typeof(doc) <> 'object' or octet_length(doc::text) > 12288 or
     cardinality(recent) > 100 then return false; end if;
  hosts := array(select key from jsonb_object_keys(doc) as t(key) where key like 'p.%');
  if cardinality(hosts) > 24 then return false; end if;
  foreach k in array hosts loop
    if k collate "C" !~ '^p[.][sx][.][0-9a-f]{32}$'
        or jsonb_typeof(doc->k) <> 'string'
        or (doc->>k) collate "C" !~ '^[a-z]([a-z0-9-]{0,29}[a-z0-9])?[.](com|org|net|app|dev|io|tv|me|xyz|ru|jp)/(0|[1-9][0-9]?)$'
        or (doc->>k) like '%--%' then return false; end if;
  end loop;
  doc := doc - hosts;
  if octet_length(doc::text) > 8192 then return false; end if;
  keys := mirushin_private.resume_keys(doc);
  if cardinality(keys) <> cardinality(recent) or not (keys <@ recent)
    or not mirushin_private.valid_portable(doc - keys) then return false; end if;
  foreach k in array keys loop
    if not mirushin_private.valid_portable(jsonb_build_object(k,doc->k)) then
      return false;
    end if;
  end loop;
  return true;
end;
$$;
revoke all on function mirushin_private.valid_portable_v2(jsonb,text[]) from public, anon, authenticated;

create or replace function public.mirushin_account_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  return (
    select jsonb_build_object(
      'public_addons', true, 'portable_version', 2, 'portable_enabled', (select sync_open from mirushin_private.admission where singleton),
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

commit;
