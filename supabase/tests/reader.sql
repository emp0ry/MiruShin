begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('10000000-0000-0000-0000-000000000001','test@example.test',now());
insert into auth.sessions(id,user_id,created_at) values
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001',now());
do $$
declare bad jsonb;
begin
  foreach bad in array array['{"history":[]}'::jsonb,'{"bookmarks":[]}','{"point":{"url":"https://example.com"}}',
    '{"options":{"cookie":"secret"}}','{"options":{"size":1000}}','{"options":{"taps":2}}',
    '{"options":{"speed":4}}','{"options":{"mode":1.3}}','{"point":null}'] loop
    if mirushin_private.valid_reader(bad) then raise 'unsafe reader field %',bad; end if;
  end loop;
end $$;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}',true);
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001'; k text:=repeat('a',64);
  payload jsonb:=jsonb_build_object('point',jsonb_build_object('chapter',repeat('1',64),
    'p',4,'x',0.1,'y',0.92,'z',1.25,'c',0),'options','{"size":19,"fit":1}'::jsonb);
  r jsonb;
begin
  if public.mirushin_account_v1()->>'reader_sync_version' is distinct from '1' then raise 'capability'; end if;
  r:=public.mirushin_reader_v1(u,k,0,payload);
  if r->>'revision' is distinct from '1' or r->'data' is distinct from payload then raise 'write'; end if;
  if public.mirushin_reader_v1(u,k,0,'{}')->>'conflict' is distinct from 'true' then raise 'stale write'; end if;
  if public.mirushin_reader_v1(u,k)->'data' is distinct from payload then raise 'read'; end if;
  if public.mirushin_export_v1()->'reader'->k is distinct from payload then raise 'export'; end if;
  begin
    perform public.mirushin_reader_v1('10000000-0000-0000-0000-000000000002', k);
    raise 'wrong subject accepted';
  exception when insufficient_privilege then null; end;
  perform public.mirushin_reader_v1(u,erase=>true);
  if public.mirushin_reader_v1(u,k)->'data' is distinct from '{}'::jsonb then raise 'erase'; end if;
end $$;
rollback;
