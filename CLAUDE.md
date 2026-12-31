# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A GitOps repository for a 2-node k3s ("gentoo") homelab cluster, reconciled entirely by
Argo CD. There is no build, lint, or test tooling — the only "correctness check" is whether a
YAML manifest is valid and whether Argo CD can render/sync it. There is no application source
code here; app source lives in separate Gitea repos (e.g. `git.thanaspapa.com/thanas-papa/*`)
and this repo only holds their Kubernetes deployment manifests and the Argo CD `Application`
that points at them.

## Repository layout

- [Homelab roadmap](docs/roadmap.md) tracks future cluster projects, their status, and the next decision or step.
- `clusters/gentoo/root-app.yaml` — the single Argo CD "app of apps" root `Application`. It
  points at `clusters/gentoo/apps` with `directory.recurse: true`, so **every** `Application`
  and `AppProject` manifest anywhere under that directory is auto-discovered and synced —
  there is no separate registration step.
- `clusters/gentoo/apps/projects.yaml` — defines the Argo CD `AppProject`s (`gentoo-root`,
  `infra`, `apps`, `frontends`, `keyhole`, `dedup`, `dedup-stores`, `security`) that every `Application` below must reference via
  `spec.project`. Each project whitelists which Helm repos (`sourceRepos`), namespaces
  (`destinations`), and resource kinds it may create. When adding a new source repo or a new
  destination namespace, update the relevant `AppProject` here first or the sync will be
  rejected.
- `clusters/gentoo/apps/infra/*.yaml` — one `Application` manifest per infra component
  (cert-manager, gitea, postgres, rustfs, vault, tailscale-operator, kyverno, falco, ...).
  These typically pull a Helm chart directly from its upstream repo and set `spec.project: infra`.
- `clusters/gentoo/apps/tailscale/*.yaml`, `clusters/gentoo/apps/secrets/*.yaml`,
  `clusters/gentoo/apps/security-baseline.yaml`, `clusters/gentoo/apps/programmingclub.yaml`,
  `clusters/gentoo/apps/cntdwn.yaml`, `clusters/gentoo/apps/whoami.yaml` — one `Application`
  per remaining workload/concern.
- `apps/<name>/` — the actual Kubernetes manifests / Helm values referenced by the
  `Application` manifests above (via `path:` for plain manifests, or `valueFiles` /
  `valuesObject` for Helm charts). A `kustomization.yaml` in these directories is what Argo CD
  actually applies when the source is manifests-only (not every `apps/<x>` dir has one — e.g.
  `apps/redis/manifests` is consumed directly, without kustomize).
- `external/` — Terraform for what lives outside the cluster: the `thanaspapa.com` Cloudflare
  zone, tunnel routes, Access and WAF rules (`external/cloudflare`), and the Tailscale policy and
  DNS preferences (`external/tailscale`). Outside Argo CD's watched path; see
  [External services](#external-services-external) below.
- `apps/vault/` — the exception under `apps/`: Terraform for the configuration inside the cluster's Vault (policies,
  login roles, mounts, database roles), applied by hand. No `Application` points at it; see
  [Vault configuration](#vault-configuration-appsvault) below. The Vault server itself is deployed from
  `clusters/gentoo/apps/infra/vault/`.

## The Argo CD `Application` pattern used throughout

Two shapes recur constantly — recognize them before editing an `Application`:

1. **Helm chart + values-from-this-repo, single source list `sources:`** (see
   `clusters/gentoo/apps/infra/rustfs.yaml`, `infra/gitea.yaml`): the chart comes from an
   upstream Helm repo, and its values come either inline (`helm.valuesObject`) or from
   `valueFiles: [$values/apps/<name>/...]` referencing a second source in the same `sources:`
   list with `ref: values` pointing back at this repo.
2. **Plain manifests via `source.path`** (see `whoami.yaml`, `programmingclub.yaml`,
   `cntdwn.yaml`): `repoURL` + `path` pointing at a kustomize directory, either in this repo
   (`apps/<name>`) or in the app's own repo (`deploy/k8s`).

All `Application`s use `syncPolicy.automated: { enabled: true, prune: true, selfHeal: true }` —
Argo CD applies changes automatically on every push to `main`. There is no manual "deploy"
step; committing and pushing to `main` **is** the deploy. Treat every commit to this repo as
something that will be applied to the live cluster automatically.

`argocd.argoproj.io/sync-wave` annotations control ordering between `Application`s (e.g. the
CNPG operator has `sync-wave: "-5"` so it installs before anything that needs a `Cluster` CRD).
Preserve/set these deliberately when introducing ordering dependencies.

## Security & policy layer (`apps/security-baseline`)

- `namespaces.yaml` defines every namespace with Pod Security Standard labels
  (`pod-security.kubernetes.io/enforce: restricted` almost everywhere) and an opt-in
  `trust.gentoo.lan/internal-ca: "true"` label for namespaces that need the internal CA bundle
  injected (see `apps/cert-manager/internal-ca-bundle.yaml`, which uses trust-manager). New
  namespaces should get security-baseline labels, not be created ad hoc inside an app's own
  manifests.
- `kyverno-policies.yaml` holds cluster-wide `ClusterPolicy` admission rules (e.g. images may
  not use the `:latest` tag; `LoadBalancer` Services are denied unless labeled
  `homelab.slowking.dev/allow-public-load-balancer=true` or using the Tailscale
  `loadBalancerClass`). New workloads must satisfy these or add an explicit exception.
- `network-policies/<namespace>.yaml` — every namespace gets an explicit default-deny
  (`podSelector: {}`, both `Ingress`/`Egress`) plus narrow allow rules (DNS egress, specific
  ingress controllers, cross-namespace app traffic). When adding a new workload or a new
  cross-service dependency, add/extend the matching `network-policies/<namespace>.yaml` and
  wire it into `security-baseline/kustomization.yaml` — nothing gets network access by default.
  A new pod can be refused for about its first second, until the rules include its IP. A Job whose first
  action is a connection has to retry it, as `apps/vault-snapshot/cronjob.yaml` does; `backoffLimit` doesn't
  help, because every retry is a new pod with a new IP.

## Secrets (Vault, never plaintext)

Real secret material is never committed. Secrets are pulled from Vault into the cluster via the
Vault Secrets Operator CRDs (`VaultConnection`, `VaultAuth`, `VaultStaticSecret`), see
`apps/secrets/vault-sync/` and per-app examples like
`apps/cert-manager/cloudflare-token-vaultstaticsecret.example.yaml`. Files suffixed
`.example.yaml` are templates showing the expected shape — copy and fill in the real
`path`/`mount`, then let the operator sync the K8s `Secret` into `spec.destination.name`, don't
hand-write Secret manifests with real values in this repo.

Every `VaultStaticSecret` sets `destination.transformation.excludeRaw: true`, and most of them
carry `rolloutRestartTargets` naming the workloads that consume them (the ones without are
listed in commit `f2cd06d`). VSO rollout-restarts those targets when the synced data changes
**and whenever the VSS spec itself changes**: pushing the targets on 2026-12-12 restarted all 21
workloads at once. So editing any field of a VSS that has targets restarts its consumers.
Batch such edits, and check the targets roll cleanly; gitea needed `strategy: Recreate`
(LevelDB queue lock on its RWO volume) before it could roll at all.

### Database credentials

Vault manages the Postgres passwords of the applications (since 2026-12-15). Design and tests:
`docs/superpowers/specs/2026-12-15-vault-database-credentials-design.md`.

- `gitea`, `authentik`, `spyal` and `pclub` get a new password every Monday at 02:00 UTC, and their applications
  restart. Chess gets temporary users (`v-kubernet-chess-*`), replaced within 7 days. `pgadmin` is a superuser and
  still has a fixed password in KV.
- Files: `apps/vault/database.tf`, `apps/vault/postgres-vault-role.sql` (run by hand as `postgres`),
  `apps/secrets/vault-sync/database-credentials.yaml`.
- Never add a `passwordSecret` for these roles in `apps/postgres/cluster.yaml`: CNPG would overwrite Vault's password.
- VSO doesn't notice a manual `rotate-role`, a revoked lease or a changed schedule until its next planned sync, which
  can be days away, and the application loses its database meanwhile. Force it:
  `kubectl -n <ns> annotate vaultdynamicsecret <ns>-db vso.secrets.hashicorp.com/force-sync=$(date +%s) --overwrite`.
- Revoking VSO's Vault token for chess also deletes chess's database user. Force a sync after that too.
- When VSO has to log in to Vault again, it can request two chess users, write the second to the Secret and renew only
  the first, while the resource looks healthy. This is why the role's `default_ttl` equals its `max_ttl` (7 days): the
  second user outlives VSO's next replacement. Don't shorten it. With 24 h, chess lost its database on 2026-12-16.
  To check, compare the user in the Secret `chess/chess-db` with the `v-*` roles in Postgres.
- After restoring Postgres or Vault to an older point, the passwords differ; see the restore runbook.
- For a new application: extend the grants in the SQL file and run it, add the role to `database_static_roles` and
  a `database/static-creds/<name>` rule to its policy, apply, then add its `VaultDynamicSecret`.

## TLS / internal CA

`apps/cert-manager/internal-issuers.yaml` sets up a self-signed root
(`gentoo-selfsigned` → `gentoo-internal-ca` cert → `gentoo-internal-ca` ClusterIssuer) used for
internal service-to-service TLS (e.g. Postgres `serverTLSSecret`, gitea's DB connection
`SSL_MODE: verify-full`). Public-facing TLS instead uses the Cloudflare DNS-01 ACME issuers in
`apps/cert-manager/cloudflare-dns01-issuers.example.yaml`. Namespaces that need to trust the
internal CA get it injected via trust-manager, gated by the
`trust.gentoo.lan/internal-ca: "true"` namespace label.

The internal CA is pinned in **two** places that must stay in sync: the cert-manager Secret
`cert-manager/gentoo-internal-ca`, and a static copy committed at
`nixos/assets/gentoo-internal-ca.crt`, deployed to `/etc/rancher/k3s/certs/gentoo-internal-ca.crt`
and used as the `ca_file` for `registry.gentoo.lan` in each node's `registries.yaml`. Nothing
reconciles those against each other. If cert-manager ever regenerates the CA with a **new key**
(e.g. its Secret was deleted), every image pull in the cluster fails with
`x509: ... ECDSA verification failure ... "gentoo-internal-ca"` — same subject, different key.
Fix by restoring the original Secret (delete the `Certificate` first, apply the Secret, then let
Argo recreate the `Certificate` so cert-manager *adopts* it instead of reissuing, and delete the
leaf Secrets of the 8 Certificates using the `gentoo-internal-ca` ClusterIssuer so they re-chain),
or by updating the asset and rebuilding both nodes. The CA Certificate pins
`privateKey.rotationPolicy: Never` with a 10-year `duration` (cert-manager ≥1.18 defaults to
`Always`, which silently rotated the key on the 90-day renewal of 2026-09-20). After re-chaining
leaves, Vault needs `kill -HUP $(pidof vault)` in `vault-0` (PID 1 is a shell that ignores HUP —
don't restart, it reseals), and clients that load the CA once at startup (VSO, gitea-runner,
authentik, image-updater, spyal, chess) need a restart.

## Networking / exposure

- Internal-only admin UIs are exposed via Tailscale Ingress under `apps/tailscale/<app>/`
  (one `kustomization.yaml` + `ingress.yaml` per app, each with its own
  `clusters/gentoo/apps/tailscale/<app>.yaml` Application).
- Public-facing services go through Cloudflare Tunnel (`apps/cloudflared/`, plus
  `apps/cloudflared-friend/` tunneling a separate domain for a friend). Both tunnels are
  remotely managed (`TUNNEL_TOKEN`, no local ingress config). The `gentoo` tunnel's hostname
  routes and their proxied CNAMEs on `thanaspapa.com` are managed by Terraform:
  `external/cloudflare/tunnel.tf` and `dns.tf` both iterate over `local.tunnel_hostnames` in
  `locals.tf`, so publishing a new app = add its label there, `terraform plan`, `terraform apply`
  (plus its Ingress in the cluster). The chess Access app and policy are in `access.tf`; they
  guard only `/signin` and `/api/owner/*`, the rest of chess is public and its server checks the
  Access token itself. To close it again, point the Access app back at the whole hostname. The
  friend's tunnel is still routed in that account's Zero Trust dashboard.
- Neither the Kubernetes manifests nor the in-cluster Traefik enforce HTTP→HTTPS redirects — no
  Middleware CRD, no HelmChartConfig override of k3s's bundled Traefik. That guarantee instead
  comes from Cloudflare's zone-level **"Always Use HTTPS"** setting, which is on for both
  tunneled domains. For `thanaspapa.com` (`apps/cloudflared/`) it is managed by Terraform in
  `external/cloudflare/zone-settings.tf`, next to `ssl` (full), `min_tls_version` (1.2),
  `tls_1_3` and `automatic_https_rewrites`; a dashboard change shows up as drift in the next
  `terraform plan`. For `epokaprogramming.com` (`apps/cloudflared-friend/`, a friend's account)
  it is still an out-of-band dashboard setting — if it's ever found off, that's a live gap, not
  a git diff.
- HSTS is also enabled on both domains: max-age 6 months, includeSubDomains on, preload on
  (`security_header` in `external/cloudflare/zone-settings.tf` for `thanaspapa.com`; the friend's
  dashboard for `epokaprogramming.com`). Note the Cloudflare "Preload" toggle only
  sets the `preload` directive on the response header — it does not by itself get the domain
  into browsers' baked-in HSTS preload list; that requires a separate submission at
  hstspreload.org. Once a domain *is* in that list, removal is slow and propagates only as
  browsers ship new releases, so don't treat preload submission (if/when done) as reversible.
- Kyverno denies plain `LoadBalancer` Services outside of Tailscale's `loadBalancerClass`
  (see security-baseline above) — don't add a bare `type: LoadBalancer` Service expecting it
  to sync.

## Alerting

Falco → falcosidekick → Alertmanager → Discord, wired in `apps/monitoring/config/`
(`alertmanagerconfig-discord.yaml`, webhook from Vault; `prometheus-rule-alertmanager-test.yaml`
is a synthetic always-firing alert kept at `severity: warning` so it stays off Discord). Only
`severity=critical` routes to Discord; everything else hits the `null` receiver. The gotcha:
falco events arrive with **falco's** label names, not Prometheus' — the rule name is `rule`, not
`alertname`, and the namespace is `k8s_ns_name`, not `namespace`. Any template or `groupBy`
touching those must handle both, or falco alerts render with a blank title/namespace and collapse
into a single unnamed group. Falco rule exceptions go in `customRules` in `apps/falco/values.yaml`
(chart mounts them at `/etc/falco/rules.d`); validate one with
`kubectl -n falco exec <falco-pod> -c falco -- falco --validate /etc/falco/falco_rules.yaml --validate <file>`
before committing.

The main Prometheus is single-replica with its only Longhorn replica on tux, so it dies with
tux. A second, minimal `Prometheus` CR, `watchdog` (`apps/monitoring/config/prometheus-watchdog.yaml`),
has required anti-affinity against the main one, so it always runs on the other node. It
scrapes only node-exporter, loads only `PrometheusRule`s labelled `prometheus-watchdog: "true"`
(today just `node-down`), and keeps 2h in an `emptyDir`. When both Prometheuses are up and a
node-exporter alone fails, `NodeDown` arrives twice in Discord (different `prometheus` external
label); that is expected. Don't add rules to the watchdog casually — its point is to stay tiny.
Alertmanager (2 replicas, hard anti-affinity) runs on `emptyDir`, not Longhorn: with
single-replica volumes both of its PVCs had landed on tux, and the remount when tux returned
recreated the surviving pod, wiping its notification log, so RESOLVED was never sent. Its
nflog and silences re-sync from the peer via gossip. Silences are lost only if both replicas
restart together. Don't give it a Longhorn `storage` block again.

Vault and VSO are scraped through their charts' ServiceMonitors (Vault's `/v1/sys/metrics` with
unauthenticated metrics on the listener, VSO's kube-rbac-proxy on 8443).
`apps/monitoring/config/prometheus-rule-vault.yaml` raises five critical alerts: no active Vault
for 5m, any audit write failure, a failed database password rotation, VSO unscrapeable for 10m, VSO reconcile errors for 30m. Keep
Vault's `prometheus_retention_time` well above the scrape interval (it is 24h): Vault drops any
metric not updated within it, and at 30s the audit failure counters were never scraped. Don't
alert on a VaultStaticSecret's `SecretSynced` condition: it stays `False` after an outage even
once syncing has recovered. Use `Healthy`/`Ready`.

Postgres is scraped through `apps/postgres/podmonitor.yaml`, because the PodMonitor CNPG creates lacks the
`release: monitoring` label. `prometheus-rule-postgres.yaml` raises five critical alerts: WAL waiting to
be archived for 30 minutes, no base backup for 3 days, missing Postgres metrics, an instance not ready for 30 minutes,
and a replication slot more than 1 GiB behind.

A broken standby fills the disks of the healthy instances, because its replication slot keeps their WAL (about 4.5 GB a
day). On 2026-12-31 `postgres-ha-9`, diverged since the 12-27 power-up, had left them under 3% free. The fix is to check
that the primary and another standby are healthy, then delete the broken one's PVC and pod. `max_slot_wal_keep_size`
(10 GB) now limits what a slot can hold.

Loki's ruler evaluates alerts on logs, from `apps/logging/config/loki-ruler-rules.yaml`: `WifiFirmwareCrash` and
`PostgresLoginFailures` (a user's password rejected for 10 minutes, longer than a rotation takes).

The Kubernetes API audit log is `{job="kube-audit"}` in Loki, for 7 days. cachyos writes it to `/var/log/kubernetes/audit.log`
(`nixos/modules/k3s-audit.nix`, deployed by hand) and Alloy ships it. Run `nix build .#checks.x86_64-linux.k3s-audit` in `nixos/`
before changing the policy: k3s doesn't start with an invalid one. The command line of every `kubectl exec` ends up in it, so
never put a secret in one. A new program that reads secrets, changes RBAC or edits network policies has to be added to the matching rule
in `kube-audit.yaml` (`loki-ruler-rules.yaml`). Most of its alerts are on trial at `severity: warning` until 2027-01-04. Design:
`docs/superpowers/specs/2026-12-31-kube-audit-log-design.md`.

`log-window` in the same folder is an nginx in front of Loki that only knows the six questions in `log-window.conf`, and only
keyhole's `lookout` can reach it. Strangers read some of the answers on homelab.thanaspapa.com, so see "Why strangers may
use it" in keyhole's README before adding a question. Keep to plain words in there: a `.*` made Loki take ten seconds.

## CI/CD for application repos

This repo has no CI workflows of its own. Application source repos (frontends, tools) run their
own Gitea Actions builds using the self-hosted `gitea-runner` deployed from
`apps/gitea-runners/` (buildah-based image builds — runner label `gitea-buildah`, see
`apps/gitea-runners/runner-image/README.md` for how the tools image is built — pushed to the
internal Zot registry at `registry.gentoo.lan`), then Argo CD Image Updater (`argocd-image-updater` in
`clusters/gentoo/apps/infra/`) bumps the running digest and writes back to the app's own repo —
see the `argocd-image-updater.argoproj.io/*` annotations on `clusters/gentoo/apps/cntdwn.yaml`
for the pattern. There used to be a `templates/frontend-app/` scaffold for bootstrapping new
frontend repos with this pattern; it was removed (commit `45560d8`) — if asked to add a new
frontend app, look at `cntdwn.yaml` and `programmingclub.yaml` as the closest live references
instead.

`thanaspapa.com` and `homelab.thanaspapa.com` don't run here, so that they're online when the homelab isn't. Each is a
Worker with nothing but files, which Cloudflare builds from the GitHub repos `cv-website` and `homelab-web` on every push.
Their DNS records come with the Workers, so they're not in `external/cloudflare`; only the redirect from `www` and the
rule `website_plain_pages` are. What they ask for while somebody reads them is here: `ghosts`, for the lobby of the
first one, and `keyhole`, which is split over three apps:

- `keyhole` is the programs, from `deploy/k8s` in keyhole's Gitea repo: `keyhole` answers visitors and has no token,
  `lookout` looks at the cluster, and `glove` does what visitors wish.
- `glovebox` is what they may break, from `deploy/glovebox` in the same repo: three pods called `lamp`. Expect them to be
  deleted, released and scaled at any time. Argo CD ignores the annotation `glovebox/version` and reverts the rest.
- `keyhole-rights` is `apps/keyhole` here: the accounts and rights of `lookout` and `glove`, and the
  `ValidatingAdmissionPolicy` that keeps `glove` from changing more than the version and the number of lamps. The quotas
  and network rules around them are in `apps/security-baseline`. Strangers hold the other end of this, so read
  "Why strangers may use it" in keyhole's README before widening any of it.
- Prometheus ignores the pods in `glovebox` (`scrapeClasses` in `clusters/gentoo/apps/infra/monitoring.yaml`), because
  one stranger could otherwise fill its memory with new ones.

`glovebox-gate` never has a pod. Visitors send dry runs there, and its quota of 0 stops anything else. To keep visitors
from breaking anything, set `glove` to 0 replicas in keyhole's repo; the page says so and goes on without it.

Dedup is split over two apps. `dedup` is its five programs, from `deploy/k8s` in its own Gitea repo.
Its workflows write `.argocd-source-dedup.yaml` there; the Rust pipeline has one of its own.
`dedup-stores` is `apps/dedup` here: the databases, the photo store, the Ingress and the daily limits,
which a push to the Dedup repo must not be able to loosen.

## The live cluster ("gentoo")

Two nodes, both running **NixOS 26.05** (systemd), k3s `v1.35.6+k3s1` (verified 2026-10-21).
Reach them directly by SSH as `slowking` with key `-i ~/.ssh/id_ed25519` (no jump host, no
login password). The old
`cachyos-x8664` / bare `tux` / `cachyos` SSH aliases are **defunct — use the IPs**:

- **`ssh slowking@192.168.1.31`** — control-plane node, hostname `cachyos` (8 cores / 13Gi RAM,
  WiFi-only laptop). `k3s.service` via `systemctl`. `kubectl`/`helm`/`kustomize` all work here
  out of the box as `slowking` with **no sudo** — `/etc/rancher/k3s/k3s.yaml` is world-readable
  and picked up automatically (no `KUBECONFIG` needed). **Do all cluster-wide `kubectl` work
  from this node.** It's also on the tailnet alongside every Tailscale-Ingress app (argocd,
  gitea, grafana, vault, rustfs, longhorn, authentik, alertmanager).
- **`ssh slowking@192.168.1.25`** — sole worker/agent node, hostname `tux` but its **k3s
  node-name is `registry.gentoo.lan`** (matches the cluster name; also where the internal Zot
  registry ingress resolves — `registry.gentoo.lan` → 192.168.1.25). CPU-limited i5-6200U box.
  Agent `k3s.service` via `systemctl`. `kubectl` is **not usable** here (no readable kubeconfig)
  — inspect only node-local state (Longhorn replicas, containerd, host processes). The
  `gitea-runner` is nodeSelector-pinned here (needs its Localhost seccomp profile).
- **`sudo` needs a password for `slowking`** on both nodes — don't run sudo over non-interactive
  SSH; it hangs. Everything for cluster inspection works unprivileged. (The separate `deploy`
  user has NOPASSWD sudo, used only for node rebuilds — see the nixos flake below.)
- Both nodes run **Longhorn** with local storage under `/var/lib/longhorn` (`replicas/`,
  `engine-binaries/`, `longhorn-disk.cfg`) — where PVC replica data actually lives on disk.
- Don't assume server/agent k3s versions are pinned identical; check `kubectl get nodes -o wide`.

### The nixos/ flake (node OS — deployed manually, NOT by Argo CD)

`nixos/` (repo root) is a NixOS flake defining **both nodes' OS** — the one part of this repo
**outside Argo CD's watched path**, so committing/pushing `nixos/` deploys **nothing**. The
"commit to main = deploy" rule does NOT apply here. Nodes are updated only by a deliberate
manual rebuild from a machine holding the sops age key (`~/.config/sops/age/keys.txt`):

```
cd nixos
NIX_SSHOPTS="-i ~/.ssh/gentoo_deploy_ed25519 -o StrictHostKeyChecking=no" \
  nixos-rebuild switch --flake .#cachyos --target-host deploy@192.168.1.31 --use-remote-sudo
# ...and .#tux --target-host deploy@192.168.1.25 for the worker
```

- The `deploy` user has **NOPASSWD sudo**, so `--use-remote-sudo` runs non-interactively. Build
  first with `nix build .#nixosConfigurations.<host>.config.system.build.toplevel --no-link` to
  catch eval/build errors before deploying.
- Layout: `modules/*` shared, `hosts/<host>/*` per-node hardware/role, `mkNode` in `flake.nix`.
- **Node secrets use sops-nix** (age), NOT Vault — `secrets/cluster.yaml` (+ per-host files),
  recipients in `.sops.yaml` (`ws`/`cachyos`/`tux`). The runtime decrypt key IS each machine's
  SSH host key at `/etc/ssh/ssh_host_ed25519_key` — **never manage that path via sops** (circular
  dep → nothing decrypts). Add a secret with
  `sops set secrets/cluster.yaml '["k"]["v"]' '"…"'`; inject it into a rendered config file via
  `sops.templates.<name>` (never plaintext in git or the Nix store).
- **Secrets are encrypted at rest** — `--secrets-encryption` in `modules/k3s-server.nix`. Enabling
  it is safe; *rotating the key is not*. On 2026-08-03 a `k3s secrets-encrypt` rotation
  re-encrypted all 114 secrets under the key it was about to delete, making every secret in the
  cluster unreadable (`no matching key was found for the provided AES transformer`). k3s's staged
  flow needs `systemctl restart k3s` **between** `prepare`/`rotate`/`reencrypt`; `rotate-keys` in
  one shot did not restart in time. Do not run these commands here. Recovery is only possible
  while the API server still has its watch cache warm (LIST works when GET fails —
  `kubectl get secrets -A -o json` is then the only copy), because the datastore is kine/**SQLite**
  (`/var/lib/rancher/k3s/server/db/state.db`, not etcd). The fallback is the weekly copy in R2, up
  to a week old (see [Backups](#backups-cloudflare-r2)).
- Node-local quirks the flake pins (don't rediscover): `networking.enableIPv6=false` (WiFi has
  no IPv6 → image pulls resolve AAAA and fail); `--node-label node.longhorn.io/create-default-disk=true`
  on both nodes (else Longhorn has 0 capacity, no PVC schedules); `iscsiadm` symlinked into host
  PATH for Longhorn nsenter; tux `logind.lidSwitch="ignore"`. Postgres is pinned to a PG16 image
  (`apps/postgres/cluster.yaml`) to match restored data.

### Internal registry auth (registry.gentoo.lan / Zot)

App images are pulled from the in-cluster **Zot** registry at `registry.gentoo.lan` (mirror
configured in each node's `/etc/rancher/k3s/registries.yaml`). **Zot requires auth for reads**
(its `accessControl` has no anonymous policy), so `registries.yaml` MUST carry the
`registry-admin` credential or every pull 401s → cluster-wide `ImagePullBackOff`. That file is
rendered from `sops.templates."registries.yaml"` in `nixos/modules/k3s-common.nix` (secret
`registry/password`, = the `zot-auth` Secret's `registry-admin` password). **k3s reads
registries.yaml only at startup** — after changing it, k3s/k3s-agent must restart (a
`nixos-rebuild switch` does this automatically when the unit closure changes). Zot's storage
backend is the in-cluster RustFS (bucket `zot`), so image pulls need RustFS, and RustFS needs Vault.

### Working on the live cluster: keep it lightweight

Cluster inspection is almost always a handful of read-only `kubectl`/SSH commands (`get`,
`describe`, `logs`, `top`) — run these directly with the Bash/SSH tools yourself rather than
spawning a subagent for them. Spawning an agent costs a fresh context (re-establishing what
the cluster is, re-reading this file) before it even runs the one command you wanted, which is
more tokens than just running it. Reserve subagents for cluster work where the *output* itself
would flood the main conversation — e.g. paging through many pods' logs, or a broad
multi-resource audit across namespaces — and even then keep the delegated task narrow (one
specific question, a capped set of commands) so the agent comes back with a short answer
instead of a wall of raw output.

### Recovery notes verified 2026-10-21

- This workstation's default SSH config can fail with `Bad owner or permissions` from a Nix
  store SSH include. For node operations, bypass that config explicitly:
  `ssh -F /dev/null -i ~/.ssh/id_ed25519 slowking@192.168.1.31`. Use the IPs above; run all
  cluster-wide `kubectl` commands on the control-plane node.
- `.env` follows `.env.example`: `VAULT_ROOT_TOKEN`, five Shamir shares, and `VAULT_KMS_*`
  (the KMS Worker's SigV4 credentials and its `MASTER_KEYS`). Keep `.env` mode `0600`; never
  print a value or pass one as a shell/CLI argument. Send tokens and shares to the Vault API as
  JSON or headers on stdin through a port-forward on the control-plane node (start a background
  `kubectl port-forward ... </dev/null` in that SSH session, or it consumes the piped stdin). A
  nested `ssh -t` + `kubectl exec -it` can echo input even when `stty -echo` is attempted.
- **Vault auto-unseals** (since 2026-12-10) through `seal "awskms"` pointed at a Cloudflare
  Worker implementing the KMS subset Vault uses: repo `github.com/Slowbro213/vault-kms-worker`
  (local `~/Github/vault-kms-worker`), endpoint `https://kms.thanaspapa.com` (a Workers custom
  domain; `workers.dev` is disabled so the zone's WAF can't be bypassed). Two zone rules on
  `thanaspapa.com` guard it, both managed by Terraform in `external/cloudflare/rulesets.tf`:
  the WAF custom rule "vault-kms: block anything that is not a SigV4
  KMS call with Vault's access key ID" (requires `POST /`, a `TrentService.DescribeKey|Encrypt|Decrypt`
  target, and an `Authorization` header starting `AWS4-HMAC-SHA256 Credential=<VAULT_KMS_ACCESS_KEY_ID>/`)
  and a rate limit of 20 requests / 10 s per IP. **Rotating the access key ID means updating
  `TF_VAR_vault_kms_access_key_id` in `external/secrets.yaml` and applying `external/cloudflare`
  first**, or Vault's requests are blocked at the edge. The HMAC itself is still verified
  only by the Worker. Its credentials are the Secret `vault/vault-kms-credentials`, rendered by sops-nix on cachyos
  (`nixos/secrets/vault-kms.yaml`, `nixos/modules/k3s-server.nix`) into k3s's auto-deploy
  manifests; they can't come from VSO, which needs Vault unsealed first. Vault server egress is
  limited to Cloudflare's published IPv4 ranges on 443 (`network-policies/vault.yaml`). If the
  Worker is unreachable (internet down, or Cloudflare moving it to a new IP range), Vault
  exits with `error fetching AWS KMS wrapping key information` and CrashLoops until it can reach
  it; no manual step is needed once it can. Vault also calls Encrypt+Decrypt every 10 minutes as a
  seal health check, so the Worker's logs show a steady pair from the home IP.
- The five Shamir shares are now **recovery keys**: they authorize `generate-root`, but they
  **cannot unseal**. Only the Worker's `MASTER_KEYS` can. Copies: the Worker secret, `.env`,
  and `vault-kms-break-glass.env.age` (age-encrypted to the `ws` key only) in Google Drive and in
  `~/vault-snapshots/`. Nothing on the cluster holds it. Lose all of them, or lose `.env` together
  with the `ws` age key, and Vault's data is unrecoverable, even from a raft snapshot. Break-glass when Cloudflare is unavailable: run the Worker anywhere the
  pods can reach with the `.env` values (`npx wrangler dev --ip 0.0.0.0 --infer-origin-from-routes=false`; without the flag every signature fails), then point the seal
  `endpoint` at it. Kill switch: deleting the Worker or rotating its credentials stops every
  future unseal. A raft snapshot taken under the old Shamir seal just before the migration is at
  `~/vault-snapshots/pre-awskms-20261210-231224.snap` on the workstation.
- Vault is a **single Raft voter**, `vault-0`, pinned to cachyos (`server.nodeSelector`) since
  2026-12-12. Two voters on two nodes had a failure tolerance of zero; one voter on the
  control-plane node survives tux. `data-vault-0` uses the `longhorn-replicated` StorageClass
  (2 replicas, one per node; defined in `infra/longhorn.yaml`). That is the second copy of
  Vault's data now that Raft has none. A StatefulSet's `volumeClaimTemplates` are immutable, so
  changing Vault's storage means deleting the StatefulSet and letting Argo recreate it; an
  existing PVC never changes class. Moving `data-vault-0` onto the class (2026-12-12) took two
  CSI clones with Vault scaled to 0. A Longhorn clone stops at `copy-completed-awaiting-healthy`
  with one replica until the volume is attached once. The chart PDB is disabled, because with one replica it
  would be `maxUnavailable: 0` and block drains. Restarting `vault-0` is a ~20 s outage while it
  auto-unseals. Check it with `kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json`
  (the skip is needed because the listener certificate has no IP SAN). Expect `type: awskms`,
  `recovery_seal: true`, `sealed: false`. Don't scale back to two replicas: an even voter count
  brings back zero tolerance. The old `vault-1` volumes and the pre-clone `data-vault-0`
  volume were deleted on 2026-12-12; raft snapshots from before each step are in
  `~/vault-snapshots/` on the workstation (`pre-single-voter-20261212-132859.snap`,
  `pre-replicated-sc-20261212-135806.snap`).
- Vault has one audit device (runtime state, not in Git): `stdout/`, which reaches Loki through
  Alloy and is kept for Loki's 7 days. There is no audit volume (`auditStorage.enabled: false`).
  With a single device, Vault refuses requests if it fails, so the audit-failure alert matters.
  To re-add a file device, enable `auditStorage` first, or Vault can't open the path on unseal.
- After the 2026-10-21 tux recovery, both k3s nodes, all Argo CD Applications, all controllers,
  both Vault replicas, and active Longhorn volumes recovered. A focused health pass had no
  failures. The full pass also reported fresh container restarts and Warning events from the
  worker's return; controllers reconciled and became ready, while event records may remain
  until they age out. The old `postgres-ha-8` volume left from
  then was deleted on 2026-12-31, after its WAL showed no data changes beyond the live timeline.
- A detached Longhorn volume is not necessarily unused: `pgadmin-data` and `programmingclub-uploads` are detached
  whenever their apps sleep. Only a volume whose PV is `Released` has lost its claim. Rebuilding a Postgres instance
  leaves one behind, because `longhorn-rwo` retains volumes.

### Node configuration rollout verified 2026-10-21

- Build the pinned `nixos/` flake for both hosts before switching; preserve `flake.lock`.
  Remote rebuilds work with
  `NIX_SSHOPTS="-F /dev/null -i $HOME/.ssh/gentoo_deploy_ed25519 -o BatchMode=yes"`.
  Use the `deploy` account and remote sudo; no `.env` password or interactive TTY is needed.
  Run `dry-activate`, then `switch`, one host at a time (tux before cachyos), and verify
  `/run/current-system` and `/nix/var/nix/profiles/system` resolve to the built output.
- The rollout installed tux generation 14 and cachyos generation 17. Each now has a unique
  configured iSCSI initiator (`iqn.2020-01.io.homelab:<hostname>`). Existing storage sessions
  stayed connected; k3s, iscsid, and WiFi did not restart. Do not force iSCSI logouts merely
  to replace the identity on existing sessions.
- For `scripts/cluster-health-check.sh`, override its defunct host aliases with
  `CONTROL_NODE=192.168.1.31 WORKER_NODES=192.168.1.25`, and use an SSH wrapper adding
  `-F /dev/null`. The focused checks `nodes,api,resources,os,argocd,controllers,certs`
  passed 154 checks. Compare restart counters and Warning-event counts against a deployment
  baseline: the full report still flags the earlier shutdown's historical events/restarts.
  Six samples over five minutes after this rollout found no new restarts, Warning events,
  readiness failures, or attached-volume degradation; both Vault replicas stayed unsealed.
- Prometheus had pre-existing `KubeCPUOvercommit` and `KubeMemoryOvercommit` warnings;
  actual node use was below health-check thresholds. No secrets, credentials, or encryption keys were rotated.

## Backups (Cloudflare R2)

Weekly, Sundays UTC, into three private R2 buckets. Nothing is encrypted beyond R2's own encryption
at rest (owner's choice), so read access to the buckets is access to every secret in the cluster.

| What | How | Bucket | Kept |
| --- | --- | --- | --- |
| k3s datastore + server token | `k3s-backup.timer` on cachyos, 04:00 (`nixos/modules/k3s-backup.nix`) | `homelab-k3s` | 90 days |
| All Kubernetes objects, Secrets included | Velero schedule `velero-weekly`, 04:30 (`apps/velero/values.yaml`) | `homelab-velero` | 29 days |
| Vault | CronJob `vault-snapshot`, Raft snapshot **daily** 03:00 (`apps/vault-snapshot`) | `homelab-vault` | 30 days |
| Volumes | Velero → CSI `type: bak` snapshot → Longhorn backup | `homelab-longhorn` | With the Velero backup |

- Postgres volumes are skipped (`velero-volume-policy`). Postgres archives its WAL continuously to the R2
  bucket `homelab-postgres` (store `postgres-ha-r2`, since 2026-12-15), with a base backup every two days
  and 30 days kept by Barman, so it loses about 5 minutes, not a week. Keep `gzip`, the only compression
  tested with R2.
- After pointing Postgres at a new archive, `CHECKPOINT` every instance before the first base backup, or that
  backup can't be restored (see the runbook). The old archive in MinIO was deleted on 2026-12-15, so
  point-in-time recovery reaches back to that day at most until 2027-01-14.
- In `kubectl`, always write `backups.velero.io` or `backups.longhorn.io`; plain `backup` resolves to
  Longhorn's kind. The Velero CLI is `kubectl -n velero exec deploy/velero -c velero -- /velero ...`.
- Delete a backup with `velero backup delete`, which also removes its Longhorn data. Never add an R2
  lifecycle expiry to `homelab-longhorn` or `homelab-velero` (Longhorn backups share blocks), or to
  `homelab-postgres` (Barman deletes what it no longer needs).
- A Velero backup that fails while uploading its metadata leaves its Longhorn backups behind. Remove
  them by deleting the matching `backups.longhorn.io` and `backupvolumes.longhorn.io` objects.
- Keep the Velero AWS plugin at 1.14.3 or later. 1.14.2 sends an empty tagging header that R2 rejects.
- The scheduled Vault snapshots of 2026-12-16 and 12-17 failed. The oldest one that contains the database engine is
  `vault-20261217-082321.snap`; `vault-20261215-163413.snap` is from before it.
- The R2 credentials come from sops-nix (`nixos/modules/k3s-manifest-secrets.nix`), not Vault, because
  Vault can't start until its own volume is restored.
- `apps/monitoring/config/prometheus-rule-backup.yaml` raises critical alerts for a failed backup, no
  success in 8 days, and an unreachable bucket. The datastore timer reports through a node-exporter
  textfile in `/var/lib/node-exporter-textfile`.
- A full restore was tested on 2026-12-15 in an isolated VM (`nixos/restore-test/`): Vault, MinIO,
  Postgres, Gitea's repositories and Zot came back intact. Steps and gotchas:
  `docs/runbooks/restore-from-r2.md`. Design and log: `docs/superpowers/specs/2026-12-14-r2-backups-design.md`.
- MinIO was replaced by RustFS on 2026-12-15. Backups from before that day still contain it, and its images
  can't be pulled from anywhere. Keep the copies in the R2 bucket `homelab-images` and in `~/homelab-images/`
  until the last of those backups has expired (2027-01-12).
- Zot panics at startup when Authentik's OIDC discovery fails, so in a rebuild Authentik comes first.

## Object storage (RustFS)

`clusters/gentoo/apps/infra/rustfs.yaml` runs one RustFS instance pinned to cachyos, on a 20 Gi
`longhorn-replicated` volume. It serves the buckets `zot` and `loki`. The design, the trial and the move are
in `docs/superpowers/specs/2026-12-15-minio-to-rustfs-design.md`.

- Both buckets use SSE-S3 with keys in Vault's Transit engine (`transit/keys/rustfs`). RustFS logs in to Vault
  with its ServiceAccount. **Deleting that key, or losing Vault's data, makes every object unreadable.**
- While Vault is down, reads and writes fail and image pulls with them. RustFS recovers by itself. If it starts
  while Vault is down it crash-loops until Vault is back.
- The Argo CD hook Job in `apps/rustfs/setup` creates buckets, users, policies and encryption on every sync.
  It is safe to run again. A new bucket goes there.
- RustFS looks up Authentik **only at startup**. If Authentik was unreachable then, the console's Authentik button
  answers `provider not discovered` until RustFS restarts. The root login in Vault (`secret/rustfs/root`) always
  works. Storage itself doesn't need Authentik.
- The console login comes from an Authentik blueprint in `apps/authentik/blueprints/`. Members of the group
  `consoleAdmin` are administrators.
- `vault-sync-secrets` has `prune: false`: removing a `VaultStaticSecret` from Git leaves it live, and it has to
  be deleted by hand.

## Single sign-on (Authentik)

Design, tests and problems: `docs/superpowers/specs/2026-12-15-vault-as-code-and-sso-design.md`.

- Argo CD, Grafana, pgAdmin, Vault, Longhorn and Alertmanager require the Authentik group `homelab-admins`,
  declared in `apps/authentik/blueprints/admin-dashboards.yaml`. Client secrets are at `secret/<app>/oidc`.
- Clients use Authentik's Tailscale address, and the issuer must match it exactly. Zot alone uses `sso.gentoo.lan`.
- Longhorn and Alertmanager have no login of their own: their Tailscale Ingresses are in the `authentik`
  namespace and go through Authentik's embedded proxy. Don't expose them directly again.
- If Authentik is down: local admin in Argo CD, Grafana and pgAdmin, the root token for Vault, the root login for
  RustFS, `kubectl port-forward` for Longhorn and Alertmanager.
- Authentik doesn't retry a failed blueprint until its file changes. After adding one that reads new environment
  variables, check its status and reapply it.
- Argo CD itself was installed by hand, but `argocd-cm` and `argocd-rbac-cm` are managed in `apps/argocd/config`.

## External services (`external/`)

Two Terraform root modules manage what lives outside the cluster. They are applied by hand from
the workstation; unlike `clusters/`, committing them deploys nothing.

- `external/cloudflare` — the `thanaspapa.com` zone settings, DNS records, the `gentoo` tunnel's
  ingress routes, the chess Access app and policy, the two `vault-kms` rulesets, the website's `www`
  redirect and page settings, and the three R2 backup buckets. Not the
  tunnel object or its token (Vault), not the `kms` record or the Worker (wrangler, in
  `vault-kms-worker`), and nothing for `curepharm.org` (unrelated site in the same account).
- `external/tailscale` — the tailnet policy (`policy.hujson`) and DNS preferences. Not devices
  (the operator owns its own) and not OAuth clients (their secrets would land in state).

State is in the R2 bucket `homelab-tfstate`, one key per stack (the `apps/vault` stack included). Credentials and the two values
that must not be public in this repo (the Vault KMS access key ID and the chess Access emails)
are in `external/secrets.yaml` (sops + age, `ws` key only), and reach Terraform as environment
variables:

```
cd external/cloudflare      # or external/tailscale
sops exec-env ../secrets.yaml 'terraform plan -out=tfplan'
sops exec-env ../secrets.yaml 'terraform apply tfplan'
```

- Never change a Terraform-managed resource in the Cloudflare or Tailscale dashboard; the next
  apply would silently revert it.
- Run `terraform plan` before starting any change. An unexpected diff means someone edited a
  dashboard, and it gets resolved first.
- Always plan to a file and apply that file. Read every plan for replace/destroy before applying.
- Never print `terraform show -json` or `terraform state pull` unfiltered: JSON output contains
  the sensitive values in plaintext. Never `sops -d` the secrets file to stdout; set one key with
  `printf '%s' "$v" | jq -R . | sops set --value-stdin ../secrets.yaml '["KEY"]'`.
- Design, decisions, and the full project log:
  `docs/superpowers/specs/2026-12-11-external-terraform-design.md`.

## Vault configuration (`apps/vault/`)

A third Terraform root module manages Vault's mounts, policies, Kubernetes login roles (1 h tokens), database roles,
audit device and Authentik login. Not secret values. Vault runs in the cluster, but this is applied by hand from the
workstation: committing it deploys nothing. It is kept out of Argo CD because applying it needs near-root access to Vault
and every plan should be read first.

- Use its wrapper, which reads the root token from `.env` and the state credentials from `external/secrets.yaml`:
  `cd apps/vault`, `./tf plan -out=tfplan`, then `./tf apply tfplan`.
- A new `VaultStaticSecret` path needs its policy in `policies/*.hcl` applied first.
- The rules above about plans, state output and secrets apply here too.

## Git commit conventions

- Do not add a `Co-Authored-By` trailer (or any other co-sign/attribution line) to commit
  messages in this repo.

## Making changes safely

- Validate before committing. This workstation has `kubectl` and `helm` but **no** `kustomize`
  and **no** PyYAML (`python3 -c "import yaml"` raises `ModuleNotFoundError`), and the local
  kubectl context points at a dead minikube (`192.168.49.2`) — it cannot reach this cluster.
  So: render Helm-based `Application`s locally with
  `helm template <name> <chart> --repo <url> --version <ver> -f apps/<name>/values.yaml`
  (this catches bad values and shows exactly what Argo will apply), and run anything needing
  the real API — including `kubectl apply --dry-run=server -f -` to validate a CRD like
  `AlertmanagerConfig` — over SSH on 192.168.1.31.
- New `Application`s must reference an existing `AppProject` in `projects.yaml`, and that
  project's `sourceRepos`/`destinations`/`*ResourceWhitelist` must already permit what the
  new `Application` needs, or the sync will fail/be blocked.
- New workloads need: a namespace entry in `security-baseline/namespaces.yaml`, a
  default-deny + allow `NetworkPolicy` set in `security-baseline/network-policies/`, and to
  not violate the Kyverno policies in `security-baseline/kyverno-policies.yaml`.
- Container resource requests should be small and explicit (~10-100m CPU, ~16-256Mi memory
  request) with a memory-only limit — no CPU limit — matching the pattern in `whoami`,
  `cloudflared`, and gitea's read-only proxy. New small-app namespaces (frontend apps living
  in their own repos, created via `CreateNamespace=true`) should also get a backstop
  `LimitRange` in `apps/security-baseline/resource-limits/<namespace>.yaml`, wired into
  `security-baseline/kustomization.yaml`, since this repo doesn't control what those app
  repos' manifests request.
- Removing an `Application`: none carry `resources-finalizer.argocd.argoproj.io`, so deleting its
  file orphans everything it deployed. Add the finalizer in one commit and wait for it to appear
  on the live object, then delete the file in a later commit. Keep its `AppProject` permissions
  (destination namespace, whitelisted kinds) until the Application is gone: AppProjects sync at
  wave -100, before the root prunes the Application, and Argo's cascade skips anything the project
  no longer permits. On 2026-12-04 that left Velero's whole namespace and CRDs behind, and only
  its ClusterRoleBinding was deleted.
- Since `selfHeal: true` is on everywhere, don't rely on manually patching live cluster state —
  any drift from what's in git gets reverted automatically. Encode the desired state in the
  manifest itself (comments in `apps/postgres/cluster.yaml` and
  `apps/gitea-runners/runner.yaml` call out specific fields that had to be pinned explicitly to
  stop Argo CD from fighting an operator's defaults).
