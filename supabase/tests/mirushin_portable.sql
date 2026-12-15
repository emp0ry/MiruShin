begin;

insert into auth.users (id, email, email_confirmed_at) values
  ('10000000-0000-0000-0000-000000000001', 'alpha@example.test', now()),
  ('10000000-0000-0000-0000-000000000002', 'beta@example.test', now()),
  ('10000000-0000-0000-0000-000000000003', 'unverified@example.test', null);

insert into auth.sessions (id, user_id, created_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', now()),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', now() - interval '1 hour'),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003', now());

set local role anon;
do $$
begin
  begin perform public.mirushin_portable_v1(null);
    raise 'anon'; exception when insufficient_privilege then null; end;
end;
$$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}', true);
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001'; r jsonb; bad jsonb;
begin
  begin perform public.mirushin_portable_v1('10000000-0000-0000-0000-000000000002');
    raise 'cross owner'; exception when insufficient_privilege then null; end;
  begin perform 1 from mirushin_private.portable;
    raise 'direct access'; exception when insufficient_privilege then null; end;
  r:=public.mirushin_portable_v1(u,0,'{"language":"ru","r.mal.manga.2":"0/11.5/6","r.tmdb.series.12":"0/1/42","a.x.123456789abcdef0123456789abcdef0":3}');
  if r->>'revision'<>'1' or public.mirushin_export_v1()->'portable'<>r->'doc' then raise 'export'; end if;
  begin perform public.mirushin_portable_v1(u,0,'{"language":"ja"}');
    raise 'lost update'; exception when sqlstate 'PT409' then null; end;
  for bad in select unnest(array['{"title":"leak"}'::jsonb,'{"language":true}','{"r.mal.anime.12":"https://example.test"}','{"playbackSpeed":42}','{"a.s.123456789abcdef0123456789abcdef0":"url"}',(select jsonb_object_agg('r.mal.manga.'||i,'0/2/4') from generate_series(1,18) i)]) loop
    begin perform public.mirushin_portable_v1(u,1,bad);
      raise 'bad document'; exception when invalid_parameter_value then null; end;
  end loop;
  r:=public.mirushin_portable_v1(u,1,'{"r.tmdb.series.12":"0/1/9","r.mal.manga.2":null}');
  if r->'doc' ? 'r.mal.manga.2' or r#>>'{doc,r.tmdb.series.12}'<>'0/1/9' then raise 'rewind/delete'; end if;
  r:=public.mirushin_portable_v1(u,2,'{"language":"ru"}');
  if r->>'revision'<>'2' then raise 'duplicate'; end if;
  perform public.mirushin_delete_v1();
end;
$$;
reset role;
do $$ begin if exists (select from mirushin_private.portable) then raise 'cascade'; end if; end; $$;
rollback;
