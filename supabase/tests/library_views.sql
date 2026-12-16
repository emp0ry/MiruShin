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
declare k text := 'view.'||repeat('a',32)||'.filters'; v text;
begin
  foreach v in array array['not JSON','[]','{"search":"private"}','{"tags":["https://example.org"]}',
    '{"tags":[null]}','{"flags":true}','{"minScore":11}','{"adultFilter":null}'] loop
    if mirushin_private.valid_settings(jsonb_build_object(k,v),true) then raise 'invalid filter %',v; end if;
  end loop;
  if mirushin_private.valid_settings('{"searchLanguages":"en,en"}',true)
    or mirushin_private.valid_settings('{"view.name.sort":"addedNewest"}',true)
    or mirushin_private.valid_settings(jsonb_build_object(replace(k,'.filters','.sort'),'unknown'),true)
    then raise 'invalid preference'; end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}',true);
do $$
declare u uuid := '10000000-0000-0000-0000-000000000001'; k text:='view.'||repeat('a',32);
  views jsonb := jsonb_build_object('searchLanguages','ja,en',k||'.sort','addedNewest', k||'.filters','{"flags.excluded":["behind"],"minScore":5}');
  r jsonb;
begin
  r:=public.mirushin_update_settings_v1(u,0,views||'{"theme":"oled"}'::jsonb);
  if r->'settings' <> '{"theme":"oled"}'::jsonb or r->'view_settings' is distinct from views then raise 'projection'; end if;
  perform public.mirushin_update_settings_v1(u,1,'{"theme":"dark"}');
  if public.mirushin_account_v1()->'view_settings' is distinct from views then raise 'old client lost views'; end if;
  r:=public.mirushin_update_settings_v1(u,2,jsonb_build_object(k||'.filters',null));
  if r->'view_settings' is distinct from views-(k||'.filters') then raise 'reset'; end if;
end $$;
rollback;
