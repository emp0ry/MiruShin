#!/usr/bin/env bash
set -euo pipefail

# Use libpq's protected service/password files or the provider SQL editor.
# Do not supply connection strings in command-line arguments.
run_sql() {
  psql -X -q --set=ON_ERROR_STOP=1 "$@"
}

case "${1:-}" in
  status)
    run_sql <<'SQL'
select registration_open, sync_open, day_utc, daily_admitted, lifetime_admitted
from mirushin_private.admission;
select count(*) as accounts,
       count(email_confirmed_at) as confirmed,
       count(*) filter (where banned_until > now()) as suspended
from auth.users;
select count(*) as settings_records,
       coalesce(sum(octet_length(values::text)), 0) as settings_json_bytes,
       pg_total_relation_size('mirushin_private.settings') as settings_relation_bytes,
       pg_database_size(current_database()) as database_bytes
from mirushin_private.settings;
SQL
    ;;
  close-registration)
    run_sql <<'SQL'
begin;
-- Take locks in signup-hook order and expire every outstanding preview slot.
-- A waiting signup measures expiry against the start of its own statement.
update mirushin_private.preview_invitation
set expires_at = '-infinity'::timestamptz
where redeemed_at is null and expires_at > statement_timestamp();
update mirushin_private.admission set registration_open = false where singleton;
commit;
SQL
    ;;
  pause-sync|resume-sync)
    flag=false
    if [[ "$1" = resume-sync ]]; then flag=true; fi
    run_sql -c "update mirushin_private.admission set sync_open = $flag where singleton"
    ;;
  revoke-sessions)
    account="${2:?Provide a MiruShin user UUID}"
    [[ "$account" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
    run_sql --set=account="$account" <<'SQL'
delete from auth.sessions where user_id = :'account'::uuid;
SQL
    ;;
  old-unverified-count)
    run_sql -c "select count(*) from auth.users where email_confirmed_at is null and created_at < now() - interval '7 days'"
    ;;
  cleanup-old-unverified)
    run_sql <<'SQL'
with expired as (
  select id from auth.users
  where email_confirmed_at is null and created_at < now() - interval '7 days'
  order by created_at limit 50 for update skip locked
), removed as (
  delete from auth.users u using expired
  where u.id = expired.id and u.email_confirmed_at is null
  returning 1
)
select count(*) as removed from removed;
SQL
    ;;
  *)
    printf '%s\n' 'Usage: mirushin-id-admin.sh status|close-registration|pause-sync|resume-sync|revoke-sessions UUID|old-unverified-count|cleanup-old-unverified' >&2
    exit 2
    ;;
esac
