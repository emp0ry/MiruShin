begin;

-- One current row per owner. Keys are media identities, status fingerprints
-- or typed preferences. No history, source URLs, artwork or tracker data.
create function mirushin_private.valid_portable(doc jsonb) returns boolean
language plpgsql immutable strict set search_path = ''
as $$
declare f record; resumes int := 0; addons int := 0;
begin
  if jsonb_typeof(doc) <> 'object' or octet_length(doc::text) > 4096 then return false; end if;
  for f in select key, value as v, value #>> '{}' as t from jsonb_each(doc) loop
    if f.key ~ '^r[.](anilist|mal|shikimori|tmdb)[.](manga|anime|series|movie)[.][1-9][0-9]{0,9}$' then
      resumes := resumes + 1;
      if resumes > 16 or jsonb_typeof(f.v) <> 'string'
        or f.t !~ '^[0-9]{1,4}/[0-9]{1,7}([.][0-9]{1,4})?/[0-9]{1,7}$' then return false; end if;
    elsif f.key ~ '^a[.](s|x)[.][0-9a-f]{32}$' then
      addons := addons + 1;
      if addons > 12 or jsonb_typeof(f.v) <> 'number' or f.t !~ '^[0-9]$|^1[0-9]$|^2[0-3]$' then return false; end if;
    elsif f.key in ('autoSkipOpening','autoSkipEnding','autoplayNext','subtitlesEnabled','subtitleHasBackground','useAniSkip','showSkipButtons') then
      if jsonb_typeof(f.v) <> 'boolean' then return false; end if;
    elsif f.key in ('playbackSpeed','subtitleFontSize','subtitleTextColor','subtitleBackgroundOpacity','seekInterval') then
      if jsonb_typeof(f.v) <> 'number' or length(f.t)>12 then return false; end if;
      if not (case f.key
        when 'playbackSpeed' then f.t::numeric between 0.25 and 4
        when 'subtitleFontSize' then f.t::numeric between 8 and 96
        when 'subtitleTextColor' then f.t ~ '^[0-9]+$' and f.t::numeric between 0 and 4294967295
        when 'seekInterval' then f.t ~ '^[0-9]+$' and f.t::numeric between 1 and 120
        else f.t::numeric between 0 and 1 end) then return false; end if;
    elsif jsonb_typeof(f.v) <> 'string' then return false;
    elsif f.key = 'language' and f.t in ('en','ru','ja','system') then continue;
    elsif f.key = 'reader' and f.t in ('leftToRight','rightToLeft','source') then continue;
    elsif f.key = 'preferredQuality' and f.t ~ '^(auto|[0-9]{3,4}p)$' then continue;
    elsif f.key in ('preferredVoiceover','preferredSubtitleLanguage') and f.t in
      ('','ru','en','ja','Russian','English','Japanese','Русский','Английский','Японский','日本語') then continue;
    else return false;
    end if;
  end loop;
  return true;
end;
$$;
revoke all on function mirushin_private.valid_portable(jsonb) from public, anon, authenticated;

create table mirushin_private.portable (
  user_id uuid primary key references auth.users(id) on delete cascade,
  revision integer not null check (revision > 0),
  doc jsonb not null check (mirushin_private.valid_portable(doc))
);
alter table mirushin_private.portable enable row level security;
revoke all on mirushin_private.portable from public, anon, authenticated;

create function public.mirushin_portable_v1(subject uuid, expected integer default null, changes jsonb default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
  rev integer; current_doc jsonb; next_doc jsonb;
begin
  if subject is distinct from account then raise insufficient_privilege using message='Account changed'; end if;
  if not exists (select from mirushin_private.admission where singleton and sync_open) then
    raise sqlstate 'PT503' using message='Cloud sync paused';
  end if;
  if changes is not null then
    if expected is null or expected < 0 or jsonb_typeof(changes)<>'object' or octet_length(changes::text)>8192 then
      raise invalid_parameter_value using message='Invalid patch';
    end if;
    perform mirushin_private.consume_write(account);
  end if;
  select revision, doc into rev, current_doc from mirushin_private.portable where user_id=account;
  rev := coalesce(rev,0);
  current_doc := coalesce(current_doc,'{}'::jsonb);
  if changes is not null then
    if expected <> rev then raise sqlstate 'PT409' using message='Portable revision changed'; end if;
    next_doc := jsonb_strip_nulls(current_doc || changes);
    if not mirushin_private.valid_portable(next_doc) then
      raise invalid_parameter_value using message='Invalid portable fields';
    end if;
    if next_doc <> current_doc then
      rev := rev+1;
      insert into mirushin_private.portable(user_id,revision,doc) values (account,rev,next_doc)
      on conflict(user_id) do update set revision=excluded.revision, doc=excluded.doc;
      current_doc := next_doc;
    end if;
  end if;
  return jsonb_build_object('revision',rev,'doc',current_doc);
end;
$$;

revoke all on function public.mirushin_portable_v1(uuid,integer,jsonb) from public, anon, authenticated;
grant execute on function public.mirushin_portable_v1(uuid,integer,jsonb) to authenticated;

create or replace function public.mirushin_account_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account();
begin
  return (
    select jsonb_build_object(
      'portable_enabled', (select sync_open from mirushin_private.admission where singleton),
      'username', p.username,
      'settings', coalesce(s.values, '{}'::jsonb),
      'revision', coalesce(s.revision, 0),
      'age', coalesce(a.category, 'unknown'),
      'settings_enabled', (select sync_open from mirushin_private.admission where singleton)
    )
    from (select account as user_id) as owner_row
    left join mirushin_private.profile p using (user_id)
    left join mirushin_private.settings s using (user_id)
    left join mirushin_private.age a using (user_id)
  );
end;
$$;

create or replace function public.mirushin_export_v1() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare account uuid := mirushin_private.require_account(true);
begin
  return (
    select jsonb_build_object(
      'version', 1,
      'portable', coalesce((select doc from mirushin_private.portable where user_id=account),'{}'::jsonb),
      'account_id', u.id,
      'email', u.email,
      'email_confirmed_at', u.email_confirmed_at,
      'created_at', u.created_at,
      'profile', jsonb_build_object('username', p.username, 'created_at', p.created_at),
      'settings', coalesce(s.values, '{}'::jsonb),
      'settings_updated_at', s.updated_at,
      'age_declaration', case when a.user_id is not null then to_jsonb(a) - 'user_id' end,
      'providers', coalesce((select jsonb_agg(distinct provider) from auth.identities where user_id = account), '[]'::jsonb)
    )
    from auth.users u
    left join mirushin_private.profile p on p.user_id = u.id
    left join mirushin_private.settings s on s.user_id = u.id
    left join mirushin_private.age a on a.user_id = u.id
    where u.id = account
  );
end;
$$;

commit;
