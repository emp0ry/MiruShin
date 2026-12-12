begin;
insert into mirushin_private.preview_invitation (slot, email_digest, expires_at)
values (1, sha256(convert_to('invite@example.test', 'UTF8')), now() + interval '1 hour'),
       (2, sha256(convert_to('expired@example.test', 'UTF8')), now() - interval '1 minute');

set local role supabase_auth_admin;
do $$
begin
  if mirushin_private.before_signup('{"user":{"email":"unknown@example.test"}}')#>>'{error,http_code}' <> '429' then
    raise 'closed admission must reject other recipients';
  end if;
  if mirushin_private.before_signup('{"user":{"email":"expired@example.test"}}')#>>'{error,http_code}' <> '429' then
    raise 'expired invitations must be denied';
  end if;
  if mirushin_private.before_signup('{"user":{"email":"Invite@Example.test"}}') <> '{}'::jsonb then
    raise 'a valid preview invitation must be admitted';
  end if;
  if mirushin_private.before_signup('{"user":{"email":"invite@example.test"}}')#>>'{error,http_code}' <> '429' then
    raise 'redeemed invitations must be denied';
  end if;
end;
$$;

set local role authenticated;
do $$
begin
  begin
    perform * from mirushin_private.preview_invitation;
    raise 'clients must not read invitations';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;

do $$
begin
  if (select lifetime_admitted from mirushin_private.admission where singleton) <> 1 then
    raise 'preview admission must count against the global quota';
  end if;
end;
$$;
rollback;
