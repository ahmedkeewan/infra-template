# infra template

[![Lint](https://github.com/ahmedkeewan/infra-template/actions/workflows/lint.yml/badge.svg)](https://github.com/ahmedkeewan/infra-template/actions/workflows/lint.yml)

A starting point for running a small product on one server, without giving up the
things that matter when it breaks: no public ports, deploys that can be rolled
back, backups that are restore-tested, and alerts that reach you.

> **Status: draft, never run.** Static checks pass (ShellCheck, actionlint,
> Compose config, sample app build, Alloy syntax, `tofu validate`). No server
> setup, deploy, backup, restore or `tofu apply` has been run. Delete this note
> once a staging restore test passes.

```mermaid
flowchart LR
  user([Users]) --> cf[Cloudflare<br/>Tunnel + Access]
  ci([GitHub Actions]) -- deploy over SSH --> cf
  admin([Team]) -- SSH --> cf
  cf --> server
  subgraph server [Server: no public ports]
    api[api] --> pg[(Postgres)]
    api --> qd[(Qdrant)]
    worker[worker] --> pg
    worker --> qd
    alloy[Alloy]
  end
  pg -- WAL + base backups --> backups[(R2 backups<br/>14 days, point in time)]
  server -- nightly encrypted copy --> vault[(R2 vault<br/>locked 30 days)]
  vault -. weekly restore test .-> staging[Staging server]
  backups -. weekly restore test .-> staging
  alloy -- metrics + logs --> grafana[Grafana Cloud] --> discord([Discord])
```

## About

**For:** a small team running an API, background workers and a few data stores
that fit on one machine.

**Not for:** high availability, many servers or Kubernetes. One server is a single
point of failure, and this template accepts that in exchange for being small
enough to read in an afternoon.

**Principles**

- Nothing listens on the public internet; everything comes through Cloudflare.
- Cloudflare and Grafana are code, not dashboard clicks.
- A backup counts only after it has been restored.
- A hacked server must not be able to delete the last copy of the data.
- Add a tool only when its absence hurts.

**Built with:** Docker Compose (Kamal optional), Cloudflare (Tunnel, Access, R2), OpenTofu,
PostgreSQL with pgBackRest, Qdrant, Grafana Alloy and Cloud, GitHub Actions.

## Docs

| Page | When you need it |
|---|---|
| [Setup](docs/setup.md) | Starting a new project |
| [Operations](docs/operations.md) | Deploy, rollback, people, secrets |
| [Restore](docs/restore.md) | Data or the server is lost |
| [Alerts](docs/alerts.md) | Something fired |

## Layout

| Path | What |
|---|---|
| `compose.yml`, `compose.staging.yml`, `versions.env` | The stack and its pinned images |
| `provision/` | Server setup, users, the deploy script |
| `config/deploy*.yml`, `.kamal/`, `compose.kamal.yml` | Optional zero-downtime app deploys with Kamal |
| `backup/` | Nightly backup, weekly restore test |
| `monitoring/` | Grafana Alloy config; alerts and dashboard (OpenTofu) |
| `tofu/` | Cloudflare: tunnel, DNS, Access, R2 buckets and lock |
| `secrets.example/` | Blank templates for `/srv/app/secrets/` |
| `sample-app/` | A tiny API, worker and migration to try the stack with |

## License

[MIT](LICENSE)

Contributors follow the [code of conduct](CODE_OF_CONDUCT.md).

## Left out on purpose

Add each one when it hurts.

- A second server or managed Postgres: one machine is a single point of failure.
- A secrets manager (or SOPS): secrets are placed on the server by hand.
- An uptime check from outside, and error tracking in the app.
- Building the Postgres image in CI, and a CI gate on the app's tests.
