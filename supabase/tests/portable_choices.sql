begin;

insert into auth.users (id, email, email_confirmed_at) values
  ('10000000-0000-0000-0000-000000000001', 'alpha@example.test', now()),
  ('10000000-0000-0000-0000-000000000002', 'beta@example.test', now());
insert into auth.sessions (id, user_id, created_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', now()),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', now());

-- Only the exact shape is stored. Everything else is refused.
do $$
declare v text; k text := 'c.mal.anime.42';
  good text := '29800000/1/4/40/0123456789ab/0123456789ab/0123456789ab/0123456789ab/1080p/';
begin
  foreach v in array array[good, good||'AniLibria', good||'Студийная Банда / ТВ', good||'声優「A」', good||repeat('ж',40),
      '29800000/0/12.5/100/0123456789ab//////'] loop
    if not mirushin_private.valid_portable_v3(jsonb_build_object(k,v),'{}') then raise 'valid choice %',v; end if;
  end loop;
  foreach v in array array['', good||repeat('a',41), good||repeat('😀',40), good||'https://example.test/a', good||E'two\nlines',
      '29800000/1/4/101/0123456789ab////auto/', '29800000/1/4/40/https://e.t////auto/', '29800000/1/4/40/////auto/',
      '29800000/1/4/40/0123456789AB////auto/', '29800000/1/4/40/0123456789ab////4K/', '29800000/1/-4/40/0123456789ab////auto/',
      '1/1/4/40/0123456789ab////auto/', ' '||good] loop
    if mirushin_private.valid_portable_v3(jsonb_build_object(k,v),'{}') then raise 'unsafe choice %',v; end if;
  end loop;
  foreach k in array array['c.mal.anime.0','c.mal.anime.12345678901','c.imdb.anime.1','c.mal.anime.1/2','c.mal.game.1','c.','c.x'] loop
    if mirushin_private.valid_portable_v3(jsonb_build_object(k,good),'{}') then raise 'unsafe key %',k; end if;
  end loop;
  k := 'c.mal.anime.42';
  if mirushin_private.valid_portable_v3(jsonb_build_object(k,jsonb_build_object('a',1)),'{}')
    or mirushin_private.valid_portable_v3(jsonb_build_object(k,1),'{}')
    or mirushin_private.valid_portable_v3(jsonb_build_object('note',good),'{}') then raise 'unsafe type'; end if;
end $$;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}',true);
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001'; r jsonb; d jsonb; writes int; tail text:='/1/4/40/0123456789ab////auto/Studio';
begin
  if public.mirushin_account_v1()->>'portable_choices'<>'1' or public.mirushin_account_v1()->>'reader_sync_version'<>'1' then raise 'capability'; end if;
  begin perform public.mirushin_portable_v4('10000000-0000-0000-0000-000000000002'); raise 'owner'; exception when insufficient_privilege then null; end;

  r:=public.mirushin_portable_v4(u,0,jsonb_build_object('c.mal.anime.1','29800001'||tail,'r.mal.anime.1','1/4/600@1234567890abcdef','language','ru'),'{r.mal.anime.1}');
  if r#>>'{doc,c.mal.anime.1}'<>'29800001'||tail or jsonb_array_length(r->'recent')<>1 then raise 'choice'; end if;

  -- Installed clients see the document they know and cannot lose a choice.
  if public.mirushin_portable_v3(u)->'doc' ? 'c.mal.anime.1' or public.mirushin_portable_v2(u)->'doc' ? 'c.mal.anime.1'
    or public.mirushin_portable_v1(u)->'doc' ? 'c.mal.anime.1' then raise 'old reader'; end if;
  if public.mirushin_portable_v3(u)#>>'{doc,r.mal.anime.1}'<>'1/4/600@1234567890abcdef' then raise 'old position'; end if;
  perform public.mirushin_portable_v3(u,1,'{"language":"en"}');
  perform public.mirushin_portable_v2(u,2,'{"language":"ja"}');
  if public.mirushin_portable_v4(u)#>>'{doc,c.mal.anime.1}'<>'29800001'||tail then raise 'old writer'; end if;

  -- 40 titles: the oldest leaves, whatever order they arrive in.
  select jsonb_object_agg('c.tmdb.series.'||i,(29800100+i)||tail) into d from generate_series(1,40) i;
  r:=public.mirushin_portable_v4(u,3,d);
  if (select count(*) from jsonb_object_keys(r->'doc') k where k like 'c.%')<>40 or r->'doc' ? 'c.mal.anime.1' then raise 'capacity'; end if;
  r:=public.mirushin_portable_v4(u,4,jsonb_build_object('c.tmdb.movie.7','29900000'||tail));
  if r->'doc' ? 'c.tmdb.series.1' or not r->'doc' ? 'c.tmdb.movie.7' or not r->'doc' ? 'c.tmdb.series.2' then raise 'oldest'; end if;
  r:=public.mirushin_portable_v4(u,5,'{"c.tmdb.movie.7":null}');
  if r->'doc' ? 'c.tmdb.movie.7' then raise 'removal'; end if;
  select jsonb_object_agg('c.tmdb.series.'||i,(29800100+i)||tail) into d from generate_series(1,41) i;
  begin perform public.mirushin_portable_v4(u,6,d); raise 'too many'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v4(u,6,jsonb_build_object('c.tmdb.movie.7',repeat('x',30000))); raise 'too long'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v4(u,6,jsonb_build_object('junk',repeat('x',300))); raise 'junk'; exception when invalid_parameter_value then null; end;
  begin perform public.mirushin_portable_v1(u,6,jsonb_build_object('c.mal.anime.3','junk')); raise 'old junk'; exception when invalid_parameter_value then null; end;
  if public.mirushin_export_v1()->'portable'<>public.mirushin_portable_v4(u)->'doc' then raise 'export'; end if;

  -- 20 writes an hour, shared with every other kind of write.
  for i in 6..19 loop
    perform public.mirushin_portable_v4(u,i,jsonb_build_object('c.tmdb.movie.7',(29900000+i)||tail));
  end loop;
  begin
    perform public.mirushin_portable_v4(u,20,jsonb_build_object('c.tmdb.movie.7','29999999'||tail));
    raise 'write quota';
  exception when sqlstate 'PT429' then null; end;
end $$;
reset role;

-- A full account: 100 positions and 40 of the longest choices.
do $$
declare d jsonb; keys text[]; size int;
begin
  select jsonb_object_agg('c.shikimori.anime.'||(9999999900+i),
    '29800000/9999/9999999.9999/100/0123456789ab/0123456789ab/0123456789ab/0123456789ab/1080p/'||repeat('ж',40)) into d from generate_series(1,40) i;
  size := octet_length(d::text);
  if not mirushin_private.valid_choices(d) or size > 10240 then raise 'choices take % bytes',size; end if;
  select d||jsonb_object_agg('r.shikimori.anime.'||(9999999000+i),'9999/9999999.9999/9999999@1234567890abcdef'), array_agg('r.shikimori.anime.'||(9999999000+i))
    into d,keys from generate_series(1,100) i;
  if not mirushin_private.valid_portable_v3(d,keys) then raise 'full account'; end if;
end $$;

rollback;
