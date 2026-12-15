begin;

-- The v1 document has no chronology. Give old points a deterministic tie
-- break once. Every later change is ordered by the serialized account write,
-- then by the client's activity array, never by jsonb object iteration.
create function mirushin_private.resume_keys(doc jsonb)
returns text[] language sql immutable strict set search_path = ''
as $$
  select array(select key from jsonb_object_keys(doc) as k(key)
               where key like 'r.%' order by key collate "C")
$$;
revoke all on function mirushin_private.resume_keys(jsonb) from public, anon, authenticated;

create function mirushin_private.valid_portable_v2(doc jsonb, recent text[])
returns boolean language plpgsql immutable strict set search_path = ''
as $$
declare keys text[]; k text;
begin
  if jsonb_typeof(doc) <> 'object' or octet_length(doc::text) > 8192 or
     cardinality(recent) > 100 then return false; end if;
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

alter table mirushin_private.portable add column recent text[] not null default '{}';
update mirushin_private.portable set recent = mirushin_private.resume_keys(doc);
alter table mirushin_private.portable
  drop constraint portable_doc_check,
  add constraint portable_v2_check check (mirushin_private.valid_portable_v2(doc,recent));

create function mirushin_private.sync_portable(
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
      or octet_length(changes::text) > (case when legacy then 8192 else 16384 end)
      or activity is null or cardinality(activity)>100 or array_ndims(activity)>1 then
      raise invalid_parameter_value using message='Invalid patch';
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
    touched := mirushin_private.resume_keys(jsonb_strip_nulls(changes));
    if legacy then
      if cardinality(ordering)>16 or not mirushin_private.valid_portable(next_doc) then
        raise invalid_parameter_value using message='Incompatible legacy document';
      end if;
      activity := touched;
    elsif cardinality(touched) <> cardinality(activity) or not (touched <@ activity)
        or not mirushin_private.valid_portable_v2(jsonb_strip_nulls(changes), activity) then
      raise invalid_parameter_value using message='Invalid activity or fields';
    end if;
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
      if not mirushin_private.valid_portable_v2(next_doc,ordering) then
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
revoke all on function mirushin_private.sync_portable(uuid,integer,jsonb,text[],boolean) from public, anon, authenticated;

create or replace function public.mirushin_portable_v1(subject uuid, expected integer default null, changes jsonb default null)
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.sync_portable(subject,expected,changes,'{}',true) $$;

create function public.mirushin_portable_v2(subject uuid, expected integer default null,
    changes jsonb default null, activity text[] default '{}')
returns jsonb language sql security definer set search_path = ''
as $$ select mirushin_private.sync_portable(subject,expected,changes,activity,false) $$;
revoke all on function public.mirushin_portable_v2(uuid,integer,jsonb,text[]) from public, anon, authenticated;
grant execute on function public.mirushin_portable_v2(uuid,integer,jsonb,text[]) to authenticated;

create or replace function public.mirushin_account_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  return (
    select jsonb_build_object(
      'portable_version', 2, 'portable_enabled', (select sync_open from mirushin_private.admission where singleton),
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
