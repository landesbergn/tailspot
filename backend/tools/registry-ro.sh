#!/usr/bin/env bash
# Runs a command against production as the read-only login `registry_ro`
# (made by tools/registry-ro-role.sh), through its own `fly proxy`, which it
# stops afterwards. DATABASE_URL is set for the command and printed nowhere.
#
#   tools/registry-ro.sh npm run registry:import -- --plan-only --review-out ~/review.json
#   tools/registry-ro.sh --sql "select callsign, caught_at from catches where icao24 = 'c013c3'"
set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${REGISTRY_RO_PORT:-15433}"
if ! PW="$(security find-generic-password -s tailspot-registry-ro -a registry_ro -w 2>/dev/null)"; then
  echo "registry-ro: no keychain item tailspot-registry-ro. The owner runs tools/registry-ro-role.sh once." >&2
  exit 1
fi

LOG="$(mktemp)"
fly proxy "${PORT}:5432" -a tailspot-db >"$LOG" 2>&1 &
PROXY=$!
trap 'kill "$PROXY" 2>/dev/null || true; rm -f "$LOG"' EXIT
for _ in $(seq 1 30); do
  nc -z localhost "$PORT" 2>/dev/null && break
  sleep 1
done
if ! nc -z localhost "$PORT" 2>/dev/null; then
  echo "registry-ro: the proxy did not open port ${PORT}:" >&2
  cat "$LOG" >&2
  exit 1
fi

export DATABASE_URL="postgres://registry_ro:${PW}@localhost:${PORT}/tailspot_api?sslmode=disable"
if [ "${1:-}" = "--sql" ]; then
  node --input-type=module -e '
    import postgres from "postgres";
    const sql = postgres(process.env.DATABASE_URL, { max: 1 });
    try { console.log(JSON.stringify(await sql.unsafe(process.argv[1]), null, 1)); }
    finally { await sql.end(); }
  ' "$2"
else
  "$@"
fi
