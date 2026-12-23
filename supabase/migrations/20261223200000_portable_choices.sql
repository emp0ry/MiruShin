begin;

-- What a title was last watched or read with, so that another device can offer
-- to continue. It lives in the portable row: no new table, no extra write.
--
-- "c.<tracker>.<kind>.<id>": minute/season/number/percent/addon/title/entry/stream/quality/voiceover
--
-- An addon, a title, a chapter and a stream are 12 hex digits of a hash. The
-- other device compares them with what it finds in its own addon. No link, no
-- address and no page title gets here. The voiceover is the only free text.
create function mirushin_private.valid_choices(choices jsonb)
returns boolean language sql immutable strict set search_path = ''
as $$
  select count(*) <= 40 and coalesce(bool_and(
    key collate "C" ~ '^c[.](anilist|mal|shikimori|tmdb)[.](manga|anime|series|movie)[.][1-9][0-9]{0,9}$'
    and jsonb_typeof(value) = 'string'
    and octet_length(value #>> '{}') <= 190
    and (value #>> '{}') collate "C" ~ '^[0-9]{8}/[0-9]{1,4}/[0-9]{1,7}([.][0-9]{1,4})?/([0-9]{1,2}|100)/[0-9a-f]{12}/([0-9a-f]{12})?/([0-9a-f]{12})?/([0-9a-f]{12})?/(auto|[0-9]{3,4}p)?/[^[:cntrl:]]{0,40}$'
    and strpos(value #>> '{}', '://') = 0
  ), true)
  from jsonb_each(choices)
$$;
revoke all on function mirushin_private.valid_choices(jsonb) from public, anon, authenticated;

create function mirushin_private.choice_keys(doc jsonb)
returns text[] language sql immutable strict set search_path = ''
as $$ select array(select key from jsonb_object_keys(doc) as k(key) where key like 'c.%') $$;
revoke all on function mirushin_private.choice_keys(jsonb) from public, anon, authenticated;

create function mirushin_private.valid_portable_v3(doc jsonb, recent text[])
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare other jsonb;
begin
  if jsonb_typeof(doc) <> 'object' or octet_length(doc::text) > 26624 then return false; end if;
  other := doc - mirushin_private.choice_keys(doc);
  return mirushin_private.valid_choices(doc - array(select jsonb_object_keys(other)))
    and mirushin_private.valid_portable_v2(other, recent);
end;
$$;
revoke all on function mirushin_private.valid_portable_v3(jsonb,text[]) from public, anon, authenticated;

alter table mirushin_private.portable
  drop constraint portable_v2_check,
  add constraint portable_v3_check check (mirushin_private.valid_portable_v3(doc,recent));

create or replace function mirushin_private.sync_portable(
    subject uuid, expected integer, changes jsonb, activity text[], legacy boolean)
returns jsonb language plpgsql set search_path = ''
as $$
declare
  account uuid := mirushin_private.require_account();
  rev integer; current_doc jsonb; next_doc jsonb;
  ordering text[]; touched text[]; k text; excess int;
begin
  if subject is distinct from account then raise insufficient_privilege using message='Account changed'; end if;
  if not exists (select from mirushin_private.admission where singleton and sync_open) then
    raise sqlstate 'PT503' using message='Cloud sync paused';
  end if;
  if changes is not null then
    if expected is null or expected < 0 or jsonb_typeof(changes)<>'object'
      or octet_length(changes::text) > (case when legacy then 8192 else 26624 end)
      or activity is null or cardinality(activity)>100 or array_ndims(activity)>1 then
      raise invalid_parameter_value using message='Invalid patch';
    end if;
    -- An error also takes back the write it was counted as. Turn such a call
    -- away before it touches a table, or it could be repeated without end.
    touched := mirushin_private.resume_keys(jsonb_strip_nulls(changes));
    if legacy then
      activity := touched;
    elsif cardinality(touched) <> cardinality(activity) or not (touched <@ activity)
        or not mirushin_private.valid_portable_v3(jsonb_strip_nulls(changes), activity) then
      raise invalid_parameter_value using message='Invalid activity or fields';
    end if;
    if expected <> coalesce((select revision from mirushin_private.portable where user_id=account),0) then
      raise sqlstate 'PT409' using message='Portable revision changed';
    end if;
    -- This profile row update serializes all writers including v1.
    perform mirushin_private.consume_write(account);
  end if;
  select revision, doc, recent into rev, current_doc, ordering
    from mirushin_private.portable where user_id=account;
  rev := coalesce(rev,0);
  current_doc := coalesce(current_doc,'{}'::jsonb);
  ordering := coalesce(ordering,'{}'::text[]);
  if changes is not null then
    if expected <> rev then raise sqlstate 'PT409' using message='Portable revision changed'; end if;
    next_doc := jsonb_strip_nulls(current_doc || changes);
    if legacy and (cardinality(ordering)>16
        or not mirushin_private.valid_portable(next_doc - mirushin_private.choice_keys(current_doc))) then
      raise invalid_parameter_value using message='Incompatible legacy document';
    end if;
    -- The minute comes first in a choice, so the oldest ones leave.
    next_doc := next_doc - array(
      select key from jsonb_each_text(next_doc) where key like 'c.%'
      order by value collate "C" desc, key collate "C" offset 40);
    if next_doc <> current_doc then
      ordering := array(select id from unnest(ordering) with ordinality as t(id,ord)
                        where next_doc ? id order by ord);
      foreach k in array activity loop
        if current_doc->k is distinct from next_doc->k then
          ordering := array_append(array_remove(ordering,k),k);
        end if;
      end loop;
      excess := cardinality(ordering)-100;
      if excess > 0 then
        next_doc := next_doc - ordering[1:excess];
        ordering := ordering[excess+1:];
      end if;
      if not mirushin_private.valid_portable_v3(next_doc,ordering) then
        raise invalid_parameter_value using message='Invalid portable fields';
      end if;
      rev := rev+1;
      insert into mirushin_private.portable(user_id,revision,doc,recent)
        values (account,rev,next_doc,ordering)
      on conflict(user_id) do update set revision=excluded.revision,
        doc=excluded.doc, recent=excluded.recent;
      current_doc := next_doc;
    end if;
  end if;
  return jsonb_build_object('revision',rev,'doc',current_doc)
      || case when legacy then '{}'::jsonb else jsonb_build_object('recent',ordering) end;
end;
$$;

create function public.mirushin_portable_v4(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.sync_portable(subject,expected,changes,activity,false) $$;
revoke all on function public.mirushin_portable_v4(uuid,integer,jsonb,text[]) from public, anon, authenticated;
grant execute on function public.mirushin_portable_v4(uuid,integer,jsonb,text[]) to authenticated;

-- Installed clients keep receiving exactly the fields they know.
create function mirushin_private.without_choices(snapshot jsonb)
returns jsonb language sql immutable strict set search_path = ''
as $$
  select jsonb_set(snapshot,'{doc}',(snapshot->'doc') - mirushin_private.choice_keys(snapshot->'doc'))
$$;
revoke all on function mirushin_private.without_choices(jsonb) from public, anon, authenticated;

create or replace function public.mirushin_portable_v3(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.without_choices(mirushin_private.sync_portable(subject,expected,changes,activity,false)) $$;

create or replace function public.mirushin_portable_v2(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.numeric_positions(mirushin_private.without_choices(
  mirushin_private.sync_portable(subject,expected,changes,activity,false))) $$;

create or replace function public.mirushin_portable_v1(subject uuid, expected integer default null, changes jsonb default null)
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.numeric_positions(mirushin_private.without_choices(
  mirushin_private.sync_portable(subject,expected,changes,'{}',true))) $$;

create or replace function public.mirushin_account_v1()
returns jsonb language sql stable security definer set search_path = ''
as $$ select mirushin_private.project_settings(mirushin_private.mirushin_account_v1()) ||
  jsonb_build_object('reader_sync_version',1,'portable_choices',1) $$;

notify pgrst, 'reload schema';
commit;
