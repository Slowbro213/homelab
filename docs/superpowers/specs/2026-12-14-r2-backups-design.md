# Weekly cluster backups to Cloudflare R2

Date: 2026-12-14 · Status: weekly backups live since 2026-12-14, full restore tested 2026-12-15

This file is the design and the running record of the project. Each phase appends to the
[Project log](#project-log).

## Problem

The cluster has had no backups since 2026-12-04, when Velero and Longhorn's backup target were
removed with their dead endpoint (`97c5ff1`). Most volumes have one Longhorn replica, so losing
one SSD loses data for good.

## Goal

- One restore point a week in R2, covering Kubernetes resources, persistent volumes and the k3s
  datastore, with four weeks kept.
- A failed or missing backup raises a critical alert in Discord.
- A restore into an isolated machine has been done, and the steps are written down.

Out of scope:

- Native Vault Raft snapshots. They need a Vault policy and role, which belong to the Vault
  configuration-as-code project. Until then Vault is covered by its volume backup.
- Sending Barman backups directly to R2 (reported restore failures, see the
  [feasibility notes](../../r2-disaster-recovery-feasibility.md)).
- The detached `postgres-ha-8` volume.
- Client-side encryption.

## Decisions

| Decision | Choice | Reason |
| --- | --- | --- |
| Encryption | None beyond R2's own encryption at rest | Owner's choice, 2026-12-14: the owner is the only user of the R2 account. See [Risks](#risks). |
| Orchestrator | Velero with Longhorn CSI `type: bak` snapshots | Ties resources and volumes into one restore point. This path passed a backup and restore drill on 2026-12-10. Longhorn recurring jobs alone would leave PV and PVC mapping to be rebuilt by hand. |
| Kubernetes Secrets | Included in the Velero backup | No separate export is needed once encryption is dropped. |
| Postgres volumes | Skipped | Postgres is restored from its Barman archive, which is inside the MinIO volume. |
| R2 credentials | sops-nix to a k3s manifest, not Vault | Vault cannot start until its own volume is restored. |
| Schedule | Weekly | From the roadmap. Postgres can lose up to a week of data in a full disaster. |

## Size and cost

Measured 2026-12-14 against a local S3 server: 10.55 GB for the 11 attached volumes, of which
MinIO 6.14, Prometheus 3.96, Postgres 0.35 and the rest 0.10. Resources and the k3s datastore add
about 0.02 GB (2026-12-10 figure). Skipping the Postgres volumes gives about 10.2 GB for the first
backup.

Prometheus and Loki keep seven days, so most of their data is new each week. The estimate for four
restore points is 25 to 30 GB, or $0.30 to $0.40 a month at $0.0185 per GB-month above the 10 GB
allowance. The second weekly backup replaces this estimate with a measurement.

## Components

### 1. R2 buckets: `external/cloudflare/r2.tf`

Three private buckets, with no public domain:

| Bucket | Written by | Expiry |
| --- | --- | --- |
| `homelab-velero` | Velero | Velero TTL |
| `homelab-longhorn` | Longhorn | Longhorn, when Velero deletes a backup |
| `homelab-k3s` | cachyos timer | R2 lifecycle rule, 90 days |

The Velero and Longhorn buckets get no expiry rule: Longhorn backups share blocks, and an age-based
rule would delete blocks that newer backups still use. All three abort incomplete multipart uploads
after 7 days.

The owner creates one R2 token in the dashboard with object read and write on these three buckets
only. It stays out of Terraform because its secret would land in state. The R2 key already in
`external/secrets.yaml` is not reused: it only reaches `homelab-tfstate`, and widening it would put a
key to the Terraform state inside the cluster. The Terraform API token was given R2 edit on
2026-12-14 so it can create the buckets; that permission covers every bucket in the account.

### 2. Credentials: `nixos/`

- `nixos/secrets/r2-backup.yaml` holds the access key ID and secret.
- `nixos/modules/k3s-manifest-secrets.nix` renders them into two k3s manifests, following
  `vault-kms-credentials`: `longhorn-system/longhorn-backup-credential` and
  `velero/velero-r2-credentials`.
- **Existing bug fixed here:** k3s compares the modification time of the manifest symlink, which
  does not change when sops-nix renders new content. A changed secret is therefore ignored until k3s
  restarts. Each template gets a `restartUnits` entry for a oneshot unit that runs `touch -h` on its
  link. This covers `vault-kms-credentials` too.

### 3. Longhorn: `clusters/gentoo/apps/infra/longhorn.yaml`

- `defaultBackupStore` points at `s3://homelab-longhorn@auto/` with the credential above.
- `autoCleanupSnapshotAfterOnDemandBackupCompleted: true`, so local snapshots do not hold a week of
  overwritten blocks. Longhorn then has no local snapshot to compare with, so it reads the whole
  volume each week, but it uploads only blocks missing from the bucket.
- `apps/snapshot-controller` gets back the `longhorn-backup` `VolumeSnapshotClass`.

### 4. Velero: `apps/velero/`, `clusters/gentoo/apps/infra/velero.yaml`

- Restored from `97c5ff1^` with the versions proven on 2026-12-10: chart 12.2.5 and Velero 1.18.5.
  The AWS plugin moved from 1.14.2 to 1.14.5, because R2 rejects 1.14.2's uploads (see the log).
  Server only, no node agent.
- `Schedule` `weekly`: Sundays 04:30 UTC, all namespaces, TTL 696h (29 days).
- A volume policy skips PVCs labelled `cnpg.io/cluster: postgres-ha`.
- Namespace, LimitRange, NetworkPolicy and `AppProject` entries return as well. The NetworkPolicy
  allows only DNS, the Kubernetes API and Cloudflare's IPv4 ranges on 443, replacing the old
  `0.0.0.0/0` rule. `longhorn-system` gets the same Cloudflare egress for `longhorn-manager` and
  `instance-manager` pods.
- Manifests are checked against both Kyverno policy sources before they are committed.

### 5. k3s datastore: `nixos/modules/k3s-backup.nix`, cachyos only

A systemd timer, Sundays 04:00 UTC, as root:

1. Take an online SQLite backup of `state.db` and run `PRAGMA quick_check` on the copy.
2. Pack it with the server token into a timestamped `.tar.zst`, in a private temporary directory.
3. Upload it to `homelab-k3s` and confirm the stored size.
4. Write the success time to a node-exporter textfile metric.

Any failing step fails the unit and leaves the old metric in place. Node-exporter needs the textfile
collector enabled and a read-only host path for it, which needs checking against the Kyverno
`disallow-host-path` exception for monitoring.

### 6. Alerts: `apps/monitoring/config/prometheus-rule-backup.yaml`

All critical, so they reach Discord:

| Alert | Condition |
| --- | --- |
| `VeleroBackupFailed` | A weekly backup failed or partly failed |
| `VeleroBackupStale` | Last success over 8 days ago, or the metric is missing |
| `K3sDatastoreBackupStale` | Same, for the cachyos timer |
| `BackupTargetUnavailable` | Velero's storage location or Longhorn's target unavailable for 1 hour |

Staleness matters most. Velero's TTL and the 90-day rule delete by age whether or not a newer backup
exists, so unnoticed failures would eventually leave nothing to restore.

## Restore

Recovery needs the Cloudflare account, this public GitHub repository, and new hardware. It does not
need the workstation's `age` key: the KMS credentials Vault needs to unseal are in the Velero
backup, and the Worker holds the master key.

Order: k3s, Longhorn and Velero; then Vault's volume and `vault-kms-credentials`; then VSO; then
MinIO; then Postgres from Barman; then Gitea, Zot and the applications.

The k3s datastore backup is for rebuilding the control plane on a node whose Longhorn data
survived. A full rebuild uses Velero, because the datastore describes Longhorn replicas that no
longer exist.

### Restore test

A NixOS VM on the workstation with a read-only R2 token. Its network allows R2, the KMS Worker and
image registries, and blocks the LAN and the tailnet. Argo CD, cloudflared, the Tailscale operator,
Image Updater, Alertmanager routing and the Gitea runners are not started, so it cannot act as the
live cluster.

It passes when:

1. Vault unseals and lists the same secret paths as the live one.
2. Postgres recovers from Barman, and table row counts match those recorded at backup time.
3. `git fsck` passes on every Gitea repository.
4. A pod starts from an image pulled from the restored Zot.
5. The k3s datastore copy opens in a separate k3s server using the saved token, and a Secret can be
   read.

The steps and the time taken go in `docs/runbooks/restore-from-r2.md`.

The test ran from a local copy of the buckets instead of a read-only token, because Longhorn writes
lock files into the backup store during a restore
([plan](../plans/2026-12-15-r2-restore-test.md)). All five criteria passed on 2026-12-15.

## Rollout

1. Buckets and token. Check: write, read and delete one object with the token.
2. Credentials and the symlink fix, on cachyos. Check: both Secrets exist, and a changed test value
   reaches the cluster without a k3s restart.
3. Longhorn target, Velero and network policies, with no schedule. Check: back up and restore a
   throwaway namespace through R2, then delete the backup and confirm its objects leave both buckets.
4. First full backup by hand. Check: zero errors, size close to 10.2 GB.
5. k3s timer and alerts. Check: stop one input and see the alert reach Discord.
6. Restore test.
7. Enable the schedule after step 4, so weekly copies exist while the restore test is prepared.
   After the second run, record the weekly growth and correct the cost estimate.

To undo steps 3 to 5, revert the commits. The Velero `Application` carries the Argo CD finalizer, and
its `AppProject` permissions stay until it is gone.

## Risks

- **Anyone who can read the buckets can read everything.** The backup holds every Kubernetes Secret,
  the k3s token next to the datastore it decrypts, and Vault's data next to the credentials that
  unseal it. Protection is the private buckets, the narrow token and the Cloudflare login. Revisit
  encryption if anyone else gets access to the account.
- **The cluster can delete its own backups.** Its token can write and delete, so a cluster compromise
  can reach the restore points. R2 bucket locks may conflict with the files Longhorn rewrites, so
  they are left for a later test.
- **Everything offsite depends on one Cloudflare account**: the backups and the Vault unseal Worker.
  Its login and 2FA recovery codes must be kept somewhere other than the house.
- **Volume backups are crash-consistent**, as after a power cut. The restore test checks that Vault,
  MinIO and Gitea recover from that state.
- **Cloudflare IP ranges can change**, which would block uploads. `BackupTargetUnavailable` covers it.
- **MinIO's image can no longer be pulled.** Upstream stopped publishing it, so a rebuild on new
  hardware depends on the copies exported to the workstation (`~/homelab-images/`). Losing the house
  loses them too. Without MinIO there is no Zot and no Postgres archive. Open.

## Project log

### 2026-12-14: size test

Backed up 11 volumes to a local MinIO container: 26,638 objects, 10.55 GB, down from 14.80 GB for
volumes on 2026-12-10. The first attempt failed because the test Secret had empty values. The backup
target was reset afterwards. The data is kept in `~/homelab-backup-test` on the workstation, for an
optional second run to measure growth.

### 2026-12-14: buckets, credentials, datastore backup (`b548326`, `9089b4a`, `63cf38c`, `177695d`)

- cachyos was switched without restarting k3s. A changed test annotation on a rendered Secret reached
  the cluster without a restart, so the symlink fix works.
- The first datastore backup is 10.3 MB. The downloaded copy passed `quick_check`, with 5,837 rows
  and 138 Secrets, their values still encrypted.

### 2026-12-14: Velero round trip through R2 (`79f973f`, `28ae65d`)

- The first attempt failed with `501 NotImplemented` on an empty `x-amz-tagging` header. AWS plugin
  1.14.2 always sends it and R2 rejects it; MinIO had accepted it on 2026-12-10. Fixed upstream in
  1.14.3, and 1.14.5 is pinned.
- **A Velero backup that fails while uploading its metadata leaves its Longhorn backups in R2.**
  Velero keeps no record to delete them with, so they have to be removed by hand, by deleting the
  matching `backups.longhorn.io` and `backupvolumes.longhorn.io` objects.
- The second attempt passed. A throwaway namespace with a volume was backed up, deleted along with its
  PV and Longhorn volume, and restored with the same SHA-256. Deleting the backup removed its data
  from both buckets.

### 2026-12-14: first full backup and the schedule (`54e8388`)

- `velero-weekly-20261214224223` completed in 53 minutes with no errors or warnings: 3,748 objects and
  8 volumes. `homelab-longhorn` holds 10.29 GB in 25,646 objects, against a prediction of 10.2 GB.
- MinIO took almost all of that time. Its volume is thousands of small, highly compressible blocks, so
  the latency of each request sets the pace, not the 90 Mbit/s uplink.
- Longhorn counts MinIO's backup as 45 GB, although its files use 7.2 GB, because it backs up whole
  2 MiB blocks. The stored size is 6.15 GB, but a restored volume may fill up to 45 GB of disk until it
  is trimmed. The restore test checks this.
- Postgres row counts taken before and after the backup differ only in Authentik's task log tables.

### 2026-12-14/15: alert test

- With the datastore metric file on cachyos moved aside, `K3sDatastoreBackupStale` went pending at
  23:43:39 and fired an hour later, at 00:43:43. Alertmanager sent it to Discord with no new send
  failures. The file was put back at 00:54, and the alert resolved and its resolve message was sent.

### 2026-12-15: restore test in an isolated VM

Backup `velero-weekly-20261214224223` was restored into a NixOS VM on the workstation
(`nixos/restore-test/`). The VM could reach the internet but not the LAN or the tailnet, and it
read a local copy of the three buckets. Steps and times: `docs/runbooks/restore-from-r2.md`.

- **All five criteria passed.** The datastore copy opened with the saved token in 16 s and its 138
  Secrets were readable. Vault unsealed through the KMS Worker 95 s after its restore started; its
  mounts, auth methods, 26 policies and 36 KV secrets hash the same as live. Postgres recovered from
  Barman in 5 min 33 s, and all 372 tables match the row counts taken before the backup, except
  Authentik's task log. `git fsck --full` passed on all 6 Gitea repositories, with the same commit
  counts as live. A pod pulled `frontends/cntdwn` by its live digest from the restored Zot.
- Postgres ended at 22:37:14, five minutes before the backup began, which is its `archive_timeout`.
- **MinIO's images are no longer published.** `quay.io/minio/minio` and `quay.io/minio/mc` return
  401 on quay.io and on Docker Hub. The only copies were in the nodes' containerd caches, where
  garbage collection can remove them. They were exported to `~/homelab-images/` on the workstation,
  with digests matching live. A lasting fix is open. Zot cannot hold them, because it stores its
  data in MinIO. Of the 72 public images in use, only MinIO's are gone.
- **Zot panics at startup if Authentik's OIDC discovery fails.** In a rebuild either Authentik comes
  before Zot, or the `openid` block is removed until it does.
- **The restored MinIO volume took 45.3 GB of disk**, as predicted. Removing its restore snapshot and
  running `fstrim -m 64M` then `fstrim` brought it to 8.7 GB.
- Restoring by namespace leaves Velero `PartiallyFailed` for custom resources whose CRDs are not
  installed (cert-manager, Kyverno reports, VSO, ServiceMonitors). The list to exclude is in the
  runbook.
- cert-manager, CNPG and the Barman plugin were installed fresh instead of restored from
  `cnpg-system`. Gitea's volume was mounted read-only by a plain pod; Gitea itself was not started.
- The VM, its disk, the bucket copy and the row-count baseline were deleted afterwards.
