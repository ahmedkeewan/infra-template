# Setup

From an empty server to a deployed, monitored, restore-tested project. Do the
steps in order; don't continue past a failed **Check**.

## Before you start

- An Ubuntu server with root SSH, and a second one (or VM) for staging
- A domain on Cloudflare, with Zero Trust and R2 enabled
- OpenTofu 1.8+ on your machine
- Accounts: GitHub (a plan with environment secrets on private repositories),
  Grafana Cloud, healthchecks.io, and a Discord webhook for alerts
- A password manager. Every secret below gets a copy there.

## 1. Your repository

Create a repository from this template. To try the stack first, keep the sample
app and only add the SSH keys (last bullet). For your own app:

- `compose.yml`: replace the lines marked `EDIT` (start commands, healthcheck) and
  delete the `build: ./sample-app` line.
  The healthcheck needs `curl` in your image.
- `versions.env`: set `APP_IMAGE`.
- `backup/restore-test.sh` and `monitoring/main.tf`: fix the `EDIT` lines so they
  match your data and your access log.
- Add `provision/users/<you>.pub` (your SSH public key) and
  `provision/deploy.pub` (a new key pair, used only by CI).

Commit.

**Check:** `grep -rn EDIT compose.yml backup monitoring` shows nothing you haven't handled.

## 2. Cloudflare

Create an API token with edit rights for Cloudflare Tunnel, Access apps and
policies, Access service tokens, R2, and DNS on your zone.

```bash
cd tofu
cp terraform.tfvars.example terraform.tfvars   # fill it in
export CLOUDFLARE_API_TOKEN=...
export TF_VAR_state_passphrase=...             # 16+ characters, keep it
tofu init
tofu apply
```

Then in the Cloudflare dashboard create R2 API tokens (Object permissions, one
bucket each):

| Token | Bucket | Rights | Used on |
|---|---|---|---|
| backups | `<name>-backups` | read and write | production |
| vault | `<name>-vault` | read and write | production |
| backups-read | `<name>-backups` | read only | staging |
| vault-read | `<name>-vault` | read only | staging |

**Check:** `tofu output` shows `ssh_host` and `api_host`, and the tunnel is listed
in the dashboard (inactive until step 4).

## 3. Server

```bash
git archive --format=tar HEAD | ssh root@SERVER_IP 'mkdir -p /root/infra && tar -x -C /root/infra'
ssh root@SERVER_IP '/root/infra/provision/bootstrap.sh prod'
```

Root login is off from here on. Use your own user.

**Check:** `ssh you@SERVER_IP` works. If it doesn't, fix it from your provider's
console: root login over SSH is already off.

## 4. Tunnel, then close the public ports

```bash
cd tofu
tofu output -raw tunnel_token | ssh you@SERVER_IP 'sudo install -D -m 600 /dev/stdin /etc/cloudflared/token'
cd ..
git archive --format=tar HEAD | ssh you@SERVER_IP 'mkdir -p infra && tar -x -C infra'
ssh you@SERVER_IP 'sudo ./infra/provision/bootstrap.sh prod'
```

Add to `~/.ssh/config` (needs `cloudflared` on your machine):

```
Host app
  HostName <ssh_host>
  User <you>
  ProxyCommand cloudflared access ssh --hostname %h
```

**Check:** `ssh app` works. Only then close the ports:

```bash
ssh app 'sudo touch /srv/app/tunnel-only && sudo ./infra/provision/bootstrap.sh prod'
```

**Check:** `ssh you@SERVER_IP` now fails and `ssh app` still works.

## 5. Secrets

On the server, create `/srv/app/secrets/` files from `secrets.example/`
(owner root, mode 0600). What goes where: [Operations](operations.md#secrets).
Fill **all five** before the first deploy (staging needs no `grafana.env`). Create one healthchecks.io check for
the nightly backup and one for the restore test.

If the app image is private: `sudo docker login` on the server with a read-only
token.

## 6. First deploy

In GitHub create the environments `production` and `staging`, and add the secrets
listed in `.github/workflows/deploy.yml`. `SSH_KNOWN_HOSTS` is one line: the
`ssh_host` name, a space, then the server's `/etc/ssh/ssh_host_ed25519_key.pub`.

Run the **Deploy** workflow.

**Check:** `curl -i https://<api_host>/health` answers. With the sample app,
`curl -X POST https://<api_host>/items -d '{"name":"first"}'` creates an item and
`curl https://<api_host>/items` soon shows it as `indexed`. The sample has no
authentication, so set `api_public = false` or replace it before real use. Also
`ssh app 'sudo docker ps'` shows api, worker, postgres, qdrant and alloy up.

## 7. Monitoring

Create the read-only Postgres role Alloy uses (the password is
`PG_MONITOR_PASSWORD` from `grafana.env`):

```bash
ssh -t app "sudo docker exec -it app-postgres-1 psql -U app -c \"create role alloy_monitor login password 'PASSWORD' in role pg_monitor\""
```

Then apply the alerts and dashboard:

```bash
cd monitoring
export GRAFANA_URL=https://<stack>.grafana.net
export GRAFANA_AUTH=...                  # service account token that can edit alerting and dashboards
export TF_VAR_state_passphrase=...
export TF_VAR_server_name=...            # same as SERVER_NAME in grafana.env
export TF_VAR_discord_webhook=...
tofu init
tofu apply
```

**Check:** `ssh app 'sudo docker stop app-qdrant-1'`, wait for the Discord alert
(about 5 minutes), then `sudo docker start app-qdrant-1`.

## 8. First backup

```bash
ssh app 'sudo bash /srv/app/infra/backup/nightly.sh'
```

**Check:** it exits cleanly, the healthchecks.io check turns green, and both R2
buckets have objects.

## 9. Staging and the restore test

Repeat steps 2 to 6 for staging with `tofu workspace new staging`, its own tfvars
file (`-var-file`, another `name`, `api_public = false`) and
`bootstrap.sh staging`, and an `app-staging` SSH alias. Staging's `pgbackrest.env` and `backup.env` point at the
**production** buckets with the read-only tokens and the same passphrases.

```bash
ssh app-staging 'sudo bash /srv/app/infra/backup/restore-test.sh'
```

**Check:** it ends with `RESTORE TEST: PASS`. Until it does, you don't have
backups. Then delete the draft note in the README.
