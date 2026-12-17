begin;

-- Opaque edition identifiers. Empty key is the global appearance preset.
create function mirushin_private.valid_reader(doc jsonb) returns boolean
language plpgsql immutable strict set search_path='' as $$
declare f record; p jsonb := doc->'point'; bounds jsonb;
  limits constant jsonb := '{
    "mode":[0,6],"fit":[0,4],"direction":[0,2],"cover":[0,1],"spacing":[0,64],
    "width":[240,2200],"novelWidth":[240,1600],"margin":[0,80],"paged":[0,1],
    "size":[12,48],"weight":[3,8],"height":[100,250],"tracking":[-10,40],
    "paragraph":[0,60],"indent":[0,60],"align":[0,2],"font":[0,3],
    "paper":[0,5],"color":[4278190080,4294967295],"light":[30,100],
    "gray":[0,1],"invert":[0,1],"speed":[5,250],"seconds":[3,120],"autoNext":[0,1],"crop":[0,1]}';
begin
  if jsonb_typeof(doc)<>'object' or octet_length(doc::text)>2048 or
     (doc - 'point' - 'options')<>'{}'::jsonb then return false; end if;
  if p is not null then
    if jsonb_typeof(p)<>'object' or not p ?& array['chapter','p','x','y','c','z']
      or (p-array['chapter','p','x','y','c','z','h'])<>'{}'::jsonb
      or jsonb_typeof(p->'chapter')<>'string' or (p->>'chapter') collate "C" !~ '^[a-f0-9]{64}$'
      or (p?'h' and (jsonb_typeof(p->'h')<>'string' or (p->>'h') collate "C" !~ '^[a-f0-9]{64}$')) then return false; end if;
    for f in select * from jsonb_each(p-array['chapter','h']) loop
      if jsonb_typeof(f.value)<>'number' or length(f.value::text)>40 then return false; end if;
    end loop;
    if p->>'p' !~ '^[0-9]{1,4}$' or (p->>'p')::int>4999
       or p->>'c' !~ '^[0-9]{1,5}$' or (p->>'c')::int>64000
       or (p->>'x')::numeric not between 0 and 1 or (p->>'y')::numeric not between 0 and 1
       or (p->>'z')::numeric not between 1 and 5 then return false; end if;
  end if;
  if doc?'options' then
    if jsonb_typeof(doc->'options')<>'object' then return false; end if;
    for f in select * from jsonb_each(doc->'options') loop
      bounds:=limits->f.key;
      if bounds is null or jsonb_typeof(f.value)<>'number' or f.value::text !~ '^-?[0-9]{1,10}$'
        or f.value::text::bigint not between (bounds->>0)::bigint and (bounds->>1)::bigint then return false; end if;
    end loop;
  end if;
  return true;
exception when data_exception then return false;
end;
$$;
revoke all on function mirushin_private.valid_reader(jsonb) from public,anon,authenticated;

create table mirushin_private.reader(
  user_id uuid not null references auth.users(id) on delete cascade,
  book text not null check(book='' or book collate "C" ~ '^[a-f0-9]{64}$'),
  revision integer not null check(revision>0),
  doc jsonb not null check(mirushin_private.valid_reader(doc)),
  modified timestamptz not null default statement_timestamp(),
  primary key(user_id,book)
);
alter table mirushin_private.reader enable row level security;
revoke all on mirushin_private.reader from public,anon,authenticated;

create function public.mirushin_reader_v1(subject uuid,book_key text default '',expected integer default null,
  changes jsonb default null,erase boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare account uuid := mirushin_private.require_account(); rev integer; current_doc jsonb;
begin
  if account is distinct from subject then raise insufficient_privilege; end if;
  if book_key is null or (book_key<>'' and book_key collate "C" !~ '^[a-f0-9]{64}$') then
    raise invalid_parameter_value; end if;
  if erase or changes is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(account::text,171));
  end if;
  if erase then
    delete from mirushin_private.reader where user_id=account;
    return '{"erased":true}'::jsonb;
  end if;
  if not exists (select from mirushin_private.admission where singleton and sync_open) then
    raise sqlstate 'PT503' using message='Cloud sync paused';
  end if;
  select revision,doc into rev,current_doc from mirushin_private.reader where user_id=account and book=book_key;
  rev:=coalesce(rev,0);
  current_doc:=coalesce(current_doc,'{}'::jsonb);
  if changes is not null then
    if (book_key='' and changes?'point') or not mirushin_private.valid_reader(changes) then
      raise invalid_parameter_value; end if;
    if expected is distinct from rev then
      return jsonb_build_object('conflict',true,'revision',rev,'data',current_doc);
    end if;
    if changes<>current_doc then
      perform mirushin_private.consume_write(account);
      rev:=rev+1;
      insert into mirushin_private.reader(user_id,book,revision,doc) values(account,book_key,rev,changes)
      on conflict(user_id,book) do update set revision=excluded.revision, doc=excluded.doc, modified=excluded.modified;
      delete from mirushin_private.reader where user_id=account and book in (
        select book from mirushin_private.reader where user_id=account and book<>'' order by modified desc,book offset 100);
      current_doc:=changes;
    end if;
  end if;
  return jsonb_build_object('revision',rev,'data',current_doc);
end;
$$;
revoke all on function public.mirushin_reader_v1(uuid,text,integer,jsonb,boolean) from public,anon,authenticated;
grant execute on function public.mirushin_reader_v1(uuid,text,integer,jsonb,boolean) to authenticated;

create or replace function public.mirushin_account_v1()
returns jsonb language sql stable security definer set search_path=''
as $$ select mirushin_private.project_settings(mirushin_private.mirushin_account_v1()) ||
  jsonb_build_object('reader_sync_version',1) $$;

alter function public.mirushin_export_v1() set schema mirushin_private;
revoke all on function mirushin_private.mirushin_export_v1() from public,anon,authenticated;
create function public.mirushin_export_v1()
returns jsonb language sql stable security definer set search_path=''
as $$ select mirushin_private.mirushin_export_v1() || jsonb_build_object('reader',
  coalesce((select jsonb_object_agg(book,doc) from mirushin_private.reader
  where user_id=mirushin_private.require_account(true)),'{}'::jsonb)) $$;
revoke all on function public.mirushin_export_v1() from public,anon,authenticated;
grant execute on function public.mirushin_export_v1() to authenticated;

commit;
