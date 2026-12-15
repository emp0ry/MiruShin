begin;
do $$
declare k text := 'p.s.'||repeat('a',32); v text; doc jsonb;
begin
  foreach v in array array['private.internal/3','api.example.org/1','127.0.0.1/1','xn--test.net/1',
      'user@example.org/3','example.org/token/1','abc.org/100','abc.org/2?secret','abc.org/2#part','abc.org/%2F'] loop
    if mirushin_private.valid_portable_v2(jsonb_build_object(k,v),'{}') then raise 'invalid public host'; end if;
  end loop;
  select jsonb_object_agg('p.x.'||md5(i::text),'example.org/'||i) into doc from generate_series(1,24)i;
  if not mirushin_private.valid_portable_v2(doc,'{}')
     or mirushin_private.valid_portable_v2(doc||jsonb_build_object(k,'example.net/1'),'{}') then raise 'capacity'; end if;
end $$;
rollback;
