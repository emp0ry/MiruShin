begin;

-- Additive features negotiate through the account snapshot. V1 and V2
-- readers still receive numeric positions without any source suffix.
create or replace function mirushin_private.valid_portable_v2(doc jsonb, recent text[])
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare keys text[]; k text; hosts text[];
begin
  if jsonb_typeof(doc) <> 'object' or octet_length(doc::text) > 16384 or
     cardinality(recent) > 100 then return false; end if;
  hosts := array(select key from jsonb_object_keys(doc) as t(key) where key like 'p.%');
  if cardinality(hosts) > 24 then return false; end if;
  foreach k in array hosts loop
    if k collate "C" !~ '^p[.][sx][.][0-9a-f]{32}$'
        or jsonb_typeof(doc->k) <> 'string'
        or octet_length(doc->>k)>163
        or ((doc->>k) collate "C" !~ '^[a-z]([a-z0-9-]{0,29}[a-z0-9])?[.](com|org|net|app|dev|io|tv|me|xyz|ru|jp)/(0|[1-9][0-9]?)$'
        and not ((doc->>k) collate "C" ~ '^https://(?:(?:addon|addons|api|catalog|cinemeta|media|public|stremio|stream|tv|video|anime|manga|subtitles|extended|www|v[1-9]|v3-cinemeta|opensubtitles-v3)\.){0,2}[a-z](?:[a-z0-9-]{0,29}[a-z0-9])?\.(?:com|org|net|app|dev|io|tv|me|xyz|ru|jp|de|fr|it|eu|us|cc|to|co|co\.uk|org\.uk|com\.au|co\.jp)(?:/(?:addon|addons|catalog|public|stream|stremio|media|video|manga|anime|extended|api|subtitles|v[1-9])){0,3}/manifest\.json/(0|[1-9][0-9]?)$'
          and (doc->>k) collate "C" !~ '(^|[./-])(localhost|local|internal|private|secret|token|auth|apikey|config|password|nip|sslip|localtest|lvh)([./-]|$)'
          and (doc->>k) collate "C" !~ '[0-9]{7}'))
        or (doc->>k) like '%--%' then return false; end if;
  end loop;
  doc := doc - hosts;
  foreach k in array array['metadataLanguage','titleLanguage','libraryPage','playerBackend','seekPreviewMode',
      'seekPreviewsEnabled','showSkipOpeningButton','showSkipEndingButton','showNextEpisodeButton'] loop
    if not doc ? k then continue; end if;
    if (case k
      when 'metadataLanguage' then doc->>k in ('en','ru','ja','system')
      when 'titleLanguage' then doc->>k in ('ENGLISH','ROMAJI','NATIVE','RUSSIAN')
      when 'libraryPage' then doc->>k in ('all','current','planning','completed','dropped','paused','repeating')
      when 'playerBackend' then doc->>k in ('auto','mpv','fvp')
      when 'seekPreviewMode' then doc->>k in ('progressive','onDemand')
      else jsonb_typeof(doc->k)='boolean' end) is not true then return false; end if;
    doc:=doc-k;
  end loop;
  if octet_length(doc::text)>11000 then return false; end if;
  keys := mirushin_private.resume_keys(doc);
  if cardinality(keys) <> cardinality(recent) or not (keys <@ recent)
    or not mirushin_private.valid_portable(doc - keys) then return false; end if;
  foreach k in array keys loop
    if jsonb_typeof(doc->k)<>'string' or not mirushin_private.valid_portable(
      jsonb_build_object(k,regexp_replace((doc->>k) collate "C",'@[0-9a-f]{16}$',''))) then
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
      'portable_extensions', 1, 'portable_revision', coalesce(port.revision,0),
      'public_addons', true, 'portable_version', 2, 'portable_enabled', (select sync_open from mirushin_private.admission where singleton),
      'username', p.username,
      'settings', coalesce(s.values, '{}'::jsonb),
      'revision', coalesce(s.revision, 0),
      'age', coalesce(a.category, 'unknown'),
      'settings_enabled', (select sync_open from mirushin_private.admission where singleton)
    )
    from (select account as user_id) as owner_row
    left join mirushin_private.portable port using (user_id)
    left join mirushin_private.profile p using (user_id)
    left join mirushin_private.settings s using (user_id)
    left join mirushin_private.age a using (user_id)
  );
end;
$$;

create function public.mirushin_portable_v3(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.sync_portable(subject,expected,changes,activity,false) $$;
revoke all on function public.mirushin_portable_v3(uuid,integer,jsonb,text[]) from public, anon, authenticated;
grant execute on function public.mirushin_portable_v3(uuid,integer,jsonb,text[]) to authenticated;

-- Project positions for existing decoders without changing the saved row.
create function mirushin_private.numeric_positions(snapshot jsonb)
returns jsonb language sql immutable strict set search_path = ''
as $$
  select jsonb_set(snapshot,'{doc}',coalesce(jsonb_object_agg(key,case
    when key like 'r.%' then to_jsonb(split_part(value #>> '{}','@',1))
    else value end),'{}'::jsonb)) from jsonb_each(snapshot->'doc')
$$;
revoke all on function mirushin_private.numeric_positions(jsonb) from public, anon, authenticated;

create or replace function public.mirushin_portable_v2(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.numeric_positions(mirushin_private.sync_portable(subject,expected,changes,activity,false)) $$;

create or replace function public.mirushin_portable_v1(subject uuid, expected integer default null, changes jsonb default null)
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.numeric_positions(mirushin_private.sync_portable(subject,expected,changes,'{}',true)) $$;

commit;
