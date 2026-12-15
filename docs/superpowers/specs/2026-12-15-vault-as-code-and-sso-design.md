# Vault configuration as code and single sign-on

Two projects finished on 2026-12-15: Vault's configuration moved into Terraform, and every admin
dashboard now signs in through Authentik.

## Vault configuration as code

Vault's secrets were already synced from Git-declared objects, but its own configuration (mounts,
policies, login roles) existed only inside Vault. It is now in `external/vault`, a Terraform stack
with its state in R2.

| Part | File |
| --- | --- |
| KV, Transit and the audit device | `mounts.tf` |
| Kubernetes login and one role per consumer | `kubernetes.tf`, `locals.tf` |
| One policy per role | `policies/*.hcl` |
| Authentik login and the admin group | `oidc.tf` |

Decisions:

- **Existing objects were imported, not recreated**: 51 imports and no deletions.
- **Secret values stay out of Terraform.** It manages the paths and who may read them. The OIDC client secret
  is read as an ephemeral value and written through a write-only argument, so it isn't in the state.
- **Tokens last one hour.** Most login roles used Vault's 32-day default. A token leaked from a synced
  namespace is now useful for an hour.
- **Unused access was removed**: the roles and policies of `geo-game` and `minio`. The values under
  `secret/geo-game/` are still there.

### Daily snapshot

The CronJob `vault-snapshot` takes a Raft snapshot at 03:00 UTC and uploads it to the R2 bucket
`homelab-vault`, where it is kept for 30 days. Its Vault role can only take a snapshot and read its own R2 key. The alert
`VaultSnapshotStale` fires after two days without a success. The weekly volume backup remains.

A snapshot is encrypted by Vault's seal, so restoring it needs the KMS Worker's `MASTER_KEYS`.

## Single sign-on

Access is one Authentik group, `homelab-admins`, bound to every application. Someone outside it is refused by
Authentik before reaching the dashboard.

| Dashboard | Sign-in | If Authentik is down |
| --- | --- | --- |
| Argo CD | OIDC, group mapped to `role:admin` | Local `admin` |
| Grafana | OIDC, group mapped to server admin | Local admin from Vault |
| pgAdmin | OIDC, account created at first login | Local account |
| Vault | OIDC, group mapped to the `admin` policy, 1 h tokens, 8 h at most | Root token |
| RustFS | OIDC, group `consoleAdmin` | Root login from Vault |
| Longhorn, Alertmanager | Authentik's proxy in front | `kubectl port-forward` |

Gitea and Zot already used Authentik and have no group restriction.

Decisions:

- **One address for Authentik**, its Tailscale one. It has a public certificate, and both pods and browsers
  resolve it. The token issuer has to match the address exactly, so every client uses the same one.
  Zot stays on `sso.gentoo.lan` so that image pulls don't depend on the Tailscale proxy.
- **Applications are declared in an Authentik blueprint** (`apps/authentik/blueprints/admin-dashboards.yaml`).
  Each client secret has one copy in Vault, synced to Authentik and to the dashboard.
- **Longhorn and Alertmanager had no login.** Anyone on the tailnet could open them. Their Tailscale addresses
  now lead to Authentik, and network policies let only Authentik reach them from outside.
- **Argo CD's own settings are in Git**, in full. They had been installed by hand. A partial ConfigMap
  could have dropped the settings that weren't listed.

## Tests

Two temporary users signed in to every dashboard over HTTP, one in the group and one outside it.

| Test | Result |
| --- | --- |
| User in the group | Signed in to all seven with admin rights |
| User outside the group | Refused by all seven |
| Vault token from that login | Policy `admin`, one hour, could list secrets |
| Secret sync after the one-hour tokens expired | Every synced secret ready |
| Manual snapshot run | Uploaded, archive intact |

Not tested: restoring Vault from one of these snapshots, every local login with Authentik stopped, and the
proxied dashboards' live updates in a browser.

## Problems found

- **Authentik's secret key contained a line break**, left by a wrapped `openssl` command. Nothing had shown it
  until the proxy tried to send the key in an HTTP header. Removing it signed everyone out once. User IDs
  did not change, so linked accounts still work.
- **Authentik doesn't retry a failed blueprint until the file changes.** The first run happened before the client
  secrets had reached the worker. Reapplying it fixed that. In a rebuild, check the blueprint's status.
- **RustFS restarted once** because its network rules weren't active yet when its container started. It
  recovered without help.
- pgAdmin copies the saved database password only for its local account. Someone signing in through
  Authentik sees the shared server and types the password of the `pgadmin` database user.
