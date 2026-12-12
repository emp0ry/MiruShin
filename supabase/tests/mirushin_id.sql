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
  begin
    perform public.mirushin_account_v1();
    raise 'Anonymous access unexpectedly allowed';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000003","session_id":"20000000-0000-0000-0000-000000000003"}', true);
do $$
begin
  begin
    perform public.mirushin_account_v1();
    raise 'Unverified account unexpectedly allowed';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}', true);
do $$
declare subject uuid := '10000000-0000-0000-0000-000000000001';
declare result jsonb;
begin
  result := public.mirushin_account_v1();
  if result->>'age' <> 'unknown' or result->>'revision' <> '0' then raise 'Unexpected defaults'; end if;
  perform public.mirushin_update_username_v1('fixture_alpha');
  perform public.mirushin_record_age_v1(false);
  perform public.mirushin_record_age_v1(true);

  result := public.mirushin_update_settings_v1(subject, 0, '{"theme":"oled","compact":true}');
  if result->'settings' <> '{"theme":"oled","compact":true}'::jsonb then raise 'Delta lost'; end if;

  result := public.mirushin_update_settings_v1(subject, 1, '{"compact":null,"accent":"ff123456"}');
  if result->'settings' <> '{"theme":"oled","accent":"ff123456"}'::jsonb then raise 'Reset failed'; end if;
  if public.mirushin_account_v1()->>'age' <> 'underage' then raise 'Age declaration changed'; end if;
  if public.mirushin_export_v1()->>'email' <> 'alpha@example.test' then raise 'Unexpected export'; end if;

  begin
    update mirushin_private.age set category = 'adult_self_attested';
    raise 'Direct age writes unexpectedly allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.mirushin_update_settings_v1('10000000-0000-0000-0000-000000000002', 2, '{"theme":"light"}');
    raise 'Wrong owner unexpectedly allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.mirushin_update_settings_v1(subject, 0, '{"theme":"light"}');
    raise 'Stale settings write unexpectedly allowed';
  exception when sqlstate 'PT409' then null;
  end;
  begin
    perform public.mirushin_update_settings_v1(subject, 2, '{"theme":{"path":"/tmp/example"}}');
    raise 'Nested preference unexpectedly allowed';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.mirushin_update_settings_v1(subject, 2, jsonb_build_object('theme', repeat('a', 513)));
    raise 'Oversized preference unexpectedly allowed';
  exception when invalid_parameter_value then null;
  end;

  for increment in 1..15 loop
    perform public.mirushin_update_username_v1('fixture_alpha');
  end loop;
  begin
    perform public.mirushin_update_username_v1('fixture_alpha');
    raise 'Account write quota was not enforced';
  exception when sqlstate 'PT429' then null;
  end;
end;
$$;

select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000002","session_id":"20000000-0000-0000-0000-000000000002"}', true);
do $$
begin
  if public.mirushin_account_v1()->'settings' <> '{}'::jsonb then raise 'Alpha settings crossed owner boundary'; end if;
  begin
    perform public.mirushin_export_v1();
    raise 'Old session unexpectedly allowed to export';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","session_id":"20000000-0000-0000-0000-000000000001"}', true);
select public.mirushin_delete_v1();
do $$
begin
  begin
    perform public.mirushin_account_v1();
    raise 'Deleted account callback unexpectedly allowed';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;

do $$
begin
  if exists (select from mirushin_private.settings where user_id = '10000000-0000-0000-0000-000000000001')
    or exists (select from mirushin_private.age where user_id = '10000000-0000-0000-0000-000000000001')
  then raise 'Deletion did not cascade'; end if;
end;
$$;

set local role supabase_auth_admin;
do $$
begin
  if mirushin_private.before_signup('{"user":{"email":"test@example.test"}}')#>>'{error,http_code}' <> '429' then
    raise 'Closed registration unexpectedly allowed';
  end if;
end;
$$;
reset role;
update mirushin_private.admission set registration_open = true;

set local role supabase_auth_admin;
do $$
begin
  for attempt in 1..20 loop
    if mirushin_private.before_signup('{"user":{"email":"test@example.test"}}') <> '{}'::jsonb then
      raise 'Admission limit activated too early';
    end if;
  end loop;
  if mirushin_private.before_signup('{"user":{"email":"test@example.test"}}')#>>'{error,http_code}' <> '429' then
    raise 'Daily cap unexpectedly allowed more registrations';
  end if;
end;
$$;
reset role;

rollback;
