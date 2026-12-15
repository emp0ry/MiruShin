begin;

insert into auth.users (id, email, email_confirmed_at) values
  ('10000000-0000-0000-0000-000000000001', 'alpha@example.test', now()),
  ('10000000-0000-0000-0000-000000000002', 'beta@example.test', now()),
  ('10000000-0000-0000-0000-000000000003', 'unverified@example.test', null);

insert into auth.sessions (id, user_id, created_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', now()),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', now() - interval '1 hour'),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003', now());

do $$
declare k text:='p.x.'||repeat('a',32); v text;
begin
  foreach v in array array['https://addon.example.com/manifest.json/0','https://example.co.uk/addon/manifest.json/99','https://api.addon.example.org/stremio/v1/manifest.json/4'] loop
    if not mirushin_private.valid_portable_v2(jsonb_build_object(k,v),'{}') then raise 'legitimate path';end if;
  end loop;
  foreach v in array array['https://alice.example.com/manifest.json/3','https://addon.example.org/%61/manifest.json/0','https://example.org/key/manifest.json/2','https://example.org/manifest.json?key=abc/2','https://example.org:8443/manifest.json/4','https://localhost/manifest.json/3','https://api.sslip.io/manifest.json/3','https://[::1]/manifest.json/1'] loop
    if mirushin_private.valid_portable_v2(jsonb_build_object(k,v),'{}') then raise 'unsafe path';end if;
  end loop;
end $$;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}',true);
do $$
declare u uuid:='10000000-0000-0000-0000-000000000001'; r jsonb; k text:='r.mal.manga.42'; point text:='0/1.5/27@1234567890abcdef';
begin
  if public.mirushin_account_v1()->>'portable_revision'<>'0' then raise 'initial';end if;
  begin perform public.mirushin_portable_v3('10000000-0000-0000-0000-000000000002');raise 'owner'; exception when insufficient_privilege then null;end;
  r:=public.mirushin_portable_v3(u,0,jsonb_build_object(k,point,'playerBackend','mpv','libraryPage','current','titleLanguage','RUSSIAN','showSkipOpeningButton',false),array[k]);
  if r->'doc'->>k<>point or public.mirushin_account_v1()->>'portable_revision'<>'1' then raise 'missing hint';end if;
  if public.mirushin_portable_v2(u)->'doc'->>k<>'0/1.5/27' or public.mirushin_portable_v1(u)->'doc'->>k<>'0/1.5/27' then raise 'legacy decoder';end if;
  perform public.mirushin_portable_v2(u,1,'{"language":"ja"}');
  if public.mirushin_portable_v3(u)->'doc'->>k<>point then raise 'legacy update';end if;
  begin perform public.mirushin_portable_v3(u,2,jsonb_build_object(k,point||'/token'),array[k]);raise 'invalid hint';exception when invalid_parameter_value then null;end;
  begin perform public.mirushin_portable_v3(u,2,'{"playerBackend":"arbitrary"}');raise 'engine';exception when invalid_parameter_value then null;end;
  begin perform public.mirushin_portable_v3(u,2,'{"volume":50}');raise 'device';exception when invalid_parameter_value then null;end;
end $$;
rollback;
