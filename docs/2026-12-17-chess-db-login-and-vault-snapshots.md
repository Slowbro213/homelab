# Chess lost its database, and Vault snapshots failed

Found and fixed on 2026-12-17. These were two separate problems. Times are UTC.

| Problem | Impact | Fix |
| --- | --- | --- |
| Chess logged in to Postgres with a deleted user | No database for chess from 2026-12-16 17:26 to 12-17 08:17 | Forced sync and a 7-day lease (`d0ac27a`) |
| The `vault-snapshot` CronJob failed on 12-16 and 12-17 | No Vault backup in R2 with the database engine until 12-17 08:23 | The Vault login is retried (`19d1a21`) |
| Nothing reported the first problem | It was found by chance, 15 hours later | Alert `PostgresLoginFailures` (`dc34042`) |

Background: [database credentials design](superpowers/specs/2026-12-15-vault-database-credentials-design.md) and
"Database credentials" in `CLAUDE.md`.

## 1. Chess

### Cause

The Secret `chess/chess-db` held one temporary user, and the Vault Secrets Operator (VSO) renewed another.

| Time | Event |
| --- | --- |
| 12-15 17:23:55 | VSO's Vault token for chess was revoked as a test |
| 12-15 17:26:38 | A sync was forced. VSO's request got a 403, `invalid token` |
| 12-15 17:26:40.79 | VSO logged in again |
| 12-15 17:26:40.93 | First user created. VSO recorded this lease in the resource's status and renewed it from then on |
| 12-15 17:26:41.03 | Second user created. VSO wrote this one to the Secret and restarted chess |
| 12-16 17:26:41 | The second user expired after 24 hours, and the logins started to fail |

The two requests are in Vault's audit log. Dropping the old client queues another sync in VSO, right behind the one that
is running. **Inferred:** the second sync worked with an outdated copy of the resource, so Kubernetes refused its status
update. VSO 1.4.0 reports that only as an event and doesn't retry (`updateStatus` in `vaultdynamicsecret_controller.go`).
The event had expired by the time of the investigation.

It can happen again whenever VSO has to log in again. The 14 earlier credential requests of that day show no such pair.

Everything looked healthy because the lease VSO tracked was fine, chess's `/healthz` endpoint doesn't query the
database, and no alert covered the failure.

### Fix

- `default_ttl` of the Vault role `chess` is now 7 days, equal to `max_ttl`. VSO replaces the user after about 5 days, so
  a user it lost track of is still valid then. A static role would also have worked, but it brings back the short gap at
  each rotation.
- The forced sync made one credential request. The user in the Secret exists in Postgres and is valid until 12-24.

## 2. Vault snapshots

### Cause

A new pod can be refused by a network policy that allows it, until the policy rules on the node include its IP. In four
runs of four on `cachyos`, the first connection to Vault failed and all later ones worked, from about one second after
the start. The job made its first connection at once and then gave up, and every retry was a new pod with a new IP.

The manual run of 12-15 worked because it landed on `tux`. Test this job on `cachyos`.

### Fix

The init container retries the Vault login up to 30 times, 2 seconds apart. The network policies are unchanged.

The only earlier snapshot, `vault-20261215-163413.snap`, is from before the database engine was set up (12-15 16:58). So is
the last Velero backup before this fix. **To get the database credentials back, use `vault-20261217-082321.snap` or a later
one.**

## Checks

| Check | Result |
| --- | --- |
| Chess after the sync | Both pods connected as the new user, no login errors |
| Logins of Gitea, Authentik, Spyal and Programming Club with the passwords in their Secrets | All work |
| Snapshot job on `cachyos` | Refused once, logged in on the second attempt, uploaded 558 KB |
| Alert, run against the stored logs | Would have reported chess's outage after about 10 minutes, quiet for the short failures of 12-15 |
| Alert, with a made-up user `alert-test` failing to log in | Fired after 10 minutes and arrived in Discord |

Still to check:

- 2026-12-18 after 03:00: the first scheduled snapshot since the fix.
- 2026-12-22: chess's first replacement under the new lease. Compare the user in the Secret with Postgres.

The user in the Secret:

```sh
kubectl -n chess get secret chess-db -o jsonpath='{.data.DATABASE_URL}' | base64 -d \
  | sed -E 's#^postgres://([^:]*):.*#\1#'
```

It must be in this list:

```sh
primary=$(kubectl -n databases get cluster postgres-ha -o jsonpath='{.status.currentPrimary}')
kubectl -n databases exec "$primary" -c postgres -- \
  psql -Atc "select rolname, rolvaliduntil from pg_roles where rolname like 'v-%'"
```
