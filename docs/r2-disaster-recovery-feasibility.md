# Cloudflare R2 disaster recovery feasibility

The live-cluster measurement used **14.82 GB** for one backup generation. Including the detached historical PostgreSQL volume brought the total to **14.98 GB**. [Measured full-cluster backup](#measured-full-cluster-backup)

On December 10, 2026, the cluster had a plausible path to $0/month for off-site backups of the state needed to rebuild services. The measured baseline for that scope was about 5.9 GB before K3s, Vault, and additional restore points. Retaining telemetry history and every volume would make the free allowance a poor planning assumption.

## Live inventory

The figures below use decimal GB. Longhorn values come from `.status.actualSize`, which is local allocation and can include snapshot history. The MinIO figures come from `du -sk` inside the pod and include filesystem allocation. The uploaded backup footprint depends on compression, deduplication, churn, and retention. [Longhorn space consumption](https://longhorn.io/kb/space-consumption-guideline/)

| Data | Size | Recovery relevance |
| --- | ---: | --- |
| All 14 attached Longhorn volumes | 27.54 GB | Includes the MinIO and Prometheus volumes and three PostgreSQL instances. |
| Prometheus volume | 9.27 GB | Retain if historical metrics are required. |
| MinIO volume | 11.87 GB | Contains the Loki, Zot, and PostgreSQL backup buckets. |
| MinIO Loki bucket | 5.70 GB | Retain if historical logs are required. |
| MinIO Zot bucket | 2.81 GB | Preserve this bucket or ensure the deployed images can be rebuilt from outside the cluster. |
| MinIO PostgreSQL base backups and WAL | 2.20 GB | About 0.35 GB in base backups and 1.85 GB in WAL. |
| Gitea, ProgrammingClub uploads, Redis, and pgAdmin volumes | 0.86 GB | Combined Longhorn allocation. |
| Detached `postgres-ha-8` volume | 6.40 GB | Outside the attached-volume total. Determine whether its historical data needs independent preservation. |

The 5.87 GB baseline adds the observed PostgreSQL archive, Zot bucket, and four application volumes. It leaves about 4.13 GB under the storage allowance for K3s, Vault, and backup growth, assuming no other R2 usage. The K3s datastore size and the exported Vault Raft snapshot size remain unmeasured. Historical Prometheus metrics, Loki logs, Vault audit logs, and the detached PostgreSQL volume sit outside this estimate. [Current MinIO buckets](../apps/minio/buckets.yaml) · [Zot configuration](../clusters/gentoo/apps/infra/zot.yaml#L57) · [Detached volume history](../CLAUDE.md#L311)

## Recovery scope

- **K3s and GitOps.** Back up the SQLite datastore consistently and retain the matching K3s server token. Keep the Git repository, SOPS recovery identity, and credentials for pulling bootstrap images and reading R2 available independently of the cluster. [K3s backup and restore](https://docs.k3s.io/datastore/backup-restore#backup-and-restore-with-sqlite) · [NixOS recovery notes](../nixos/SECRETS-GUIDE.md#L429)
- **Vault.** Save a native Raft snapshot and retain the original unseal shares independently. The Raft snapshot covers Vault state. Audit log history has its own storage requirements if it must survive a disaster. [Vault snapshot restore](https://developer.hashicorp.com/vault/docs/sysadmin/snapshots/restore) · [Vault storage configuration](../clusters/gentoo/apps/infra/vault/vault.yaml#L78)
- **PostgreSQL.** The latest scheduled backup observed was completed on December 9, and the configured destination is in-cluster MinIO with a 30-day recovery window. Preserve a restorable base backup and its WAL chain off-site. Start by copying a complete recoverable archive to R2 and testing recovery through a fresh MinIO endpoint. Test direct R2 as a separate project before switching the live Barman target. Upstream reports include a failed restore after apparently successful uploads and an open fix for uneven multipart parts with compressed base backups. [Barman configuration](../apps/postgres/objectstore.yaml#L7) · [Barman recovery](https://cloudnative-pg.io/plugin-barman-cloud/docs/usage/#restoring-a-cluster) · [Reported R2 restore failure](https://github.com/cloudnative-pg/plugin-barman-cloud/issues/411) · [Multipart issue](https://github.com/EnterpriseDB/barman/pull/1161)
- **Persistent application data.** Back up the selected application volumes with Longhorn. Its live default backup target has no URL. Test a small backup and restore against a private R2 bucket first. Let Longhorn manage its own object retention because retained backups can share blocks. Preserve Zot images by copying the bucket via the S3 API or verifying that the deployed images are reproducible. [Longhorn backup target and retention](https://longhorn.io/docs/1.11.1/snapshots-and-backups/backup-and-restore/set-backup-target/) · [Registry bootstrap dependency](../CLAUDE.md#L250)

## Billing and validation

R2 Standard includes 10 GB-month, 1 million Class A operations, and 10 million Class B operations per account per month. R2 averages each day's peak storage over the billing period. Class A includes uploads and listings. Class B includes object reads and metadata lookups. Direct R2 egress is free. R2 requires an account subscription and bills for overage. Cloudflare documents R2 usage analytics and account-wide budget alerts. Its spending-limit feature covers Workers and Durable Objects. [R2 pricing](https://developers.cloudflare.com/r2/pricing/) · [R2 subscription](https://developers.cloudflare.com/r2/get-started/) · [Billing controls](https://developers.cloudflare.com/billing/understand/usage-based-billing/) · [R2 analytics](https://developers.cloudflare.com/r2/platform/metrics-analytics/)

At the announced $0.0185 per GB-month overage rate, a steady 30 GB costs about $0.37/month and 50 GB costs about $0.74/month for storage, assuming requests stay within their allowances. The rate starts January 1, 2027 for new subscriptions and March 15, 2027 for existing pay-as-you-go subscriptions. [R2 pricing change](https://developers.cloudflare.com/changelog/post/2026-12-08-r2-pricing-update/)

An 8 GB working target would leave room for retention overlap. Validate it by measuring the actual R2 inventory and request counts over at least one retention cycle. Restore first into an isolated environment and verify that K3s, Vault, PostgreSQL, the registry, and application data can be recovered using credentials available outside the original cluster.

## Workstation MinIO restore drill

On December 10, 2026, Velero 1.18.5 with the AWS plugin 1.14.2 and Longhorn 1.11.1 completed an S3 round trip on the live K3s cluster using a disposable namespace and PVC. A temporary MinIO process on the workstation accepted connections from both nodes over Tailscale. Velero stored metadata in one bucket. Longhorn wrote the volume data to a second bucket using a dedicated backup target and a CSI `type: bak` snapshot. [Velero CSI support](https://velero.io/docs/v1.18/csi/) · [Longhorn backup-backed CSI snapshots](https://longhorn.io/docs/1.11.1/snapshots-and-backups/csi-snapshot-support/csi-volume-snapshot-associated-with-longhorn-backup/)

The source contained a Deployment, a ConfigMap marker, and an 8 MiB random file on a 128 MiB Longhorn PVC. Velero backed up eight items and completed one CSI snapshot. MinIO held nine Velero objects totaling 15,594 bytes and ten Longhorn objects totaling 8,428,057 bytes after the backup.

After the source Deployment, PVC, PV, and Longhorn volume were gone, the Velero Backup record was removed from the Kubernetes API. Velero re-imported it from the read-only MinIO location with a new UID. The restore into a separate namespace completed eight of eight items. The new Longhorn volume reported `restoreRequired: false`, healthy status, and a `fromBackup` URL pointing at the MinIO backup. The ConfigMap marker matched and the running restored pod returned the same SHA-256 as the source file. [Velero object storage synchronization](https://velero.io/docs/v1.18/how-velero-works/#object-storage-sync)

This drill verified the Kubernetes metadata and application volume restore paths on the existing cluster. R2 compatibility, rebuilding onto a fresh control plane, database recovery, Vault recovery, and steady-state retained bytes need separate tests.

## Measured full-cluster backup

On December 10, 2026, the live-cluster backup ran from 19:57:14 to 20:05:45 UTC. Velero completed 3,076 Kubernetes items and all 14 CSI backups with zero reported warnings or errors. An online SQLite backup passed `PRAGMA quick_check` before upload, and the matching K3s server token was included. An additional Longhorn backup captured the released `postgres-ha-8` volume with its frontend disabled. The numbers are the sum of stored object sizes returned by the MinIO S3 API, using decimal GB.

| Backup component | Bytes on S3 | GB |
| --- | ---: | ---: |
| MinIO PVC, including Zot images, Loki objects, and existing PostgreSQL backups | 9,487,434,047 | 9.487 |
| Prometheus PVC | 4,891,315,241 | 4.891 |
| Other 12 live PVCs, including PostgreSQL and Vault | 418,916,804 | 0.419 |
| Velero Kubernetes metadata | 9,028,052 | 0.009 |
| Compressed K3s SQLite datastore and server token | 14,867,794 | 0.015 |
| **Total for the live cluster** | **14,821,561,938** | **14.822** |
| Detached historical PostgreSQL volume | 161,035,808 | 0.161 |
| **Total including the detached volume** | **14,982,597,746** | **14.983** |

Both datasets together contained 31,491 objects. Holding either total in R2 Standard for a full month would use about 5 billable GB-month beyond the free allowance, or about $0.09/month at the announced 2027 storage rate if requests stay within their allowances. Omitting the Prometheus PVC would reduce the live backup to 9.93 GB, leaving only about 70 MB of free-tier headroom for this generation. [Cloudflare R2 pricing](https://developers.cloudflare.com/r2/pricing/)

The measurement includes the live Vault PVCs. A separate application-level Vault Raft snapshot and a full-cluster restore were outside the measured backup. Successive backup generations and their retained changed blocks remain unmeasured.
