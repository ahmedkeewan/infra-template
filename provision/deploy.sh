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
if [ "$(cat /srv/app/role)" = staging ]; then
  echo "COMPOSE_FILE=compose.yml:compose.staging.yml" >> "$new/versions.env"
fi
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
dc "$new" run --rm -T migrate
alloy_config "$new"
dc "$new" up -d --wait --remove-orphans
# Picks up a config change (naming it would start it on staging, so prod only).
[ "$(cat /srv/app/role)" != prod ] || dc "$new" up -d --no-deps --force-recreate alloy
trap - ERR
rm -rf "$cur.prev"
[ ! -d "$cur" ] || mv "$cur" "$cur.prev"
mv "$new" "$cur"
echo "deployed"
