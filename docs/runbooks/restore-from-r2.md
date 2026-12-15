# Restore from R2

How to bring Vault, object storage, Zot and Gitea's repositories back from the weekly backup in Cloudflare R2,
and Postgres from its own archive there. The steps below were run end to end on 2026-12-15, restoring backup
`velero-weekly-20261214224223` into an isolated VM. Design and log:
[R2 backups design](../superpowers/specs/2026-12-14-r2-backups-design.md).

## Result of the 2026-12-15 test

| Check | Result | Time |
| --- | --- | --- |
| Download all three buckets (9.8 GB, 25,656 files) | `rclone check`: 0 differences | 2 min 38 s |
| k3s datastore opens with the saved token | 138 Secrets, values readable | 16 s to ready |
| Longhorn and Velero see the backups | 8 backup volumes, 1 Velero backup | 2 min |
| Vault | Unsealed through the KMS Worker by itself. 36 KV secrets, 26 policies, mounts and auth methods identical to live (compared by hash) | 95 s |
| MinIO | All three buckets present as at 22:43. KMS key encrypts and decrypts | 10 min (45 GB volume) |
| Zot | A pod pulled `frontends/cntdwn` by its live digest through the restored registry | 1 min |
| Gitea | `git fsck --full` passes on all 6 repositories. Commit counts equal live | 1 min |
| Postgres | Recovered straight from `homelab-postgres`, with nothing else restored. All 373 tables (301,430 rows) equal live at the chosen point | 53 s |

Postgres doesn't depend on the weekly backup. Its WAL goes to R2 in segments closed by
`archive_timeout` (5 min), so expect to lose about 5 minutes. Everything else goes back to the last
weekly backup, up to a week.

## Things that will bite

- **MinIO's images are no longer published.** Only backups from before 2026-12-15 16:23 UTC need them. `quay.io/minio/minio:RELEASE.2024-12-18T13-15-44Z` and
  `quay.io/minio/mc:RELEASE.2024-11-21T17-21-54Z` return 401 on quay.io and Docker Hub. On a new
  machine MinIO stays in `ImagePullBackOff`, and Zot with it. Copies are in
  the R2 bucket `homelab-images` and in `~/homelab-images/` on the workstation, next to the RustFS
  images and a `SHA256SUMS`. Download them from the Cloudflare dashboard or with
  `wrangler r2 object get homelab-images/<file> --file <file> --remote`, and import them with
  `k3s ctr -n k8s.io images import <file>` before restoring the `minio` namespace. An image that a
  manifest pins by digest also needs `k3s ctr -n k8s.io images tag <name>:<tag> <name>@<digest>`.
- **Zot does not start without Authentik.** It panics at boot when OIDC discovery to
  `sso.gentoo.lan` fails. Until Authentik is back, drop `http.auth.openid` from the `zot-config`
  ConfigMap; htpasswd logins keep working.
- **Restored volumes take their full logical size.** The 50 GB MinIO volume took 45 GB of disk until
  its restore snapshot was removed and trimmed twice (see step 6). Leave room for it.
- **Velero reports `PartiallyFailed`** for every namespace holding custom resources whose CRDs are not
  installed (cert-manager, Kyverno reports, VSO, ServiceMonitors). Read the errors; those are expected.
- **`longhorn-replicated` volumes are `degraded` on one node.** They still attach. A second node
  rebuilds the replica.
- **Vault's unseal uses the live KMS Worker**, and shares its rate limit (20 requests / 10 s per IP)
  with the live Vault when both run from the same address.

## Never restore

`argocd`, `cloudflared`, `cloudflared-friend`, `tailscale`, `monitoring`, `gitea-runners`,
`cert-manager`, `kyverno`, `velero`, `longhorn-system`, `kube-system`. They act on the outside world
(tunnels, the tailnet, Discord, Git write-back) or hold read-write R2 credentials. Restore by
namespace allowlist, never the whole backup.

## Steps

### 1. Download the buckets

On the workstation, with the `ws` age key. The credentials stay in environment variables:

```
F=nixos/secrets/r2-backup.yaml
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
  RCLONE_CONFIG_R2_ENDPOINT=https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$(sops decrypt --extract '["r2-backup"]["access-key-id"]' $F)"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$(sops decrypt --extract '["r2-backup"]["secret-access-key"]' $F)"
d=~/homelab-restore-test; mkdir -p -m 700 $d/share/r2
for b in homelab-velero homelab-k3s homelab-longhorn; do
  rclone copy r2:$b $d/share/r2/$b --transfers 32 && rclone check r2:$b $d/share/r2/$b
done
```

This copy holds every Secret in the cluster in plain text. Delete it when done.

The VM restores from this copy instead of from R2. Longhorn writes lock files into the backup store
during a restore, so a read-only token fails, and a read-write one would let the restore change the
real backups.

### 2. Start the isolated VM

```
ssh-keygen -q -t ed25519 -N '' -f $d/key && cp $d/key.pub $d/share/ssh.pub
nixos/restore-test/run.sh $d/share          # leave running
V() { ssh -F /dev/null -i $d/key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 2222 root@127.0.0.1 "$@"; }
```

`run.sh` runs qemu inside a pasta network namespace and loads `fw.nft` first, which drops
everything to private, tailnet and multicast ranges. Check from inside that `192.168.1.31:6443`,
`192.168.1.25:443`, `192.168.1.1:80` and the tailnet are blocked and `kms.thanaspapa.com:443` is
reachable. The VM's node is named `cachyos` because Vault is pinned to it. At boot the
`backup-copy` unit copies the buckets to `/var/lib/s3` and serves them over S3 at
`http://10.0.2.15:9000` (access key and secret `restore-test`).

### 3. Check the k3s datastore copy

Inside the VM, with k3s stopped:

```
systemctl stop k3s; d=/var/lib/ds; mkdir -p $d/x $d/server/db
tar --zstd -xf /restore/r2/homelab-k3s/k3s-*.tar.zst -C $d/x && cp $d/x/state.db $d/server/db/
k3s server --data-dir $d --disable-agent --secrets-encryption --token-file $d/x/token \
  --https-listen-port 7443 --disable-scheduler --disable-controller-manager --disable-cloud-controller \
  --disable=traefik,servicelb,metrics-server,local-storage &
kubectl --kubeconfig $d/server/cred/admin.kubeconfig --server https://127.0.0.1:7443 get secrets -A
kill %1; rm -rf $d; systemctl start k3s
```

The token decrypts the secrets-encryption key stored in the datastore. Without the token the
Secrets are unreadable.

### 4. Longhorn, snapshot controller and Velero

Render values from the repo on the workstation. Longhorn's `Application` uses `sources:`, so its
values are at `.spec.sources[0]`. Reading `.spec.source` gives `null`, and Longhorn installs with no
backup target. The workstation has no `yq`; use `alias yq='nix shell nixpkgs#yq-go -c yq'`.

```
yq '.spec.sources[0].helm.valuesObject | .extraObjects |= map(select(.kind != "RecurringJob"))' \
  clusters/gentoo/apps/infra/longhorn.yaml > longhorn.yaml
yq '.configuration.backupStorageLocation[0].config.s3Url="http://10.0.2.15:9000"
  | .configuration.backupStorageLocation[0].accessMode="ReadOnly"
  | .schedules={} | .metrics.serviceMonitor.enabled=false' apps/velero/values.yaml > velero.yaml
kubectl kustomize apps/snapshot-controller > snapshot.yaml
```

The filter leaves out the `RecurringJob`: on a new cluster Helm would apply it before its CRD exists, and fail.

In the VM: apply the snapshot CRDs, wait for `Established`, then the rest of `snapshot.yaml`.
Create `longhorn-system/longhorn-backup-credential` (`AWS_ACCESS_KEY_ID`,
`AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINTS=http://10.0.2.15:9000`) and
`velero/velero-r2-credentials` (key `cloud`, an AWS credentials file), then
`helm install longhorn` (chart v1.11.1) and `helm install velero` (chart 12.2.5). Check
`kubectl -n longhorn-system get backupvolumes.longhorn.io` lists 8 volumes and
`kubectl -n velero get backups.velero.io` lists the backup.

### 5. Vault

```
vl() { kubectl -n velero exec deploy/velero -c velero -- /velero "$@"; }
X=ephemeralreports.reports.kyverno.io,policyreports.wgpolicyk8s.io,servicemonitors.monitoring.coreos.com,podmonitors.monitoring.coreos.com,certificaterequests.cert-manager.io,events,events.events.k8s.io
vl restore create r-vault --from-backup <backup> --include-namespaces vault --exclude-resources $X --wait
kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json
```

Expect `sealed: false`, `type: awskms`. The restored `vault-kms-credentials` Secret is enough to
unseal; on a rebuilt cachyos sops-nix renders it too. To compare with live, list mounts, auth
methods and policies, walk every KV path, and compare a SHA-256 of each secret's data. Pass the
root token through `kubectl exec -i` stdin, never as an argument.

### 6. Object storage and Zot

**Backups from 2026-12-15 16:23 UTC or later hold RustFS.** This path has not been tested yet. Vault must be
running and unsealed first (step 5), because RustFS's encryption keys are in its Transit engine.

```
vl restore create r-rustfs --from-backup <backup> --include-namespaces rustfs,registry --exclude-resources $X --wait
```

RustFS is ready when `kubectl -n rustfs rollout status deploy/rustfs` returns. It looks up Authentik only at
startup, so restart it once Authentik runs if you need the console's Authentik login. Then go to "For Zot" below.

**The backup from 2026-12-14 holds MinIO**, with the Postgres archive as it was then. Import the two MinIO images
first (see above). Then:

```
vl restore create r-minio --from-backup <backup> --include-namespaces minio,registry --exclude-resources $X --wait
```

The MinIO volume restore takes about 10 minutes for 45 GB. Once MinIO runs, reclaim the space:
delete the volume's only snapshot through the Longhorn API (`action=snapshotDelete`; it is marked
removed), then on the node run `fstrim -m 64M <globalmount>` followed by `fstrim <globalmount>`.
That took the volume from 45.3 GB to 8.7 GB.

For Zot: remove `http.auth.openid` from `zot-config` if Authentik is not running, restart it, and give
containerd the registry. Write `/etc/rancher/k3s/registries.yaml` with a mirror for
`registry.gentoo.lan` and the `username`/`password` from the restored `registry/zot-auth` Secret.
Set `ca_file: /etc/rancher/k3s/certs/gentoo-internal-ca.crt`, a copy of
`nixos/assets/gentoo-internal-ca.crt` (the same CA as `ca.crt` in `registry/registry-gentoo-lan-tls`).
Write the file with `jq` from the Secret, mode 600, so the password never reaches the terminal. Then restart k3s. `registry.gentoo.lan` must resolve to the
node running Traefik.

### 7. Gitea repositories

```
kubectl create ns gitea
vl restore create r-gitea --from-backup <backup> --include-namespaces gitea --include-resources persistentvolumeclaims,persistentvolumes --wait
```

The claim binds when a pod uses it (`WaitForFirstConsumer`). Mount it read-only in a pod and run
`git fsck --full` on each `/data/git/gitea-repositories/*/*.git` (set `safe.directory '*'`). Gitea
itself is not started here: it could send webhooks, mail or mirror pushes.

### 8. Postgres

This step needs internet access, but not RustFS, Vault or Velero: it reads the live archive in R2.

Install cert-manager (chart v1.20.2, values from `.spec.source.helm.valuesObject` of its `Application`), CNPG (chart 0.28.2, defaults)
and the Barman plugin (`kubectl apply --server-side -f apps/cnpg-barman-plugin/manifest.yaml`). Then:

```
kubectl create ns databases
yq 'del(.spec.retentionPolicy)' apps/postgres/objectstore-r2.yaml | kubectl apply -f -
kubectl apply -f - <<'Y'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: postgres-ha
  namespace: databases
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:16.10-standard-bookworm
  postgresql:
    parameters:
      max_connections: "200"
  storage:
    size: 20Gi
  bootstrap:
    recovery:
      source: origin
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: postgres-ha-r2
          serverName: postgres-ha
Y
```

The store needs the Secret `databases/postgres-r2-credentials` (`ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`).
Create it from Vault's `secret/postgres/r2`. If Vault is gone, use the Secret in a Velero backup taken
after 2026-12-15, or create a new token for the bucket in the Cloudflare dashboard.

This is the tested minimum. Take the image and `max_connections` from `apps/postgres/cluster.yaml` if they
have changed. To bring back the real cluster, use that file with the same `bootstrap` and
`externalClusters`; it also needs its TLS and role Secrets.

The cluster has no WAL archiver and the store has no retention policy, so a test can't write to the
live archive or expire anything in it. Keep it that way. Before the cluster becomes the real database
again, give it a new `serverName` for archiving, or CNPG refuses because the archive is not empty.

The test on 2026-12-15 stopped at a named point. To do that, add `recoveryTarget` under `.spec.bootstrap.recovery`. A `targetName` also
needs `backupID`, the name of a folder under `ha-cluster/postgres-ha/base/` that is older than the point.

**After pointing Postgres at a new, empty archive**, run `CHECKPOINT;` on the primary and then on every
standby before the first base backup. A backup taken from a standby starts at that standby's last
checkpoint. If that is older than the switch, the backup says `completed` but its first WAL file is
only in the old archive, and the restore fails with `WAL not found`. This happened on 2026-12-15.
Check that the `begin_wal` file named in `backup.info` exists under `wals/`.

#### Database passwords after a restore

Not tested. If Postgres or Vault comes back from an older point than the other, Vault's passwords no longer match
those in Postgres. Postgres keeps running, but applications can't log in. With both of them running:

1. On the primary, as `postgres`, run `external/vault/postgres-vault-role.sql`, then set any new password for the
   role `vault`.
2. Write that password to Vault: `database/config/postgres-ha`, field `password`. Then call
   `database/rotate-root/postgres-ha`, so only Vault knows it.
3. Call `database/rotate-role/<name>` for `authentik`, `gitea`, `programmingclub` and `spyal`.
4. Force a sync of all five:
   `kubectl -n <ns> annotate vaultdynamicsecret <ns>-db vso.secrets.hashicorp.com/force-sync=$(date +%s) --overwrite`
5. Drop temporary chess users left from before (`v-kubernet-chess-*`), except the current one.

### 9. Clean up

Stop the VM, then delete `~/homelab-restore-test` (the VM disk, the bucket copy, the throwaway key,
and the row-count baseline).
