# Operations

`ssh app` as in [Setup](setup.md#4-tunnel-then-close-the-public-ports). On the
server, compose commands run from `/srv/app/infra`:

```bash
cd /srv/app/infra
dc() { sudo docker compose --env-file versions.env "$@"; }
dc ps
dc logs --tail 100 api
```

The same commands work on staging: Deploy adds the staging override to
`versions.env` there.

## Deploy and rollback

- **Deploy:** commit a new `APP_IMAGE` in `versions.env`, run the Deploy workflow.
- **Rollback:** run Deploy on the previous commit.
- Migrations run before the new app starts, so they must also work with the
  previous version. A rollback does not undo a migration.
- A failed deploy restarts the previous version. Check the workflow log, then
  `dc ps` on the server.

## Kamal (optional)

Deploy restarts `api`, so requests fail for a few seconds. [Kamal](https://kamal-deploy.org)
avoids that: it starts the new `api` next to the old one and switches traffic once
`/health` passes. In Kamal mode Kamal runs `api` and `worker` (`config/deploy.yml`);
Compose and the Deploy workflow keep running everything else. Kamal deploys run
from your machine, as your own server user. CI deploys do not cover Kamal yet.

**Switch a server over** (staging first). Postgres and Qdrant restart once, when
they move to the `kamal` network:

```bash
ssh app 'sudo touch /srv/app/kamal'
# Run the Deploy workflow, then stop the Compose app so Kamal can take port 8000:
ssh app 'cd /srv/app/infra && sudo docker compose --env-file versions.env --profile kamal-off rm -sf api worker'
gem install kamal -v 2.12.0           # needs Ruby, Docker and cloudflared locally
kamal setup -d staging                # first time; later: kamal deploy -d staging
```

- **Deploy:** `kamal deploy -d production`. `.kamal/hooks/pre-deploy` runs the
  migration first, as Deploy does.
- **Rollback:** `kamal rollback -d production <version>`. `kamal app containers -d production` lists versions.
- **Infra changes** (Compose, backups, Alloy) still go through the Deploy workflow.
- **Back to Compose:** `kamal remove -d production`, delete `/srv/app/kamal`, run Deploy.

## Changing the server

Users, cron and the deploy script are applied by bootstrap, not by Deploy:

```bash
git archive --format=tar HEAD | ssh app 'rm -rf infra && mkdir infra && tar -x -C infra'
ssh app 'sudo ./infra/provision/bootstrap.sh prod'   # or staging
```

Compose, backup scripts and the Alloy config apply with a normal Deploy.

## People

- **Add:** commit `provision/users/<name>.pub`, run bootstrap, add their email to
  `team_emails` and `tofu apply`.
- **Temporary:** add a first line `# expires: YYYY-MM-DD` to the file.
- **Remove:** delete the file and their email, then run bootstrap and `tofu apply`.
- Every user is root-equivalent and can read all secrets. When someone leaves,
  rotate every secret in the table below, the tunnel token and the CI service token.

## Secrets

Files live in `/srv/app/secrets/` on each server (root, 0600). Keep a copy of each
in the password manager: a rebuilt server needs them.

| File | Holds | Read by |
|---|---|---|
| `app.env` | App settings, database URL | api, worker, migrate |
| `postgres.env` | Database password | postgres |
| `pgbackrest.env` | R2 backups token and encryption passphrase | postgres |
| `backup.env` | R2 vault token and passphrase, healthchecks URLs | backup scripts |
| `grafana.env` | Grafana Cloud endpoints and token, monitor password | alloy (production only) |

**Lose `PGBACKREST_REPO1_CIPHER_PASS` or `VAULT_PASS` and those backups cannot be read.**

Elsewhere:

| Secret | Where |
|---|---|
| Deploy key, Access service token, host key | GitHub environment secrets |
| Tunnel token | `/etc/cloudflared/token` on the server |
| Cloudflare and Grafana API tokens, state passphrase | Password manager, exported in your shell |

After editing an env file, recreate the service: `dc up -d --force-recreate api worker`.

## Upgrades

Change one pin per commit (`versions.env`, `images/postgres/Dockerfile`) and try it
on staging first. A Postgres major version needs a dump and restore; don't just
change the number. Docker is not upgraded automatically, because that restarts
every container.
