begin;

-- Use the same owner-scoped view map. The capability prevents newer clients
-- from submitting fields to a database that still has the older validator.
create or replace function mirushin_private.valid_view_setting(k text, v jsonb, delta boolean)
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare f record; item jsonb; filters jsonb;
begin
  if k <> 'searchLanguages' and k collate "C" !~ '^view[.][0-9a-f]{32}[.](sort|filters|aniLanguage|aniPage|aniAiring|aniScope|aniProgress)$' then
    return false;
  end if;
  if v = 'null'::jsonb then return delta; end if;
  if jsonb_typeof(v) <> 'string' then return false; end if;
  if k = 'searchLanguages' then
    return (v #>> '{}') in ('en','ru','ja','en,ru','en,ja','ru,en','ru,ja','ja,en','ja,ru',
      'en,ru,ja','en,ja,ru','ru,en,ja','ru,ja,en','ja,en,ru','ja,ru,en');
  elsif k like '%.aniLanguage' then
    return (v #>> '{}') in ('ENGLISH','ROMAJI','RUSSIAN','NATIVE');
  elsif k like '%.aniPage' then
    return (v #>> '{}') in ('all','current','planning','completed','dropped','paused','repeating');
  elsif k like '%.aniScope' then
    return (v #>> '{}') in ('all','watchingAndRewatching');
  elsif k like '%.aniAiring' or k like '%.aniProgress' then
    return (v #>> '{}') in ('on','off');
  elsif k like '%.sort' then
    return (v #>> '{}') in ('titleAZ','titleZA','scoreHigh','scoreLow','progressHigh','progressLow',
      'updatedNewest','updatedOldest','addedNewest','addedOldest','repeatHigh','repeatLow',
      'airingNearest','avgScoreHigh','avgScoreLow');
  end if;
  if octet_length(v #>> '{}') > 8192 then return false; end if;
  filters := (v #>> '{}')::jsonb;
  if jsonb_typeof(filters) <> 'object' then return false; end if;
  for f in select * from jsonb_each(filters) loop
    if f.key in ('minScore','minRating') then
      if jsonb_typeof(f.value) <> 'number' or (f.value::text)::numeric not between 0 and 10 then return false; end if;
    elsif f.key in ('adultFilter','licensedFilter') then
      if f.value not in ('"include"', '"exclude"') then return false; end if;
    elsif f.key collate "C" ~ '^(statuses|mediaStatuses|genres|formats|sources|tags|flags|types|providers)([.]excluded)?$' then
      if jsonb_typeof(f.value) <> 'array' or jsonb_array_length(f.value) > 128 then return false; end if;
      for item in select * from jsonb_array_elements(f.value) loop
        if jsonb_typeof(item) <> 'string' or octet_length(item #>> '{}') not between 1 and 160
          or (item #>> '{}') collate "C" ~ '[[:cntrl:]]|://' then return false; end if;
      end loop;
    else return false; end if;
  end loop;
  return true;
exception when data_exception then return false;
end;
$$;
revoke all on function mirushin_private.valid_view_setting(text,jsonb,boolean) from public, anon, authenticated;

create or replace function mirushin_private.project_settings(snapshot jsonb)
returns jsonb language sql immutable strict set search_path = ''
as $$
  select snapshot || jsonb_build_object(
    'anilist_views', 1,
    'settings', coalesce(jsonb_object_agg(key,value) filter (where not is_view),'{}'::jsonb),
    'view_settings', coalesce(jsonb_object_agg(key,value) filter (where is_view),'{}'::jsonb)
  ) from (select key,value,key='searchLanguages' or key like 'view.%' as is_view
          from jsonb_each(snapshot->'settings')) fields
$$;
revoke all on function mirushin_private.project_settings(jsonb) from public, anon, authenticated;

do $$
declare prefix text := 'view.' || repeat('a',32) || '.';
begin
  if not mirushin_private.valid_settings(jsonb_build_object(
    prefix||'aniAiring','on',prefix||'aniScope','watchingAndRewatching',
    prefix||'aniLanguage','RUSSIAN',prefix||'aniPage','current',prefix||'aniProgress','off'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniAiring','arbitrary'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniToken','token'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniPage','invalid'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniScope','invalid'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniLanguage','invalid'),true)
    or mirushin_private.valid_settings(jsonb_build_object(prefix||'aniProgress',true),true)
  then raise exception 'Unexpected AniList settings validation'; end if;
end;
$$;

commit;
