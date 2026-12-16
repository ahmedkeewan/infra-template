# Alerts

All post to Discord (Grafana) or notify through healthchecks.io. Commands run on
the server, with `dc` from [Operations](operations.md).

| Alert | Fires when | First thing to check |
|---|---|---|
| Server silent | No metrics for 5 min | Can you `ssh app`? If not: the provider's console. If yes: `dc logs alloy` |
| CPU above 85% | 10 min | `sudo docker stats --no-stream`: which container |
| Memory above 85% | 5 min | Same; `free -h` |
| Swap above 60% | 15 min | Memory is short: find the growing container |
| Disk above 80% | 10 min | `sudo du -xsh /srv/app/* /var/lib/docker`; old images and snapshots |
| Container memory above 90% of limit | 10 min | `dc logs` for that service; raise `mem_limit` or fix the leak |
| Core container not running | api, worker, postgres or qdrant missing 5 min | `dc ps`, then `dc logs --tail 100 <service>` |
| Alloy cannot see new containers | Repeated cadvisor errors | `dc up -d --force-recreate alloy` |
| API 5xx errors | 5 or more in 15 min | `dc logs --since 20m api`; was there a deploy? Roll back |
| Postgres connections above 80 | 5 min | `dc exec postgres psql -U app -c "select state, count(*) from pg_stat_activity group by 1"` |
| Postgres not answering | 3 min | `dc logs --tail 100 postgres`; is the disk full? |
| Qdrant not answering | 3 min | `dc logs --tail 100 qdrant` |
| healthchecks: nightly backup | Failed or did not run | `journalctl -t app-backup` |
| healthchecks: restore test | Failed or did not run | `journalctl -t app-restore` on staging. **Treat as "no backups" until fixed** |

Not covered: a broken tunnel or an API that stops answering while the server is
fine. Add an outside uptime check.

Thresholds live in `monitoring/main.tf`. Change them there and `tofu apply`, not
in the Grafana UI.
