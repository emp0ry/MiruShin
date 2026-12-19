begin;

insert into auth.users (id, email, email_confirmed_at) values
  ('10000000-0000-0000-0000-000000000001', 'alpha@example.test', now()),
  ('10000000-0000-0000-0000-000000000002', 'beta@example.test', now()),
  ('10000000-0000-0000-0000-000000000003', 'unverified@example.test', null);

insert into auth.sessions (id, user_id, created_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', now()),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', now() - interval '1 hour');

update mirushin_private.admission set sync_open=true where singleton;
set local role authenticated;
set local request.jwt.claims='{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}';
do $$
declare
  owner_id uuid := '10000000-0000-0000-0000-000000000001';
  payload text := 'v1.' || repeat('b',100);
begin
  begin
    perform * from mirushin_private.web_push_connections;
    raise 'direct access';
  exception when insufficient_privilege then null; end;
  begin
    perform public.mirushin_web_push_connections_v1('10000000-0000-0000-0000-000000000002');
    raise 'owner mismatch';
  exception when insufficient_privilege then null; end;
  begin
    perform public.mirushin_web_push_connections_v1(owner_id,0,'{}');
    raise 'unsealed payload';
  exception when check_violation then null; end;
  begin
    perform public.mirushin_web_push_connections_v1(owner_id,0,'v1.'||repeat('a',65536));
    raise 'oversized envelope';
  exception when check_violation then null; end;
  perform public.mirushin_web_push_connections_v1(owner_id,0,payload);
  if public.mirushin_party_connections_v1(owner_id) <> '{"revision":0,"sealed":null}'::jsonb
    or public.mirushin_connections_v1(owner_id) <> '{"revision":0,"sealed":null}'::jsonb
    then raise 'shared connection state'; end if;
  if (public.mirushin_web_push_connections_v1(owner_id)->>'sealed') is distinct from payload then raise 'read'; end if;
  begin
    perform public.mirushin_web_push_connections_v1(owner_id,0,payload);
    raise 'stale update';
  exception when sqlstate 'PT409' then null; end;
  perform public.mirushin_web_push_connections_v1(owner_id,1,null,true);
  if public.mirushin_web_push_connections_v1(owner_id) <> '{"revision":2,"sealed":null}'::jsonb then raise 'clear'; end if;
  begin
    perform public.mirushin_web_push_connections_v1(owner_id,0,payload);
    raise 'resurrection';
  exception when sqlstate 'PT409' then null; end;
end $$;
reset role;
delete from auth.users where id='10000000-0000-0000-0000-000000000001';
do $$ begin
  if exists (select from mirushin_private.web_push_connections) then raise 'cascade'; end if;
  if has_function_privilege('anon','public.mirushin_web_push_connections_v1(uuid,integer,text,boolean)','EXECUTE') then raise 'anonymous';end if;
end $$;
rollback;
