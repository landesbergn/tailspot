#!/usr/bin/env bash
# Run once, by the owner: creates the read-only Postgres login `registry_ro`
# on production (or gives it a new password) and stores the password in this
# Mac's login keychain. The unattended registry review (README, "The
# unattended review") reads production with it and cannot write.
#
# The password is made here, sent to Postgres on stdin and saved to the
# keychain; it is never printed.
#
# registry_ro may read the registry tables, the tier table, the import's logs
# and nine columns of `catches` (which plane, which device, callsign, type,
# tier, points, first-of-type, notable kind, when; nothing else of a catch).
# Every transaction it opens is read-only.
set -euo pipefail

PW="$(openssl rand -hex 24)"

fly postgres connect -a tailspot-db <<SQL
\set ON_ERROR_STOP on
\pset pager off
\c tailspot_api
SELECT 'CREATE ROLE registry_ro LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'registry_ro') \gexec
ALTER ROLE registry_ro PASSWORD '${PW}';
ALTER ROLE registry_ro SET default_transaction_read_only = on;
GRANT CONNECT ON DATABASE tailspot_api TO registry_ro;
GRANT USAGE ON SCHEMA public TO registry_ro;
GRANT SELECT ON registry, registry_history, typecodes, registry_change_log, registry_catch_log TO registry_ro;
GRANT SELECT (icao24, device_id, callsign, typecode, rarity, points, first_of_type, notable_kind, caught_at) ON catches TO registry_ro;
\q
SQL

security add-generic-password -U -s tailspot-registry-ro -a registry_ro -w "${PW}"

# Prove it: log in as registry_ro and read each table it was granted.
"$(dirname "$0")/registry-ro.sh" --sql "select (select count(*) from typecodes) as typecodes, (select count(*) from registry_history) as history, (select count(*) from registry_change_log) as changes, (select count(*) from registry_catch_log) as catch_log, (select count(distinct icao24) from catches) as caught, exists (select 1 from registry) as registry" >/dev/null
echo "registry_ro is ready: it logged in and read every table. Its password is in the login keychain (tailspot-registry-ro)."
