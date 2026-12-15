# RustFS Trial in the VM Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Decide, with every row of the spec's phase 3 table tested on restored data, whether RustFS can replace MinIO.

**Architecture:** The isolated VM restores Vault, MinIO and Zot from the weekly backup. RustFS is installed next to MinIO with the settings meant for the live cluster, both buckets are copied, and Zot and a throwaway Loki run on it. Failures are injected, then Loki writes for 24 hours. The live cluster is only read.

**Tech Stack:** RustFS 1.0.7 (chart 1.0.7), `rc` v0.1.38, Vault 1.21.2 Transit, Longhorn chart v1.11.1, Velero chart 12.2.5, Loki chart 6.55.0, Authentik chart 2026.2.3, rclone, skopeo, Playwright.

**Spec:** [Replace MinIO with RustFS](../specs/2026-12-15-minio-to-rustfs-design.md), phase 3. Phase 4 gets its own plan after the gate passes.

## Global Constraints

- Nothing in this plan changes the live cluster or the live Vault. `LIVE` runs read-only commands.
- The VM holds a copy of every cluster Secret. Its network isolation is checked before any data is restored, and the trial directory is deleted at the end.
- No secret value in Git or in command arguments. Never `sops -d` to stdout.
- No comments in new repository files; reasons go in commit messages. No `Co-Authored-By` trailer.
- Pushing to `main` deploys everything except `nixos/` and `external/`.
- Don't delete `~/homelab-images/`, `~/homelab-backup-test`, or anything in the live MinIO.
- `kubectl` uses full resource names: `backups.velero.io`, never `backup`.
- The workstation must stay on and logged in for the 24-hour run. The VM is a user service and takes 14 GB of memory.
- A failed row stops the trial. Diagnose it, record it, and bring it to the owner. Only the console row may fail without blocking.

## Findings that refine the spec

From a local smoke test of the RustFS image against a development Vault, and from reading the live cluster:

- **Reads depend on Vault too.** With Vault frozen, a read of an encrypted object hung for more than 40 seconds. The 10-minute test shows how far RustFS's key cache covers this. If it doesn't, a Vault outage also stops image pulls from Zot, and the owner should know that before phase 4.
- **Port 9001 serves the S3 and admin APIs as well as the console.** The console's Ingress is therefore an API endpoint, so phase 4 must expose it on the tailnet only.
- **The setup script can be run again safely, and the Vault policy below is enough.** Both were checked in the smoke test. Killing RustFS during writes lost none of 707 acknowledged objects there.
- **Encrypted objects don't have MD5 ETags.** `rclone` needs `--ignore-checksum` for uploads, and copies are compared with `rclone check --download`.
- **RustFS buckets must stay unversioned.** MinIO's chart sets versioning to "suspended", so each chunk Loki deletes leaves a delete marker. The live `loki` bucket has 8,291 objects and about 115,000 markers on disk. Copies don't include the markers.
- **51 live Loki chunks from June, July and October will never expire.** They have no index entry. The expiry test counts them separately.
- **The memory limit is judged on the working set,** the number Kubernetes uses, with RSS recorded beside it. If the working set is above 1 GiB only because of page cache, the row hasn't passed and the owner decides.
- **RustFS is installed before Authentik exists,** which also tests that a missing login provider doesn't stop the storage.

## Files

| File | Change |
| --- | --- |
| `nixos/restore-test/vm.nix` | `skopeo`, and hostnames for RustFS and Authentik |
| `docs/superpowers/specs/2026-12-15-minio-to-rustfs-design.md` | Results in the project log |
| `docs/roadmap.md` | Status |
| `~/homelab-rustfs-trial/` | Trial directory on the workstation, deleted at the end |

The manifests and scripts of the trial are in [Trial files](#trial-files) at the end of this plan. They stay out of `apps/` because only `rustfs-values.yaml`, `rustfs-kms.hcl`, `setup.sh`, `policy.json` and the `rustfs` network policies carry over to phase 4, and the trial may change them.

In every task, start each workstation shell with `. ~/homelab-rustfs-trial/share/trial/env.sh`. It defines `D` (trial directory), `V '<commands>'` (runs in the VM, in `/var/lib/trial`), `LIVE` (the control-plane node) and `yq`.

---

### Task 1: The VM, with the backup copy inside and isolated

**Files:**
- Modify: `nixos/restore-test/vm.nix:11,74`
- Create: `~/homelab-rustfs-trial/`

**Produces:** the running VM, `env.sh`, and the trial files at `/restore/trial` inside the VM.

- [ ] **Step 1: Give the VM the tools and names it needs**

```bash
cd ~/Github/homelab
sed -i 's|networking.hosts."10.0.2.15" = .*|networking.hosts."10.0.2.15" = [ "registry.gentoo.lan" "rustfs.gentoo.lan" "sso.gentoo.lan" ];|
  s|openiscsi rclone sqlite vault-bin zstd|openiscsi rclone skopeo sqlite vault-bin zstd|' nixos/restore-test/vm.nix
git diff --stat
nix build --no-link ./nixos#nixosConfigurations.restore-test.config.system.build.vm
git add nixos/restore-test/vm.nix
git commit -m "nixos/restore-test: add skopeo and the RustFS and Authentik names

The RustFS trial checks every image with skopeo and logs in to the console
through Authentik inside the VM."
git push
```

Expected: one file with 2 insertions and 2 deletions, and the build succeeds. `nixos/` deploys nothing.

- [ ] **Step 2: Create the trial directory and extract the trial files**

```bash
d=~/homelab-rustfs-trial
P=~/Github/homelab/docs/superpowers/plans/2026-12-15-rustfs-trial-in-vm.md
mkdir -m 700 $d && mkdir -p $d/share/trial $d/share/images $d/share/r2
awk -v dir=$d/share/trial '/^```/{ if(f){close(f);f="";next} if(match($0,/file=[^ ]+/)){f=dir "/" substr($0,RSTART+5,RLENGTH-5); printf "" > f; next} } f{print > f}' $P
ls $d/share/trial | wc -l
ssh-keygen -q -t ed25519 -N '' -f $d/key && cp $d/key.pub $d/share/ssh.pub
(cd ~/homelab-images && sha256sum -c SHA256SUMS) && cp ~/homelab-images/*.tar $d/share/images/
```

Expected: `42` files, and every image `OK`.

- [ ] **Step 3: Render the values that come from this repository**

```bash
. ~/homelab-rustfs-trial/share/trial/env.sh
cd $REPO; t=$D/share/trial
yq '.spec.sources[0].helm.valuesObject' clusters/gentoo/apps/infra/longhorn.yaml > $t/longhorn.yaml
yq '.configuration.backupStorageLocation[0].config.s3Url="http://10.0.2.15:9000" | .configuration.backupStorageLocation[0].accessMode="ReadOnly" | .schedules={} | .metrics.serviceMonitor.enabled=false' apps/velero/values.yaml > $t/velero.yaml
yq '.spec.source.helm.valuesObject | .loki.storage.s3.endpoint="rustfs-svc.rustfs.svc.cluster.local:9000" | .loki.rulerConfig.alertmanager_url="http://127.0.0.1:9"' clusters/gentoo/apps/infra/logging/loki.yaml > $t/loki.yaml
kubectl kustomize apps/snapshot-controller > $t/snapshot.yaml
yq 'select(.kind == "CustomResourceDefinition")' $t/snapshot.yaml > $t/snapshot-crds.yaml
cp apps/logging/config/loki-ruler-rules.yaml $t/
cp apps/authentik/values.yaml $t/authentik.yaml
wc -l $t/{longhorn,velero,loki,snapshot,snapshot-crds,authentik}.yaml
grep -c 'kind: CustomResourceDefinition' $t/snapshot-crds.yaml
grep -n 'rustfs-svc' $t/loki.yaml
```

Expected: no file is empty or only `null`, 3 CRDs, and one line with the RustFS endpoint.

- [ ] **Step 4: Download the backup buckets**

```bash
cd $REPO; F=nixos/secrets/r2-backup.yaml
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_ENDPOINT=https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$(sops decrypt --extract '["r2-backup"]["access-key-id"]' $F)"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$(sops decrypt --extract '["r2-backup"]["secret-access-key"]' $F)"
nix shell nixpkgs#rclone -c sh -c "for b in homelab-velero homelab-longhorn; do rclone copy r2:\$b $D/share/r2/\$b --transfers 32 && rclone check r2:\$b $D/share/r2/\$b; done"
unset RCLONE_CONFIG_R2_ACCESS_KEY_ID RCLONE_CONFIG_R2_SECRET_ACCESS_KEY
ls $D/share/r2/homelab-velero/backups
```

Expected: `0 differences found` twice, and the weekly backups by name. Use the newest one as `B` from here on:

```bash
echo "B=$(ls $D/share/r2/homelab-velero/backups | sort | tail -1)" >> $D/share/trial/env.sh
. $D/share/trial/env.sh; echo $B
```

- [ ] **Step 5: Start the VM as a user service that blocks suspend**

```bash
systemd-run --user --unit=rustfs-trial -E PATH="$PATH" systemd-inhibit --what=sleep:idle --who=rustfs-trial --why='RustFS trial' \
  bash $REPO/nixos/restore-test/run.sh $D/share
until VSSH true 2> /dev/null; do sleep 5; done
VSSH 'install -d -m 700 /var/lib/trial'
V 'kubectl wait --for=condition=Ready node/cachyos --timeout=5m; skopeo --version; getent hosts rustfs.gentoo.lan sso.gentoo.lan registry.gentoo.lan'
```

Expected: `condition met`, skopeo 1.22.2, all three names on `10.0.2.15`. Logs: `journalctl --user -u rustfs-trial`.

- [ ] **Step 6: Check the isolation before any data goes in**

```bash
TS=$(LIVE 'tailscale ip -4')
V "for a in 192.168.1.31/6443 192.168.1.25/443 192.168.1.1/80 $TS/443; do timeout 4 bash -c \"</dev/tcp/\$a\" 2>/dev/null && echo \"REACHABLE \$a\" || echo \"blocked \$a\"; done
   timeout 5 bash -c '</dev/tcp/kms.thanaspapa.com/443' && echo 'kms reachable'"
```

Expected: four `blocked` lines and `kms reachable`. Stop the VM if anything says `REACHABLE`.

### Task 2: Vault, MinIO and Zot restored

**Files:** uses `base.sh`, `restore.sh`, `zot-config.sh`.

**Consumes:** `B`, the backup name. **Produces:** Vault unsealed, MinIO with all buckets, Zot answering at `registry.gentoo.lan`.

- [ ] **Step 1: Images, Longhorn, Velero**

```bash
V 'bash /restore/trial/base.sh'
V 'sleep 60; kubectl -n longhorn-system get backupvolumes.longhorn.io --no-headers | wc -l; kubectl -n velero get backups.velero.io'
```

Expected: `base-done`, 8 volumes, and the backup named `$B`.

- [ ] **Step 2: Restore Vault**

```bash
V "bash /restore/trial/restore.sh r-vault $B --include-namespaces vault"
V 'until kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json 2>/dev/null | jq -e "(.sealed | not)" >/dev/null; do sleep 5; done
   kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json | jq "{type, sealed, recovery_seal}"'
```

Expected: `awskms`, `sealed: false`, `recovery_seal: true`. `PartiallyFailed` for the missing VSO and ServiceMonitor CRDs is normal.

- [ ] **Step 3: Restore MinIO and Zot**

```bash
V "bash /restore/trial/restore.sh r-minio $B --include-namespaces minio,registry"
V 'kubectl -n minio rollout status deploy/minio --timeout=20m'
V "bash /restore/trial/zot-config.sh 'del(.http.auth.openid)'"
V 'curl -sk -o /dev/null -w "%{http_code}\n" https://registry.gentoo.lan/v2/'
```

Expected: MinIO and Zot roll out, and `401`, which is Zot asking for a login. The MinIO volume took about 10 minutes in the restore test.

### Task 3: RustFS installed with encryption through Vault

**Files:** uses `prepare.sh`, `registries.sh`, `vault-side.sh`, `vx.sh`, `netpol.yaml`, `rustfs-values.yaml`, `admin.yaml`, `setup.sh`, `policy.json`, `rclone-conf.sh`, `unit.sh`, `sample.sh`, `users.sh`.

**Produces:** buckets `zot`, `loki`, `trial` (encrypted) and `plain` (not encrypted); the `toolbox` Deployment with the `rc` aliases `local` and `minio`; rclone remotes `minio`, `rustfs`, `as-zot`, `as-loki`; `/var/lib/trial/mem.tsv` with a sample every minute.

- [ ] **Step 1: Namespace, generated credentials, registry login**

```bash
V 'bash /restore/trial/prepare.sh'
V 'bash registries.sh'
```

Expected: `prepared`, then `condition met`.

- [ ] **Step 2: A Vault token that only works in the copy**

The restored Vault still accepts the root token from `.env`. It goes in over stdin, stays in memory, and creates a token that exists only in the VM.

```bash
sed -n 's/^VAULT_ROOT_TOKEN=//p' $REPO/.env | tr -d "\"'" | V 'umask 077; cat > /dev/shm/root
  VX_TOKEN=/dev/shm/root bash vx.sh token create -ttl=120h -policy=root -field=token > vault-token; rm /dev/shm/root'
V 'bash vx.sh token lookup -format=json | jq "{ttl: .data.ttl, policies: .data.policies}"'
```

Expected: a TTL just under 432000 and the policy `root`.

- [ ] **Step 3: Transit keys, policy and role**

```bash
V 'bash vault-side.sh'
V 'bash vx.sh read -format=json transit/keys/rustfs | jq "{type: .data.type, rotate: .data.auto_rotate_period}"'
```

Expected: `aes256-gcm96` and `7776000` (90 days).

- [ ] **Step 4: Install RustFS without Authentik running**

```bash
V 'kubectl apply -f /restore/trial/netpol.yaml
   helm install rustfs rustfs --repo https://charts.rustfs.com --version 1.0.7 -n rustfs -f /restore/trial/rustfs-values.yaml --wait --timeout 10m
   kubectl -n rustfs get pod,pvc -o wide
   kubectl -n rustfs logs deploy/rustfs | grep -i -E "oidc|kms|error" | cut -c1-240 | head -20'
V 'bash unit.sh sample; sleep 130; tail -2 mem.tsv'
```

Expected: pod ready with 0 restarts, PVC bound on `longhorn-replicated`, an OIDC initialisation failure in the log that didn't stop startup, and two samples. A Vault `403` here means the role or the policy is wrong.

- [ ] **Step 5: Run the setup Job twice**

```bash
V 'kubectl apply -f /restore/trial/admin.yaml
   kubectl -n rustfs wait --for=condition=Complete job/rustfs-setup --timeout=5m; kubectl -n rustfs logs job/rustfs-setup | tail -1
   kubectl -n rustfs delete job rustfs-setup; kubectl apply -f /restore/trial/admin.yaml
   kubectl -n rustfs wait --for=condition=Complete job/rustfs-setup --timeout=5m; kubectl -n rustfs logs job/rustfs-setup | tail -1
   kubectl -n rustfs rollout status deploy/toolbox
   kubectl -n rustfs exec deploy/toolbox -- sh -c "rc mb local/trial && rc bucket encryption set local/trial --mode sse-s3 && rc mb local/plain"'
```

Expected: `setup-done` twice.

- [ ] **Step 6: Users row, and versioning**

```bash
V 'bash rclone-conf.sh; bash users.sh; for b in zot loki; do rclone backend versioning rustfs:$b; done'
```

Expected: `zot on zot` and `loki on loki` are `ok` four times each. `zot on loki` and `loki on zot` are `refused` four times each. Both buckets say `Unversioned`.

### Task 4: Both buckets copied, Zot running on RustFS

**Files:** uses `digests.sh`, `pull-all.sh`, `mem-report.sh`, `zot-to-rustfs.sh`, `zot-config.sh`, `push-gc.sh`.

**Produces:** `digests.txt`, a list of every image in the bucket as `<repository>@<digest>`.

- [ ] **Step 1: Baseline from MinIO**

```bash
V 'bash digests.sh minio; bash pull-all.sh before.txt'
```

Expected: the number of images, and how many are `ok`. A `FAIL` here is an image already broken in the backup. List it with `V 'grep FAIL before.txt'`; it isn't held against RustFS.

- [ ] **Step 2: Copy both buckets**

```bash
V 'date +%s > copy.start
   for b in zot loki; do time kubectl -n rustfs exec deploy/toolbox -- rc mirror minio/$b local/$b --summary -P 8; done
   for b in zot loki; do rclone size minio:$b; rclone size rustfs:$b; rclone check --download minio:$b rustfs:$b 2>&1 | tail -3; done'
```

Expected: equal object counts and sizes, and `0 differences found` for both.

- [ ] **Step 3: Point Zot at RustFS and pull everything again**

```bash
V 'bash zot-to-rustfs.sh; kubectl -n minio scale deploy/minio --replicas=0
   bash pull-all.sh after.txt; diff before.txt after.txt && echo same-as-baseline'
```

Expected: `same-as-baseline`. MinIO is stopped, so nothing can still be reading from it.

- [ ] **Step 4: Pull one image the way a node does**

```bash
V 'r=$(grep "^ok frontends/cntdwn@" after.txt | head -1 | cut -d" " -f2); k3s crictl rmi registry.gentoo.lan/$r 2>/dev/null; k3s crictl pull registry.gentoo.lan/$r'
```

Expected: `Image is up to date` with the digest.

- [ ] **Step 5: Push, delete, garbage collection**

Zot normally collects after one hour. The trial shortens that.

```bash
V "bash zot-config.sh '.storage.gc = true | .storage.gcDelay = \"1m\" | .storage.gcInterval = \"5m\"'"
V 'bash push-gc.sh'
```

Expected: `pulled by digest, layer identical`, `layer and manifest in bucket: 2`, `deleted image is no longer served`, `collected after about … s`.

- [ ] **Step 6: Nothing else was collected**

```bash
V "bash zot-config.sh 'del(.storage.gc, .storage.gcDelay, .storage.gcInterval)'"
V 'cp digests.txt digests.before; bash digests.sh rustfs; comm -23 digests.before digests.txt | tee gone.txt | wc -l; bash pull-all.sh after-gc.txt'
```

Expected: `0` images gone and the same `ok` count as before. If some are gone, check that they were untagged, which Zot removes on the live registry too.

- [ ] **Step 7: Memory during the copy**

```bash
V 'bash mem-report.sh $(cat copy.start); kubectl -n rustfs get pod -l app.kubernetes.io/name=rustfs -o json | jq ".items[0].status.containerStatuses[0] | {restartCount, lastState}"'
```

Expected: 0 restarts, empty `lastState`, and a peak below 2048 MiB.

### Task 5: Loki running on RustFS

**Files:** uses `restore.sh`, `expired.sh`, `loki.sh`, `lq.sh`.

- [ ] **Step 1: Count expired chunks before Loki starts**

```bash
V 'bash expired.sh rustfs | tee expired.start'
```

Expected: `expired` above 0, because the backup is older than today, and 51 orphans. If `expired` is 0, wait for more logs to pass 172 hours, or the test proves nothing.

- [ ] **Step 2: Restore Loki's Secrets and install it**

```bash
V "bash /restore/trial/restore.sh r-logging $B --include-namespaces logging --include-resources secrets,namespaces"
V 'bash loki.sh; kubectl -n logging get pod'
```

Expected: `loki-0` ready.

- [ ] **Step 3: Old logs equal the live cluster's**

The day must be inside the backup and younger than Loki's 7 days when the query runs. `2026-12-13` works until 2026-12-18. After that use a later day that ends before the backup was taken.

```bash
DAY=2026-12-13T00:00:00Z
Q='sum by (namespace) (count_over_time({namespace=~".+"}[24h]))'
LIVE "bash -s -- '$Q' $DAY" < $D/share/trial/lq.sh > $D/live.tsv
V "bash lq.sh '$Q' $DAY" > $D/trial.tsv
wc -l < $D/live.tsv; diff $D/live.tsv $D/trial.tsv && echo identical
```

Expected: 28 namespaces and `identical`.

### Task 6: Encryption

**Files:** uses `sse.sh`, `raw.sh`.

- [ ] **Step 1: Every object reports SSE-S3**

```bash
V 'for b in zot loki; do echo "$b objects: $(rclone lsf -R --files-only rustfs:$b | wc -l)"; bash sse.sh $b; done'
```

Expected: one line per bucket, `x-amz-server-side-encryption: AES256`, with a count equal to the number of objects. Loki is writing, so its count may be a few higher.

- [ ] **Step 2: The raw volume**

```bash
V 'bash raw.sh'
```

Expected: `plain` far above 0, which proves the search works, then `trial` 0 and image manifests 0.

- [ ] **Step 3: Vault's audit log shows the Transit calls**

```bash
V 'rclone --ignore-checksum copyto /etc/os-release rustfs:trial/audit; sleep 5
   kubectl -n vault logs vault-0 --since=10m | jq -Rr "fromjson? | select(.type == \"response\" and ((.request.path // \"\") | startswith(\"transit/\"))) | [.request.operation, .request.path, (.error // \"ok\")] | @tsv" | sort | uniq -c'
```

Expected: `transit/encrypt/rustfs` with `ok`, and no errors.

### Task 7: Console login through Authentik

**Files:** uses `restore.sh`, `blueprint.sh`, `blueprint.yaml`, `authentik-postgres.yaml`, `authentik-trial.yaml`, `console-ingress.yaml`, `console.py`.

- [ ] **Step 1: A throwaway Authentik**

```bash
V "bash /restore/trial/restore.sh r-authentik $B --include-namespaces authentik --include-resources secrets,namespaces"
V 'bash blueprint.sh; kubectl apply -f /restore/trial/authentik-postgres.yaml -f /restore/trial/console-ingress.yaml
   kubectl -n authentik rollout status deploy/trial-postgres --timeout=5m
   helm install authentik authentik --repo https://charts.goauthentik.io --version 2026.2.3 -n authentik -f /restore/trial/authentik.yaml -f /restore/trial/authentik-trial.yaml --wait --timeout 20m
   kubectl -n authentik exec deploy/authentik-worker -- ak apply_blueprint /blueprints/mounted/secret-trial-blueprint/trial.yaml
   curl -s --cacert ca.pem https://sso.gentoo.lan/application/o/rustfs/.well-known/openid-configuration | jq -r .issuer'
```

Expected: `https://sso.gentoo.lan/application/o/rustfs/`.

- [ ] **Step 2: Does RustFS find Authentik by itself?**

```bash
V 'for i in $(seq 20); do r=$(curl -sk https://rustfs.gentoo.lan/rustfs/admin/v3/oidc/providers); echo "$r" | grep -q -i authentik && break; sleep 30; done; echo "$((i * 30)) s: $r"'
```

Expected: the provider `Authentik`. If it isn't listed after 10 minutes, run `V 'kubectl -n rustfs rollout restart deploy/rustfs; kubectl -n rustfs rollout status deploy/rustfs'`, check again, and record that RustFS needs a restart when Authentik comes up later.

- [ ] **Step 3: Log in with a browser**

```bash
E="let p = (builtins.getFlake \"path:$REPO/nixos\").inputs.nixpkgs.legacyPackages.x86_64-linux; in"
PY=$(nix build --impure --no-link --print-out-paths --expr "$E p.python3.withPackages (q: [ q.playwright ])")
export PLAYWRIGHT_BROWSERS_PATH=$(nix build --impure --no-link --print-out-paths --expr "$E p.playwright-driver.browsers")
VSSH -N -D 127.0.0.1:1080 & 
sleep 2; cd $D
V '. ./creds.env; echo "trial $SSO_PASSWORD"' | $PY/bin/python share/trial/console.py sso
V '. ./creds.env; echo "outsider $SSO_PASSWORD"' | $PY/bin/python share/trial/console.py sso
```

Expected: for `trial`, a URL on `rustfs.gentoo.lan`, `buckets ['zot', 'loki']`, and only the two `gentoo.lan` hosts contacted. For `outsider`, no buckets. Look at `$D/console-sso-tria.png` and `$D/console-sso-outs.png` as well.

- [ ] **Step 4: Root login with Authentik stopped**

```bash
V 'kubectl -n authentik scale deploy --all --replicas=0; kubectl -n authentik wait --for=delete pod --all --timeout=3m'
V '. ./creds.env; echo "$ROOT_ACCESS_KEY $ROOT_SECRET_KEY"' | $PY/bin/python share/trial/console.py root
kill %1
```

Expected: `buckets ['zot', 'loki']`. Authentik stays stopped from here on.

### Task 8: Vault outages and crashes

**Files:** uses `outage.sh`, `writer.sh`, `verify.sh`, `cold-start.sh`.

The ledgers of acknowledged objects are kept on the workstation, so a crash in the VM can't lose them.

- [ ] **Step 1: Vault stops for 10 minutes**

```bash
V 'head -c 20000000 /dev/urandom | rclone --ignore-checksum rcat rustfs:trial/fixed/big; rm -f outage.stop'
V 'timeout 60 bash writer.sh before' > $D/ledger-before
V 'bash unit.sh outage'
V 'timeout 900 bash writer.sh during' > $D/ledger-during &
sleep 60; V 'kubectl -n vault scale statefulset vault --replicas=0'
sleep 600; V 'kubectl -n vault scale statefulset vault --replicas=1'
wait; V 'touch outage.stop; journalctl -u trial-outage -o cat'
V 'bash verify.sh' < $D/ledger-before; V 'bash verify.sh' < $D/ledger-during
```

Expected: only `intact` in both ledgers, `write=ok` again after Vault is back, and `restarts=` the same on every line. Record how long `read=` and `pull=` stayed `ok`, and how long recovery took.

- [ ] **Step 2: RustFS starts while Vault is down**

```bash
V 'bash cold-start.sh'
```

Expected: not ready while Vault is down, then ready by itself. The wait can be up to 5 minutes, the longest Kubernetes waits between restarts.

- [ ] **Step 3: Crash during writes**

```bash
V 'timeout 150 bash writer.sh crash' > $D/ledger-crash &
for i in 1 2 3; do sleep 25; V 'pkill -9 -x rustfs && echo killed'; done; wait
V 'kubectl -n rustfs rollout status deploy/rustfs --timeout=6m'
V 'timeout 60 bash writer.sh forced' > $D/ledger-forced &
sleep 20; V 'kubectl -n rustfs delete pod -l app.kubernetes.io/name=rustfs --force --grace-period=0'; wait
V 'kubectl -n rustfs rollout status deploy/rustfs --timeout=6m'
wc -l $D/ledger-crash $D/ledger-forced
for l in crash forced; do V 'bash verify.sh' < $D/ledger-$l; done
```

Expected: `killed` three times, both ledgers with more than 100 lines, and only `intact`.

- [ ] **Step 4: Zot and Loki recovered too, then clean up**

```bash
V 'bash pull-all.sh after-crash.txt; kubectl -n registry get pod; kubectl -n logging get pod
   kubectl -n logging logs loki-0 -c loki --since=5m | grep -c level=error
   rclone delete rustfs:trial'
```

Expected: every image `ok`, pods running, and no new Loki errors.

### Task 9: 24 hours with Loki writing

**Files:** uses `gen.sh`, `read-loop.sh`, `mem-report.sh`, `loki-count.sh`, `expired.sh`.

The generator writes about 12.6 KB/s in 64 streams. Live Loki takes 8.8 KB/s in 64 streams. Every 10 minutes a random image is pulled and the last hour of logs is queried.

- [ ] **Step 1: Start from a fresh RustFS pod**

```bash
V 'kubectl -n rustfs delete pod -l app.kubernetes.io/name=rustfs; kubectl -n rustfs rollout status deploy/rustfs --timeout=6m
   rm -f gen.stop gen.count gen.retry read-loop.log read-loop.err; date +%s > run.start
   bash unit.sh gen; bash unit.sh read-loop; sleep 90; systemctl is-active trial-sample trial-gen trial-read-loop; cat gen.count read-loop.log; tail -1 mem.tsv'
```

Expected: `active` three times, a growing count, and `pull=ok`.

- [ ] **Step 2: Leave it alone for 24 hours**

The workstation stays on and logged in. If the VM stops, the run starts again from step 1.

- [ ] **Step 3: Evaluate**

```bash
V 'echo "hours: $((($(date +%s) - $(cat run.start)) / 3600))"; touch gen.stop; sleep 30
   bash mem-report.sh $(cat run.start)
   kubectl -n rustfs get pod -l app.kubernetes.io/name=rustfs -o json | jq ".items[0].status.containerStatuses[0] | {restartCount, lastState}"
   bash loki-count.sh @$(cat run.start); cat gen.retry 2>/dev/null | wc -l
   grep -c pull=ok read-loop.log; grep -v pull=ok read-loop.log
   cat expired.start; bash expired.sh rustfs
   kubectl -n registry logs deploy/zot --since=24h | grep -c "\"level\":\"error\""'
```

Expected:
- At least 24 hours, with the longest gap between samples under 180 s.
- The last hour's working set at or below 1024 MiB, 0 restarts, empty `lastState`. If the hourly values are still rising, estimate from the trend when they would pass 1 GiB, and bring that to the owner instead of passing the row.
- `queried` equal to `pushed`.
- Every pull `ok`.
- `expired=0`, with `expired.start` above 0 and the number of orphans no higher than at the start.

### Task 10: Power cut, results, cleanup

**Files:**
- Modify: `docs/superpowers/specs/2026-12-15-minio-to-rustfs-design.md`, `docs/roadmap.md`

- [ ] **Step 1: Power cut during writes**

Not in the spec's table, but tux has lost power twice this month. Record the result; it isn't part of the gate.

```bash
V 'timeout 60 bash writer.sh power' > $D/ledger-power &
sleep 40; V 'echo b > /proc/sysrq-trigger' & 
sleep 30; until V 'rclone --retries 1 --ignore-checksum copyto /etc/os-release rustfs:trial/after-power-cut' 2> /dev/null; do sleep 10; done
wc -l < $D/ledger-power; V 'bash verify.sh' < $D/ledger-power
V 'kubectl get pod -A --no-headers | grep -v -E "Running|Completed"'
```

Expected: only `intact`, and no pods listed. The loop waits for a successful encrypted write because right after the boot Kubernetes still reports the state from before the cut. The VM's disk cache is on the workstation, so this tests what RustFS and the guest flushed, not the drive.

- [ ] **Step 2: Write the results**

Add `### <date>: phase 3 done` (or `failed`) to the spec's project log, with a table that has one row per test in the spec, the measured number for each, how long reads lasted without Vault, and the power-cut result. Change the spec's status line and the roadmap row. List what phase 4 has to change.

```bash
cd $REPO && git add docs && git commit -m "docs: RustFS trial results" && git push
```

- [ ] **Step 3: Delete the copy**

After the owner has seen the results. The directory holds every cluster Secret in plain text.

```bash
systemctl --user stop rustfs-trial; systemctl --user is-active rustfs-trial
rm -rf ~/homelab-rustfs-trial; ls -d ~/homelab-images ~/homelab-backup-test
```

Expected: `inactive`, and the two directories that stay.

---

## Trial files

Task 1 extracts these with one command. `env.sh` and `console.py` run on the workstation, the rest inside the VM.

```bash file=env.sh
D=$HOME/homelab-rustfs-trial
REPO=$HOME/Github/homelab
VSSH() { ssh -F /dev/null -i "$D/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p 2222 root@127.0.0.1 "$@"; }
V() { VSSH "cd /var/lib/trial 2> /dev/null; export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; $1"; }
LIVE() { ssh -F /dev/null -i "$HOME/.ssh/id_ed25519" -o BatchMode=yes slowking@192.168.1.31 "$@"; }
yq() { nix shell nixpkgs#yq-go -c yq "$@"; }
```

```yaml file=admin.yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: rustfs-setup
  namespace: rustfs
spec:
  backoffLimit: 10
  template:
    metadata:
      labels:
        app.kubernetes.io/name: rustfs-admin
    spec:
      restartPolicy: OnFailure
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: rc
          image: rustfs/rc:v0.1.38@sha256:45783de178318fc3cd6d622c376a0ab8952ffc135075d6ae583b8b3d028ba5ee
          command: [sh, /setup/setup.sh]
          envFrom:
            - secretRef:
                name: rustfs-admin
          env:
            - name: RC_CONFIG_DIR
              value: /tmp/rc
            - name: RUSTFS_ADDR
              value: rustfs-svc.rustfs.svc.cluster.local:9000
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: [ALL]
          resources:
            requests:
              cpu: 20m
              memory: 32Mi
            limits:
              memory: 512Mi
          volumeMounts:
            - name: setup
              mountPath: /setup
            - name: tmp
              mountPath: /tmp
      volumes:
        - name: setup
          configMap:
            name: rustfs-setup
        - name: tmp
          emptyDir: {}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: toolbox
  namespace: rustfs
spec:
  selector:
    matchLabels:
      app.kubernetes.io/instance: toolbox
  template:
    metadata:
      labels:
        app.kubernetes.io/name: rustfs-admin
        app.kubernetes.io/instance: toolbox
    spec:
      automountServiceAccountToken: false
      terminationGracePeriodSeconds: 1
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: rc
          image: rustfs/rc:v0.1.38@sha256:45783de178318fc3cd6d622c376a0ab8952ffc135075d6ae583b8b3d028ba5ee
          command: [sleep, infinity]
          envFrom:
            - secretRef:
                name: rustfs-admin
          env:
            - name: RC_CONFIG_DIR
              value: /tmp/rc
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: [ALL]
          resources:
            requests:
              cpu: 20m
              memory: 32Mi
            limits:
              memory: 1Gi
          volumeMounts:
            - name: tmp
              mountPath: /tmp
      volumes:
        - name: tmp
          emptyDir: {}
```

```yaml file=authentik-postgres.yaml
apiVersion: v1
kind: Service
metadata:
  name: trial-postgres
  namespace: authentik
spec:
  selector:
    app: trial-postgres
  ports:
    - port: 5432
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: trial-postgres
  namespace: authentik
spec:
  selector:
    matchLabels:
      app: trial-postgres
  template:
    metadata:
      labels:
        app: trial-postgres
    spec:
      containers:
        - name: postgres
          image: postgres:16.10-alpine
          env:
            - name: POSTGRES_DB
              value: authentik
            - name: POSTGRES_USER
              valueFrom:
                secretKeyRef:
                  name: authentik-config
                  key: AUTHENTIK_POSTGRESQL__USER
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: authentik-config
                  key: AUTHENTIK_POSTGRESQL__PASSWORD
```

```yaml file=authentik-trial.yaml
global:
  env:
    - name: AUTHENTIK_POSTGRESQL__HOST
      value: trial-postgres.authentik.svc.cluster.local
    - name: AUTHENTIK_POSTGRESQL__NAME
      value: authentik
    - name: AUTHENTIK_POSTGRESQL__SSLMODE
      value: disable
blueprints:
  secrets: [trial-blueprint]
```

```yaml file=blueprint.yaml
version: 1
metadata:
  name: rustfs-trial
entries:
  - model: authentik_core.group
    id: group
    identifiers:
      name: consoleAdmin
  - model: authentik_core.user
    identifiers:
      username: trial
    attrs:
      name: Trial
      email: trial@example.invalid
      password: "@SSO_PASSWORD@"
      groups: [!KeyOf group]
  - model: authentik_core.user
    identifiers:
      username: outsider
    attrs:
      name: Outsider
      email: outsider@example.invalid
      password: "@SSO_PASSWORD@"
  - model: authentik_providers_oauth2.oauth2provider
    id: provider
    identifiers:
      name: rustfs
    attrs:
      client_type: confidential
      client_id: "@OIDC_CLIENT_ID@"
      client_secret: "@OIDC_CLIENT_SECRET@"
      authorization_flow: !Find [authentik_flows.flow, [slug, default-provider-authorization-implicit-consent]]
      invalidation_flow: !Find [authentik_flows.flow, [slug, default-provider-invalidation-flow]]
      signing_key: !Find [authentik_crypto.certificatekeypair, [name, authentik Self-signed Certificate]]
      include_claims_in_id_token: true
      issuer_mode: per_provider
      redirect_uris:
        - matching_mode: strict
          url: https://rustfs.gentoo.lan/rustfs/admin/v3/oidc/callback/default
      property_mappings:
        - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-openid]]
        - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-email]]
        - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-profile]]
  - model: authentik_core.application
    identifiers:
      slug: rustfs
    attrs:
      name: RustFS
      provider: !KeyOf provider
```

```yaml file=console-ingress.yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: rustfs-console
  namespace: rustfs
spec:
  ingressClassName: traefik
  rules:
    - host: rustfs.gentoo.lan
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: rustfs-svc
                port:
                  name: console
  tls:
    - hosts: [rustfs.gentoo.lan]
```

```yaml file=namespace.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: rustfs
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
    trust.gentoo.lan/internal-ca: "true"
```

```yaml file=netpol.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: rustfs
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: rustfs
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - { protocol: UDP, port: 53 }
        - { protocol: TCP, port: 53 }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-rustfs
  namespace: rustfs
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: rustfs
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: registry
          podSelector:
            matchLabels:
              app.kubernetes.io/name: zot
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: logging
          podSelector:
            matchLabels:
              app.kubernetes.io/name: loki
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: rustfs-admin
      ports:
        - { protocol: TCP, port: 9000 }
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
      ports:
        - { protocol: TCP, port: 9001 }
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: vault
          podSelector:
            matchLabels:
              app.kubernetes.io/name: vault
              component: server
      ports:
        - { protocol: TCP, port: 8200 }
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
      ports:
        - { protocol: TCP, port: 8443 }
        - { protocol: TCP, port: 443 }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-rustfs-admin-egress
  namespace: rustfs
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: rustfs-admin
  policyTypes: [Egress]
  egress:
    - to:
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: rustfs
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: minio
          podSelector:
            matchLabels:
              app: minio
      ports:
        - { protocol: TCP, port: 9000 }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: trial-allow-rustfs
  namespace: minio
spec:
  podSelector:
    matchLabels:
      app: minio
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: rustfs
      ports:
        - { protocol: TCP, port: 9000 }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: trial-allow-rustfs
  namespace: registry
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: rustfs
          podSelector:
            matchLabels:
              app.kubernetes.io/name: rustfs
      ports:
        - { protocol: TCP, port: 9000 }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: trial-allow-rustfs-and-api
  namespace: vault
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: vault
      component: server
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: rustfs
          podSelector:
            matchLabels:
              app.kubernetes.io/name: rustfs
      ports:
        - { protocol: TCP, port: 8200 }
  egress:
    - to:
        - ipBlock:
            cidr: 10.0.2.15/32
      ports:
        - { protocol: TCP, port: 6443 }
```

```yaml file=rustfs-values.yaml
replicaCount: 1
image:
  rustfs:
    tag: 1.0.7@sha256:d56a18b722567850f35bb11f9767d145809e5a98548d4fd3b20fd77318db8774
  initImage:
    tag: stable@sha256:b7f3d86d6e84fc17718c48bcde1450807faa2d56704205c697b4bd5df7b9e29f
mode:
  standalone:
    enabled: true
  distributed:
    enabled: false
secret:
  existingSecret: rustfs-root
config:
  rustfs:
    obs_log_directory: ""
    obs_environment: production
extraEnv:
  - name: RUSTFS_KMS_ENABLE
    value: "true"
  - name: RUSTFS_KMS_BACKEND
    value: vault-transit
  - name: RUSTFS_KMS_DEFAULT_KEY_ID
    value: rustfs
  - name: RUSTFS_KMS_VAULT_ADDRESS
    value: https://vault.vault.svc.cluster.local:8200
  - name: RUSTFS_KMS_VAULT_KUBERNETES_ROLE
    value: rustfs
  - name: RUSTFS_KMS_VAULT_CA_CERT
    value: /etc/ssl/gentoo/ca.crt
  - name: RUSTFS_EXTRA_CA_CERT
    value: /etc/ssl/gentoo/ca.crt
  - name: RUSTFS_OUTBOUND_ALLOW_ORIGINS
    value: https://sso.gentoo.lan
  - name: RUSTFS_BROWSER_REDIRECT_URL
    value: https://rustfs.gentoo.lan
  - name: RUSTFS_IDENTITY_OPENID_ENABLE
    value: "on"
  - name: RUSTFS_IDENTITY_OPENID_DISPLAY_NAME
    value: Authentik
  - name: RUSTFS_IDENTITY_OPENID_CONFIG_URL
    value: https://sso.gentoo.lan/application/o/rustfs/.well-known/openid-configuration
  - name: RUSTFS_IDENTITY_OPENID_ISSUER
    value: https://sso.gentoo.lan/application/o/rustfs/
  - name: RUSTFS_IDENTITY_OPENID_SCOPES
    value: openid,profile,email
  - name: RUSTFS_IDENTITY_OPENID_GROUPS_CLAIM
    value: groups
  - name: RUSTFS_IDENTITY_OPENID_USERNAME_CLAIM
    value: preferred_username
  - name: RUSTFS_IDENTITY_OPENID_REDIRECT_URI
    value: https://rustfs.gentoo.lan/rustfs/admin/v3/oidc/callback/default
  - name: RUSTFS_IDENTITY_OPENID_REDIRECT_URI_DYNAMIC
    value: "off"
  - name: RUSTFS_IDENTITY_OPENID_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: rustfs-oidc
        key: clientId
  - name: RUSTFS_IDENTITY_OPENID_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: rustfs-oidc
        key: clientSecret
extraVolumes:
  - name: gentoo-internal-ca
    secret:
      secretName: gentoo-internal-ca-bundle
extraVolumeMounts:
  - name: gentoo-internal-ca
    mountPath: /etc/ssl/gentoo
    readOnly: true
podSecurityContext:
  fsGroup: 10001
  fsGroupChangePolicy: OnRootMismatch
  runAsUser: 10001
  runAsGroup: 10001
  seccompProfile:
    type: RuntimeDefault
ingress:
  enabled: false
nodeSelector:
  kubernetes.io/hostname: cachyos
resources:
  requests:
    cpu: 100m
    memory: 512Mi
  limits:
    memory: 2Gi
storageclass:
  name: longhorn-replicated
  dataStorageSize: 20Gi
```

```json file=policy.json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketMultipartUploads"],
      "Resource": ["arn:aws:s3:::BUCKET"]
    },
    {
      "Effect": "Allow",
      "Action": ["s3:AbortMultipartUpload", "s3:DeleteObject", "s3:GetObject", "s3:ListMultipartUploadParts", "s3:PutObject"],
      "Resource": ["arn:aws:s3:::BUCKET/*"]
    }
  ]
}
```

```hcl file=rustfs-kms.hcl
path "transit/keys" {
  capabilities = ["list"]
}
path "transit/keys/rustfs" {
  capabilities = ["read"]
}
path "transit/encrypt/rustfs" {
  capabilities = ["update"]
}
path "transit/decrypt/rustfs" {
  capabilities = ["update"]
}
path "transit/keys/rustfs-internal-kms-probe" {
  capabilities = ["read"]
}
path "transit/encrypt/rustfs-internal-kms-probe" {
  capabilities = ["update"]
}
path "transit/decrypt/rustfs-internal-kms-probe" {
  capabilities = ["update"]
}
path "secret/data/rustfs/kms/transit-metadata/*" {
  capabilities = ["create", "read", "update"]
}
path "secret/metadata/rustfs/kms/transit-metadata/*" {
  capabilities = ["read"]
}
```

```bash file=base.sh
#!/usr/bin/env bash
set -euo pipefail
cd /restore/trial
for f in /restore/images/*.tar; do k3s ctr -n k8s.io images import "$f" > /dev/null; done
tag() { k3s ctr -n k8s.io images tag --force "docker.io/$1" "docker.io/${1%:*}@$2" > /dev/null; }
tag rustfs/rustfs:1.0.7 sha256:d56a18b722567850f35bb11f9767d145809e5a98548d4fd3b20fd77318db8774
tag rustfs/rc:v0.1.38 sha256:45783de178318fc3cd6d622c376a0ab8952ffc135075d6ae583b8b3d028ba5ee
tag library/busybox:stable sha256:b7f3d86d6e84fc17718c48bcde1450807faa2d56704205c697b4bd5df7b9e29f
kubectl apply --server-side -f snapshot-crds.yaml
kubectl wait --for=condition=Established --timeout=60s -f snapshot-crds.yaml
kubectl apply --server-side -f snapshot.yaml
for n in longhorn-system velero; do kubectl create namespace "$n" --dry-run=client -o yaml | kubectl apply -f -; done
kubectl -n longhorn-system create secret generic longhorn-backup-credential --dry-run=client -o yaml \
  --from-literal=AWS_ACCESS_KEY_ID=restore-test --from-literal=AWS_SECRET_ACCESS_KEY=restore-test \
  --from-literal=AWS_ENDPOINTS=http://10.0.2.15:9000 | kubectl apply -f -
printf '[default]\naws_access_key_id=restore-test\naws_secret_access_key=restore-test\n' > /root/cloud
kubectl -n velero create secret generic velero-r2-credentials --from-file=cloud=/root/cloud --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install longhorn longhorn --repo https://charts.longhorn.io --version v1.11.1 -n longhorn-system -f longhorn.yaml --wait --timeout 15m
helm upgrade --install velero velero --repo https://vmware-tanzu.github.io/helm-charts --version 12.2.5 -n velero -f velero.yaml --wait --timeout 10m
echo base-done
```

```bash file=blueprint.sh
#!/usr/bin/env bash
set -euo pipefail
. /var/lib/trial/creds.env
jq -n --rawfile b /restore/trial/blueprint.yaml '{apiVersion: "v1", kind: "Secret", metadata: {namespace: "authentik", name: "trial-blueprint"},
  stringData: {"trial.yaml": ($b | gsub("@SSO_PASSWORD@"; env.SSO_PASSWORD) | gsub("@OIDC_CLIENT_ID@"; env.OIDC_CLIENT_ID) | gsub("@OIDC_CLIENT_SECRET@"; env.OIDC_CLIENT_SECRET))}}' \
  | kubectl apply -f -
```

```bash file=cold-start.sh
#!/usr/bin/env bash
set -euo pipefail
state() { kubectl -n rustfs get pod -l app.kubernetes.io/name=rustfs --no-headers; }
kubectl -n vault scale statefulset vault --replicas=0
kubectl -n vault wait --for=delete pod/vault-0 --timeout=3m
kubectl -n rustfs delete pod -l app.kubernetes.io/name=rustfs
sleep 300
echo "with Vault down for 5 min: $(state)"
kubectl -n vault scale statefulset vault --replicas=1
until kubectl -n vault wait --for=condition=Ready pod/vault-0 --timeout=10m 2> /dev/null; do sleep 2; done
t=$(date +%s)
kubectl -n rustfs rollout status deploy/rustfs --timeout=15m
echo "RustFS ready $(($(date +%s) - t)) s after Vault: $(state)"
```

```python file=console.py
import re
import sys
from playwright.sync_api import sync_playwright

mode, user, password = sys.argv[1], *sys.stdin.read().split()
with sync_playwright() as p:
    b = p.chromium.launch(proxy={"server": "socks5://127.0.0.1:1080"})
    pg = b.new_context(ignore_https_errors=True).new_page()
    hosts = set()
    pg.on("request", lambda r: hosts.add(re.sub(r"^(\w+://[^/]+).*", r"\1", r.url)))
    pg.goto("https://rustfs.gentoo.lan/rustfs/console/", wait_until="networkidle")
    if mode == "sso":
        pg.get_by_text(re.compile("Authentik")).first.click()
        pg.locator("input[name=uidField]").fill(user)
        pg.keyboard.press("Enter")
        pg.locator("input[name=password]").fill(password)
        pg.keyboard.press("Enter")
        pg.wait_for_url(re.compile(r"^https://rustfs\.gentoo\.lan/"), timeout=60000)
    else:
        pg.locator("input[autocomplete=username], input[type=text]").first.fill(user)
        pg.locator("input[type=password]").first.fill(password)
        pg.keyboard.press("Enter")
    pg.wait_for_timeout(10000)
    text = pg.inner_text("body")
    pg.screenshot(path=f"console-{mode}-{user[:4]}.png")
    print("url", pg.url.split("#")[0])
    print("hosts", sorted(hosts))
    print("buckets", [x for x in ("zot", "loki") if re.search(rf"^\s*{x}\s*$", text, re.M)])
    b.close()
```

```bash file=digests.sh
#!/usr/bin/env bash
set -euo pipefail
from=${1:-minio}
rclone lsf -R --files-only --include '**/index.json' "$from:zot" | while read -r f; do
  repo=${f#*var/lib/registry/}
  rclone cat "$from:zot/$f" | jq -r --arg r "${repo%/index.json}" '.manifests[]?.digest | "\($r)@\(.)"'
done | sort -u > /var/lib/trial/digests.txt
wc -l < /var/lib/trial/digests.txt
```

```bash file=expired.sh
#!/usr/bin/env bash
set -euo pipefail
rclone lsf -R --files-only "$1:loki/fake" | jq -Rrn --argjson now "$(date +%s)" '
  def hex: ascii_downcase | explode | reduce .[] as $c (0; . * 16 + (if $c > 96 then $c - 87 else $c - 48 end));
  [inputs | split("/")[-1] | split(":") | select(length == 3) | ($now - (.[1] | hex / 1000)) / 3600]
  | "chunks=\(length) expired=\(map(select(. > 172 and . < 720)) | length) orphans_over_30d=\(map(select(. >= 720)) | length)"'
```

```bash file=gen.sh
#!/usr/bin/env bash
set -u
d=/var/lib/trial
ip=$(kubectl -n logging get svc loki -o jsonpath='{.spec.clusterIP}')
n=$(cat "$d/gen.count" 2>/dev/null || echo 0)
while [ ! -e "$d/gen.stop" ]; do
  t=$(date +%s%N)
  head -c 12000 /dev/urandom | base64 -w 150 | head -n 80 | jq -Rnc --arg t "$t" --argjson n "$n" '
    [inputs] | to_entries | {streams: (group_by(.key % 64) | map({
      stream: {job: "trialgen", s: "\(.[0].key % 64)"},
      values: map([$t, "seq=\($n + .key) \(.value)"])}))}' > "$d/gen.json"
  until curl -sf --max-time 20 -H 'Content-Type: application/json' --data-binary "@$d/gen.json" "http://$ip:3100/loki/api/v1/push"; do
    date -u +%FT%TZ >> "$d/gen.retry"
    sleep 2
  done
  n=$((n + 80))
  echo "$n" > "$d/gen.count"
  sleep 1
done
```

```bash file=loki-count.sh
#!/usr/bin/env bash
set -euo pipefail
t=$(date -u -d "$1" +%s)
end=$(date +%s)
sum=0
while [ "$t" -lt "$end" ]; do
  t=$((t + 3600))
  n=$(bash /var/lib/trial/lq.sh 'sum(count_over_time({job="trialgen"}[1h]))' "@$t" | cut -f2)
  sum=$((sum + ${n:-0}))
done
echo "queried=$sum pushed=$(cat /var/lib/trial/gen.count)"
```

```bash file=loki.sh
#!/usr/bin/env bash
set -euo pipefail
. /var/lib/trial/creds.env
jq -n '{stringData: {MINIO_LOKI_ACCESS_KEY: "loki", MINIO_LOKI_SECRET_KEY: env.LOKI_SECRET_KEY}}' > /dev/shm/p.json
kubectl -n logging patch secret loki-s3-credentials --patch-file /dev/shm/p.json
rm /dev/shm/p.json
kubectl apply -f /restore/trial/loki-ruler-rules.yaml
helm upgrade --install loki loki --repo https://grafana.github.io/helm-charts --version 6.55.0 -n logging -f /restore/trial/loki.yaml --wait --timeout 10m
```

```bash file=lq.sh
#!/usr/bin/env bash
set -euo pipefail
q=$(jq -rn --arg q "$1" '$q | @uri')
t=$(date -u -d "$2" +%s)
kubectl get --raw "/api/v1/namespaces/logging/pods/loki-0:3100/proxy/loki/api/v1/query?query=$q&time=$t" \
  | jq -r '.data.result[] | [(.metric | tostring), .value[1]] | @tsv' | sort
```

```bash file=mem-report.sh
#!/usr/bin/env bash
set -euo pipefail
awk -v from="$1" '$1 >= from {
  if (p && $1 - p > g) g = $1 - p
  p = $1; h = int(($1 - from) / 3600); n[h]++; w[h] += $3; r[h] += $4; last = h
  if ($3 > m) m = $3
}
END {
  for (i = 0; i <= last; i++) if (n[i]) printf "hour %2d  samples %2d  working set %4d MiB  rss %4d MiB\n", i, n[i], w[i] / n[i] / 1048576, r[i] / n[i] / 1048576
  printf "peak working set %d MiB, longest gap %d s\n", m / 1048576, g
}' /var/lib/trial/mem.tsv
```

```bash file=outage.sh
#!/usr/bin/env bash
set -u
d=/var/lib/trial
export SSL_CERT_FILE=$d/ca.pem
try() { if timeout 25 "$@" > /dev/null 2>&1; then echo ok; else echo FAIL; fi; }
while [ ! -e "$d/outage.stop" ]; do
  echo "$(date -u +%T)" \
    "vault=$(kubectl -n vault get pod vault-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2> /dev/null || true)" \
    "list=$(try rclone --retries 1 lsf rustfs:trial/fixed)" \
    "read=$(try rclone --retries 1 cat rustfs:trial/fixed/big)" \
    "write=$(try rclone --retries 1 --low-level-retries 1 --ignore-checksum copyto /etc/os-release "rustfs:trial/outage/$(date +%s)")" \
    "pull=$(try skopeo --insecure-policy inspect --raw --authfile "$d/auth.json" "docker://registry.gentoo.lan/$(head -n 1 "$d/digests.txt")")" \
    "restarts=$(kubectl -n rustfs get pod -l app.kubernetes.io/name=rustfs -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}')"
  sleep 15
done
```

```bash file=prepare.sh
#!/usr/bin/env bash
set -euo pipefail
d=/var/lib/trial
t=/restore/trial
install -d -m 700 "$d" /root/.config/rclone
umask 077
h() { head -c 20 /dev/urandom | od -An -vtx1 | tr -d ' \n'; }
[ -e "$d/creds.env" ] || cat > "$d/creds.env" <<C
export ROOT_ACCESS_KEY=root$(h | cut -c1-8) ROOT_SECRET_KEY=$(h)
export ZOT_SECRET_KEY=$(h) LOKI_SECRET_KEY=$(h)
export OIDC_CLIENT_ID=$(h) OIDC_CLIENT_SECRET=$(h) SSO_PASSWORD=$(h)
C
. "$d/creds.env"
get() { kubectl -n "$1" get secret "$2" -o json | jq -r --arg k "$3" '.data[$k] | @base64d'; }
MINIO_USER=$(get minio minio-root-credentials rootUser)
MINIO_PASSWORD=$(get minio minio-root-credentials rootPassword)
export MINIO_USER MINIO_PASSWORD
secret() { jq -n --arg ns "$1" --arg n "$2" "{apiVersion: \"v1\", kind: \"Secret\", metadata: {namespace: \$ns, name: \$n}, stringData: $3}" | kubectl apply -f -; }
kubectl apply -f "$t/namespace.yaml"
secret rustfs rustfs-root '{RUSTFS_ACCESS_KEY: env.ROOT_ACCESS_KEY, RUSTFS_SECRET_KEY: env.ROOT_SECRET_KEY}'
secret rustfs rustfs-oidc '{clientId: env.OIDC_CLIENT_ID, clientSecret: env.OIDC_CLIENT_SECRET}'
secret rustfs rustfs-admin '{
  ROOT_ACCESS_KEY: env.ROOT_ACCESS_KEY, ROOT_SECRET_KEY: env.ROOT_SECRET_KEY,
  ZOT_SECRET_KEY: env.ZOT_SECRET_KEY, LOKI_SECRET_KEY: env.LOKI_SECRET_KEY,
  RC_HOST_local: "http://\(env.ROOT_ACCESS_KEY):\(env.ROOT_SECRET_KEY)@rustfs-svc.rustfs.svc.cluster.local:9000",
  RC_HOST_minio: "http://\(env.MINIO_USER | @uri):\(env.MINIO_PASSWORD | @uri)@minio.minio.svc.cluster.local:9000"}'
kubectl -n registry get secret gentoo-internal-ca-bundle -o json \
  | jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: "rustfs"}}' | kubectl apply -f -
get registry gentoo-internal-ca-bundle ca.crt > "$d/ca.pem"
get registry zot-auth username > "$d/u"
get registry zot-auth password > "$d/p"
jq -n --rawfile u "$d/u" --rawfile p "$d/p" '{auths: {"registry.gentoo.lan": {auth: ("\($u | rtrimstr("\n")):\($p | rtrimstr("\n"))" | @base64)}}}' > "$d/auth.json"
rm "$d/u" "$d/p"
kubectl -n rustfs create configmap rustfs-setup --from-file="$t/setup.sh" --from-file="$t/policy.json" --dry-run=client -o yaml | kubectl apply -f -
ip=$(kubectl -n kube-system get svc traefik -o jsonpath='{.spec.clusterIP}')
jq -n --arg ip "$ip" '{apiVersion: "v1", kind: "ConfigMap", metadata: {namespace: "kube-system", name: "coredns-custom"},
  data: {"gentoo-lan.server": "gentoo.lan:53 {\n  errors\n  hosts {\n    \($ip) sso.gentoo.lan\n    \($ip) registry.gentoo.lan\n    \($ip) rustfs.gentoo.lan\n  }\n}\n"}}' | kubectl apply -f -
kubectl -n kube-system rollout restart deploy/coredns
install -m 755 "$t"/*.sh "$d/"
echo prepared
```

```bash file=pull-all.sh
#!/usr/bin/env bash
set -u
out=$1
d=/var/lib/trial
export SSL_CERT_FILE=$d/ca.pem
: > "$out"
while read -r ref; do
  rm -rf "$d/img"
  if skopeo --insecure-policy copy -q --all --src-authfile "$d/auth.json" "docker://registry.gentoo.lan/$ref" "dir:$d/img" 2>> "$out.err"; then
    echo "ok $ref" >> "$out"
  else
    echo "FAIL $ref" >> "$out"
  fi
done < "$d/digests.txt"
rm -rf "$d/img"
cut -d' ' -f1 "$out" | sort | uniq -c
```

```bash file=push-gc.sh
#!/usr/bin/env bash
set -euo pipefail
d=/var/lib/trial
export SSL_CERT_FILE=$d/ca.pem
o=$d/oci
img=registry.gentoo.lan/trial/gc
rm -rf "$o" "$d/pulled"
mkdir -p "$o/blobs/sha256" "$d/layer"
head -c 5000000 /dev/urandom > "$d/layer/random"
tar -C "$d/layer" -cf "$d/layer.tar" random
add() { s=$(sha256sum < "$1" | cut -c1-64); mv "$1" "$o/blobs/sha256/$s"; echo "$s"; }
size() { stat -c %s "$o/blobs/sha256/$1"; }
l=$(add "$d/layer.tar")
jq -nc --arg l "$l" '{architecture: "amd64", os: "linux", config: {}, rootfs: {type: "layers", diff_ids: ["sha256:\($l)"]}}' > "$d/c.json"
c=$(add "$d/c.json")
jq -nc --arg l "$l" --arg c "$c" --argjson ls "$(size "$l")" --argjson cs "$(size "$c")" '{schemaVersion: 2,
  mediaType: "application/vnd.oci.image.manifest.v1+json",
  config: {mediaType: "application/vnd.oci.image.config.v1+json", digest: "sha256:\($c)", size: $cs},
  layers: [{mediaType: "application/vnd.oci.image.layer.v1.tar", digest: "sha256:\($l)", size: $ls}]}' > "$d/m.json"
m=$(add "$d/m.json")
jq -nc --arg m "$m" --argjson ms "$(size "$m")" '{schemaVersion: 2, manifests: [{mediaType: "application/vnd.oci.image.manifest.v1+json", digest: "sha256:\($m)", size: $ms, annotations: {"org.opencontainers.image.ref.name": "v1"}}]}' > "$o/index.json"
echo '{"imageLayoutVersion":"1.0.0"}' > "$o/oci-layout"
[ -z "${BUILD_ONLY:-}" ] || exit 0
in_bucket() { rclone lsf -R --files-only rustfs:zot/trial/gc | grep -c -e "$l" -e "$m" || true; }
skopeo --insecure-policy copy -q --preserve-digests --dest-authfile "$d/auth.json" "oci:$o:v1" "docker://$img:v1"
skopeo --insecure-policy copy -q --src-authfile "$d/auth.json" "docker://$img@sha256:$m" "dir:$d/pulled"
cmp "$d/pulled/$l" "$o/blobs/sha256/$l" && echo "pulled by digest, layer identical"
echo "layer and manifest in bucket: $(in_bucket)"
skopeo delete --authfile "$d/auth.json" "docker://$img:v1"
if skopeo inspect --raw --authfile "$d/auth.json" "docker://$img@sha256:$m" > /dev/null 2>&1; then echo "STILL SERVED"; else echo "deleted image is no longer served"; fi
for i in $(seq 40); do
  n=$(in_bucket)
  if [ "$n" = 0 ]; then echo "collected after about $((i * 30)) s"; exit 0; fi
  sleep 30
done
echo "NOT COLLECTED after 20 min"
exit 1
```

```bash file=raw.sh
#!/usr/bin/env bash
set -euo pipefail
pv=$(kubectl -n rustfs get pvc rustfs-data -o jsonpath='{.spec.volumeName}')
raw() { tr '\0' '\n' < "/dev/longhorn/$pv" | grep -a -c -F -e "$1" || true; }
for b in plain trial; do
  m=marker-$(head -c 8 /dev/urandom | od -An -vtx1 | tr -d ' \n')
  yes "$m" 2> /dev/null | head -c 10000000 > /dev/shm/m || true
  rclone --ignore-checksum copyto /dev/shm/m "rustfs:$b/raw-check"
  sync
  echo "$b: readable lines on the raw volume: $(raw "$m")"
done
rm /dev/shm/m
echo "image manifests readable on the raw volume: $(raw '"schemaVersion"')"
```

```bash file=rclone-conf.sh
#!/usr/bin/env bash
set -euo pipefail
umask 077
. /var/lib/trial/creds.env
get() { kubectl -n "$1" get secret "$2" -o json | jq -r --arg k "$3" '.data[$k] | @base64d'; }
remote() {
  printf '[%s]\ntype = s3\nprovider = Other\nregion = us-east-1\nforce_path_style = true\nno_check_bucket = true\nendpoint = http://%s:9000\naccess_key_id = %s\nsecret_access_key = %s\n' "$@"
}
m=$(kubectl -n minio get svc minio -o jsonpath='{.spec.clusterIP}')
r=$(kubectl -n rustfs get svc rustfs-svc -o jsonpath='{.spec.clusterIP}')
{
  remote minio "$m" "$(get minio minio-root-credentials rootUser)" "$(get minio minio-root-credentials rootPassword)"
  remote rustfs "$r" "$ROOT_ACCESS_KEY" "$ROOT_SECRET_KEY"
  remote as-zot "$r" zot "$ZOT_SECRET_KEY"
  remote as-loki "$r" loki "$LOKI_SECRET_KEY"
} > /root/.config/rclone/rclone.conf
rclone listremotes
```

```bash file=read-loop.sh
#!/usr/bin/env bash
set -u
d=/var/lib/trial
export SSL_CERT_FILE=$d/ca.pem
loki=$(kubectl -n logging get svc loki -o jsonpath='{.spec.clusterIP}')
while [ ! -e "$d/gen.stop" ]; do
  ref=$(shuf -n 1 "$d/digests.txt")
  rm -rf "$d/img-loop"
  if skopeo --insecure-policy copy -q --all --src-authfile "$d/auth.json" "docker://registry.gentoo.lan/$ref" "dir:$d/img-loop" 2>> "$d/read-loop.err"; then r=ok; else r=FAIL; fi
  n=$(curl -sG --max-time 60 "http://$loki:3100/loki/api/v1/query" --data-urlencode 'query=sum(count_over_time({job="trialgen"}[1h]))' | jq -r '.data.result[0].value[1]')
  echo "$(date -u +%FT%TZ) pull=$r lines_last_hour=$n $ref" >> "$d/read-loop.log"
  sleep 600
done
```

```bash file=registries.sh
#!/usr/bin/env bash
set -euo pipefail
umask 077
d=/etc/rancher/k3s
install -D -m 644 /var/lib/trial/ca.pem "$d/certs/gentoo-internal-ca.crt"
jq '(.auths["registry.gentoo.lan"].auth | @base64d | capture("^(?<username>[^:]*):(?<password>.*)$"; "s")) as $a
  | {mirrors: {"registry.gentoo.lan": {endpoint: ["https://registry.gentoo.lan"]}},
     configs: {"registry.gentoo.lan": {auth: $a, tls: {ca_file: "/etc/rancher/k3s/certs/gentoo-internal-ca.crt"}}}}' \
  /var/lib/trial/auth.json > "$d/registries.yaml"
systemctl restart k3s
kubectl wait --for=condition=Ready node/cachyos --timeout=5m
```

```bash file=restore.sh
#!/usr/bin/env bash
set -euo pipefail
name=$1
backup=$2
shift 2
x=ephemeralreports.reports.kyverno.io,policyreports.wgpolicyk8s.io,servicemonitors.monitoring.coreos.com,podmonitors.monitoring.coreos.com,certificaterequests.cert-manager.io,events,events.events.k8s.io
kubectl -n velero exec deploy/velero -c velero -- /velero restore create "$name" --from-backup "$backup" --exclude-resources "$x" "$@" --wait
kubectl -n velero get restores.velero.io "$name" -o jsonpath='{.status.phase} errors={.status.errors} warnings={.status.warnings}{"\n"}'
```

```bash file=sample.sh
#!/usr/bin/env bash
set -u
while :; do
  kubectl get --raw /api/v1/nodes/cachyos/proxy/stats/summary | jq -r '
    .pods[] | select(.podRef.namespace == "rustfs" and (.podRef.name | startswith("rustfs-")))
    | .podRef.name as $p | .containers[] | select(.name == "rustfs")
    | [(now | floor), $p, .memory.workingSetBytes, .memory.rssBytes] | @tsv' >> /var/lib/trial/mem.tsv
  sleep 60
done
```

```bash file=setup.sh
#!/bin/sh
set -eu
export RC_HOST_local="http://$ROOT_ACCESS_KEY:$ROOT_SECRET_KEY@$RUSTFS_ADDR"
for b in zot loki; do
  rc mb "local/$b" --ignore-existing
  rc bucket encryption set "local/$b" --mode sse-s3
  sed "s/BUCKET/$b/" /setup/policy.json > "/tmp/$b.json"
  rc admin policy create local "$b" "/tmp/$b.json"
done
rc admin user add local zot "$ZOT_SECRET_KEY"
rc admin user add local loki "$LOKI_SECRET_KEY"
rc admin policy attach local zot --user zot
rc admin policy attach local loki --user loki
echo setup-done
```

```bash file=sse.sh
#!/usr/bin/env bash
set -u
one() {
  u=$(rclone link --expire 1h "rustfs:$1" 2> /dev/null)
  curl -s -o /dev/null -D - -r 0-0 "$u" | tr -d '\r' | grep -i '^x-amz-server-side-encryption:' || echo "NOT ENCRYPTED $1"
}
export -f one
rclone lsf -R --files-only "rustfs:$1" | sed "s|^|$1/|" | tr '\n' '\0' | xargs -0 -P 8 -I{} bash -c 'one "$1"' _ {} | sort | uniq -c
```

```bash file=unit.sh
#!/usr/bin/env bash
set -euo pipefail
n=$1
shift
install -m 755 /restore/trial/*.sh /var/lib/trial/
systemctl reset-failed "trial-$n" 2> /dev/null || true
systemd-run --quiet --unit="trial-$n" -p Restart=on-failure -E PATH="$PATH" -E HOME=/root -E KUBECONFIG=/etc/rancher/k3s/k3s.yaml bash "/var/lib/trial/$n.sh" "$@"
```

```bash file=users.sh
#!/usr/bin/env bash
set -u
try() { if rclone --retries 1 --low-level-retries 1 "$@" > /dev/null 2>&1; then echo ok; else echo refused; fi; }
for b in zot loki; do rclone --ignore-checksum copyto /etc/os-release "rustfs:$b/users/seed"; done
for u in zot loki; do
  for b in zot loki; do
    echo "$u on $b: list=$(try lsf "as-$u:$b/users")" \
      "read=$(try cat "as-$u:$b/users/seed")" \
      "write=$(try --ignore-checksum copyto /etc/os-release "as-$u:$b/users/$u")" \
      "delete=$(try deletefile "as-$u:$b/users/seed")"
    rclone --ignore-checksum copyto /etc/os-release "rustfs:$b/users/seed"
  done
done
for b in zot loki; do rclone delete "rustfs:$b/users"; done
```

```bash file=vault-side.sh
#!/usr/bin/env bash
set -euo pipefail
cd /restore/trial
vx() { bash vx.sh "$@"; }
kubectl create clusterrolebinding vault-server-binding --clusterrole=system:auth-delegator --serviceaccount=vault:vault \
  --dry-run=client -o yaml | kubectl apply -f -
VX_IN=/var/lib/rancher/k3s/server/tls/server-ca.crt vx write auth/kubernetes/config \
  kubernetes_host=https://kubernetes.default.svc kubernetes_ca_cert=- disable_iss_validation=true
[ "$(vx secrets list -format=json | jq 'has("transit/")')" = true ] || vx secrets enable transit
vx write -f transit/keys/rustfs type=aes256-gcm96 auto_rotate_period=2160h > /dev/null
vx write -f transit/keys/rustfs-internal-kms-probe type=aes256-gcm96 > /dev/null
VX_IN=rustfs-kms.hcl vx policy write rustfs-kms -
vx write auth/kubernetes/role/rustfs bound_service_account_names=rustfs bound_service_account_namespaces=rustfs \
  token_policies=rustfs-kms token_ttl=1h
```

```bash file=verify.sh
#!/usr/bin/env bash
set -u
one() {
  got=$(rclone cat "rustfs:trial/$1" 2> /dev/null | sha256sum | cut -c1-64)
  if [ "$got" = "$2" ]; then echo intact; else echo "LOST $1"; fi
}
export -f one
xargs -P 8 -L 1 bash -c 'one "$0" "$1"' | sort | uniq -c
```

```bash file=vx.sh
#!/usr/bin/env bash
set -euo pipefail
{ head -n 1 "${VX_TOKEN:-/var/lib/trial/vault-token}" | tr -d '\n'; echo; [ -z "${VX_IN:-}" ] || cat "$VX_IN"; } \
  | kubectl -n vault exec -i vault-0 -- env VAULT_SKIP_VERIFY=true sh -c 'IFS= read -r VAULT_TOKEN; export VAULT_TOKEN; exec vault "$@"' vault "$@"
```

```bash file=writer.sh
#!/usr/bin/env bash
set -u
run=$1
put() {
  local w=$1 i=0 f k n s
  f=$(mktemp -p /dev/shm)
  while :; do
    k=$run/$w-$i
    if [ $((i % 10)) -eq 9 ]; then n=12000000; else n=$((RANDOM * 30 + 1)); fi
    head -c "$n" /dev/urandom > "$f"
    s=$(sha256sum < "$f" | cut -c1-64)
    rclone --ignore-checksum --retries 1 --low-level-retries 1 --s3-upload-cutoff 8M --s3-chunk-size 5M \
      copyto "$f" "rustfs:trial/$k" 2> /dev/null && echo "$k $s"
    i=$((i + 1))
    sleep 0.2
  done
}
for w in 1 2 3 4; do put "$w" & done
wait
```

```bash file=zot-config.sh
#!/usr/bin/env bash
set -euo pipefail
kubectl -n registry get configmap zot-config -o json \
  | jq --arg c "$(kubectl -n registry get configmap zot-config -o jsonpath='{.data.config\.json}' | jq "$1")" \
    '{apiVersion, kind, metadata: {name: .metadata.name, namespace: .metadata.namespace}, data: (.data | .["config.json"] = $c)}' \
  | kubectl apply --server-side --force-conflicts -f -
kubectl -n registry rollout restart deploy/zot
kubectl -n registry rollout status deploy/zot --timeout=10m
```

```bash file=zot-to-rustfs.sh
#!/usr/bin/env bash
set -euo pipefail
. /var/lib/trial/creds.env
jq -n '{stringData: {AWS_ACCESS_KEY_ID: "zot", AWS_SECRET_ACCESS_KEY: env.ZOT_SECRET_KEY}}' > /dev/shm/p.json
kubectl -n registry patch secret zot-s3-credentials --patch-file /dev/shm/p.json
rm /dev/shm/p.json
kubectl -n registry patch deploy zot -p '{"spec": {"template": {"spec": {"initContainers": [{"name": "wait-for-minio",
  "command": ["sh", "-c", "until nc -z -w2 rustfs-svc.rustfs.svc.cluster.local 9000; do sleep 2; done"]}]}}}}'
bash /var/lib/trial/zot-config.sh '.storage.storageDriver.regionendpoint = "http://rustfs-svc.rustfs.svc.cluster.local:9000"'
```
