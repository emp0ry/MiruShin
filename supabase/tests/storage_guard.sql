begin;

insert into auth.users (id, email, email_confirmed_at) values
  ('10000000-0000-0000-0000-000000000001', 'alpha@example.test', now()),
  ('10000000-0000-0000-0000-000000000002', 'beta@example.test', now());
insert into auth.sessions (id, user_id, created_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', now()),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', now());

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}',true);
do $$ begin
  perform public.mirushin_portable_v3('10000000-0000-0000-0000-000000000001',0,'{"language":"ru","reader":"source"}');
  perform public.mirushin_connections_v1('10000000-0000-0000-0000-000000000001',0,'v1.'||repeat('a',5000));
end $$;
reset role;

-- Pretend that the database is full.
do $$ begin
  execute replace(pg_get_functiondef('mirushin_private.storage_guard'::regproc),'450 * 1024 * 1024','1');
end $$;

set local role authenticated;
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001';
begin
  begin perform public.mirushin_portable_v3(u,1,'{"playerBackend":"auto"}'); raise 'portable grew'; exception when sqlstate 'PT503' then null; end;
  begin perform public.mirushin_connections_v1(u,1,'v1.'||repeat('a',6000)); raise 'copy grew'; exception when sqlstate 'PT503' then null; end;
  begin perform public.mirushin_reader_v1(u,'',0,'{"options":{"mode":1}}'); raise 'reader grew'; exception when sqlstate 'PT503' then null; end;
  -- Reading, clearing and deleting go on.
  if public.mirushin_portable_v3(u)#>>'{doc,language}'<>'ru' then raise 'reading'; end if;
  perform public.mirushin_portable_v3(u,1,'{"reader":null}');
  if public.mirushin_connections_v1(u,1,null,true)->>'sealed' is not null then raise 'clearing'; end if;
  perform public.mirushin_export_v1();
  perform public.mirushin_delete_v1();
end $$;
reset role;
do $$ begin if exists (select from mirushin_private.portable) then raise 'deleting'; end if; end $$;

rollback;
