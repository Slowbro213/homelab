# Replace MinIO with RustFS

Date: 2026-12-15 · Status: done. Plans: [phases 1 and 2](../plans/2026-12-15-images-and-postgres-archive-to-r2.md),
[phase 3](../plans/2026-12-15-rustfs-trial-in-vm.md). The waiting times in phases 3 to 5 were waived, see the log.

This file is the design and the running record of the project. Each phase appends to the
[Project log](#project-log).

## Problem

MinIO is abandoned upstream: the repository is archived, and the images we run can no longer be
pulled from quay.io or Docker Hub. It will get no security fixes. The only copies of its images are
the nodes' caches and `~/homelab-images/` on the workstation.

It also holds the only Postgres archive. The archive reaches R2 once a week, inside MinIO's volume,
so losing both nodes can lose a week of database changes.

## Goal

- Postgres archives straight to R2, and a restore from there has been tested.
- RustFS serves Zot and Loki, with encryption keys held in Vault.
- MinIO is gone from the cluster and the repo.
- Every image needed to rebuild object storage has a copy we control.

Out of scope:

- **The future HDD.** RustFS keeps metadata on the same drive as the data, so it can't split them
  the way Garage can. A second store or lifecycle tiering can be added later without redoing this.
- **More than one RustFS instance.** Its multi-node mode needs at least four nodes.
- **TLS between RustFS and its clients.** Traffic to MinIO is plain HTTP inside the cluster today,
  and stays that way. Traffic from RustFS to Vault uses TLS.
- **Pushing RustFS's own metrics.** It only exports them over OTLP, which our Prometheus has turned off.

## Decisions

| Decision | Choice | Reason |
| --- | --- | --- |
| Store | RustFS 1.0.7, chart 1.0.7 | Owner's choice, 2026-12-15. Maintained, Apache 2.0, server-side encryption with Vault. |
| Postgres archive | R2 directly | Cuts the loss in a full disaster from a week to about 5 minutes (`archive_timeout`). A database restore no longer needs an object store in the cluster. |
| Copies of the data | One instance, 2 Longhorn replicas (`longhorn-replicated`) | Same pattern as Vault. MinIO's volume has one replica. |
| Placement | Pinned to cachyos | The only control-plane node is there. If cachyos is down, nothing could be rescheduled to tux anyway. If tux is down, reads and writes continue. |
| Encryption | SSE-S3 on both buckets, keys in Vault Transit | The key never leaves Vault. MinIO's key is a fixed value in a Kubernetes Secret. |
| Login to Vault | Kubernetes auth with the pod's ServiceAccount | No stored credential. The public docs only show a static token, but the 1.0.7 source supports this. |
| Users | One per bucket, limited to that bucket | As with MinIO today. |
| Data migration | Copy through the S3 API | RustFS can't read objects that MinIO encrypted from disk. |

## What gets worse

- **The registry and logs will depend on Vault.** RustFS stops at startup if its key service can't
  start, and encrypted writes fail while Vault is down. MinIO needs no Vault once its Secret exists.
  The case that matters is a power cut with the internet still down: Vault can't unseal, so RustFS
  and Zot stay down too. Pods whose images are cached on the node still start.
- **Postgres archiving will depend on the internet.** During an outage, WAL waits on the database
  volumes. At the current rate (about 270 segments of 16 MB a day) the 19 GB free lasts about four
  days.
- **Losing Vault's data loses the RustFS data.** Both buckets are replaceable: images can be rebuilt,
  and Loki keeps seven days.

The owner accepted the first point on 2026-12-15. The alternative was a fixed key from a Secret, as
MinIO has; objects written that way would have to be rewritten to move to Vault later.

## Target

```
Postgres ──WAL, base backups──▶ R2: homelab-postgres
Zot ─────▶ RustFS ──▶ 20 Gi volume, replicas on cachyos and tux ──weekly──▶ R2 (Velero)
Loki ────▶   │
             └──▶ Vault Transit (keys)
```

| Part | Setting |
| --- | --- |
| Namespace | `rustfs`, restricted Pod Security, internal CA label, default-deny network policies |
| Workload | The chart in standalone mode, log directory empty so logs go to stdout and Loki |
| Volume | 20 Gi. Zot and Loki use 4.7 GB today. |
| Memory | 2 Gi limit, as MinIO has. MinIO uses 905 MiB today. |
| Images | `rustfs/rustfs`, `rustfs/rc` and the chart's `busybox`, all pinned by digest |
| Buckets, users, policies | An idempotent Argo CD hook Job running `rc` |
| Console | Tailscale Ingress, login through Authentik. The root credential in Vault is the break-glass login. |
| Alert | Critical when RustFS has no ready pod for 10 minutes, from kube-state-metrics |

Allowed traffic: Zot and Loki to port 9000, Tailscale to the console, and RustFS to DNS, Vault and
Authentik. Vault's policy gains an ingress rule for RustFS.

The Vault side (Transit engine, key, policy, role) is created by hand through the API and recorded in
the log. The Vault configuration-as-code project then imports it.

## Phases

Each phase ends in a working cluster. The next one starts only when its gate passes.

### 1. Save the images

Add the bucket `homelab-images` in `external/cloudflare/r2.tf` with no expiry. `homelab-k3s` is not
suitable because it deletes objects after 90 days. Upload the two MinIO image files with their
checksums, and the three RustFS images.

**Gate:** the files downloaded from R2 match `SHA256SUMS`, and one imports into containerd.

### 2. Move the Postgres archive to R2

**Monitoring first.** Prometheus collects no Postgres metrics today: CloudNativePG's PodMonitor has no
`release: monitoring` label, which our Prometheus requires. Archiving had failed 401 times by
2026-11-26, and nothing alerted. Replace it with a PodMonitor in this repo, and add critical alerts
for archiving that has failed for 30 minutes and for missing Postgres metrics.

**Then prove that R2 works.** R2 requires every part of a multipart upload except the last to be the
same size. Barman's parts vary when it compresses a base backup, and the fix
([barman#1161](https://github.com/EnterpriseDB/barman/pull/1161)) is not merged. There is also an open
report of [failed restores from R2](https://github.com/cloudnative-pg/plugin-barman-cloud/issues/411).
The first thing to try is a `--min-chunk-size` larger than the whole compressed backup, so each upload
has a single part. Check three things from a test cluster in the VM: backup, restore, and deletion of
expired backups, which others report failing on S3-compatible stores.

**Then switch.** Add the bucket `homelab-postgres`, a token limited to it (stored in Vault), and
egress to Cloudflare's ranges on 443. Create a second `ObjectStore` and point the cluster at it, so
rolling back is a one-line revert. Take a base backup immediately: the new archive can't restore
anything without one.

**Gate:** a restore from R2 in the VM has the same row counts as live, WAL arrives within 10 minutes,
and a deliberately broken archive raises the alert.

**If R2 can't pass:** the archive moves to RustFS with the other buckets, and the weekly loss window
stays.

### 3. Trial RustFS in the VM

Use the isolated VM from the restore test with Vault, MinIO and Zot restored from backup, so the copy
is rehearsed on real data. Add throwaway Loki and Authentik instances.

| Test | Pass |
| --- | --- |
| Memory | At most 1 GiB after a 24-hour run with Loki writing. No OOM kill at the 2 Gi limit while copying all the data and pulling images. |
| Zot | Push, pull by digest, delete, and garbage collection work. Every image in the copied bucket can be pulled. |
| Loki | Old and new logs can be queried. Expired logs are deleted. |
| Encryption | Objects report SSE-S3, Vault's audit log shows the Transit calls, and the raw volume has no readable object content. |
| Vault stops for 10 minutes | RustFS recovers without a restart, and nothing already written is lost. Record whether reads work meanwhile. |
| RustFS starts while Vault is down | It comes up by itself once Vault is back. |
| Crash | After killing the pod during writes, every acknowledged object reads back intact. |
| Users | Each user is refused on the other bucket. |
| Console | Authentik login works, and the root login still works with Authentik stopped. |

**Gate:** every row passes. The console row alone doesn't block: without it, the console ships with
the root login only.

**If it fails:** stop and revise this spec around a single Garage instance. Garage has no
Vault-managed encryption, so that decision would have to be made again.

### 4. Move Zot and Loki

1. Deploy RustFS next to MinIO, with empty buckets.
2. Pause image builds. Copy `zot`, compare object counts and sizes, then switch Zot.
3. Pull every image that runs in the cluster through RustFS, then resume builds.
4. Copy `loki`, switch Loki, then copy once more without deleting anything. The second pass picks up
   what Loki wrote to MinIO during the first.

Memory is enough for both stores: cachyos has 4.6 GB available.

**Gate:** seven days with no RustFS restarts or storage errors in Zot or Loki, and a test restore of
Vault, RustFS and Zot from a weekly backup.

**Rollback:** point Zot or Loki back at MinIO, which is untouched. Images pushed since the switch
have to be copied back.

### 5. Remove MinIO

Wait until 30 days after phase 2, so the R2 archive covers the whole recovery window. Then:

1. Add the Argo CD finalizer to the MinIO Applications and wait for it on the live objects.
2. Delete the Applications in a later commit, then `apps/minio`, its Tailscale Ingress, Vault sync
   entries and network policies, and the Kyverno exceptions in both policy layers.
3. Remove the `AppProject` permissions only after the Applications are gone.
4. Delete MinIO's volume and its Vault paths, after the owner confirms.

The restore runbook and `CLAUDE.md` change in the phase that makes them wrong, not at the end. The
MinIO images stay in R2 until the last backup containing its volume has expired, 29 days later.

## Project log

### 2026-12-15: design

- Checked before writing: MinIO's consumers, the RustFS 1.0.7 source and chart, RustFS's 44 security
  advisories (the newest, published 2026-12-08, is fixed in 1.0.2), and the upstream Barman reports.
- Found that Postgres metrics were never collected. The fix is part of phase 2.

### 2026-12-15: approved, phases 1 and 2 planned

- The owner accepted the dependency on Vault, and the upload of the image files to R2.
- Barman starts a new upload part after about 21 MB and our compressed base backup is 56 MB, so the
  R2 part-size problem would affect us today. The plan tests `--min-chunk-size=1GB`.
- Added a third Postgres alert: no base backup for three days.

### 2026-12-15: phase 1 done

- The two MinIO images, RustFS 1.0.7, `rc` v0.1.38 and the pinned busybox are in `homelab-images`.
- Gate passed: the files downloaded from R2 match `SHA256SUMS`, and all five images run in the VM with
  `imagePullPolicy: Never`.
- Importing a file only creates the tag name. Images that are pinned by digest need an extra
  `ctr images tag`, which is now in the runbook.

### 2026-12-15: Barman works with R2

Tested in the VM with Barman 3.19.1, a 338 MB compressed backup and our current settings.

| Check | Result |
| --- | --- |
| Backup | Completed in 16 parts, all but the last 21,495,808 bytes |
| Restore | 4,100,000 rows with the same checksum as the source, 100,000 of them only in WAL. 2 min 20 s |
| Deletion | The older backup and 210 unneeded WAL files were removed, the newest backup kept |

- The part-size problem described in phase 2 doesn't affect gzip: all parts come out equal, so no
  `--min-chunk-size` is needed. Barman's code suggests `snappy` and `lz4` would give uneven parts. That
  wasn't tested, so test a large backup before switching `data.compression` to either.
- No checksum setting and no newer plugin were needed.

### 2026-12-15: phase 2 done

Postgres has archived to `homelab-postgres` since 11:21 UTC.

| Gate | Result |
| --- | --- |
| WAL arrives within 10 minutes | Within a minute of the push, no pod restarted |
| Restore in the VM equals live | 373 tables, 301,430 rows, no differences, 53 seconds |
| A broken archive raises the alert | Blocked at 12:37 UTC+1, fired by 13:09, delivered to Discord. After unblocking, all 7 waiting WAL files arrived and the alert cleared within 2 minutes |

- **The first base backup was `completed` but could not be restored.** CNPG took it from a standby, and a
  standby's backup starts at its last checkpoint. That was before the switch, so the WAL file it needed
  was only in MinIO. After a `CHECKPOINT` on every instance, a new backup passed. The bad one was
  deleted. Only the restore test revealed this.
- Rolling back to MinIO needs the same: checkpoint every instance, then take a base backup.
- The old archive in MinIO is untouched. R2 holds a full 30-day window from 2027-01-14, the earliest
  date MinIO may be removed.

### 2026-12-15: phase 3 planned

The plan is [RustFS Trial in the VM](../plans/2026-12-15-rustfs-trial-in-vm.md). Before writing it, RustFS
ran on the workstation against a development Vault:

| Check | Result |
| --- | --- |
| Killed during writes | 707 of 707 acknowledged objects intact |
| Encryption at rest | A marker was readable on disk in the unencrypted bucket only. Object names stay visible in both |
| Users | Each was refused on the other bucket |
| Vault frozen | Writes failed, and a read of an encrypted object hung for more than 40 seconds |

- **Reads may need Vault.** If the trial confirms it, a Vault outage also stops image pulls from Zot.
- MinIO's chart suspends versioning instead of leaving it off, so the live `loki` bucket carries about
  115,000 delete markers. RustFS buckets stay unversioned.
- Not tested yet: Vault's Kubernetes login, the Authentik login, Zot and Loki on RustFS, and memory over time.

### 2026-12-15: phase 3, the trial

Run in the isolated VM on data restored from the weekly backup.

| Test | Result |
| --- | --- |
| Zot | Passed. All 51 images pulled. Push, pull by digest, delete and garbage collection work |
| Loki | Passed. 1,187,019 restored log lines came back identical |
| Encryption | Passed. SSE-S3 reported, Transit calls in Vault's audit log, nothing readable on the raw volume |
| Vault stopped for 10 minutes | Passed. No restarts. Listing worked; **reads, writes and image pulls failed** and recovered within a minute |
| RustFS starts while Vault is down | Passed. It crash-looped and was ready 30 s after Vault |
| Crash during writes | Passed. 280 of 280 objects intact after killing the process, 175 of 175 after deleting the pod |
| Users | Passed. Each was refused on the other bucket |
| Console | Passed. Authentik login works, and the root login works without Authentik |
| Memory over 24 hours | Stopped after 2.4 hours, because the owner accepted the risk: 121 MiB on average, 247 MiB at the peak. The trial VM was deleted on 2026-12-15 |

- After the 10-minute Vault outage, the first check failed to read 14 of 3,645 acknowledged objects. A check after
  a RustFS restart read all 3,645, so no data was lost. A second, 90-second outage read 1,465 of 1,465 three times
  without a restart. The 14 were probably brief read errors during the first check; the cause was not found.

### 2026-12-15: phase 4, Zot and Loki moved

The owner chose speed over the remaining safeguards: no 24-hour gate, no seven-day watch, and no wait until
2027-01-14 before removing MinIO.

| Check on the live cluster | Result |
| --- | --- |
| `zot` copied | 258 objects, 2.91 GiB. All 244 blobs hash to their own digest, the other 14 files equal MinIO's |
| `loki` copied | 8,351 objects. A copy after the switch found nothing missing |
| Zot | Pull, push, read back and delete work. An app on both nodes restarted and pulled its image |
| Loki | Every day sampled since 2026-12-10 can be queried, new logs arrive, no failed chunk writes |

- The first copy of `loki` stopped at 3,431 objects because `rc mirror` cancels everything after one error. Running
  it again skips what is already there.
- Copying `zot` with 8 parallel transfers ran the copy pod out of memory at 1 Gi. 3 Gi and 3 transfers worked.
- **The Authentik login failed at first.** RustFS looks up the provider once, at startup, and it had started before
  Authentik had created the application. RustFS needs a restart after that.

Created in Vault through the API, for the configuration-as-code project to import:

| Object | Detail |
| --- | --- |
| `transit/` | New secrets engine |
| `transit/keys/rustfs` | `aes256-gcm96`, rotates every 90 days, not exportable, deletion not allowed |
| `transit/keys/rustfs-internal-kms-probe` | Used by RustFS's own health check |
| Policies `rustfs-kms`, `rustfs-sync` | The Transit key, and the KV paths below |
| Kubernetes roles `rustfs`, `rustfs-sync` | ServiceAccounts `rustfs` and `vault-sync` in `rustfs`, one-hour tokens |
| `secret/rustfs/{root,oidc,zot,loki}` | Generated values |
| Policies `registry`, `logging`, `authentik` | One added path each: `rustfs/zot`, `rustfs/loki`, `rustfs/oidc` |

### 2026-12-15: phase 5, MinIO removed

- Removed: both Applications (finalizer first, then the files), the namespace, network policies, Kyverno
  exceptions, eight synced secrets, the old Postgres `ObjectStore`, and in Vault the `minio` role, the `minio`
  policy, `secret/minio/*` and the `minio` paths in the `logging`, `postgres` and `registry` policies.
- Point-in-time recovery of Postgres now starts at the first base backup in R2, taken on 2026-12-15. It covers the
  full 30 days again from 2027-01-14.
- The weekly backup from 2026-12-14 still contains MinIO's volume, its Secrets and Vault's old data. Keep the MinIO
  images until it expires on 2027-01-12.
- **Not tested:** restoring RustFS and Zot from a weekly backup.
