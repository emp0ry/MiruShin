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
do $$ begin
  begin perform public.mirushin_portable_v2(null);
    raise 'anon'; exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}', true);
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001'; r jsonb; d jsonb; keys text[];
begin
  if public.mirushin_account_v1()->>'portable_version' <> '2' then raise 'capability'; end if;
  begin perform public.mirushin_portable_v2('10000000-0000-0000-0000-000000000002');
    raise 'cross owner'; exception when insufficient_privilege then null; end;
  begin perform mirushin_private.sync_portable(u,0,'{}','{}',false);
    raise 'private helper'; exception when insufficient_privilege then null; end;
  r:=public.mirushin_portable_v1(u,0,'{"language":"ru","r.mal.manga.42":"0/4.5/17"}');
  select jsonb_object_agg('r.tmdb.series.'||i,'1/5/222'),
         array_agg('r.tmdb.series.'||i order by i desc)
    into d,keys from generate_series(1,99) i;
  r:=public.mirushin_portable_v2(u,1,d,keys);
  if jsonb_array_length(r->'recent') <> 100 or r#>>'{recent,1}' <> 'r.tmdb.series.99' then raise 'capacity/order'; end if;
  r:=public.mirushin_portable_v2(u,2,'{"r.mal.manga.42":"0/4.5/1"}','{r.mal.manga.42}');
  r:=public.mirushin_portable_v2(u,3,'{"r.anilist.anime.2":"0/12.5/5"}','{r.anilist.anime.2}');
  if r->'doc' ? 'r.tmdb.series.99' or r#>>'{doc,r.mal.manga.42}' <> '0/4.5/1'
    or r#>>'{recent,99}' <> 'r.anilist.anime.2' then raise 'oldest victim/rewind'; end if;
  begin perform public.mirushin_portable_v1(u,4,'{"language":"ja"}');
    raise 'unsafe downgrade'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v2(u,3,'{"language":"ja"}');
    raise 'stale revision'; exception when sqlstate 'PT409' then null; end;
  begin perform public.mirushin_portable_v2(u,4,'{"r.mal.manga.42":"0/4.5/9"}','{r.mal.manga.21}');
    raise 'unbound activity'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v2(u,4,'{"r.mal.manga.42":"0/4.5/9"}','{r.mal.manga.42,r.mal.manga.42}');
    raise 'duplicate'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v2(u,4,'{"r.mal.manga.42":"https://example.test"}','{r.mal.manga.42}');
    raise 'unsafe value'; exception when invalid_parameter_value then null; end;
  r:=public.mirushin_portable_v2(u,4,'{"r.anilist.anime.2":null}');
  if jsonb_array_length(r->'recent') <> 99 or r->'doc' ? 'r.anilist.anime.2'
    or public.mirushin_export_v1()->'portable' <> r->'doc' then raise 'removal/export'; end if;
  if public.mirushin_portable_v2(u,5,'{"language":"ru"}')->>'revision' <> '5' then raise 'duplicate write'; end if;
  perform public.mirushin_delete_v1();
end $$;
reset role;
do $$ begin if exists (select from mirushin_private.portable) then raise 'cascade'; end if; end; $$;
rollback;
