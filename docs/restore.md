# Restore

> These commands have not been run yet. Rehearse them on staging before you need them.

## Which one

| What happened | Use |
|---|---|
| Bad migration or deleted rows, server fine | [A. Point in time](#a-postgres-to-a-point-in-time) |
| Server dead, R2 backups fine | [B. New server](#b-rebuild-the-server), then A without `--target` |
| Server or keys compromised, backups bucket wiped or untrusted | [B](#b-rebuild-the-server), then [C. From the vault](#c-from-the-locked-vault) |

Run everything on the server, in one shell:

```bash
cd /srv/app/infra
dc() { sudo docker compose --env-file versions.env "$@"; }
sudo mv /etc/cron.d/app /root/app.cron   # no nightly backup in the middle of a restore
```

When you finish: `sudo mv /root/app.cron /etc/cron.d/app`, then run
`sudo bash backup/nightly.sh`.

## A. Postgres to a point in time

```bash
dc stop api worker postgres
sudo find /srv/app/data/postgres -mindepth 1 -delete   # DESTROYS the current database
dc run --rm --no-deps -u postgres postgres pgbackrest \
  --type=time "--target=2026-01-01 12:00:00+00" --target-action=promote restore
dc up -d --wait
```

For the latest state, leave out `--type`, `--target` and `--target-action`.
The window is 14 days.

**Check:** the missing data is back and the api healthcheck is green.

## B. Rebuild the server

1. **Turn the old server off.** Two servers archiving into one repository corrupt it.
2. If it was compromised, rotate every secret first (see [Operations](operations.md#secrets)).
   Keep the two backup passphrases: you need them to read the old backups.
3. Follow [Setup](setup.md) steps 3 to 6 on the new server, with the secrets from
   the password manager, and the new host key in `SSH_KNOWN_HOSTS`.
4. Restore the data with A or C, then Qdrant (below).

## C. From the locked vault

Each night writes `pg/<time>.enc` and `qdrant/<time>.enc`, kept 35 days and
impossible to change for 30.

```bash
sudo bash     # root shell; the helpers read /srv/app/secrets/backup.env
cd /srv/app/infra
. backup/lib.sh
vault "?list-type=2&prefix=pg%2F" | grep -o '<Key>[^<]*'       # pick a time before the damage
vault "?list-type=2&prefix=qdrant%2F" | grep -o '<Key>[^<]*'
vault /pg/TIME.enc | crypt -d > /root/pg.dump
vault /qdrant/TIME.enc | crypt -d > /root/qdrant.snapshot
exit
```

Postgres:

```bash
dc stop api worker
sudo sh -c 'docker exec -i app-postgres-1 pg_restore -U app -d app --clean --if-exists --exit-on-error < /root/pg.dump'
dc up -d --wait
```

The dump holds no roles: create `alloy_monitor` again
([Setup step 7](setup.md#7-monitoring)).

A rebuilt database cannot archive into the old pgBackRest repository. Set
`PGBACKREST_REPO1_PATH` in `compose.yml` to a new path (for example
`/pgbackrest-2`) and deploy before the next backup.

## Qdrant

With `/root/qdrant.snapshot` from section C. (A server that only died needs this
too: Qdrant is only in the vault.)

```bash
dc stop qdrant
sudo find /srv/app/data/qdrant -mindepth 1 -delete   # DESTROYS the current collections
dc run -d --no-deps --name qd-restore -v /root/qdrant.snapshot:/in.snapshot:ro qdrant \
  ./qdrant --storage-snapshot /in.snapshot
sudo docker logs -f qd-restore      # wait until it is listening, then Ctrl-C
sudo docker stop qd-restore && sudo docker rm qd-restore
dc up -d --wait
```

**Check:** `curl -s http://127.0.0.1:6333/collections` lists your collections.

Then delete `/root/pg.dump` and `/root/qdrant.snapshot`: they are unencrypted.
