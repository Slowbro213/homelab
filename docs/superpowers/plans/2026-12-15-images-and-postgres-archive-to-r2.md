# Images and Postgres Archive to R2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep copies of the object-storage images in R2, and have Postgres archive straight to R2 with a tested restore and working alerts.

**Architecture:** Two new private R2 buckets come from Terraform. A throwaway CloudNativePG cluster in the isolated VM proves that Barman can back up to, restore from and delete from R2. Only then does the live cluster switch to a second `ObjectStore`, with MinIO's archive left in place for rollback.

**Tech Stack:** Terraform (cloudflare provider 5.30), CloudNativePG 1.29.1 (chart 0.28.2), plugin-barman-cloud v0.13.0 (Barman 3.19.1), Vault 1.21.2 with VSO, kube-prometheus-stack, skopeo, wrangler.

**Spec:** [Replace MinIO with RustFS](../specs/2026-12-15-minio-to-rustfs-design.md), phases 1 and 2. Phases 3 to 5 get their own plan after this one, because phase 2's result decides whether Postgres also has to move to RustFS.

## Global Constraints

- Pushing to `main` deploys everything except `nixos/` and `external/`.
- No secret value in Git or in command arguments. Never `sops -d` to stdout.
- No comments in new repository files; reasons go in commit messages. No `Co-Authored-By` trailer.
- Terraform: plan to a file, read it for replace/destroy, apply that file. Run a plan before changing anything.
- Never touch the `curepharm*` resources or the `homelab-tfstate` bucket.
- R2 endpoint: `https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com`.
- No trailing slash in `destinationPath`. It doubles the slash in object keys and once broke every retention sweep.
- The VM never gets a credential for the live cluster or for any bucket except `homelab-postgres`.
- Don't delete `~/homelab-images/` or anything in MinIO. MinIO's archive is the rollback.
- `kubectl` uses full resource names: `backups.postgresql.cnpg.io`, never `backup`.

**Executed 2026-12-15.** Two steps below are wrong as written: the first base backup (Task 5, step 4) needs
a `CHECKPOINT` on every instance first, and `targetName` (Task 6, step 2) also needs a `backupID`. The
runbook has the corrected versions.

## Findings that refine the spec

- **The R2 part-size problem doesn't affect gzip.** This plan first assumed it did and included
  `--min-chunk-size=1GB`. Task 3's control backup succeeded in 16 equal parts: with gzip, Python's tar
  writer passes Barman exact 64 KiB blocks. From the code, only `snappy` and `lz4` would give uneven parts (not tested). The flag was
  dropped, and Task 3 step 5 was skipped.
- **WAL files are not affected.** They are 16 MB at most and are uploaded in equal parts.
- **The archiving alert uses the number of WAL files waiting, on the primary only.** It catches an archive that hangs as well as one that fails, and ignores the standbys.
- **One alert is added to the spec's two:** no base backup for three days. Backups run every two days.
- **CNPG's PodMonitor has no owner reference,** so CNPG won't delete it when monitoring is turned off in the `Cluster`. Ours uses the same name, and Argo CD adopts it.
- **RustFS images are pinned to the `linux/amd64` manifest digest,** not the multi-platform one, so that an image imported from a file matches the pin.

## Files

| File | Change |
| --- | --- |
| `external/cloudflare/r2.tf` | Buckets `homelab-images`, `homelab-postgres` |
| `apps/postgres/podmonitor.yaml` | New: lets Prometheus scrape Postgres |
| `apps/postgres/cluster.yaml` | CNPG's own PodMonitor off; later, the archive switch |
| `apps/postgres/objectstore-r2.yaml` | New: the R2 archive |
| `apps/postgres/kustomization.yaml` | Both new files |
| `apps/monitoring/config/prometheus-rule-postgres.yaml` | New: three critical alerts |
| `apps/monitoring/config/kustomization.yaml` | The new rule file |
| `apps/secrets/vault-sync/static-secrets.yaml` | `postgres-r2-credentials` |
| `apps/security-baseline/network-policies/databases.yaml` | Egress to Cloudflare on 443 |
| `docs/runbooks/restore-from-r2.md`, `CLAUDE.md`, `docs/roadmap.md`, the spec | Updated in the task that makes them wrong |

---

### Task 1: Image copies in R2

**Files:** Modify `external/cloudflare/r2.tf`

**Produces:**
- Buckets `homelab-images` and `homelab-postgres`.
- `$SP/env.sh`, which every later command block loads first. Shell variables don't survive between commands.

- [x] **Step 1: Write the helpers**

`SP` is the session's scratchpad directory. If a different session runs this plan, replace that path
everywhere in this file first.

```bash
SP=/tmp/claude-1000/s/292959094318/scratchpad; mkdir -p -m 700 $SP
cat > $SP/env.sh <<EOF
SP=$SP
EOF
cat >> $SP/env.sh <<'EOF'
REPO=/home/slowking/Github/homelab
D=/home/slowking/homelab-r2-proof
R2=https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
export CONTAINERS_REGISTRIES_CONF=$SP/registries.conf
K() { ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "$@"; }
V() { ssh -F /dev/null -i $D/key -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p 2222 root@127.0.0.1 "$@"; }
r2() { AWS_ACCESS_KEY_ID=$(jq -r .accessKey $SP/r2.json) AWS_SECRET_ACCESS_KEY=$(jq -r .secretKey $SP/r2.json) AWS_DEFAULT_REGION=auto nix shell nixpkgs#awscli2 -c aws --endpoint-url $R2 "$@"; }
EOF
echo 'unqualified-search-registries = ["docker.io"]' > $SP/registries.conf
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; K 'kubectl get nodes'
```

Expected: both nodes `Ready`.

- [x] **Step 2: Check for drift**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO/external/cloudflare
sops exec-env ../secrets.yaml 'terraform plan -no-color' | tail -3
```

Expected: `No changes.` Otherwise stop and resolve the drift.

- [x] **Step 3: Add the buckets**

In `external/cloudflare/r2.tf`:

```hcl
  backup_buckets = {
    homelab-velero   = null
    homelab-longhorn = null
    homelab-k3s      = 90
    homelab-images   = null
    homelab-postgres = null
  }
```

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO/external/cloudflare
sops exec-env ../secrets.yaml 'terraform plan -no-color -out=tfplan' | grep -E '^  #|^Plan'
```

Expected: four resources created, `Plan: 4 to add, 0 to change, 0 to destroy.` Then:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO/external/cloudflare
sops exec-env ../secrets.yaml 'terraform apply -no-color tfplan' | tail -2
cd $REPO && git add external/cloudflare/r2.tf && git commit -m "external: R2 buckets for images and the Postgres archive" && git push
```

- [x] **Step 4: Export the RustFS images**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd ~/homelab-images
cat > $SP/export.sh <<'EOF'
set -euo pipefail
x() { skopeo copy -q --preserve-digests "docker://docker.io/$1@$3" "oci-archive:$4:docker.io/$1:$2"; }
x rustfs/rustfs 1.0.7 sha256:d56a18b722567850f35bb11f9767d145809e5a98548d4fd3b20fd77318db8774 rustfs-1.0.7.oci.tar
x rustfs/rc v0.1.38 sha256:45783de178318fc3cd6d622c376a0ab8952ffc135075d6ae583b8b3d028ba5ee rustfs-rc-v0.1.38.oci.tar
x library/busybox stable sha256:b7f3d86d6e84fc17718c48bcde1450807faa2d56704205c697b4bd5df7b9e29f busybox-stable-b7f3d86d.oci.tar
EOF
nix shell nixpkgs#skopeo -c bash $SP/export.sh
sha256sum rustfs-1.0.7.oci.tar rustfs-rc-v0.1.38.oci.tar busybox-stable-b7f3d86d.oci.tar >> SHA256SUMS
sha256sum -c SHA256SUMS
for f in rustfs-*.tar busybox-*.tar; do tar xOf $f index.json | jq -r '.manifests[]|.digest'; done
```

Expected: five `OK` lines, and the same three digests as in `export.sh`.

- [x] **Step 5: Upload and compare**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; export CLOUDFLARE_ACCOUNT_ID=78672f558d5cdf011519e9dc5f777314
cat > $SP/upload.sh <<'EOF'
set -euo pipefail
mkdir -p "$SP/img-check"
for f in SHA256SUMS *.oci.tar; do
  npx --yes wrangler@4 r2 object put "homelab-images/$f" --file "$f" --remote >/dev/null
  npx --yes wrangler@4 r2 object get "homelab-images/$f" --file "$SP/img-check/$f" --remote >/dev/null
done
EOF
cd ~/homelab-images && SP=$SP sops exec-env $REPO/external/secrets.yaml "bash $SP/upload.sh"
cd $SP/img-check && sha256sum -c SHA256SUMS && cmp SHA256SUMS ~/homelab-images/SHA256SUMS
```

Expected: five `OK` lines from the downloaded copies, and no output from `cmp`.

- [x] **Step 6: Start the VM**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; mkdir -p -m 700 $D/share/r2
ssh-keygen -q -t ed25519 -N '' -f $D/key && cp $D/key.pub $D/share/ssh.pub
$REPO/nixos/restore-test/run.sh $D/share
```

Run `run.sh` in the background and leave it running. Once `V true` succeeds:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'kubectl wait --for=condition=Ready node/cachyos --timeout=300s
for t in 192.168.1.31/6443 192.168.1.25/443 192.168.1.1/80; do timeout 5 bash -c "</dev/tcp/$t" 2>/dev/null && echo "OPEN $t" || echo "blocked $t"; done
timeout 5 bash -c "</dev/tcp/78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com/443" && echo "R2 reachable"'
```

Expected: node ready, three `blocked` lines, `R2 reachable`. Any `OPEN` line means the isolation failed: stop the VM.

- [x] **Step 7: Run the images from the downloaded files**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
for f in $SP/img-check/*.oci.tar; do V 'cat > /root/i.tar && k3s ctr -n k8s.io images import --digests /root/i.tar' < $f; done
cat > $SP/img-pods.sh <<'EOF'
run() { kubectl run "$1" --image="$2" --image-pull-policy=Never --restart=Never --command -- "${@:3}"; }
run minio quay.io/minio/minio:RELEASE.2024-12-18T13-15-44Z minio --version
run mc quay.io/minio/mc:RELEASE.2024-11-21T17-21-54Z mc --version
run rustfs docker.io/rustfs/rustfs@sha256:d56a18b722567850f35bb11f9767d145809e5a98548d4fd3b20fd77318db8774 rustfs --version
run rc docker.io/rustfs/rc@sha256:45783de178318fc3cd6d622c376a0ab8952ffc135075d6ae583b8b3d028ba5ee rc --version
run busybox docker.io/library/busybox@sha256:b7f3d86d6e84fc17718c48bcde1450807faa2d56704205c697b4bd5df7b9e29f true
sleep 20; kubectl get pods
EOF
V bash -s < $SP/img-pods.sh
```

Expected: five pods `Completed`. `imagePullPolicy: Never` means they can only have come from the files. If a digest-pinned pod reports `ErrImageNeverPull`, add the missing name with `k3s ctr -n k8s.io images tag <imported name> <name@digest>`, and put that command in the runbook.

- [x] **Step 8: Clean up and record**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; V 'kubectl delete pod minio mc rustfs rc busybox; rm /root/i.tar'; rm -r $SP/img-check
```

In `docs/runbooks/restore-from-r2.md`, replace the MinIO images bullet under "Things that will bite" with:

```markdown
- **MinIO's images are no longer published.** Both tags return 401 on quay.io and Docker Hub. Copies
  are in the R2 bucket `homelab-images` and in `~/homelab-images/` on the workstation, next to the
  RustFS images and a `SHA256SUMS`. Download them from the Cloudflare dashboard or with
  `wrangler r2 object get homelab-images/<file> --file <file> --remote`, and import them with
  `k3s ctr -n k8s.io images import --digests <file>` before restoring the `minio` namespace.
```

In `CLAUDE.md`, replace "The copies are the nodes' containerd caches and `~/homelab-images/` on the workstation." with "Copies are in the R2 bucket `homelab-images` and in `~/homelab-images/` on the workstation." Add a project-log entry to the spec, commit and push.

**Gate (phase 1):** downloaded checksums match, and all five images run from the files.

---

### Task 2: Postgres metrics and alerts

**Files:** Create `apps/postgres/podmonitor.yaml`, `apps/monitoring/config/prometheus-rule-postgres.yaml`. Modify `apps/postgres/cluster.yaml`, both `kustomization.yaml` files.

**Produces:** alerts `PostgresWALArchivingStalled`, `PostgresBaseBackupStale`, `PostgresMetricsMissing`. Task 6 relies on the first.

- [x] **Step 1: Confirm the gap**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
cat > $SP/prom.sh <<'EOF'
. "$(dirname "$0")/env.sh"
K "kubectl -n monitoring exec -i prometheus-monitoring-kube-prometheus-prometheus-0 -c prometheus -- promtool query instant http://localhost:9090 '$1'"
EOF
bash $SP/prom.sh 'count(cnpg_pg_replication_in_recovery)'
```

Expected: no output.

- [x] **Step 2: Write the rules**

`apps/monitoring/config/prometheus-rule-postgres.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: postgres
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: postgres
      rules:
        - alert: PostgresWALArchivingStalled
          expr: |
            max by (namespace, pod) (cnpg_collector_pg_wal_archive_status{value="ready"}) > 0
            and on (namespace, pod)
            cnpg_pg_replication_in_recovery == 0
          for: 30m
          labels:
            severity: critical
          annotations:
            summary: "Postgres has not been able to archive its WAL for 30 minutes"
            description: "Changes since then exist only on the database volumes, which fill up if this lasts for days. Read the `plugin-barman-cloud` container's log on {{ $labels.pod }}, and check the internet connection."
        - alert: PostgresBaseBackupStale
          expr: |
            time() - max(barman_cloud_cloudnative_pg_io_last_available_backup_timestamp) > 259200
            or
            absent(barman_cloud_cloudnative_pg_io_last_available_backup_timestamp)
          for: 1h
          labels:
            severity: critical
            namespace: databases
          annotations:
            summary: "No successful Postgres base backup in the last 3 days"
            description: "Run `kubectl -n databases get backups.postgresql.cnpg.io` and read the newest one's error. If R2 rejects the upload parts, the compressed backup has outgrown `--min-chunk-size` in `apps/postgres/objectstore-r2.yaml`."
        - alert: PostgresMetricsMissing
          expr: absent(cnpg_pg_replication_in_recovery{namespace="databases"} == 0)
          for: 15m
          labels:
            severity: critical
            namespace: databases
          annotations:
            summary: "No Postgres primary is reporting metrics"
            description: "Either the cluster has no primary or Prometheus cannot scrape it. The other Postgres alerts cannot fire while this lasts."
```

Add `  - prometheus-rule-postgres.yaml` after `prometheus-rule-backup.yaml` in `apps/monitoring/config/kustomization.yaml`.

- [x] **Step 3: Test the rules**

`$SP/rules-test.yaml`. These cases passed on 2026-12-15 against the same expressions:

```yaml
rule_files: [rules.yaml]
evaluation_interval: 1m
tests:
  - interval: 1m
    name: a stalled primary fires, a standby does not
    input_series:
      - {series: 'cnpg_collector_pg_wal_archive_status{value="ready",namespace="databases",pod="p"}', values: '0x9 1+1x60'}
      - {series: 'cnpg_collector_pg_wal_archive_status{value="ready",namespace="databases",pod="s"}', values: '5x70'}
      - {series: 'cnpg_pg_replication_in_recovery{namespace="databases",pod="p"}', values: '0x70'}
      - {series: 'cnpg_pg_replication_in_recovery{namespace="databases",pod="s"}', values: '1x70'}
    promql_expr_test:
      - expr: ALERTS{alertname="PostgresWALArchivingStalled",alertstate="firing"}
        eval_time: 35m
        exp_samples: []
      - expr: count by (pod) (ALERTS{alertname="PostgresWALArchivingStalled",alertstate="firing"})
        eval_time: 45m
        exp_samples: [{labels: '{pod="p"}', value: 1}]
  - interval: 1m
    name: normal archiving never fires
    input_series:
      - {series: 'cnpg_collector_pg_wal_archive_status{value="ready",namespace="databases",pod="p"}', values: '0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1 0 0 0 1'}
      - {series: 'cnpg_pg_replication_in_recovery{namespace="databases",pod="p"}', values: '0x60'}
    promql_expr_test:
      - expr: ALERTS{alertname=~"PostgresWAL.*|PostgresMetrics.*"}
        eval_time: 40m
        exp_samples: []
  - interval: 1h
    name: old backup and missing primary
    input_series:
      - {series: 'barman_cloud_cloudnative_pg_io_last_available_backup_timestamp{pod="p"}', values: '0x100'}
      - {series: 'cnpg_pg_replication_in_recovery{namespace="databases",pod="s"}', values: '1x100'}
    promql_expr_test:
      - expr: count(ALERTS{alertname="PostgresBaseBackupStale",alertstate="firing"})
        eval_time: 71h
        exp_samples: []
      - expr: count(ALERTS{alertname="PostgresBaseBackupStale",alertstate="firing"})
        eval_time: 75h
        exp_samples: [{labels: '{}', value: 1}]
      - expr: count(ALERTS{alertname="PostgresMetricsMissing",alertstate="firing"})
        eval_time: 2h
        exp_samples: [{labels: '{}', value: 1}]
```

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
nix shell nixpkgs#yq-go -c yq .spec $REPO/apps/monitoring/config/prometheus-rule-postgres.yaml > $SP/rules.yaml
cd $SP && nix shell nixpkgs#prometheus.cli -c promtool test rules rules-test.yaml
```

Expected: `SUCCESS`.

- [x] **Step 4: Replace the PodMonitor**

`apps/postgres/podmonitor.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: postgres-ha
  namespace: databases
  labels:
    release: monitoring
spec:
  selector:
    matchLabels:
      cnpg.io/cluster: postgres-ha
      cnpg.io/podRole: instance
  podMetricsEndpoints:
    - port: metrics
```

Add `  - podmonitor.yaml` to `apps/postgres/kustomization.yaml`, and set `enablePodMonitor: false` in `apps/postgres/cluster.yaml`.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO
for d in apps/postgres apps/monitoring/config; do kubectl kustomize $d | K 'kubectl apply --dry-run=server --server-side --force-conflicts -f -' | grep -iE 'error|invalid|podmonitor|rule.*postgres'; done
```

Expected: the PodMonitor and the rule are listed, with no error.

- [x] **Step 5: Deploy and check**

Commit (`monitoring: scrape Postgres and alert on its backups`; the body says CNPG's PodMonitor lacked the label Prometheus requires), and push. After Argo CD syncs:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
K 'kubectl -n argocd get app cnpg-cluster -o jsonpath="{.status.sync.status} {.status.health.status}{\"\n\"}"; kubectl -n databases get podmonitor,pods'
bash $SP/prom.sh 'up{namespace="databases"}'
bash $SP/prom.sh 'ALERTS{alertname=~"Postgres.*"}'
```

Expected: `Synced Healthy`, one PodMonitor, no pod restarted, three `up` series with value 1, no alerts.

---

### Task 3: Prove Barman works with R2

Nothing in this task touches the live cluster.

**Files:** none in the repo

**Produces:**
- `$SP/r2.json` (mode 600): `{"accessKey": "...", "secretKey": "..."}` for `homelab-postgres`. Tasks 4 to 6 use it.
- The proven `ObjectStore` settings that Task 4 copies.

- [x] **Step 1: Create the token**

In the Cloudflare dashboard, in the owner's browser session: R2 → Manage API tokens → Create Account API token. Name `homelab-postgres`, permission Object Read & Write, only the bucket `homelab-postgres`, no expiry. Write the two values to `$SP/r2.json` with `umask 077`. Then check its scope:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
echo ok > $SP/t; r2 s3 cp $SP/t s3://homelab-postgres/t && r2 s3 rm s3://homelab-postgres/t
r2 s3 ls s3://homelab-k3s 2>&1 | tail -1
```

Expected: upload and delete succeed, and listing `homelab-k3s` is `AccessDenied`.

- [x] **Step 2: Install the operator and plugin in the VM**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'helm upgrade --install cert-manager cert-manager --repo https://charts.jetstack.io --version v1.20.2 -n cert-manager --create-namespace --set crds.enabled=true --wait
helm upgrade --install cnpg cloudnative-pg --repo https://cloudnative-pg.github.io/charts --version 0.28.2 -n cnpg-system --create-namespace --wait'
V 'kubectl apply --server-side -f -' < $REPO/apps/cnpg-barman-plugin/manifest.yaml
V 'kubectl -n cnpg-system wait --for=condition=Available deploy --all --timeout=300s; kubectl create ns proof'
jq '{apiVersion:"v1",kind:"Secret",metadata:{name:"r2",namespace:"proof"},stringData:{ACCESS_KEY_ID:.accessKey,ACCESS_SECRET_KEY:.secretKey}}' $SP/r2.json | V 'kubectl apply -f -'
```

- [x] **Step 3: Create a database with a large backup**

`$SP/proof.yaml`:

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: proof-store
  namespace: proof
spec:
  configuration:
    destinationPath: s3://homelab-postgres/proof
    endpointURL: https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
    s3Credentials:
      accessKeyId:
        name: r2
        key: ACCESS_KEY_ID
      secretAccessKey:
        name: r2
        key: ACCESS_SECRET_KEY
    wal:
      compression: gzip
    data:
      compression: gzip
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: r2-proof
  namespace: proof
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:16.10-standard-bookworm
  storage:
    size: 20Gi
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      enabled: true
      isWALArchiver: true
      parameters:
        barmanObjectName: proof-store
```

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'kubectl apply -f -' < $SP/proof.yaml
V 'kubectl -n proof wait --for=condition=Ready cluster/r2-proof --timeout=600s'
cat > $SP/fill.sql <<'EOF'
CREATE TABLE payload AS SELECT g AS id, md5(random()::text)||md5(random()::text)||md5(random()::text)||md5(random()::text) AS body FROM generate_series(1,4000000) g;
CHECKPOINT;
EOF
echo 'SELECT count(*), sum(hashtextextended(body,0)) FROM payload;' > $SP/sum.sql
V 'kubectl -n proof exec -i r2-proof-1 -c postgres -- psql -U postgres -d app' < $SP/fill.sql
V 'kubectl -n proof exec -i r2-proof-1 -c postgres -- psql -U postgres -d app -At' < $SP/sum.sql | tee $SP/sum-before
```

Expected: `SELECT 4000000`, and one line with the row count and checksum. Random data barely compresses, so the backup is several hundred MB.

- [x] **Step 4: Control: back up with today's settings**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
cat > $SP/backup.sh <<'EOF'
. "$(dirname "$0")/env.sh"
V "kubectl apply -f - <<Y
{apiVersion: postgresql.cnpg.io/v1, kind: Backup, metadata: {name: $1, namespace: proof}, spec: {method: plugin, cluster: {name: r2-proof}, pluginConfiguration: {name: barman-cloud.cloudnative-pg.io}}}
Y
for i in \$(seq 120); do p=\$(kubectl -n proof get backups.postgresql.cnpg.io $1 -o jsonpath='{.status.phase}'); case \$p in completed|failed) break;; esac; sleep 5; done
kubectl -n proof get backups.postgresql.cnpg.io $1 -o json | jq -c '.status|{phase,error,backupId}'"
EOF
bash $SP/backup.sh control
V 'kubectl -n proof logs r2-proof-1 -c plugin-barman-cloud --tail=400' | grep -iE 'InvalidPart|same length|same size|ERROR' | tail -3
```

Expected: `failed`, with an R2 error about part sizes. If it completes, R2 accepts uneven parts after all. Record that and continue; the next step is still needed as a test of the setting.

- [ ] **Step 5: Back up in a single part** (skipped, not needed)

Add to `spec.configuration.data` in `$SP/proof.yaml`:

```yaml
      additionalCommandArgs:
        - --min-chunk-size=1GB
```

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'kubectl apply -f -' < $SP/proof.yaml
bash $SP/backup.sh single-part
r2 s3api list-objects-v2 --bucket homelab-postgres --prefix proof/r2-proof/base/ --query 'Contents[].[Key,Size,ETag]' --output text
```

Expected: `completed`, and a `data.tar.gz` of several hundred MB whose ETag ends in `-1`: one part.

- [x] **Step 6: Restore it, including newer WAL**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
cat > $SP/more.sql <<'EOF'
INSERT INTO payload SELECT g, md5(g::text) FROM generate_series(4000001,4100000) g;
SELECT pg_switch_wal();
EOF
V 'kubectl -n proof exec -i r2-proof-1 -c postgres -- psql -U postgres -d app' < $SP/more.sql
V 'kubectl -n proof exec -i r2-proof-1 -c postgres -- psql -U postgres -d app -At' < $SP/sum.sql | tee $SP/sum-before
sleep 60
cat > $SP/restore.yaml <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: r2-restored
  namespace: proof
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:16.10-standard-bookworm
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
          barmanObjectName: proof-store
          serverName: r2-proof
EOF
V 'kubectl apply -f -' < $SP/restore.yaml
V 'kubectl -n proof wait --for=condition=Ready cluster/r2-restored --timeout=1200s'
V 'kubectl -n proof exec -i r2-restored-1 -c postgres -- psql -U postgres -d app -At' < $SP/sum.sql | diff - $SP/sum-before && echo IDENTICAL
```

Expected: `IDENTICAL`, with 4,100,000 rows. The last 100,000 came only from WAL.

- [x] **Step 7: Delete an expired backup**

This runs the same binary and version the plugin uses for retention.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
bash $SP/backup.sh second
cat > $SP/expire.yaml <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: expire
  namespace: proof
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: expire
          image: ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar:v0.13.0
          command:
            - barman-cloud-backup-delete
            - --endpoint-url=https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
            - --cloud-provider=aws-s3
            - --retention-policy=REDUNDANCY 1
            - s3://homelab-postgres/proof
            - r2-proof
          env:
            - name: AWS_ACCESS_KEY_ID
              valueFrom: {secretKeyRef: {name: r2, key: ACCESS_KEY_ID}}
            - name: AWS_SECRET_ACCESS_KEY
              valueFrom: {secretKeyRef: {name: r2, key: ACCESS_SECRET_KEY}}
EOF
V 'kubectl apply -f -; kubectl -n proof wait --for=condition=Complete job/expire --timeout=300s; kubectl -n proof logs job/expire' < $SP/expire.yaml
r2 s3api list-objects-v2 --bucket homelab-postgres --prefix proof/r2-proof/base/ --query 'Contents[].Key' --output text | tr '\t' '\n'
```

Expected: the Job completes and only the newest backup's files are listed.

- [x] **Step 8: Decide**

| Result | Next |
| --- | --- |
| Steps 5, 6 and 7 passed | Continue to Task 4 with these settings |
| Restore or delete failed with a checksum or `Content-MD5` error | Set `AWS_REQUEST_CHECKSUM_CALCULATION` and `AWS_RESPONSE_CHECKSUM_VALIDATION` to `when_required` in `spec.instanceSidecarConfiguration.env` of the store and in the Job. Repeat from step 5. If it passes, Task 4's `ObjectStore` gets the same block |
| Still failing | Repeat from step 2 with plugin v0.16.0 in the VM. If that passes, upgrading the live plugin becomes its own commit before Task 4 |
| Still failing | Stop. Record it in the spec and report to the owner: Postgres stays on MinIO and later moves to RustFS |

- [x] **Step 9: Clean up**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'kubectl delete ns proof'
r2 s3 rm --recursive --only-show-errors s3://homelab-postgres/proof/
r2 s3api list-objects-v2 --bucket homelab-postgres --query KeyCount
```

Expected: `0`. Record the results in the spec's log and commit. Leave the VM for Task 6, or stop it with `V poweroff`; its disk is kept.

---

### Task 4: Credential, network access and store on the live cluster

Nothing uses these until Task 5.

**Files:** Create `apps/postgres/objectstore-r2.yaml`. Modify `apps/postgres/kustomization.yaml`, `apps/secrets/vault-sync/static-secrets.yaml`, `apps/security-baseline/network-policies/databases.yaml`.

**Produces:** `ObjectStore` `postgres-ha-r2` and Secret `postgres-r2-credentials` (keys `ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`) in `databases`.

- [x] **Step 1: Open a tunnel to Vault**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
cat > $SP/vault-tunnel.sh <<'EOF'
#!/usr/bin/env bash
exec ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -L 18200:127.0.0.1:18200 slowking@192.168.1.31 \
  'kubectl -n vault port-forward svc/vault-active 18200:8200 </dev/null'
EOF
cat > $SP/vault-api.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
REPO=/home/slowking/Github/homelab
method=$1 path=$2 body=${3:-}
tok=$(sed -n 's/^VAULT_ROOT_TOKEN=//p' "$REPO/.env"); tok=${tok%\"}; tok=${tok#\"}; tok=${tok%\'}; tok=${tok#\'}
args=(-sS --fail-with-body --cacert "$REPO/nixos/assets/gentoo-internal-ca.crt" --resolve vault-active.vault.svc:18200:127.0.0.1 -X "$method")
[ -z "$body" ] || args+=(-H 'Content-Type: application/json' --data-binary "@$body")
curl "${args[@]}" -H @<(printf 'X-Vault-Token: %s\n' "$tok") "https://vault-active.vault.svc:18200/v1/$path"
EOF
chmod 700 $SP/vault-*.sh
```

Start `$SP/vault-tunnel.sh` in the background. Then `$SP/vault-api.sh GET sys/seal-status | jq .sealed` prints `false`.

- [x] **Step 2: Store the credential and allow reading it**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
jq '{data: .}' $SP/r2.json | $SP/vault-api.sh POST secret/data/postgres/r2 - | jq .data.version
$SP/vault-api.sh GET sys/policies/acl/postgres | jq -r .data.policy > $SP/policy.hcl
grep -n path $SP/policy.hcl
printf '\npath "secret/data/postgres/r2" {\n  capabilities = ["read"]\n}\n' >> $SP/policy.hcl
jq -Rs '{policy: .}' $SP/policy.hcl > $SP/policy.json
$SP/vault-api.sh PUT sys/policies/acl/postgres $SP/policy.json
$SP/vault-api.sh GET sys/policies/acl/postgres | jq -r .data.policy | grep path
```

Expected: version `1`, and the old paths plus the new one.

- [x] **Step 3: Write the manifests**

Add after the `postgres-s3-credentials` document in `apps/secrets/vault-sync/static-secrets.yaml`:

```yaml
---
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultStaticSecret
metadata:
  name: postgres-r2-credentials
  namespace: databases
spec:
  type: kv-v2
  mount: secret
  path: postgres/r2
  refreshAfter: 1h
  vaultAuthRef: vault
  destination:
    create: true
    name: postgres-r2-credentials
    overwrite: true
    transformation:
      excludeRaw: true
      excludes:
        - ".*"
      templates:
        ACCESS_KEY_ID:
          text: '{{- get .Secrets "accessKey" -}}'
        ACCESS_SECRET_KEY:
          text: '{{- get .Secrets "secretKey" -}}'
```

In `apps/security-baseline/network-policies/databases.yaml`, add to `allow-databases-egress` after the MinIO rule, which stays until MinIO is removed:

```yaml
    - to:
        - ipBlock:
            cidr: 173.245.48.0/20
        - ipBlock:
            cidr: 103.21.244.0/22
        - ipBlock:
            cidr: 103.22.200.0/22
        - ipBlock:
            cidr: 103.31.4.0/22
        - ipBlock:
            cidr: 141.101.64.0/18
        - ipBlock:
            cidr: 108.162.192.0/18
        - ipBlock:
            cidr: 190.93.240.0/20
        - ipBlock:
            cidr: 188.114.96.0/20
        - ipBlock:
            cidr: 197.234.240.0/22
        - ipBlock:
            cidr: 198.41.128.0/17
        - ipBlock:
            cidr: 162.158.0.0/15
        - ipBlock:
            cidr: 104.16.0.0/13
        - ipBlock:
            cidr: 104.24.0.0/14
        - ipBlock:
            cidr: 172.64.0.0/13
        - ipBlock:
            cidr: 131.0.72.0/22
      ports:
        - protocol: TCP
          port: 443
```

`apps/postgres/objectstore-r2.yaml`:

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: postgres-ha-r2
  namespace: databases
spec:
  retentionPolicy: "30d"
  configuration:
    destinationPath: s3://homelab-postgres/ha-cluster
    endpointURL: https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
    s3Credentials:
      accessKeyId:
        name: postgres-r2-credentials
        key: ACCESS_KEY_ID
      secretAccessKey:
        name: postgres-r2-credentials
        key: ACCESS_SECRET_KEY
    wal:
      compression: gzip
    data:
      compression: gzip
```

Add `  - objectstore-r2.yaml` to `apps/postgres/kustomization.yaml`.

- [x] **Step 4: Validate, deploy and check**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO
for d in apps/postgres apps/secrets/vault-sync apps/security-baseline; do kubectl kustomize $d | K 'kubectl apply --dry-run=server --server-side --force-conflicts -f - 2>&1' | grep -iE 'error|invalid|postgres-ha-r2|postgres-r2|databases-egress'; done
```

Expected: the three objects are listed, with no error. Commit (`postgres: R2 store, credential and egress`), and push. After the sync:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
K 'kubectl -n databases get secret postgres-r2-credentials -o json' | jq -c '.data|map_values(@base64d)|{accessKey:.ACCESS_KEY_ID,secretKey:.ACCESS_SECRET_KEY}' | cmp - <(jq -c '{accessKey,secretKey}' $SP/r2.json) && echo MATCH
K 'kubectl -n databases get objectstores.barmancloud.cnpg.io,pods'
```

Expected: `MATCH`, two stores, and no restarted pod.

---

### Task 5: Switch the live archive

**Files:** Modify `apps/postgres/cluster.yaml`

**Rollback:** revert the commit, then take a base backup into MinIO straight away, because its archive has a gap from the time spent on R2.

- [x] **Step 1: Check that the cluster is healthy**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
K 'kubectl -n databases get cluster postgres-ha; kubectl -n databases get backups.postgresql.cnpg.io --sort-by=.metadata.creationTimestamp | tail -2'
bash $SP/prom.sh 'ALERTS{alertname=~"Postgres.*"}'
```

Expected: 3 ready instances, the last backup completed, no alerts.

- [x] **Step 2: Switch**

In `apps/postgres/cluster.yaml`, set `barmanObjectName: postgres-ha-r2`. Commit (`postgres: archive to R2 instead of MinIO`) and push.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
K 'kubectl -n databases get cluster postgres-ha -o jsonpath="{.spec.plugins[0].parameters.barmanObjectName} {.status.phase}{\"\n\"}"; kubectl -n databases get pods'
```

Expected: `postgres-ha-r2 Cluster in healthy state`. If CNPG restarts the instances, it does so one at a time with a switchover, and applications reconnect. Wait until all three are ready.

- [x] **Step 3: Check that WAL reaches R2**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
P=$(K 'kubectl -n databases get cluster postgres-ha -o jsonpath="{.status.currentPrimary}"')
echo 'SELECT pg_switch_wal();' | K "kubectl -n databases exec -i $P -c postgres -- psql -U postgres -At"
sleep 60
echo "SELECT last_archived_wal, last_archived_time, last_failed_time FROM pg_stat_archiver;" | K "kubectl -n databases exec -i $P -c postgres -- psql -U postgres -At"
r2 s3api list-objects-v2 --bucket homelab-postgres --prefix ha-cluster/postgres-ha/wals/ --query 'Contents[-1].[Key,LastModified]' --output text
```

Expected: the newest object is the last archived WAL file, less than 10 minutes old. If archiving hasn't recovered after 10 minutes, roll back.

- [x] **Step 4: Take a base backup**

Until this completes, R2 can't restore anything.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
K 'kubectl apply -f - <<Y
{apiVersion: postgresql.cnpg.io/v1, kind: Backup, metadata: {name: first-r2-backup, namespace: databases}, spec: {method: plugin, cluster: {name: postgres-ha}, pluginConfiguration: {name: barman-cloud.cloudnative-pg.io}}}
Y
kubectl -n databases wait --for=jsonpath="{.status.phase}"=completed backups.postgresql.cnpg.io/first-r2-backup --timeout=900s'
r2 s3api list-objects-v2 --bucket homelab-postgres --prefix ha-cluster/postgres-ha/base/ --query 'Contents[].[Key,Size,ETag]' --output text
```

Expected: completed, with a `data.tar.gz` of about 56 MB uploaded in equal parts.

---

### Task 6: Prove the restore and the alert

**Files:** Modify `apps/security-baseline/network-policies/databases.yaml` (temporarily), `docs/runbooks/restore-from-r2.md`, `CLAUDE.md`, `docs/roadmap.md`, the spec

- [x] **Step 1: Mark a point and count the live rows**

Counts are taken before and after the restore point. Only tables that didn't change in between are compared.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
cat > $SP/counts.sql <<'EOF'
SELECT format('%s.%s.%s %s', current_database(), schemaname, relname, (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', schemaname, relname), false, true, '')))[1]::text) FROM pg_stat_user_tables ORDER BY 1;
EOF
cat > $SP/counts.sh <<'EOF'
. "$(dirname "$0")/env.sh"; run=$1 pod=$2
for db in $(echo 'SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1;' | $run "kubectl -n databases exec -i $pod -c postgres -- psql -U postgres -At"); do
  $run "kubectl -n databases exec -i $pod -c postgres -- psql -U postgres -d $db -At" < $SP/counts.sql
done
EOF
P=$(K 'kubectl -n databases get cluster postgres-ha -o jsonpath="{.status.currentPrimary}"')
bash $SP/counts.sh K $P > $SP/live-a
echo "SELECT pg_create_restore_point('r2-gate'); SELECT pg_switch_wal();" | K "kubectl -n databases exec -i $P -c postgres -- psql -U postgres -At"
bash $SP/counts.sh K $P > $SP/live-b
comm -12 <(sort $SP/live-a) <(sort $SP/live-b) > $SP/live-stable; wc -l $SP/live-a $SP/live-stable
```

Expected: about 370 tables, nearly all stable.

- [x] **Step 2: Restore that point in the VM**

Start the VM if it was stopped. The VM reads the real archive here. The restored cluster has no archiver, so it can't write to it.

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
V 'kubectl create ns databases'
jq '{apiVersion:"v1",kind:"Secret",metadata:{name:"postgres-r2-credentials",namespace:"databases"},stringData:{ACCESS_KEY_ID:.accessKey,ACCESS_SECRET_KEY:.secretKey}}' $SP/r2.json | V 'kubectl apply -f -'
nix shell nixpkgs#yq-go -c yq 'del(.spec.retentionPolicy)' $REPO/apps/postgres/objectstore-r2.yaml | V 'kubectl apply -f -'
cat > $SP/gate.yaml <<'EOF'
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
      recoveryTarget:
        targetName: r2-gate
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: postgres-ha-r2
          serverName: postgres-ha
EOF
V 'kubectl apply -f -' < $SP/gate.yaml
V 'kubectl -n databases wait --for=condition=Ready cluster/postgres-ha --timeout=1800s'
bash $SP/counts.sh V postgres-ha-1 | sort > $SP/restored
comm -23 $SP/live-stable $SP/restored
```

Expected: no output from the last command, so every stable table matches. The scheduled backup runs at 02:00 on odd days; don't let one start between steps 1 and 2, because a named target needs a base backup older than it.

- [x] **Step 3: Break archiving on purpose**

This sends one real critical alert to Discord. Delete the Cloudflare rule added in Task 4 from `databases.yaml`, commit as `test: block Postgres from R2 to check the archiving alert`, and push. Force a WAL file and wait 40 minutes:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
P=$(K 'kubectl -n databases get cluster postgres-ha -o jsonpath="{.status.currentPrimary}"')
echo 'SELECT pg_switch_wal();' | K "kubectl -n databases exec -i $P -c postgres -- psql -U postgres -At"
bash $SP/prom.sh 'ALERTS{alertname="PostgresWALArchivingStalled"}'
```

Expected: `pending` within minutes, then `firing` for the primary only, and a message in Discord. Databases keep working throughout.

- [x] **Step 4: Undo it**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; cd $REPO; git revert --no-edit HEAD && git push
```

After the sync:

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh
bash $SP/prom.sh 'cnpg_collector_pg_wal_archive_status{value="ready"}'
bash $SP/prom.sh 'ALERTS{alertname="PostgresWALArchivingStalled"}'
```

Expected: 0 files waiting on every instance, no alert, and a resolved message in Discord.

- [x] **Step 5: Clean up**

```bash
. /tmp/claude-1000/s/292959094318/scratchpad/env.sh; V poweroff || true
sleep 15; rm -rf $D; rm -f $SP/r2.json $SP/policy.* $SP/live-* $SP/restored
K 'kubectl -n databases delete backups.postgresql.cnpg.io first-r2-backup'
```

Deleting the `Backup` object leaves its data in R2. Stop the Vault tunnel.

- [x] **Step 6: Update the docs**

- `docs/runbooks/restore-from-r2.md`, step 8: use `barmanObjectName: postgres-ha-r2`. State that Postgres needs only its namespace's Secrets and internet access, not MinIO, and that the expected loss is about 5 minutes instead of a week. Remove "and Postgres's archive" from the MinIO images bullet, if it is still there.
- `CLAUDE.md`, Backups: Postgres is restored from `homelab-postgres` in R2; MinIO's copy of the archive stops at the switch and stays until MinIO is removed. Add "keep gzip" and "never add an expiry to `homelab-postgres`". Zot, but no longer the Postgres archive, lives in MinIO.
- `CLAUDE.md`, Alerting: one sentence on the three Postgres alerts.
- `docs/roadmap.md`: phases 1 and 2 done; next is the plan for the RustFS trial.
- The spec's project log: measured results, the date of the switch, and the earliest date MinIO may be removed (30 days later).

Commit as `docs: Postgres archives to R2` and push.

**Gate (phase 2):** every stable table matches live, WAL reached R2 within 10 minutes, and the alert fired and resolved.
