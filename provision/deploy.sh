#!/usr/bin/env bash
# Installed as /usr/local/sbin/app-deploy. Reads a tar.gz of this repo on stdin:
#   git archive --format=tar.gz HEAD | ssh deploy@host
# Migrations run before the new app; if anything fails the old version is started
# again. Migrations must therefore work with the previous app version.
# Note: whoever holds the deploy key can ship any compose file, i.e. is root.
set -euo pipefail
exec 9>/run/app-deploy.lock
flock -n 9 || { echo "another deploy is running" >&2; exit 1; }
new=/srv/app/infra.next cur=/srv/app/infra
rm -rf "$new" && mkdir -p "$new"
tar -xzf - -C "$new"
files=compose.yml
[ "$(cat /srv/app/role)" != staging ] || files+=:compose.staging.yml
# Kamal mode: api and worker are deployed by Kamal; this deploys the rest.
kamal=false; [ ! -e /srv/app/kamal ] || kamal=true
if $kamal; then
  files+=:compose.kamal.yml
  docker network inspect kamal >/dev/null 2>&1 || docker network create kamal
fi
echo "COMPOSE_FILE=$files" >> "$new/versions.env"
dc() { local d=$1; shift; (cd "$d" && docker compose --env-file versions.env "$@"); }

dc "$new" config -q
dc "$new" build
dc "$new" pull --ignore-buildable
# Alloy's config lives outside the repo dir, which is renamed on every deploy.
alloy_config() {
  [ ! -f "$1/monitoring/config.alloy" ] || install -D -m 644 "$1/monitoring/config.alloy" /srv/app/config/config.alloy
}
rollback() {
  echo "deploy failed" >&2
  [ ! -d "$cur" ] || alloy_config "$cur"
  if [ -d "$cur" ]; then echo "restarting the previous version" >&2; dc "$cur" up -d --wait; fi
}
trap rollback ERR
dc "$new" up -d --wait postgres qdrant
$kamal || dc "$new" run --rm -T migrate   # Kamal runs it in .kamal/hooks/pre-deploy
alloy_config "$new"
dc "$new" up -d --wait --remove-orphans
# Picks up a config change (naming it would start it on staging, so prod only).
[ "$(cat /srv/app/role)" != prod ] || dc "$new" up -d --no-deps --force-recreate alloy
trap - ERR
rm -rf "$cur.prev"
[ ! -d "$cur" ] || mv "$cur" "$cur.prev"
mv "$new" "$cur"
echo "deployed"
