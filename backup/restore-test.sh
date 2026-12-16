#!/usr/bin/env bash
# Proves the backups restore, in throwaway containers; live data is not touched.
# Weekly on staging (cron). Staging's pgbackrest.env and backup.env hold
# READ-ONLY keys plus the same passphrases as prod.
set -euo pipefail
cd /srv/app/infra
. backup/lib.sh
hc=$(val backup.env HC_RESTORE)
[ -n "$hc" ] || { echo "HC_RESTORE must be set" >&2; exit 1; }
dir=$(mktemp -d /srv/app/backup/restore-XXXXXX)
done_ok=
cleanup() {
  docker rm -f pg-restoretest qd-restoretest >/dev/null 2>&1 || true
  rm -rf "$dir"
  [ -n "$done_ok" ] || ping_hc "$hc/fail"
}
trap cleanup EXIT
ping_hc "$hc/start"
mkdir "$dir/pg" "$dir/qd"; chown 999:999 "$dir/pg"
export PGDATA_DIR=$dir/pg QDRANT_DIR=$dir/qd
dc() { docker compose -p restoretest -f compose.yml --env-file versions.env "$@"; }

# Newest object under a prefix; fails if it is more than 2 days old.
latest() {
  local key
  key=$(vault "?list-type=2&prefix=$1%2F" | grep -o '<Key>[^<]*' | cut -c6- | sort | tail -n1)
  [[ $key > "$1/$(date -u -d '2 days ago' +%Y%m%dT%H%M)" ]] || { echo "no recent backup under $1/ (newest: ${key:-none})" >&2; return 1; }
  echo "$key"
}

echo "== postgres point-in-time repo"
dc build postgres
dc run --rm --no-deps -T -u postgres postgres pgbackrest --archive-mode=off restore
dc run -d --no-deps --name pg-restoretest postgres postgres -c archive_mode=off >/dev/null
q() { docker exec pg-restoretest psql -U app -d "$1" -v ON_ERROR_STOP=1 -tAc "$2"; }
for _ in $(seq 180); do
  [ "$(q app 'select pg_is_in_recovery()' 2>/dev/null)" = f ] && break
  sleep 10
done
# EDIT: check something that must never be empty in your app.
[ "$(q app "select count(*) from pg_tables where schemaname='public'")" -gt 0 ]

echo "== postgres vault dump"
key=$(latest pg)   # on its own line so a stale backup stops the script
vault "/$key" | crypt -d > "$dir/dump"
q app 'create database vaultcheck' >/dev/null
docker exec -i pg-restoretest pg_restore -U app -d vaultcheck --exit-on-error < "$dir/dump"
[ "$(q vaultcheck "select count(*) from pg_tables where schemaname='public'")" -gt 0 ]

echo "== qdrant"
key=$(latest qdrant)
vault "/$key" | crypt -d > "$dir/qdrant.snapshot"
dc run -d --no-deps --name qd-restoretest -v "$dir/qdrant.snapshot:/in.snapshot:ro" qdrant \
  ./qdrant --storage-snapshot /in.snapshot >/dev/null
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' qd-restoretest)
curl -fsS --retry 60 --retry-delay 5 --retry-connrefused "http://$ip:6333/collections" | jq -e '.result.collections | length > 0' >/dev/null

done_ok=1
ping_hc "$hc"
echo "RESTORE TEST: PASS"
