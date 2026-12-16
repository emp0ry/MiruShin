begin;

-- Search order and tab preferences use the existing settings revision, export,
-- owner checks and write quota. Never expose the new fields as ordinary
-- settings to older clients, which treat unknown fields as deletions.
create function mirushin_private.valid_view_setting(k text, v jsonb, delta boolean)
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare f record; item jsonb; filters jsonb;
begin
  if k <> 'searchLanguages' and k collate "C" !~ '^view[.][0-9a-f]{32}[.](sort|filters)$' then
    return false;
  end if;
  if v = 'null'::jsonb then return delta; end if;
  if jsonb_typeof(v) <> 'string' then return false; end if;
  if k = 'searchLanguages' then
    return (v #>> '{}') in ('en','ru','ja','en,ru','en,ja','ru,en','ru,ja','ja,en','ja,ru',
      'en,ru,ja','en,ja,ru','ru,en,ja','ru,ja,en','ja,en,ru','ja,ru,en');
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

create or replace function mirushin_private.valid_settings(value jsonb, is_delta boolean)
returns boolean
language plpgsql immutable strict set search_path = ''
as $$
declare field record;
begin
  if jsonb_typeof(value) <> 'object' or octet_length(value::text) > 65536 then
    return false;
  end if;
  for field in select * from jsonb_each(value) loop
    if field.key not in ('theme', 'startup', 'compact', 'cards', 'accent') then
      if not mirushin_private.valid_view_setting(field.key,field.value,is_delta) then return false; end if;
      continue;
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

create function mirushin_private.project_settings(snapshot jsonb)
returns jsonb language sql immutable strict set search_path = ''
as $$
  select snapshot || jsonb_build_object(
    'settings', coalesce(jsonb_object_agg(key,value) filter (where not is_view),'{}'::jsonb),
    'view_settings', coalesce(jsonb_object_agg(key,value) filter (where is_view),'{}'::jsonb)
  ) from (select key,value,key='searchLanguages' or key like 'view.%' as is_view
          from jsonb_each(snapshot->'settings')) fields
$$;
revoke all on function mirushin_private.project_settings(jsonb) from public, anon, authenticated;

-- Keep installed capabilities intact, including on servers without portable sync.
alter function public.mirushin_account_v1() set schema mirushin_private;
alter function public.mirushin_update_settings_v1(uuid,integer,jsonb) set schema mirushin_private;
revoke all on function mirushin_private.mirushin_account_v1(), mirushin_private.mirushin_update_settings_v1(uuid,integer,jsonb) from public, anon, authenticated;
create function public.mirushin_account_v1()
returns jsonb language sql stable security definer set search_path = ''
as $$ select mirushin_private.project_settings(mirushin_private.mirushin_account_v1()) $$;
create function public.mirushin_update_settings_v1(subject uuid, expected integer, changes jsonb)
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.project_settings(mirushin_private.mirushin_update_settings_v1(subject,expected,changes)) $$;
revoke all on function public.mirushin_account_v1(), public.mirushin_update_settings_v1(uuid,integer,jsonb) from public, anon, authenticated;
grant execute on function public.mirushin_account_v1(), public.mirushin_update_settings_v1(uuid,integer,jsonb) to authenticated;
notify pgrst, 'reload schema';
commit;
