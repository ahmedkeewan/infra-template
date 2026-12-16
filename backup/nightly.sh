#!/usr/bin/env bash
# Two layers: pgBackRest (point-in-time, 14 days) and an encrypted full copy of
# every store in the locked vault bucket, which survives a hacked server.
# ponytail: full copy every night, 5 GB per object; move to restic past that.
set -euo pipefail
cd /srv/app/infra
. backup/lib.sh
exec 9>/run/app-backup.lock
flock -n 9 || { echo "another backup is running" >&2; exit 1; }
hc=$(val backup.env HC_BACKUP)
[ -n "$hc" ] && [ -n "$VAULT_PASS" ] || { echo "HC_BACKUP and VAULT_PASS must be set" >&2; exit 1; }
tmp=$(mktemp -d /srv/app/backup/XXXXXX)
done_ok=
trap 'rm -rf "$tmp"; [ -n "$done_ok" ] || ping_hc "$hc/fail"' EXIT
ping_hc "$hc/start"
dc() { docker compose --env-file versions.env "$@"; }
stamp=$(date -u +%Y%m%dT%H%M)
type="diff"; [ "$(date -u +%u)" != 7 ] || type="full"
ship() { vault "/$1/$stamp.enc" -T "$2" >/dev/null; rm "$2"; }

# First run only: creates the pgBackRest repository; a no-op afterwards.
dc exec -T -u postgres postgres pgbackrest stanza-create
dc exec -T -u postgres postgres pgbackrest --type="$type" backup
dc exec -T -u postgres postgres pg_dump -U app -Fc app | crypt > "$tmp/pg"
ship pg "$tmp/pg"

qd=http://127.0.0.1:6333
snap=$(curl -fsS -X POST "$qd/snapshots?wait=true" | jq -r .result.name)
curl -fsS "$qd/snapshots/$snap" | crypt > "$tmp/qdrant"
curl -fsS -X DELETE "$qd/snapshots/$snap" >/dev/null
ship qdrant "$tmp/qdrant"

done_ok=1
ping_hc "$hc"
