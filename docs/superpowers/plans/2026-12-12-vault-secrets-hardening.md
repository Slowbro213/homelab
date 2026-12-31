# Vault and Secrets Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Apply the chapter 06 review's selected fixes: issues 2, 3, 5, 6 and 8, plus cleanups 1, 2, 3, 5, 6, 7, 8 and 9. Record cleanup 4 (token lifetimes) as a pinned roadmap item. Then bring `CLAUDE.md` and the Kubernetes book's chapter 06 back in line with the cluster.

**Architecture:** Each change goes into Git, where Argo CD applies it, unless it lives only inside Vault. Those changes (roles, KV settings, audit devices, Raft membership, policies) go through Vault's HTTP API with the root token. The token travels as a curl header file through an SSH tunnel to a `kubectl port-forward` on cachyos. Tasks are ordered so that every Secret-data change (`excludeRaw`, credential merge) lands *before* VSO's `rolloutRestartTargets` exist. Otherwise, those changes would restart every consumer. For issue 2, Vault moves to a **single Raft voter (`vault-0`) pinned to cachyos**. Its data volume gets a **second Longhorn replica on tux**, so the data still exists on two disks. An outage on `tux` then leaves Vault running. An outage on `cachyos` already stops the whole control plane.

**Tech Stack:** Argo CD (app of apps, Helm `valuesObject`), HashiCorp Vault 1.21 (Helm chart 0.32.0, Raft, awskms seal), Vault Secrets Operator 1.4.0, kube-prometheus-stack 84.5.0, Grafana Alloy chart 1.8.0, Longhorn, kustomize-applied NetworkPolicies, the book's `build.py`/`check.py`.

## Global Constraints

- Pushing to `main` deploys. Push only after that task's local validation passes. `nixos/` and `external/` are not touched.
- No `Co-Authored-By` or other attribution trailer in commit messages (`CLAUDE.md` overrides the harness reminder).
- No explanatory comments in repo files. Put the reasoning in commit messages.
- Never print secret values. Compare values in-process and print only `MATCH`/`DIFF`. Never pass the root token as a CLI argument; it goes only into a curl header file (`-H @<(...)`). Never `sops -d` to stdout.
- No `sudo` over SSH. Run all `kubectl` on cachyos: `ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31`.
- Don't touch the Released PV `pvc-8e3e7a51-be84-48d7-91c1-539a14cc8828`.
- `vault-sync-secrets` has `prune: false`. Objects removed from `apps/secrets/vault-sync/` must also be deleted with `kubectl`.
- The Vault StatefulSet uses `updateStrategy: OnDelete`, so a server config change needs a manual pod delete.
- Workstation has `helm` and `jq` but no `yq`, `kustomize` or PyYAML. Use `nix-shell -p yq-go --run 'yq ...'` to pull `valuesObject` out of an Application, and use `kubectl apply --dry-run=server` over SSH for CRs.
- `CLAUDE.md` and `docs/roadmap.md` have uncommitted changes from the user that predate this plan. Don't commit them without asking (Task 13).
- Ignore the `SecretSynced=False` condition on all 44 VaultStaticSecrets. It is a stale condition from the 2026-12-07 outage; `Healthy`/`Ready` are the live signals.

## Facts this plan relies on (verified 2026-12-12)

- Vault pods: `vault-0` on cachyos, `vault-1` on `registry.gentoo.lan` (tux). Raft node IDs equal pod names. `data-vault-0` is PV `pvc-c0ec863c-9fd7-4b7a-a52f-5da38c1ef1c9`. StorageClass `longhorn-rwo` has `numberOfReplicas: "1"`, `dataLocality: disabled`.
- The Vault chart sets the PDB to `maxUnavailable: 0` when `server.ha.replicas` is 1 (`_helpers.tpl` `vault.pdb.maxUnavailable`), which would block node drains. Disable it.
- The `vault-internal-tls` Secret in `vault` has `ca.crt`. Its SANs include `vault-active.vault.svc`. The `vault` namespace has no internal-CA bundle.
- `/vault/audit` on vault-0 is `drwxrwsr-x root:vault`, writable by the Vault process.
- VSO metrics: kube-rbac-proxy Service `vault-secrets-operator-metrics-service`, port name `https` (8443), labels include `control-plane: controller-manager`. Prometheus' ClusterRole already has `nonResourceURLs: [/metrics] get`, so the proxy's SubjectAccessReview passes without new RBAC. Useful VSO metric: `controller_runtime_reconcile_errors_total{controller=...}`.
- The Vault chart's ServiceMonitor selects the `vault-active` Service and scrapes `/v1/sys/metrics?format=prometheus`.
- Prometheus selects ServiceMonitors and PrometheusRules labeled `release: monitoring`, in any namespace.
- The duplicated MinIO credentials match exactly (compared in-process):
  - `minio/minio-loki-credentials {accessKey,secretKey}` = `logging/loki-s3-credentials {MINIO_LOKI_ACCESS_KEY,MINIO_LOKI_SECRET_KEY}`
  - `minio/minio-zot-credentials` = `registry/zot-s3-credentials {AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY}`
  - `minio/minio-postgres-credentials` = `databases/postgres-s3-credentials {ACCESS_KEY_ID,ACCESS_SECRET_KEY}`
- All 25 Grafana dashboard ConfigMaps and its datasource ConfigMap are in `monitoring`. No Secrets carry Grafana sidecar labels.
- The Alloy config uses only `discovery.kubernetes` (pods), `loki.source.kubernetes`, `loki.source.journal` and `loki.write`. It does not need Secrets or ConfigMaps.
- The live namespaces `cntdwn` and `programmingclub` carry restricted PSS labels plus `trust.gentoo.lan/internal-ca: "true"`. The label was last written by Velero and has no source in Git.
- None of the 34 VSS without `excludeRaw` has a `transformation:` block, and in each of them `destination:` is the last key under `spec:`.
- Nothing in the repo uses `vault.hashicorp.com/agent-inject`.

## File map

| File | Change | Task |
| --- | --- | --- |
| `apps/secrets/vault-sync/vault-auth.yaml` | remove the `cert-manager` ServiceAccount and VaultAuth | 3 |
| `apps/cert-manager/cloudflare-token-vaultstaticsecret.example.yaml` | gains that ServiceAccount + VaultAuth, so the example is self-contained | 3 |
| `apps/secrets/vault-sync/token-reviewer.yaml` | delete | 3 |
| `apps/secrets/vault-sync/kustomization.yaml` | drop `token-reviewer.yaml` | 3 |
| `clusters/gentoo/apps/infra/vault/vault.yaml` | injector off; single voter, nodeSelector, PDB off, telemetry; ServiceMonitor | 4, 9, 11 |
| `apps/security-baseline/network-policies/vault.yaml` | drop injector egress; add metrics ingress | 4, 11 |
| `apps/security-baseline/namespaces.yaml` | add `cntdwn`, `programmingclub` | 5 |
| `apps/secrets/vault-sync/static-secrets.yaml` | `excludeRaw` ×34; three VSS repointed at `minio/*`; `rolloutRestartTargets` | 6, 7, 12 |
| `clusters/gentoo/apps/infra/monitoring.yaml` | Grafana RBAC namespaced, sidecars ConfigMap-only; KSM without `secrets` | 8 |
| `clusters/gentoo/apps/infra/logging/alloy-logs.yaml` | explicit RBAC rules without Secrets/ConfigMaps | 8 |
| `clusters/gentoo/apps/infra/vault/vault-secrets-operator.yaml` | ServiceMonitor | 11 |
| `apps/security-baseline/network-policies/vault-secrets-operator.yaml` | metrics ingress from Prometheus | 11 |
| `apps/security-baseline/network-policies/monitoring.yaml` | Prometheus egress to Vault/VSO | 11 |
| `apps/monitoring/config/prometheus-rule-vault.yaml` (new) + `kustomization.yaml` | alerts | 11 |
| `CLAUDE.md`, `docs/roadmap.md` | Vault topology/audit/alerts; pinned token-lifetimes item | 13 |
| `~/Downloads/docs/kubernetes-book/research/security-and-recovery.md` (lines 84–883) | chapter 06 | 14 |

---

### Task 1: Tooling and baseline

**Files:** scratchpad only: `$SP` = `/tmp/claude-1000/-home-slowking-Github-homelab/d9eda436-8d3d-4565-ac71-34e50e024668/scratchpad`. If the session differs, use the current scratchpad and adjust every path below.

**Interfaces:**
- Produces:
  - `$SP/k.sh '<remote shell>'`: runs a command on cachyos.
  - `$SP/vault-tunnel.sh`: long-running. Exposes Vault at `https://vault-active.vault.svc:18200` locally.
  - `$SP/vault-api.sh METHOD PATH [BODYFILE|-] [CONTENT_TYPE]`: root-token API call that prints the JSON response.
  - `$SP/argo-wait.sh APP`: waits for the root app to reach HEAD and for APP to be Synced/Healthy.
  - `$SP/baseline/*`: pre-change snapshots.

- [ ] **Step 1: Write the helpers**

```bash
SP=/tmp/claude-1000/-home-slowking-Github-homelab/d9eda436-8d3d-4565-ac71-34e50e024668/scratchpad
mkdir -p $SP/baseline
cat > $SP/k.sh <<'EOF'
#!/usr/bin/env bash
exec ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "$@"
EOF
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
method=$1 path=$2 body=${3:-} ct=${4:-application/json}
tok=$(sed -n 's/^VAULT_ROOT_TOKEN=//p' "$REPO/.env"); tok=${tok%\"}; tok=${tok#\"}; tok=${tok%\'}; tok=${tok#\'}
url="https://vault-active.vault.svc:18200/v1/$path"
common=(-sS --fail-with-body --cacert "$REPO/nixos/assets/gentoo-internal-ca.crt" --resolve vault-active.vault.svc:18200:127.0.0.1 -X "$method")
if [ -n "$body" ]; then
  curl "${common[@]}" -H @<(printf 'X-Vault-Token: %s\n' "$tok") -H "Content-Type: $ct" --data-binary "@$body" "$url"
else
  curl "${common[@]}" -H @<(printf 'X-Vault-Token: %s\n' "$tok") "$url"
fi
EOF
cat > $SP/argo-wait.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SP=$(dirname "$0"); app=$1
rev=$(git -C /home/slowking/Github/homelab rev-parse HEAD)
$SP/k.sh "kubectl -n argocd annotate application gentoo-root argocd.argoproj.io/refresh=normal --overwrite >/dev/null"
for i in $(seq 1 60); do
  r=$($SP/k.sh "kubectl -n argocd get application gentoo-root -o jsonpath='{.status.sync.revision} {.status.sync.status}'")
  [ "$r" = "$rev Synced" ] && break; sleep 10
done
$SP/k.sh "kubectl -n argocd annotate application $app argocd.argoproj.io/refresh=normal --overwrite >/dev/null"
for i in $(seq 1 60); do
  s=$($SP/k.sh "kubectl -n argocd get application $app -o jsonpath='{.status.sync.status} {.status.health.status} {.status.operationState.phase}'")
  case "$s" in "Synced Healthy Succeeded"|"Synced Healthy ") echo "$app: $s at $rev"; exit 0;; esac
  sleep 10
done
echo "$app NOT settled: $s"; exit 1
EOF
chmod 700 $SP/*.sh
```

`argo-wait.sh` sleeps in a loop, so start it with `run_in_background: true` and wait for the completion notification.

- [ ] **Step 2: Start the tunnel (background) and test it**

Start `$SP/vault-tunnel.sh` with `run_in_background: true`, then:

Run: `$SP/vault-api.sh GET sys/storage/raft/configuration | jq -c '[.data.config.servers[]|{node_id,leader,voter}]'`
Expected: `[{"node_id":"vault-0",...,"voter":true},{"node_id":"vault-1",...,"voter":true}]`. Exactly one entry has `leader: true`.

The tunnel dies whenever the active pod changes. If a later call fails with `Connection refused`, restart the tunnel.

- [ ] **Step 3: Record the baseline**

```bash
$SP/k.sh 'kubectl get vaultstaticsecrets -A -o json' | jq -r '.items[]|"\(.metadata.namespace)/\(.spec.destination.name)"' | sort > $SP/baseline/vss-dest.txt
$SP/k.sh 'for l in $(kubectl get vaultstaticsecrets -A -o json | jq -r ".items[]|\"\(.metadata.namespace)/\(.spec.destination.name)\""); do printf "%s " $l; kubectl -n ${l%%/*} get secret ${l#*/} -o json | jq -c ".data|keys"; done' > $SP/baseline/secret-keys.txt
$SP/k.sh 'kubectl get pods -A -o json' | jq -r '.items[]|"\(.metadata.namespace)/\(.metadata.name) \([.status.containerStatuses[]?.restartCount]|add)"' | sort > $SP/baseline/pods.txt
$SP/vault-api.sh GET sys/audit | jq -c '.data|with_entries(.value|={type,options})' > $SP/baseline/audit.json
$SP/vault-api.sh GET secret/config | jq -c .data > $SP/baseline/kv-config.json
wc -l $SP/baseline/*.txt; cat $SP/baseline/audit.json $SP/baseline/kv-config.json
```

Expected: 44 lines in `vss-dest.txt`. `audit.json` shows `file/` with `file_path: /tmp/vault-audit.log`. `kv-config.json` shows `max_versions: 2, cas_required: true`.

---

### Task 2: Vault-only cleanups: drop `debug-any`, raise KV history (cleanups 1, 8)

**Files:** none (Vault runtime state).

- [ ] **Step 1: Confirm nothing logs in with `debug-any`**

Run: `$SP/vault-api.sh GET auth/kubernetes/role/debug-any | jq -c '.data|{bound_service_account_names,bound_service_account_namespaces,token_policies}'`
Expected: `{"bound_service_account_names":["*"],"bound_service_account_namespaces":["*"],"token_policies":["default"]}`

Run: `grep -rn 'role: debug-any' /home/slowking/Github/homelab/apps /home/slowking/Github/homelab/clusters`
Expected: no output.

- [ ] **Step 2: Delete the role**

Run: `$SP/vault-api.sh DELETE auth/kubernetes/role/debug-any && $SP/vault-api.sh LIST auth/kubernetes/role | jq -r '.data.keys[]' | grep -c debug-any`
Expected: `0`.

- [ ] **Step 3: Raise `max_versions` to 10 without changing other settings**

```bash
jq '{max_versions: 10, cas_required: .cas_required, delete_version_after: .delete_version_after}' $SP/baseline/kv-config.json > $SP/kv-config-new.json
$SP/vault-api.sh POST secret/config $SP/kv-config-new.json
$SP/vault-api.sh GET secret/config | jq -c .data
```

Expected: `{"cas_required":true,"delete_version_after":"0s","max_versions":10}`. `delete_version_after` keeps its baseline value.

Nothing to commit. Record both changes for Task 14.

---

### Task 3: Remove unused auth objects (cleanups 2, 3)

**Files:**
- Modify: `apps/secrets/vault-sync/vault-auth.yaml`: delete the `ServiceAccount vault-sync` in `cert-manager` (around line 8–12) and the `VaultAuth vault` in `cert-manager` (lines 156–167).
- Modify: `apps/cert-manager/cloudflare-token-vaultstaticsecret.example.yaml`
- Delete: `apps/secrets/vault-sync/token-reviewer.yaml`
- Modify: `apps/secrets/vault-sync/kustomization.yaml`

- [ ] **Step 1: Prove the token-reviewer binding is unused**

```bash
$SP/vault-api.sh GET auth/kubernetes/config | jq -c '.data|{token_reviewer_jwt_set,disable_local_ca_jwt,kubernetes_host}'
$SP/k.sh 'kubectl get clusterrolebinding vault-server-binding -o jsonpath="{.roleRef.name} {.subjects[0].namespace}/{.subjects[0].name}"; echo'
```

Expected: `token_reviewer_jwt_set: false`, `disable_local_ca_jwt: false`, which means Vault reviews tokens with its own pod's ServiceAccount. The binding prints `system:auth-delegator vault/vault`. If `token_reviewer_jwt_set` is `true`, stop and report: the reviewer SA might be in use.

- [ ] **Step 2: Edit the files**

In `vault-auth.yaml`, delete these two YAML documents, each together with its `---` separator:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: vault-sync
  namespace: cert-manager
```

```yaml
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultAuth
metadata:
  name: vault
  namespace: cert-manager
spec:
  vaultConnectionRef: vault
  method: kubernetes
  mount: kubernetes
  kubernetes:
    role: cert-manager
    serviceAccount: vault-sync
```

Replace `apps/cert-manager/cloudflare-token-vaultstaticsecret.example.yaml` with:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: vault-sync
  namespace: cert-manager
---
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultAuth
metadata:
  name: vault
  namespace: cert-manager
spec:
  vaultConnectionRef: vault
  method: kubernetes
  mount: kubernetes
  kubernetes:
    role: cert-manager
    serviceAccount: vault-sync
---
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultStaticSecret
metadata:
  name: cloudflare-api-token
  namespace: cert-manager
spec:
  type: kv-v2
  mount: secret
  path: cert-manager/cloudflare
  refreshAfter: 1h
  vaultAuthRef: vault
  destination:
    create: true
    name: cloudflare-api-token
    overwrite: true
    transformation:
      excludeRaw: true
```

Delete `token-reviewer.yaml`, and remove the `  - token-reviewer.yaml` line from `apps/secrets/vault-sync/kustomization.yaml`.

- [ ] **Step 3: Validate**

```bash
cd /home/slowking/Github/homelab
git diff --stat
grep -n 'cert-manager' apps/secrets/vault-sync/vault-auth.yaml
cat apps/secrets/vault-sync/vault-auth.yaml | $SP/k.sh 'kubectl apply --dry-run=server -f - >/dev/null && echo OK'
```

Expected: the grep prints nothing and the dry-run prints `OK`.

- [ ] **Step 4: Commit and push**

```bash
git add apps/secrets/vault-sync/vault-auth.yaml apps/secrets/vault-sync/kustomization.yaml apps/secrets/vault-sync/token-reviewer.yaml apps/cert-manager/cloudflare-token-vaultstaticsecret.example.yaml
git commit -m "vault-sync: drop the unused cert-manager VaultAuth and token reviewer

The cert-manager VaultAuth named a Vault role that does not exist, and
only the unapplied .example.yaml referred to it. Move the ServiceAccount
and VaultAuth into that example so activating it brings everything along
(plus creating the role and policy in Vault).

vault-token-reviewer was never used: Kubernetes auth has no
token_reviewer_jwt and reviews with the Vault pod's own ServiceAccount,
which the chart already binds to system:auth-delegator
(vault-server-binding)."
git push origin main
```

Run `$SP/argo-wait.sh vault-sync-secrets` in the background.

- [ ] **Step 5: Delete the orphans (prune is off)**

```bash
$SP/k.sh 'kubectl -n cert-manager delete vaultauth vault; kubectl -n cert-manager delete sa vault-sync; kubectl -n vault delete sa vault-token-reviewer; kubectl delete clusterrolebinding vault-token-reviewer'
$SP/k.sh 'kubectl get vaultstaticsecrets -A -o json' | jq '[.items[]|select(.status.conditions[]?|select(.type=="Healthy" and .status=="True"))]|length'
```

Expected: four `deleted` lines, then `44`.

---

### Task 4: Disable the agent injector (cleanup 5)

**Files:**
- Modify: `clusters/gentoo/apps/infra/vault/vault.yaml:11-16` (drop `ignoreDifferences`) and `:28-43` (replace the injector block)
- Modify: `apps/security-baseline/network-policies/vault.yaml`: delete the `allow-vault-injector-egress` document (starts line 59/62)

- [ ] **Step 1: Edit `vault.yaml`**

Delete lines 11–16 (the whole `ignoreDifferences:` list and the blank line after it). Replace the `injector:` block (from `injector:` through its `type: RuntimeDefault`) with:

```yaml
        injector:
          enabled: false
```

- [ ] **Step 2: Edit the NetworkPolicy file**

Delete the full YAML document whose `metadata.name` is `allow-vault-injector-egress`, including its `---`.

- [ ] **Step 3: Validate the render**

```bash
cd /home/slowking/Github/homelab
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/vault/vault.yaml" > $SP/vault-values.yaml
helm template vault vault --repo https://helm.releases.hashicorp.com --version 0.32.0 -n vault -f $SP/vault-values.yaml > $SP/vault-render.yaml
grep -c 'agent-injector' $SP/vault-render.yaml
grep -n 'kind:' $SP/vault-render.yaml | sort | uniq -c | sort -rn | head
grep -n 'injector' apps/security-baseline/network-policies/vault.yaml
```

Expected: `0` injector matches in the render, and no injector match in the NetworkPolicy file. The kinds include StatefulSet, Services and the PDB, with no MutatingWebhookConfiguration.

- [ ] **Step 4: Commit and push**

```bash
git add clusters/gentoo/apps/infra/vault/vault.yaml apps/security-baseline/network-policies/vault.yaml
git commit -m "vault: disable the agent injector

No workload uses vault.hashicorp.com/agent-inject; every secret reaches
the cluster through VSO. The injector was a mutating webhook on every
pod create with nothing to do. Its caBundle ignoreDifferences and its
egress NetworkPolicy go with it."
git push origin main
```

Run `$SP/argo-wait.sh vault` and `$SP/argo-wait.sh security-baseline` in the background.

- [ ] **Step 5: Verify it is gone and Vault is untouched**

Run: `$SP/k.sh 'kubectl -n vault get deploy,svc,pods --no-headers; kubectl get mutatingwebhookconfiguration | grep -c vault'`
Expected: no `vault-agent-injector` deployment or service. `vault-0` and `vault-1` have the same restart counts and ages as before. The webhook count is `0`.

---

### Task 5: Give `cntdwn` and `programmingclub` their labels in Git (cleanup 6)

**Files:**
- Modify: `apps/security-baseline/namespaces.yaml` (append)

- [ ] **Step 1: Append two Namespace documents**

```yaml
---
apiVersion: v1
kind: Namespace
metadata:
  name: cntdwn
  labels:
    trust.gentoo.lan/internal-ca: "true"
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
---
apiVersion: v1
kind: Namespace
metadata:
  name: programmingclub
  labels:
    trust.gentoo.lan/internal-ca: "true"
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
```

- [ ] **Step 2: Validate**

Run: `cat apps/security-baseline/namespaces.yaml | $SP/k.sh 'kubectl apply --dry-run=server -f - | grep -E "cntdwn|programmingclub"'`
Expected: both report `configured (server dry run)` or `unchanged (server dry run)`.

- [ ] **Step 3: Commit and push**

```bash
git add apps/security-baseline/namespaces.yaml
git commit -m "security-baseline: declare the cntdwn and programmingclub namespaces

Their trust.gentoo.lan/internal-ca label was last written by a Velero
restore and had no source in Git. Without it trust-manager drops the
CA bundle and VSO in those namespaces fails TLS to Vault. The labels
match what is live, so this changes nothing on the cluster."
git push origin main
```

Run `$SP/argo-wait.sh security-baseline` in the background.

- [ ] **Step 4: Verify Argo owns them now**

Run: `$SP/k.sh 'for n in cntdwn programmingclub; do kubectl get ns $n -o json | jq -c "{n:.metadata.name,track:.metadata.annotations[\"argocd.argoproj.io/tracking-id\"],ca:.metadata.labels[\"trust.gentoo.lan/internal-ca\"]}"; done'`
Expected: both carry a `security-baseline:` tracking id and `ca: "true"`.

---

### Task 6: `excludeRaw` on every VaultStaticSecret (cleanup 7)

**Files:**
- Modify: `apps/secrets/vault-sync/static-secrets.yaml` (34 documents)

- [ ] **Step 1: Check nothing reads `_raw`**

Run: `grep -rn '_raw' /home/slowking/Github/homelab/apps /home/slowking/Github/homelab/clusters | grep -v static-secrets.yaml`
Expected: no output. Consumers that use `envFrom` (`loki`, the frontends) only lose an unused `_raw` environment variable.

- [ ] **Step 2: Insert the transformation with a script**

```bash
cat > $SP/add-exclude-raw.py <<'EOF'
import sys, re
p = sys.argv[1]
docs = re.split(r'(?m)^---[ ]*\n', open(p).read())
out, n = [], 0
for d in docs:
    if 'kind: VaultStaticSecret' in d and 'transformation:' not in d:
        lines = d.split('\n')
        i = lines.index('  destination:')
        j = i + 1
        while j < len(lines) and lines[j].startswith('    '):
            j += 1
        lines[j:j] = ['    transformation:', '      excludeRaw: true']
        d = '\n'.join(lines); n += 1
    out.append(d)
open(p, 'w').write('---\n'.join(out))
print(n)
EOF
python3 -I $SP/add-exclude-raw.py /home/slowking/Github/homelab/apps/secrets/vault-sync/static-secrets.yaml
grep -c 'excludeRaw: true' /home/slowking/Github/homelab/apps/secrets/vault-sync/static-secrets.yaml
```

Expected: `34`, then `44`. The script also turns the stray `--- ` on line 238 into `---`.

- [ ] **Step 3: Validate**

```bash
cd /home/slowking/Github/homelab
git diff --stat apps/secrets/vault-sync/static-secrets.yaml
cat apps/secrets/vault-sync/static-secrets.yaml | $SP/k.sh 'kubectl apply --dry-run=server -f - | grep -vc unchanged'
```

Expected: about 70 insertions, plus a one-line change on line 238. The dry-run reports 34 `configured`.

- [ ] **Step 4: Commit and push**

```bash
git add apps/secrets/vault-sync/static-secrets.yaml
git commit -m "vault-sync: excludeRaw on every VaultStaticSecret

VSO adds a _raw key holding the whole KV response (data plus metadata)
unless told not to. Ten VSS already excluded it; nothing reads it, and
for envFrom consumers it became a stray environment variable. Do this
before any rolloutRestartTargets exist so the data change restarts
nothing."
git push origin main
```

Run `$SP/argo-wait.sh vault-sync-secrets` in the background.

- [ ] **Step 5: Verify every Secret lost `_raw` and kept everything else**

```bash
$SP/k.sh 'for l in $(kubectl get vaultstaticsecrets -A -o json | jq -r ".items[]|\"\(.metadata.namespace)/\(.spec.destination.name)\""); do printf "%s " $l; kubectl -n ${l%%/*} get secret ${l#*/} -o json | jq -c ".data|keys"; done' > $SP/after-excluderaw-keys.txt
grep -c '_raw' $SP/after-excluderaw-keys.txt
diff <(sed 's/"_raw",\{0,1\}//; s/,\]/]/' $SP/baseline/secret-keys.txt | sort) <(sort $SP/after-excluderaw-keys.txt)
```

Expected: `0`, and an empty diff. VSO resyncs on the spec change. If a few still show `_raw`, wait 2 minutes and rerun. No pod restarts: `diff $SP/baseline/pods.txt <($SP/k.sh 'kubectl get pods -A -o json' | jq -r '.items[]|"\(.metadata.namespace)/\(.metadata.name) \([.status.containerStatuses[]?.restartCount]|add)"' | sort)` shows only unrelated churn.

---

### Task 7: One copy of each MinIO service credential (cleanup 9)

`minio/<user>` becomes the only record. The consumer VSS read it and rename the keys with templates. `loki/s3`, `zot/s3` and `postgres/s3` are then deleted.

**Files:**
- Modify: `apps/secrets/vault-sync/static-secrets.yaml`: VSS `loki-s3-credentials` (logging), `zot-s3-credentials` (registry), `postgres-s3-credentials` (databases)

- [ ] **Step 1: Grant each consumer policy the `minio/*` record (keep the old path for now)**

```bash
for p in logging registry postgres; do $SP/vault-api.sh GET sys/policies/acl/$p | jq -r .data.policy > $SP/policy-$p.hcl; done
grep -n 'path' $SP/policy-logging.hcl $SP/policy-registry.hcl $SP/policy-postgres.hcl
```

Expected: `logging` has `secret/data/loki/s3`, `registry` has `secret/data/zot/s3`, `postgres` has `secret/data/postgres/s3`. Policies contain no secret values.

Append one stanza to each file (`minio/loki` for logging, `minio/zot` for registry, `minio/postgres` for postgres), then PUT it back:

```bash
printf '\npath "secret/data/minio/loki" {\n  capabilities = ["read"]\n}\n' >> $SP/policy-logging.hcl
printf '\npath "secret/data/minio/zot" {\n  capabilities = ["read"]\n}\n' >> $SP/policy-registry.hcl
printf '\npath "secret/data/minio/postgres" {\n  capabilities = ["read"]\n}\n' >> $SP/policy-postgres.hcl
for p in logging registry postgres; do jq -Rs '{policy: .}' $SP/policy-$p.hcl > $SP/policy-$p.json; $SP/vault-api.sh PUT sys/policies/acl/$p $SP/policy-$p.json; $SP/vault-api.sh GET sys/policies/acl/$p | jq -r .data.policy | grep -c 'minio/'; done
```

Expected: `1` three times.

- [ ] **Step 2: Repoint the three VSS**

Replace each of the three documents in `static-secrets.yaml` with the matching version below. Each keeps its `metadata` and `vaultAuthRef`.

```yaml
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultStaticSecret
metadata:
  name: loki-s3-credentials
  namespace: logging
spec:
  type: kv-v2
  mount: secret
  path: minio/loki
  refreshAfter: 1h
  vaultAuthRef: vault
  destination:
    create: true
    name: loki-s3-credentials
    overwrite: true
    transformation:
      excludeRaw: true
      excludes:
        - ".*"
      templates:
        MINIO_LOKI_ACCESS_KEY:
          text: '{{- get .Secrets "accessKey" -}}'
        MINIO_LOKI_SECRET_KEY:
          text: '{{- get .Secrets "secretKey" -}}'
```

```yaml
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultStaticSecret
metadata:
  name: zot-s3-credentials
  namespace: registry
spec:
  type: kv-v2
  mount: secret
  path: minio/zot
  refreshAfter: 1h
  vaultAuthRef: vault
  destination:
    create: true
    name: zot-s3-credentials
    overwrite: true
    transformation:
      excludeRaw: true
      excludes:
        - ".*"
      templates:
        AWS_ACCESS_KEY_ID:
          text: '{{- get .Secrets "accessKey" -}}'
        AWS_SECRET_ACCESS_KEY:
          text: '{{- get .Secrets "secretKey" -}}'
```

```yaml
apiVersion: secrets.hashicorp.com/v1beta1
kind: VaultStaticSecret
metadata:
  name: postgres-s3-credentials
  namespace: databases
spec:
  type: kv-v2
  mount: secret
  path: minio/postgres
  refreshAfter: 1h
  vaultAuthRef: vault
  destination:
    create: true
    name: postgres-s3-credentials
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

VSO never applies `excludes` to templated keys, so `excludes: [".*"]` drops only `accessKey`/`secretKey`.

- [ ] **Step 3: Validate, commit, push**

```bash
cat apps/secrets/vault-sync/static-secrets.yaml | $SP/k.sh 'kubectl apply --dry-run=server -f - | grep -v unchanged'
git add apps/secrets/vault-sync/static-secrets.yaml
git commit -m "vault-sync: read MinIO service credentials from minio/* only

loki/s3, zot/s3 and postgres/s3 held byte-identical copies of
minio/loki, minio/zot and minio/postgres under different key names, so
rotating one side would silently break S3 access. The consumer VSS now
read the minio/* record and rename keys with templates; the resulting
Secrets are unchanged. The logging, registry and postgres policies were
granted the minio/* path in Vault first."
git push origin main
```

Expected dry-run: exactly the three VSS `configured`. Run `$SP/argo-wait.sh vault-sync-secrets` in the background.

- [ ] **Step 4: Verify the Secrets are byte-identical to before**

```bash
$SP/k.sh '
g() { kubectl -n $1 get secret $2 -o json | jq -r ".data[\"$3\"] // empty"; }
c() { a=$(g $1 $2 $3); b=$(g $4 $5 $6); if [ -n "$a" ] && [ "$a" = "$b" ]; then r=MATCH; else r=DIFF; fi; echo "$5.$6: $r"; }
c minio minio-loki-credentials accessKey logging loki-s3-credentials MINIO_LOKI_ACCESS_KEY
c minio minio-loki-credentials secretKey logging loki-s3-credentials MINIO_LOKI_SECRET_KEY
c minio minio-zot-credentials accessKey registry zot-s3-credentials AWS_ACCESS_KEY_ID
c minio minio-zot-credentials secretKey registry zot-s3-credentials AWS_SECRET_ACCESS_KEY
c minio minio-postgres-credentials accessKey databases postgres-s3-credentials ACCESS_KEY_ID
c minio minio-postgres-credentials secretKey databases postgres-s3-credentials ACCESS_SECRET_KEY
for s in logging/loki-s3-credentials registry/zot-s3-credentials databases/postgres-s3-credentials; do printf "%s " $s; kubectl -n ${s%%/*} get secret ${s#*/} -o json | jq -c ".data|keys"; done
kubectl get vaultstaticsecrets -A -o json | jq -c ".items[]|select(.spec.path|test(\"^minio/\"))|{ns:.metadata.namespace,n:.metadata.name,h:([.status.conditions[]|select(.type==\"Healthy\")|.status][0])}"'
```

Expected: six `MATCH`. The key lists are exactly `["MINIO_LOKI_ACCESS_KEY","MINIO_LOKI_SECRET_KEY"]`, `["AWS_ACCESS_KEY_ID","AWS_SECRET_ACCESS_KEY"]` and `["ACCESS_KEY_ID","ACCESS_SECRET_KEY"]`. All six VSS reading `minio/*` are Healthy `True`. If any shows `DIFF` or is unhealthy, revert the commit and stop.

- [ ] **Step 5: Remove the old paths from the policies, then delete the old records**

```bash
for p in logging:loki/s3 registry:zot/s3 postgres:postgres/s3; do
  pol=${p%%:*} old=${p#*:}
  $SP/vault-api.sh GET sys/policies/acl/$pol | jq -r .data.policy > $SP/policy-$pol.hcl
  python3 -I -c 'import re,sys; p,o=sys.argv[1],sys.argv[2]; t=open(p).read(); t2=re.sub(r"\n?path \"secret/data/"+re.escape(o)+r"\" \{[^}]*\}\n?","\n",t); assert t2!=t; open(p,"w").write(t2)' $SP/policy-$pol.hcl $old
  jq -Rs '{policy: .}' $SP/policy-$pol.hcl > $SP/policy-$pol.json
  $SP/vault-api.sh PUT sys/policies/acl/$pol $SP/policy-$pol.json
  $SP/vault-api.sh GET sys/policies/acl/$pol | jq -r .data.policy | grep -c "$old" || true
done
for r in loki/s3 zot/s3 postgres/s3; do $SP/vault-api.sh DELETE secret/metadata/$r; done
$SP/vault-api.sh LIST secret/metadata/loki | jq -c .data.keys; $SP/vault-api.sh LIST secret/metadata/zot | jq -c .data.keys
```

Expected: `0` three times. The listings no longer contain `s3` (`postgres/` may have no other keys, in which case the LIST returns 404 — that is fine).

- [ ] **Step 6: Check consumers still reach MinIO an hour later**

Run after the next refresh (`refreshAfter: 1h`):
`$SP/k.sh 'kubectl get vaultstaticsecrets -A -o json | jq "[.items[]|select(.status.conditions[]?|select(.type==\"Healthy\" and .status==\"False\"))]|length"; kubectl -n logging logs sts/loki --since=1h | grep -ci "access denied\|InvalidAccessKeyId" ; kubectl -n registry logs deploy/zot --since=1h | grep -ci "InvalidAccessKeyId"'`
Expected: `0`, `0`, `0`.

---

### Task 8: Remove cluster-wide Secret read from Grafana, Alloy and kube-state-metrics (issue 5)

**Files:**
- Modify: `clusters/gentoo/apps/infra/monitoring.yaml` (under `grafana:` and a new `kube-state-metrics:` key)
- Modify: `clusters/gentoo/apps/infra/logging/alloy-logs.yaml:144-145` (`rbac:` block)

- [ ] **Step 1: Edit `monitoring.yaml`**

Under `grafana:`, directly after `grafana:` and before `resources:`, add:

```yaml
          rbac:
            namespaced: true

          sidecar:
            dashboards:
              searchNamespace:
                - monitoring
              resource: configmap
            datasources:
              resource: configmap
```

At the same level as `grafana:` (for example just before `prometheusOperator:`), add:

```yaml
        kube-state-metrics:
          collectors:
            - certificatesigningrequests
            - configmaps
            - cronjobs
            - daemonsets
            - deployments
            - endpointslices
            - horizontalpodautoscalers
            - ingresses
            - jobs
            - leases
            - limitranges
            - mutatingwebhookconfigurations
            - namespaces
            - networkpolicies
            - nodes
            - persistentvolumeclaims
            - persistentvolumes
            - poddisruptionbudgets
            - pods
            - replicasets
            - replicationcontrollers
            - resourcequotas
            - services
            - statefulsets
            - storageclasses
            - validatingwebhookconfigurations
            - volumeattachments
```

That is the chart's default list without `secrets`.

- [ ] **Step 2: Edit `alloy-logs.yaml`**

Replace

```yaml
        rbac:
          create: true
```

with

```yaml
        rbac:
          create: true
          rules:
            - apiGroups: ["", "discovery.k8s.io", "networking.k8s.io"]
              resources: ["endpoints", "endpointslices", "ingresses", "pods", "services"]
              verbs: ["get", "list", "watch"]
            - apiGroups: [""]
              resources: ["pods", "pods/log", "namespaces"]
              verbs: ["get", "list", "watch"]
```

`clusterRules` stays at the chart default (nodes, nodes/pods, nodes/metrics, /metrics).

- [ ] **Step 3: Render and check RBAC**

```bash
cd /home/slowking/Github/homelab
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/monitoring.yaml" > $SP/kps-values.yaml
helm template monitoring kube-prometheus-stack --repo https://prometheus-community.github.io/helm-charts --version 84.5.0 -n monitoring -f $SP/kps-values.yaml > $SP/kps-render.yaml
nix-shell -p yq-go --run "yq 'select(.kind==\"ClusterRole\" or .kind==\"Role\") | select(.metadata.name|test(\"grafana|kube-state\")) | {\"k\": .kind, \"n\": .metadata.name, \"r\": [.rules[].resources[]?]}' -o json -I0 $SP/kps-render.yaml"
grep -A2 'name: NAMESPACE\|name: RESOURCE' $SP/kps-render.yaml | grep value | sort | uniq -c
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/logging/alloy-logs.yaml" > $SP/alloy-values.yaml
helm template alloy-logs alloy --repo https://grafana.github.io/helm-charts --version 1.8.0 -n logging -f $SP/alloy-values.yaml | nix-shell -p yq-go --run "yq 'select(.kind==\"ClusterRole\") | [.rules[].resources[]?]' -o json -I0"
```

Expected:
- Grafana has a `Role` (no `ClusterRole`) with configmaps/secrets. KSM's `ClusterRole` resources do not include `secrets`.
- Sidecar env shows `NAMESPACE` = `monitoring` and `RESOURCE` = `configmap`.
- Alloy's ClusterRole lists no `secrets` and no `configmaps`.

- [ ] **Step 4: Commit and push**

```bash
git add clusters/gentoo/apps/infra/monitoring.yaml clusters/gentoo/apps/infra/logging/alloy-logs.yaml
git commit -m "monitoring, alloy: stop granting cluster-wide Secret read

Grafana's sidecars, Alloy and kube-state-metrics each had get/list/watch
on every Secret in the cluster, the same reach as VSO, without needing
it. All dashboards and datasources are ConfigMaps in monitoring, so
Grafana's RBAC becomes a Role there and its sidecars watch ConfigMaps
only. Alloy's config uses pod discovery and pod logs, not
remote.kubernetes.*. kube-state-metrics drops the secrets collector; no
rule or dashboard uses kube_secret_*."
git push origin main
```

Run `$SP/argo-wait.sh monitoring` and `$SP/argo-wait.sh alloy-logs` in the background.

- [ ] **Step 5: Verify access is gone and everything still works**

```bash
$SP/k.sh '
for sa in monitoring:monitoring-grafana logging:alloy-logs monitoring:monitoring-kube-state-metrics; do printf "%s vault:%s monitoring:%s\n" $sa $(kubectl auth can-i list secrets -n vault --as=system:serviceaccount:$sa) $(kubectl auth can-i list secrets -n monitoring --as=system:serviceaccount:$sa); done
kubectl -n monitoring logs deploy/monitoring-grafana -c grafana-sc-dashboard --since=10m | grep -ci forbidden
kubectl -n logging logs ds/alloy-logs -c alloy --since=10m | grep -ci forbidden
kubectl -n monitoring get pods -l app.kubernetes.io/name=grafana --no-headers'
```

Expected:
- Grafana: `vault:no monitoring:yes`. Alloy: `vault:no monitoring:no`. KSM: `vault:no monitoring:no`.
- `0` forbidden lines in both logs.
- The Grafana pod is `3/3 Running`. The user should open Grafana and confirm the dashboards are still listed.

---

### Task 9: Single Raft voter on cachyos, second disk copy on tux, telemetry on (issue 2, part of 6)

**Files:**
- Modify: `clusters/gentoo/apps/infra/vault/vault.yaml` (`server:` block and `ha:` block)

- [ ] **Step 1: Add the second Longhorn replica to `data-vault-0`**

```bash
$SP/k.sh 'kubectl -n longhorn-system patch volumes.longhorn.io pvc-c0ec863c-9fd7-4b7a-a52f-5da38c1ef1c9 --type merge -p "{\"spec\":{\"numberOfReplicas\":2}}"'
```

Wait until the following shows `healthy`, plus two `running` replicas, one on `cachyos` and one on `registry.gentoo.lan`. Poll with a background loop or Monitor; the rebuild copies about 50 MB.

`$SP/k.sh 'kubectl -n longhorn-system get volumes.longhorn.io pvc-c0ec863c-9fd7-4b7a-a52f-5da38c1ef1c9 -o jsonpath="{.status.robustness}{\"\n\"}"; kubectl -n longhorn-system get replicas.longhorn.io -l longhornvolume=pvc-c0ec863c-9fd7-4b7a-a52f-5da38c1ef1c9 -o custom-columns=NODE:.spec.nodeID,STATE:.status.currentState --no-headers'`

- [ ] **Step 2: Take a Raft snapshot to the workstation**

```bash
ts=$(date +%Y%m%d-%H%M%S)
$SP/vault-api.sh GET sys/storage/raft/snapshot > ~/vault-snapshots/pre-single-voter-$ts.snap
chmod 600 ~/vault-snapshots/pre-single-voter-$ts.snap
ls -l ~/vault-snapshots/pre-single-voter-$ts.snap; file ~/vault-snapshots/pre-single-voter-$ts.snap
```

Expected: several hundred KB or more, `gzip compressed data`.

- [ ] **Step 3: Make `vault-0` the leader**

Run: `$SP/vault-api.sh GET sys/storage/raft/configuration | jq -r '.data.config.servers[]|select(.leader)|.node_id'`

If it prints `vault-1`, run `$SP/vault-api.sh PUT sys/step-down`. Restart the tunnel, because the active pod changed, and repeat until it prints `vault-0`.

- [ ] **Step 4: Edit `vault.yaml`**

In `server:`, after `affinity: ""`, add:

```yaml
          nodeSelector:
            kubernetes.io/hostname: cachyos
```

Replace the `ha:` block's first lines and add the telemetry stanzas. The result must read:

```yaml
          ha:
            enabled: true
            replicas: 1
            disruptionBudget:
              enabled: false
            raft:
              enabled: true
              setNodeId: true
              config: |
                ui = true

                listener "tcp" {
                  tls_disable = 0
                  address = "[::]:8200"
                  cluster_address = "[::]:8201"
                  tls_cert_file = "/vault/userconfig/vault-internal-tls/tls.crt"
                  tls_key_file = "/vault/userconfig/vault-internal-tls/tls.key"
                  tls_client_ca_file = "/vault/userconfig/vault-internal-tls/ca.crt"

                  telemetry {
                    unauthenticated_metrics_access = true
                  }
                }

                telemetry {
                  prometheus_retention_time = "30s"
                  disable_hostname = true
                }

                storage "raft" {
                  path = "/vault/data"
                }

                service_registration "kubernetes" {}

                seal "awskms" {
                  region     = "us-east-1"
                  kms_key_id = "018bba0f-dea2-4258-9515-f3b5b71e0519"
                  endpoint   = "https://kms.thanaspapa.com"
                }
```

- [ ] **Step 5: Render**

```bash
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/vault/vault.yaml" > $SP/vault-values.yaml
helm template vault vault --repo https://helm.releases.hashicorp.com --version 0.32.0 -n vault -f $SP/vault-values.yaml > $SP/vault-render.yaml
grep -c 'kind: PodDisruptionBudget' $SP/vault-render.yaml
nix-shell -p yq-go --run "yq 'select(.kind==\"StatefulSet\")|{\"r\": .spec.replicas, \"ns\": .spec.template.spec.nodeSelector}' -o json -I0 $SP/vault-render.yaml"
grep -c 'unauthenticated_metrics_access' $SP/vault-render.yaml
```

Expected: `0`, then `{"r":1,"ns":{"kubernetes.io/hostname":"cachyos"}}`, then `1`.

- [ ] **Step 6: Remove `vault-1` from Raft (do not push before this)**

```bash
echo '{"server_id":"vault-1"}' > $SP/remove-peer.json
$SP/vault-api.sh POST sys/storage/raft/remove-peer $SP/remove-peer.json
$SP/vault-api.sh GET sys/storage/raft/configuration | jq -c '[.data.config.servers[]|{node_id,leader,voter}]'
```

Expected: `[{"node_id":"vault-0","leader":true,"voter":true}]`.

- [ ] **Step 7: Commit and push**

```bash
git add clusters/gentoo/apps/infra/vault/vault.yaml
git commit -m "vault: one Raft voter pinned to cachyos, telemetry on

Two voters on two nodes meant a failure tolerance of zero: either node
going down stopped Vault, and tux is the node that keeps dying. A
single voter on cachyos survives tux; losing cachyos already takes the
control plane with it. The data copy on tux is kept below the Raft
layer instead: data-vault-0's Longhorn volume now has two replicas,
one per node (set on the Longhorn Volume, which is not in Git).
vault-1 was removed from Raft before this commit, after a snapshot.

With one replica the chart sets the PDB to maxUnavailable 0, which
would block every drain of cachyos, so the PDB is off.

The telemetry stanzas expose /v1/sys/metrics for Prometheus; they take
effect when vault-0 is next deleted (OnDelete)."
git push origin main
```

Run `$SP/argo-wait.sh vault` in the background. Expected: StatefulSet `replicas: 1`, `vault-1` terminated, no PDB.

- [ ] **Step 8: Roll `vault-0` onto the new config**

```bash
$SP/k.sh 'kubectl -n vault delete pod vault-0 && kubectl -n vault wait --for=condition=Ready pod/vault-0 --timeout=300s && kubectl -n vault get pod vault-0 -o wide --no-headers && kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json | jq -c "{type,sealed,recovery_seal,ha_enabled,is_self:.leader_address}"'
```

Expected: Ready on `cachyos`, `type: awskms`, `sealed: false`, `recovery_seal: true`. Restart the tunnel, then:

```bash
$SP/vault-api.sh GET sys/storage/raft/autopilot/state | jq -c '{healthy,failure_tolerance,voters}'
curl -sS --cacert /home/slowking/Github/homelab/nixos/assets/gentoo-internal-ca.crt --resolve vault-active.vault.svc:18200:127.0.0.1 'https://vault-active.vault.svc:18200/v1/sys/metrics?format=prometheus' | grep -c '^vault_core_unsealed'
```

Expected: `{"healthy":true,"failure_tolerance":0,"voters":["vault-0"]}` (zero is correct for a single voter; tux no longer counts). The metric count is `1` or more.

- [ ] **Step 9: Remove `vault-1`'s volumes**

The stale Raft directory would confuse any future scale-up.

```bash
$SP/k.sh 'kubectl -n vault get pvc --no-headers; kubectl -n vault delete pvc data-vault-1 audit-vault-1; kubectl -n vault get pvc --no-headers'
```

Expected: only `data-vault-0` and `audit-vault-0` remain.

- [ ] **Step 10: Check VSO reconnected**

Run: `$SP/k.sh 'kubectl get vaultstaticsecrets -A -o json | jq "[.items[]|select(.status.conditions[]?|select(.type==\"Healthy\" and .status==\"True\"))]|length"'`
Expected: `44` (allow a few minutes after the restart).

---

### Task 10: Audit to the volume and to stdout (issue 3)

**Files:** none (Vault runtime state).

- [ ] **Step 1: Enable the two new devices**

```bash
echo '{"type":"file","description":"persistent audit log on the audit PVC","options":{"file_path":"/vault/audit/vault-audit.log"}}' > $SP/audit-pvc.json
echo '{"type":"file","description":"audit to stdout for Alloy/Loki","options":{"file_path":"stdout"}}' > $SP/audit-stdout.json
$SP/vault-api.sh PUT sys/audit/pvc $SP/audit-pvc.json
$SP/vault-api.sh PUT sys/audit/stdout $SP/audit-stdout.json
$SP/vault-api.sh GET sys/audit | jq -c '.data|with_entries(.value|=.options.file_path)'
```

Expected: `{"file/":"/tmp/vault-audit.log","pvc/":"/vault/audit/vault-audit.log","stdout/":"stdout"}`.

- [ ] **Step 2: Prove both write**

```bash
$SP/vault-api.sh GET sys/mounts >/dev/null
$SP/k.sh 'kubectl -n vault exec vault-0 -- ls -l /vault/audit/vault-audit.log; kubectl -n vault logs vault-0 --since=2m | grep -c "\"type\":\"response\""'
```

Expected: a non-empty file owned by `vault`, and a count of 1 or more.

- [ ] **Step 3: Disable the `/tmp` device and delete its file**

```bash
$SP/vault-api.sh DELETE sys/audit/file
$SP/vault-api.sh GET sys/audit | jq -c '.data|keys'
$SP/k.sh 'kubectl -n vault exec vault-0 -- rm -f /tmp/vault-audit.log'
```

Expected: `["pvc/","stdout/"]`.

- [ ] **Step 4: Confirm the audit stream reaches Loki**

Ask the user to run this in Grafana Explore (Loki): `{namespace="vault", container="vault"} |= "\"type\":\"response\""` over the last 15 minutes. Expected: entries with HMAC'd tokens. Alloy discovers pods in every namespace, so no config change is needed.

---

### Task 11: Scrape and alert on Vault and VSO (issue 6)

**Files:**
- Modify: `clusters/gentoo/apps/infra/vault/vault.yaml`: add `serverTelemetry` under `valuesObject`
- Modify: `clusters/gentoo/apps/infra/vault/vault-secrets-operator.yaml`: add `telemetry` under `valuesObject`
- Modify: `apps/security-baseline/network-policies/vault.yaml`, `vault-secrets-operator.yaml`, `monitoring.yaml` (append one document each)
- Create: `apps/monitoring/config/prometheus-rule-vault.yaml`
- Modify: `apps/monitoring/config/kustomization.yaml`

- [ ] **Step 1: ServiceMonitors through the charts**

In `vault.yaml`, at the same level as `server:` and `ui:`, add:

```yaml
        serverTelemetry:
          serviceMonitor:
            enabled: true
            selectors:
              release: monitoring
            interval: 60s
            tlsConfig:
              ca:
                secret:
                  name: vault-internal-tls
                  key: ca.crt
              serverName: vault-active.vault.svc
```

In `vault-secrets-operator.yaml`, at the same level as `controller:`, add:

```yaml
        telemetry:
          serviceMonitor:
            enabled: true
            selectors:
              release: monitoring
            interval: 60s
```

- [ ] **Step 2: NetworkPolicies**

Append to `apps/security-baseline/network-policies/vault.yaml`:

```yaml
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-vault-metrics-from-prometheus
  namespace: vault
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: vault
      component: server
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: monitoring
          podSelector:
            matchLabels:
              app.kubernetes.io/name: prometheus
      ports:
        - protocol: TCP
          port: 8200
```

Append to `apps/security-baseline/network-policies/vault-secrets-operator.yaml`:

```yaml
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-vso-metrics-from-prometheus
  namespace: vault-secrets-operator
spec:
  podSelector:
    matchLabels:
      control-plane: controller-manager
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: monitoring
          podSelector:
            matchLabels:
              app.kubernetes.io/name: prometheus
      ports:
        - protocol: TCP
          port: 8443
```

Append to `apps/security-baseline/network-policies/monitoring.yaml`:

```yaml
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-prometheus-to-vault-metrics-egress
  namespace: monitoring
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: prometheus
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: vault
      ports:
        - protocol: TCP
          port: 8200
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: vault-secrets-operator
      ports:
        - protocol: TCP
          port: 8443
```

Check the pod labels before trusting the selectors:
`$SP/k.sh 'kubectl -n vault get pod vault-0 --show-labels --no-headers; kubectl -n vault-secrets-operator get pods --show-labels --no-headers'`
Expected: vault-0 has `app.kubernetes.io/name=vault` and `component=server`. The VSO pod has `control-plane=controller-manager`.

- [ ] **Step 3: Alert rules**

Create `apps/monitoring/config/prometheus-rule-vault.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: vault
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: vault
      rules:
        - alert: VaultUnavailable
          expr: absent(up{namespace="vault", job="vault-active"} == 1)
          for: 5m
          labels:
            severity: critical
            namespace: vault
          annotations:
            summary: "Vault has no active server"
            description: "No vault-active target has been scrapeable for 5m. Vault is down, sealed, or cannot reach the KMS Worker; VSO cannot refresh any secret until it returns."
        - alert: VaultAuditDeviceFailing
          expr: sum(increase({__name__=~"vault_audit_log_(request|response)_failure(_total)?", namespace="vault"}[10m])) > 0
          labels:
            severity: critical
            namespace: vault
          annotations:
            summary: "Vault failed to write an audit entry"
            description: "An audit device failed in the last 10m. If every device fails, Vault refuses all requests. Check the audit PVC (/vault/audit) and vault-0's logs."
    - name: vault-secrets-operator
      rules:
        - alert: VaultSecretsOperatorDown
          expr: absent(up{namespace="vault-secrets-operator"} == 1)
          for: 10m
          labels:
            severity: critical
            namespace: vault-secrets-operator
          annotations:
            summary: "Vault Secrets Operator metrics are unreachable"
            description: "VSO has not been scrapeable for 10m. Secrets synced from Vault are not being refreshed."
        - alert: VaultSecretsOperatorReconcileErrors
          expr: sum by (controller) (increase(controller_runtime_reconcile_errors_total{namespace="vault-secrets-operator"}[15m])) > 0
          for: 30m
          labels:
            severity: critical
            namespace: vault-secrets-operator
          annotations:
            summary: "VSO {{ $labels.controller }} has failed to reconcile for 30m"
            description: "The {{ $labels.controller }} controller has logged reconcile errors continuously for 30 minutes. Check `kubectl get vaultstaticsecrets -A` and the operator logs."
```

Add `  - prometheus-rule-vault.yaml` to `apps/monitoring/config/kustomization.yaml` after `prometheus-rule-node-down.yaml`.

- [ ] **Step 4: Validate**

```bash
cd /home/slowking/Github/homelab
for f in apps/monitoring/config/prometheus-rule-vault.yaml apps/security-baseline/network-policies/vault.yaml apps/security-baseline/network-policies/vault-secrets-operator.yaml apps/security-baseline/network-policies/monitoring.yaml; do cat $f | $SP/k.sh 'kubectl apply --dry-run=server -f - | grep -v unchanged'; done
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/vault/vault.yaml" > $SP/vault-values.yaml
helm template vault vault --repo https://helm.releases.hashicorp.com --version 0.32.0 -n vault -f $SP/vault-values.yaml | nix-shell -p yq-go --run "yq 'select(.kind==\"ServiceMonitor\")'" | tee $SP/vault-sm.yaml | $SP/k.sh 'kubectl -n vault apply --dry-run=server -f -'
nix-shell -p yq-go --run "yq '.spec.source.helm.valuesObject' clusters/gentoo/apps/infra/vault/vault-secrets-operator.yaml" > $SP/vso-values.yaml
helm template vault-secrets-operator vault-secrets-operator --repo https://helm.releases.hashicorp.com --version 1.4.0 -n vault-secrets-operator -f $SP/vso-values.yaml | nix-shell -p yq-go --run "yq 'select(.kind==\"ServiceMonitor\")'" | $SP/k.sh 'kubectl -n vault-secrets-operator apply --dry-run=server -f -'
grep -n 'release: monitoring' $SP/vault-sm.yaml
```

Expected: the rule is `created (server dry run)`, and each NetworkPolicy file shows one new `created`. Both ServiceMonitors are `created (server dry run)`, and the Vault one carries `release: monitoring`.

- [ ] **Step 5: Commit and push**

```bash
git add clusters/gentoo/apps/infra/vault/vault.yaml clusters/gentoo/apps/infra/vault/vault-secrets-operator.yaml apps/security-baseline/network-policies/vault.yaml apps/security-baseline/network-policies/vault-secrets-operator.yaml apps/security-baseline/network-policies/monitoring.yaml apps/monitoring/config/prometheus-rule-vault.yaml apps/monitoring/config/kustomization.yaml
git commit -m "monitoring: scrape and alert on Vault and VSO

Nothing watched the component every other secret depends on. Vault's
chart ServiceMonitor scrapes the active server's /v1/sys/metrics
(unauthenticated metrics enabled on the listener), verified against the
internal CA from vault-internal-tls. VSO's ServiceMonitor goes through
its kube-rbac-proxy, which Prometheus' existing nonResourceURL /metrics
permission satisfies.

Four critical alerts (so they reach Discord): no active Vault for 5m,
any audit write failure (Vault blocks requests once every device
fails), VSO unscrapeable for 10m, VSO reconcile errors for 30m. The
VSS SecretSynced condition is not used: it stays False after an outage
even once syncing recovers."
git push origin main
```

Run `$SP/argo-wait.sh security-baseline`, `$SP/argo-wait.sh vault`, `$SP/argo-wait.sh vault-secrets-operator` and `$SP/argo-wait.sh monitoring-config` in the background.

- [ ] **Step 6: Verify targets, metric names and quiet alerts**

```bash
$SP/k.sh '
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 19090:9090 </dev/null >/dev/null 2>&1 & PF=$!; sleep 5
q() { curl -s localhost:19090/api/v1/query --data-urlencode "query=$1" | jq -c "[.data.result[]|{m:.metric,v:.value[1]}]"; }
q "up{namespace=~\"vault|vault-secrets-operator\"}"
q "count by (__name__) ({__name__=~\"vault_audit_log_.*\"})"
q "absent(up{namespace=\"vault\", job=\"vault-active\"} == 1)"
q "absent(up{namespace=\"vault-secrets-operator\"} == 1)"
curl -s localhost:19090/api/v1/rules | jq -r ".data.groups[]|select(.name|test(\"vault\"))|.rules[]|\"\(.name) \(.health) \(.state)\""
kill $PF'
```

Expected:
- Two `up` series, both `"1"`: `job="vault-active"` and `job="vault-secrets-operator-metrics-service"`.
- The audit metric names include `vault_audit_log_request_failure` (with or without `_total`). If the name differs from the regex, fix the rule in a follow-up commit.
- Both `absent()` queries return `[]`.
- Four rules, `ok`, `inactive`.

Don't wait for scrape samples before running this. Prometheus picks up a new ServiceMonitor within about a minute.

---

### Task 12: Restart consumers when a secret changes (issue 8)

**Files:**
- Modify: `apps/secrets/vault-sync/static-secrets.yaml`

Targets, from the live workload scan. Each target must be in the same namespace as its VSS:

| Namespace | VSS | rolloutRestartTargets |
| --- | --- | --- |
| monitoring | grafana-secrets, loki-basic-auth | Deployment monitoring-grafana |
| minio | minio-root-credentials | Deployment minio |
| logging | loki-s3-credentials | StatefulSet loki |
| logging | loki-basic-auth | Deployment loki-gateway, DaemonSet alloy-logs, DaemonSet loki-canary |
| registry | zot-s3-credentials, zot-auth, zot-oidc-credentials | Deployment zot |
| redis | redis-auth | StatefulSet redis-master |
| nats | nats-auth | StatefulSet nats |
| authentik | authentik-config | Deployment authentik-server, Deployment authentik-worker |
| cloudflare | cloudflared-tunnel-token | Deployment cloudflared |
| cloudflare-friend | cloudflared-friend-tunnel-token | Deployment cloudflared-friend |
| gitea | gitea-admin, gitea-db, gitea-app-secrets, gitea-authentik-secret | Deployment gitea |
| gitea-runners | gitea-runner-registration | Deployment gitea-runner |
| programmingclub | programmingclub-app, programmingclub-db, programmingclub-google, programmingclub-redis | Deployment programmingclub-queue, programmingclub-reverb, programmingclub-web |
| spyal | spyal-app, spyal-db, spyal-redis | Deployment spyal-web |
| chess | chess-db | Deployment chess |
| pgadmin | pgadmin-credentials | Deployment pgadmin |

Deliberately left without targets:
- `zot-pull` (all six): read at image-pull time.
- `argocd-image-updater-gitea`: read per write-back.
- `minio-kms`: a new KMS key makes existing objects unreadable, and a restart can't fix that.
- `minio-{loki,zot,postgres}-credentials`: consumed by MinIO's user provisioning.
- `postgres-s3-credentials` and the `databases/*` role Secrets: CloudNativePG re-reads them itself.
- `alertmanager-discord-webhook`: the operator re-renders the config.

- [ ] **Step 1: Check VSO may patch these kinds**

Run: `$SP/k.sh 'for k in deployments statefulsets daemonsets; do kubectl auth can-i patch $k -n gitea --as=system:serviceaccount:vault-secrets-operator:vault-secrets-operator-controller-manager; done'`
Expected: `yes` ×3.

- [ ] **Step 2: Insert the targets with a script**

```bash
cat > $SP/add-restart-targets.py <<'EOF'
import sys, re
T = {
 ('monitoring','grafana-secrets'): [('Deployment','monitoring-grafana')],
 ('monitoring','loki-basic-auth'): [('Deployment','monitoring-grafana')],
 ('minio','minio-root-credentials'): [('Deployment','minio')],
 ('logging','loki-s3-credentials'): [('StatefulSet','loki')],
 ('logging','loki-basic-auth'): [('Deployment','loki-gateway'),('DaemonSet','alloy-logs'),('DaemonSet','loki-canary')],
 ('registry','zot-s3-credentials'): [('Deployment','zot')],
 ('registry','zot-auth'): [('Deployment','zot')],
 ('registry','zot-oidc-credentials'): [('Deployment','zot')],
 ('redis','redis-auth'): [('StatefulSet','redis-master')],
 ('nats','nats-auth'): [('StatefulSet','nats')],
 ('authentik','authentik-config'): [('Deployment','authentik-server'),('Deployment','authentik-worker')],
 ('cloudflare','cloudflared-tunnel-token'): [('Deployment','cloudflared')],
 ('cloudflare-friend','cloudflared-friend-tunnel-token'): [('Deployment','cloudflared-friend')],
 ('gitea','gitea-admin'): [('Deployment','gitea')],
 ('gitea','gitea-db'): [('Deployment','gitea')],
 ('gitea','gitea-app-secrets'): [('Deployment','gitea')],
 ('gitea','gitea-authentik-secret'): [('Deployment','gitea')],
 ('gitea-runners','gitea-runner-registration'): [('Deployment','gitea-runner')],
 ('chess','chess-db'): [('Deployment','chess')],
 ('spyal','spyal-app'): [('Deployment','spyal-web')],
 ('spyal','spyal-db'): [('Deployment','spyal-web')],
 ('spyal','spyal-redis'): [('Deployment','spyal-web')],
 ('pgadmin','pgadmin-credentials'): [('Deployment','pgadmin')],
}
for n in ('programmingclub-app','programmingclub-db','programmingclub-google','programmingclub-redis'):
    T[('programmingclub', n)] = [('Deployment','programmingclub-queue'),('Deployment','programmingclub-reverb'),('Deployment','programmingclub-web')]
p = sys.argv[1]
docs = re.split(r'(?m)^---[ ]*\n', open(p).read())
seen = set()
for i, d in enumerate(docs):
    m = re.search(r'(?m)^  name: (\S+)\n  namespace: (\S+)$', d)
    if not m or 'kind: VaultStaticSecret' not in d: continue
    key = (m.group(2), m.group(1))
    if key not in T: continue
    assert 'rolloutRestartTargets' not in d, key
    block = '  rolloutRestartTargets:\n' + ''.join(f'    - kind: {k}\n      name: {n}\n' for k, n in T[key])
    docs[i] = d.replace('\n  destination:\n', '\n' + block + '  destination:\n', 1)
    seen.add(key)
missing = set(T) - seen
assert not missing, missing
open(p, 'w').write('---\n'.join(docs))
print(len(seen))
EOF
python3 -I $SP/add-restart-targets.py /home/slowking/Github/homelab/apps/secrets/vault-sync/static-secrets.yaml
```

Expected: `27`. If an assertion fires, a VSS name or namespace in the table differs from the file. Fix the table from the file, not the other way round.

- [ ] **Step 3: Check every target exists**

```bash
grep -A1 'kind: \(Deployment\|StatefulSet\|DaemonSet\)$' /home/slowking/Github/homelab/apps/secrets/vault-sync/static-secrets.yaml | head -5
cat /home/slowking/Github/homelab/apps/secrets/vault-sync/static-secrets.yaml | $SP/k.sh 'cat > /tmp/vss.yaml; kubectl apply --dry-run=server -f /tmp/vss.yaml | grep -c configured; kubectl apply --dry-run=client -o json -f /tmp/vss.yaml | jq -r ".items[]|.metadata.namespace as \$ns|.spec.rolloutRestartTargets[]?|\"\(\$ns) \(.kind) \(.name)\"" | sort -u | while read ns k n; do kubectl -n $ns get $k $n -o name >/dev/null 2>&1 && echo "ok $ns/$k/$n" || echo "MISSING $ns/$k/$n"; done | grep -c MISSING; rm /tmp/vss.yaml'
```

Expected: `27` configured, `0` MISSING.

- [ ] **Step 4: Commit and push**

```bash
git add apps/secrets/vault-sync/static-secrets.yaml
git commit -m "vault-sync: restart consumers when a synced secret changes

Every consumer reads its secret as environment variables (or reads a
mounted file only at start), so a rotated value in Vault reached the
Secret within an hour and then sat unused until something happened to
restart the pod. VSO now rollout-restarts the workloads that consume
each secret.

No targets for pull secrets, MinIO's per-user and KMS secrets, the
CloudNativePG role and backup secrets, or the Alertmanager webhook:
their consumers re-read on their own, or (minio-kms) a restart would
not help."
git push origin main
```

Run `$SP/argo-wait.sh vault-sync-secrets` in the background.

- [ ] **Step 5: Adding targets must restart nothing**

Ten minutes after sync, run:
`diff <(cut -d' ' -f1 $SP/baseline/pods.txt | sed 's/-[a-z0-9]\{5,10\}\(-[a-z0-9]\{5\}\)\{0,1\}$//' | sort -u) <($SP/k.sh 'kubectl get pods -A --no-headers' | awk '{print $1"/"$2}' | sed 's/-[a-z0-9]\{5,10\}\(-[a-z0-9]\{5\}\)\{0,1\}$//' | sort -u)`
and `$SP/k.sh 'kubectl -n gitea get deploy gitea -o jsonpath="{.spec.template.metadata.annotations}"'`.
Expected: the gitea annotations do not contain `vso.secrets.hashicorp.com/restartedAt`. VSO restarts only when Secret data changes, and Task 6/7 left the data unchanged.

- [ ] **Step 6: End-to-end test with a harmless extra key**

```bash
v=$($SP/vault-api.sh GET secret/metadata/grafana/admin | jq .data.current_version)
jq -n --argjson v "$v" '{options:{cas:$v},data:{"rotation-test":"1"}}' > $SP/patch-add.json
$SP/vault-api.sh PATCH secret/data/grafana/admin $SP/patch-add.json application/merge-patch+json | jq -c '.data.version'
```

Within `refreshAfter` (1h), `monitoring-grafana` should get a `vso.secrets.hashicorp.com/restartedAt` annotation and a new pod. Watch it with a background loop or Monitor:

`$SP/k.sh 'kubectl -n monitoring get deploy monitoring-grafana -o jsonpath="{.spec.template.metadata.annotations.vso\.secrets\.hashicorp\.com/restartedAt}"'`

Then remove the key, which causes one more restart:

```bash
v=$($SP/vault-api.sh GET secret/metadata/grafana/admin | jq .data.current_version)
jq -n --argjson v "$v" '{options:{cas:$v},data:{"rotation-test":null}}' > $SP/patch-del.json
$SP/vault-api.sh PATCH secret/data/grafana/admin $SP/patch-del.json application/merge-patch+json | jq -c '.data.version'
```

Expected: after the second refresh, `grafana-secrets` keys are back to `["admin-password","admin-user"]` and Grafana is `3/3 Running`. Argo shows `monitoring` still Synced; it ignores the annotation because Git doesn't manage that field.

---

### Task 13: Repo docs: CLAUDE.md and the roadmap pin (cleanup 4 deferred)

**Files:**
- Modify: `CLAUDE.md` (Vault recovery notes, internal-CA paragraph, Alerting)
- Modify: `docs/roadmap.md`

- [ ] **Step 1: Find every Vault-topology statement in `CLAUDE.md`**

Run: `grep -n 'two raft\|both Vault\|each pod\|vault-1\|Vault replicas\|audit' CLAUDE.md`

- [ ] **Step 2: Rewrite the current-state statements; leave the dated history alone**

Replace the sentence beginning "Check each pod with `kubectl -n vault exec <pod>`…" through "…before `step-down` or other HA operations." with:

```markdown
- Vault is a **single Raft voter**, `vault-0`, pinned to cachyos (`server.nodeSelector`) since
  2026-12-12. Two voters on two nodes had a failure tolerance of zero; one voter on the
  control-plane node survives tux. `data-vault-0`'s Longhorn volume has `numberOfReplicas: 2`
  (one per node), set on the Longhorn `Volume` and not in Git. That is the second copy of
  Vault's data now that Raft has none. The chart PDB is disabled, because with one replica it
  would be `maxUnavailable: 0` and block drains. Restarting `vault-0` is a short outage while it
  auto-unseals. Check it with `kubectl -n vault exec vault-0 -- env VAULT_SKIP_VERIFY=true vault status -format=json`
  (the skip is needed because the listener certificate has no IP SAN). Expect `type: awskms`,
  `recovery_seal: true`, `sealed: false`. Don't scale back to two replicas: an even voter count
  brings back zero tolerance.
- Vault audit devices (runtime state, not in Git): `pvc/` writes `/vault/audit/vault-audit.log`
  on the audit PVC, and `stdout/` goes to Loki through Alloy. Vault refuses requests only when
  every device fails. The file is never rotated; at about 6 MB/day the 10Gi volume lasts years.
  `kill -HUP` reopens it.
```

In the internal-CA paragraph, change "`kill -HUP $(pidof vault)` in each pod" to "`kill -HUP $(pidof vault)` in `vault-0`".

In "Alerting", append:

```markdown
Vault and VSO are scraped through their charts' ServiceMonitors (Vault's `/v1/sys/metrics` with
unauthenticated metrics on the listener, VSO's kube-rbac-proxy on 8443).
`apps/monitoring/config/prometheus-rule-vault.yaml` raises four critical alerts: no active Vault
for 5m, any audit write failure, VSO unscrapeable for 10m, VSO reconcile errors for 30m. Don't
alert on a VaultStaticSecret's `SecretSynced` condition: it stays `False` after an outage even
once syncing has recovered. Use `Healthy`/`Ready`.
```

- [ ] **Step 3: Pin the token-lifetimes cleanup in `docs/roadmap.md`**

Add a table row:

```markdown
| Vault token lifetimes | Pinned 2026-12-12 after the chapter 06 review; not started. | Set `token_max_ttl` (and a 1h `token_ttl`) on the 16 Kubernetes-auth roles still on the 32-day default, and lower the `token/` and `kubernetes/` mount `max_lease_ttl`. Check VSO re-login behaviour on one role first. |
```

Add a section:

```markdown
## Vault token lifetimes

Sixteen of Vault's Kubernetes-auth roles issue tokens with `token_ttl: 0`, which falls through to the mount and system default of 768 hours. No role sets `token_max_ttl`. VSO renews and logs in again on its own, so a one-hour TTL on every role costs nothing in normal operation and shortens the life of a token leaked from VSO's memory from a month to an hour. Left out of the 2026-12-12 hardening on purpose, to change one variable at a time.
```

- [ ] **Step 4: Ask before committing**

Run: `git diff --stat CLAUDE.md; git status --short docs/roadmap.md`

`CLAUDE.md` already had uncommitted user edits, and `docs/roadmap.md` is untracked. Ask the user whether to commit those files as they stand, including their own edits, or to leave them uncommitted. If they say commit:

```bash
git add CLAUDE.md docs/roadmap.md
git commit -m "docs: Vault single voter, audit devices and alerts; pin token lifetimes"
git push origin main
```

Committing docs changes nothing on the cluster; neither path is watched by Argo.

---

### Task 14: Update chapter 06 and rebuild the book

**Files:**
- Modify: `~/Downloads/docs/kubernetes-book/research/security-and-recovery.md`, lines 84–883 only (chapter 06). Chapters 08 and 11 in the same file are out of scope.
- Regenerated: `~/Downloads/docs/kubernetes-book/index.html`, `book.md`, `manifest.json`

- [ ] **Step 1: Collect fresh observations (metadata only)**

```bash
$SP/k.sh 'kubectl get secrets -A --no-headers | wc -l; kubectl get secrets -A -o json | jq "[.items[]|select(.metadata.labels[\"app.kubernetes.io/managed-by\"]==\"hashicorp-vso\")]|length"; kubectl get vaultstaticsecrets -A --no-headers | wc -l; kubectl get vaultauths -A --no-headers | wc -l; kubectl get ns -l trust.gentoo.lan/internal-ca=true --no-headers | wc -l'
$SP/vault-api.sh LIST auth/kubernetes/role | jq '.data.keys|length'
$SP/vault-api.sh LIST sys/policies/acl | jq '.data.keys|length'
$SP/vault-api.sh GET sys/audit | jq -c '.data|with_entries(.value|=.options.file_path)'
$SP/vault-api.sh GET sys/storage/raft/autopilot/state | jq -c '{healthy,failure_tolerance,voters}'
```

Record these in `$SP/observed-2026-12-12.txt` for the edits.

- [ ] **Step 2: Rewrite the affected sections**

Find each section with `grep -n '<heading>' research/security-and-recovery.md`. Change only what the work changed, and mark new observations "observed 2026-12-12":

| Section (line at start of task) | Change |
| --- | --- |
| About the evidence (≈92) | add the 2026-12-12 observation pass and that it also made the changes below |
| The map (94) | drop the injector; one Vault pod |
| Who can read a Secret (184) | Grafana now Role-scoped, Alloy/KSM have no Secret access |
| Audit devices and identity (273) | note two devices now, why two |
| Integrated storage: Raft (279) | single voter, durability from Longhorn's two replicas |
| The Application wrapper / server settings (289, 296) | no `ignoreDifferences`; `nodeSelector`; PDB off; storage para: `data-vault-0` has 2 replicas |
| The server configuration (309) | add both `telemetry` stanzas to the HCL and explain them |
| Two voters, zero failure tolerance (343) | retitle "One voter, on the control-plane node"; explain the quorum arithmetic, why not 3 voters on 2 nodes, the Longhorn replica, the removed `vault-1` |
| The agent injector that does nothing (359) | retitle "The agent injector (removed)": one paragraph, why it was disabled |
| Network and namespace boundaries (365) | injector egress gone; Prometheus ingress 8200 and VSO 8443 |
| The audit log is in `/tmp` (375) | retitle "Audit logging"; `pvc/` and `stdout/`, the failure rule, the alert, no rotation |
| The Kubernetes auth method (496) | the token-reviewer paragraph becomes "Vault reviews with its own ServiceAccount (`vault-server-binding`)"; the reviewer SA is gone |
| Roles (506) | remove `debug-any` from the table and bullet list; remove the cert-manager bullet (now: the example carries its own VaultAuth); role count 24 |
| Policies (546) | `logging`: `minio/loki`, `loki/basic-auth`; `registry`: `minio/zot`, `zot/auth`, `zot/oidc`; `postgres` row if present |
| KV layout (572) | `max_versions: 10`; record count down by three; no `loki/s3`, `zot/s3`, `postgres/s3` |
| Wiring one namespace (609) | CA label count and the fact that `cntdwn`/`programmingclub` are now in `namespaces.yaml` |
| VSO's permissions are the real crown jewels (702) | others with cluster-wide Secret read now: list what remains, Grafana/Alloy/KSM removed |
| Shaping secrets / full catalogue (711, 763) | all 44 VSS `excludeRaw`; the MinIO "stored twice" passage becomes the template-rename example |
| Change, refresh and failure (797–823) | rotation now restarts consumers via `rolloutRestartTargets` (table of who and who not); "When Vault is unavailable" gets the alerts; "Reading VSO's status honestly" explains the stale `SecretSynced` |
| What lives outside Git (836) | `max_versions: 10`; audit devices `pvc/`+`stdout/`; Raft is one voter; Longhorn replica count on `data-vault-0` |
| Read-only checks (848–883) | replace "The injector does nothing" with checks for audit devices, Raft config, Prometheus `up{namespace=~"vault.*"}` |
| Failure-modes table ("One node down") | tux down: Vault unaffected (volume degraded, rebuilds on return); cachyos down: Vault and the control plane down together |

Repoint every `../../<file>#Lx-Ly` link into a file changed by Tasks 3–12, using HEAD's line numbers:
`grep -on '\.\./\.\./[^)#]*#L[0-9-]*L*[0-9]*' research/security-and-recovery.md | awk -F: '$1>=84 && $1<=883'`, then check each range against `git -C /home/slowking/Github/homelab show HEAD:<file> | sed -n 'x,yp'`.

Run `grep -n '```mermaid' research/security-and-recovery.md | awk -F: '$1>=84 && $1<=883'`. For each diagram that shows the injector, `vault-1` or two Vault pods, update it.

Write no literal `repo:` anywhere (check.py fails on it).

- [ ] **Step 3: Build from HEAD, not the working tree**

```bash
B=$SP/book; rm -rf $B; mkdir -p $B/head $B/removed $B/overlay
git -C /home/slowking/Github/homelab archive HEAD | tar -x -C $B/head
for f in clusters/gentoo/apps/infra/velero.yaml apps/velero/values.yaml apps/snapshot-controller/volumesnapshotclass.yaml; do mkdir -p $B/removed/$(dirname $f); git -C /home/slowking/Github/homelab show 97c5ff1^:$f > $B/removed/$f; done
cp -a $B/head/. $B/overlay/; cp -a $B/removed/. $B/overlay/
sed "s#^SP = Path(.*#SP = Path('$B')#" /tmp/claude-1000/-home-slowking-Github-homelab/94927da2-306c-4464-ab88-93bb8c68704f/scratchpad/runbook.py > $B/runbook.py
grep -n '^SP = ' $B/runbook.py
cd ~/Downloads/docs/kubernetes-book && cp index.html book.md manifest.json $B/
nix-shell -p 'python3.withPackages (ps: [ps.markdown])' --run "python3 -I $B/runbook.py build && python3 -I $B/runbook.py check"
```

Expected: the build prints its summary and the check passes with no assertion. If the earlier session's `runbook.py` is gone, recreate it from the kubernetes-book-build memory. It needs to override `build.ROOT` with `head`, add a `safe_file` fallback to `removed`, set `check.ROOT` to `overlay`, and set `GIT_DIR` to the repo's `.git`.

- [ ] **Step 4: Render the Mermaid diagrams headlessly**

```bash
cd ~/Downloads/docs/kubernetes-book
nix-shell -p chromium --run "chromium --headless --disable-gpu --no-sandbox --virtual-time-budget=20000 --dump-dom file://$PWD/index.html" > $B/dom.html 2>$B/chromium.err
grep -c 'class="mermaid"' $B/dom.html; grep -ci 'Syntax error\|Parse error' $B/dom.html
```

Expected: a diagram count above zero, and `0` errors. If chromium reports `Script error.`, inline `assets/mermaid.min.js` into a scratch copy of the HTML and re-run, as the memory describes.

- [ ] **Step 5: Spot-check chapter 06 in the output**

Run: `grep -c 'debug-any\|token-reviewer\|/tmp/vault-audit\|max_versions: 2' book.md`
Expected: `0`, or only in clearly historical sentences ("was", "until 2026-12-12"). Read the rewritten sections once in `book.md`.

`~/Downloads` is not a Git repo, so there is nothing to commit. Tell the user the PDF (`kubernetes-reference.pdf`) must be reprinted from the HTML by hand.

- [ ] **Step 6: Update memory**

Edit `~/.claude/projects/-home-slowking-Github-homelab/memory/kubernetes-book-build.md`: chapter 06 refreshed 2026-12-12 against the new HEAD (give the SHA). Write a new project memory, `vault-single-voter-2026-12-12.md`: single voter on cachyos, 2 Longhorn replicas on `data-vault-0` set out-of-Git, the snapshot path, and audit devices `pvc/`+`stdout/`. Add its line to `MEMORY.md`.
