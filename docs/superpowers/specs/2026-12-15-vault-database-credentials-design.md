# Database credentials from Vault

Done 2026-12-15. Before this, every application's Postgres password was a fixed value in Vault's KV store that
never changed. Now Vault creates or changes the passwords itself.

## Design

| Application | Postgres user | What Vault does |
| --- | --- | --- |
| Gitea, Authentik, Spyal, Programming Club | Fixed (`gitea`, `authentik`, `spyal`, `pclub`) | Changes the password every Monday at 02:00 UTC |
| Chess | A new temporary user each time | Replaces it after about 5 days and deletes the old one within 7 days of its creation |
| pgAdmin | Fixed (`pgadmin`), a superuser | Nothing, still a fixed password in KV |

The path of a credential:

1. Vault's `database` engine changes the password, or creates the user, in Postgres.
2. The Vault Secrets Operator reads it through a `VaultDynamicSecret` and writes the Kubernetes Secret.
3. The operator restarts the application, which connects with the new credential.

Where things are: `external/vault/database.tf` (connection, roles, schedule), `external/vault/postgres-vault-role.sql`
(Vault's own Postgres account), `apps/secrets/vault-sync/database-credentials.yaml` (sync to Kubernetes).

Decisions:

- **Vault's Postgres account is not a superuser.** It can create roles and manage the five application roles, and
  nothing else. This is why `pgadmin` is left out: only a superuser can change a superuser's password.
- **Only Vault knows that account's password.** It was rotated right after setup and is in no file or Terraform state.
- **Two methods on purpose.** A scheduled rotation suits any application, but new connections can fail for the
  seconds between the change and the restart. Temporary users avoid that gap, because the old and new users
  overlap, and one leaked credential can be revoked alone. They need more care with table ownership.
- **Chess's temporary users act as the role `chess`** (`SET role`), so tables they create belong to `chess` and
  outlive them. `chess` itself can no longer log in.
- **CloudNativePG no longer sets these passwords.** With a `passwordSecret` it would overwrite Vault's.
- **The operator keeps its Vault logins across restarts**, encrypted with the Transit key `vso-client-cache`. A
  temporary user is deleted when the login that requested it ends.
- **Chess's Vault login is periodic**, so it can be renewed without end. A normal one stops after 32 days.
- **Chess's users live for 7 days without renewal** (since 2026-12-17, 24 hours before). See *Problems found*.

## Tests

Schedules and lifetimes were shortened for the tests and then restored through Terraform.

| Test | Result |
| --- | --- |
| All five applications after the switch | Running, connected as the expected users, no database errors in their logs |
| Temporary user creates a table | Owned by `chess` |
| Scheduled rotation on Spyal (every 10 minutes) | New password synced and the application restarted within about 30 s, unattended |
| Temporary user with a 2-minute lifetime | Renewed, then replaced before its limit. The old user was deleted afterwards |
| Operator restarted | Chess kept the same user |
| Chess's live credential revoked | User gone at once. Recovered at the next renewal, 75 s later with the short lifetime |
| The operator's Vault login for chess ended | User gone at once. No recovery within 2 minutes, fixed with a forced sync |
| A rotation made to fail | Old password still valid, Vault retried by itself, `VaultDatabaseRotationFailed` fired |

Not tested: a restore of Postgres or Vault to an older point with these credentials, and the first real Monday
rotation (2026-12-21).

## Problems found

- **The operator refuses to take over a Secret owned by another object.** The old `VaultStaticSecret` had to be
  deleted first. Until then every retry for chess created another unused database user.
- **The operator only looks again when it expects a rotation.** It doesn't notice a manual rotation, a changed
  schedule or a revoked credential until then. Force a sync after any of these.
- **The operator can lose track of chess's user** (found 2026-12-17). After its Vault login was revoked in a test, it
  requested two users within 0.1 s, wrote the second to the Secret and renewed only the first. The second expired after
  24 hours, and chess had no database from 2026-12-16 17:26 to 12-17 08:17 while everything looked healthy. Now
  `default_ttl` equals `max_ttl`, so the second user outlives the next replacement, and `PostgresLoginFailures` reports
  any user rejected for 10 minutes. Details: `docs/2026-12-17-chess-db-login-and-vault-snapshots.md`.

## Not covered

- `pgadmin`'s password, the shared Redis password, OIDC client secrets and the R2 keys don't rotate.
- Postgres still accepts connections from inside the cluster with a password only, not a client certificate.
