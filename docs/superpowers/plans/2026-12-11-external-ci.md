# CI for the `external/` Terraform stacks — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** GitHub Actions applies `external/cloudflare` and `external/tailscale` on every push to
`main` and fails a nightly run when the live config has drifted from git.

**Architecture:** A reusable workflow (`terraform.yml`) holds all the logic, and two thin
callers (one per stack) set the triggers. CI decrypts the existing `external/secrets.yaml`
through a new `ci` age key, stored only as an environment secret restricted to `main`. Rollout
is staged: push → plan first, push → apply once CI's plans are proven clean.

**Tech Stack:** GitHub Actions (ubuntu-24.04), Terraform 1.12.0, sops 3.11.0 (age), jq,
`gh` CLI, actionlint 1.7.12 + shellcheck (via `nix shell`).

Spec: [`docs/superpowers/specs/2026-12-11-external-ci-design.md`](../specs/2026-12-11-external-ci-design.md)

## Global Constraints

- Repo is **public** (`github.com/Slowbro213/homelab`). No secret value may appear in a commit,
  a run log, a job summary, or an artifact. `tfplan` (plaintext sensitive values) is never uploaded.
- Terraform `1.12.0`. sops `3.11.0`, binary `sops-v3.11.0.linux.amd64`, SHA-256
  `775f1384d55decfad228e7196a3f683791914f92a473f78fc47700531c29dfef`.
- Actions, pinned by commit SHA:
  - `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1` (v7.0.1);
  - `hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e` (v4.0.1).

  No other actions.
- GitHub Environment `external`, deployment branch policy `main` only, no required reviewers,
  one secret `SOPS_AGE_KEY`.
- Schedules: Cloudflare `17 5 * * *`, Tailscale `47 5 * * *` (UTC).
- No `Co-Authored-By` (or any attribution) trailer in commits (CLAUDE.md).
- No new explanatory comments in repo files; put reasoning in commit messages. A version tag
  after a SHA pin (`# v7.0.1`) is a label, not an explanation, and is allowed.
- Never stage the user's WIP:
  - the uncommitted roadmap line in `CLAUDE.md`;
  - `docs/roadmap.md`, `docs/falco-runtime-detection.md`, `docs/r2-disaster-recovery-feasibility.md`.
- Never `sops -d` to the terminal. Secret values travel by stdin or environment, never argv.
- **Ask the user before the first push** (Task 3). It publishes eight Terraform commits and
  `secrets.yaml` for the first time.
- Scratchpad (`$S` below):
  `/tmp/claude-1000/-home-slowking-Github-homelab/0da43701-2dd6-4e1e-9228-00fecb938a12/scratchpad/ci`
- Repo root (`$R` below): `/home/slowking/Github/homelab`. Shell state does not persist between
  commands: start every snippet by setting `S=…` and `R=…` as above.

## File Structure

| File | Responsibility |
|---|---|
| `.github/workflows/terraform.yml` | Reusable workflow: tools, masking, fmt/validate/plan, drift report, destroy guard, apply. |
| `.github/workflows/external-cloudflare.yml` | Triggers, concurrency and mode mapping for `external/cloudflare`. |
| `.github/workflows/external-tailscale.yml` | Same for `external/tailscale`. |
| `external/.sops.yaml` | Adds the `ci` recipient. |
| `external/secrets.yaml` | Re-wrapped for `ws` + `ci` (values unchanged). |
| `external/cloudflare/dns.tf` | Temporarily gains `cloudflare_dns_record.ci_test` (Task 4), then loses it again. |
| `CLAUDE.md` | External services section, Networking/Vault/CI-CD mentions (Task 6). |
| `docs/superpowers/specs/2026-12-11-external-ci-design.md` | Status + a log entry per task. |
| `docs/superpowers/specs/2026-12-11-external-terraform-design.md` | Decision 10 superseded note (Task 6). |

Scratch helpers (never committed): `$S/values.py`, `$S/scan.sh`.

---

### Task 1: CI age identity

**Files:**
- Modify: `external/.sops.yaml`
- Modify: `external/secrets.yaml` (via `sops updatekeys`)
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (log entry)

**Interfaces:**
- Produces: `$S/scan.sh` (no args = scan the staged diff; with file args = scan those files;
  prints `pattern hits: N` and `literal hits: N`, both must be 0). GitHub Environment
  `external` holding `SOPS_AGE_KEY`. `external/secrets.yaml` decryptable by `ws` and `ci`.

- [ ] **Step 1: Write the scratch helpers**

```bash
S=/tmp/claude-1000/-home-slowking-Github-homelab/0da43701-2dd6-4e1e-9228-00fecb938a12/scratchpad/ci
mkdir -p "$S/empty"
cat > "$S/values.py" <<'EOF'
import json, os
for k in ["CLOUDFLARE_API_TOKEN", "TAILSCALE_OAUTH_CLIENT_ID", "TAILSCALE_OAUTH_CLIENT_SECRET",
          "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "TF_VAR_vault_kms_access_key_id"]:
    print(os.environ[k])
for e in json.loads(os.environ["TF_VAR_chess_allowed_emails"]):
    print(e)
EOF
cat > "$S/scan.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
R=/home/slowking/Github/homelab
S=/tmp/claude-1000/-home-slowking-Github-homelab/0da43701-2dd6-4e1e-9228-00fecb938a12/scratchpad/ci
cd "$R"
vals=$(sops exec-env external/secrets.yaml "python3 -I $S/values.py")
[ "$(printf '%s\n' "$vals" | wc -l)" -ge 7 ] || { echo "value extraction failed"; exit 1; }
if [ "$#" -gt 0 ]; then
  text=$(cat "$@")
  pattext=$text
else
  text=$(git diff --cached -U0 | grep '^+' | grep -v '^+++' || true)
  pattext=$(git diff --cached -U0 -- . ':!external/secrets.yaml' | grep '^+' | grep -v '^+++' || true)
fi
pat=$(printf '%s\n' "$pattext" | grep -cE 'AKIA|-----BEGIN|AGE-SECRET-KEY|tskey-|@gmail|@[a-z0-9-]+\.(com|org|net)' || true)
lit=$(printf '%s\n' "$text" | grep -cF -f <(printf '%s\n' "$vals") || true)
echo "pattern hits: $pat"
echo "literal hits: $lit"
EOF
chmod +x "$S/scan.sh"
```

- [ ] **Step 2: Record a fingerprint of the current values, and prove a keyless decrypt fails**

```bash
cd /home/slowking/Github/homelab/external
sops exec-env secrets.yaml "python3 -I $S/values.py" | sha256sum > "$S/values.before"
HOME="$S/empty" XDG_CONFIG_HOME="$S/empty" sops exec-env secrets.yaml 'true'; echo "exit $?"
```

Expected: the second command fails with `Failed to get the data key required to decrypt the
SOPS file` and a non-zero exit. That proves the `HOME`/`XDG_CONFIG_HOME` override hides the
`ws` key, which Step 5 relies on. If it decrypts instead, `env | grep ^SOPS_` will show a
`SOPS_AGE_KEY_FILE` or `SOPS_AGE_KEY` to `unset` first.

- [ ] **Step 3: Generate the `ci` key** (private key never printed)

```bash
( umask 077; age-keygen -o "$S/ci-age.txt" 2>/dev/null )
age-keygen -y "$S/ci-age.txt"
```

Expected: one line, `age1…`. That is the `ci` public key, used in Step 4 as `<CI_PUBKEY>`.

- [ ] **Step 4: Add the recipient and re-wrap**

Write `external/.sops.yaml` (replace `<CI_PUBKEY>` with the Step 3 output):

```yaml
keys:
  - &ws age12lk6x3ugvxxmst4dvtpfc6mwjazr6ayrth000rtfe9uc4lyrjduqx62tfs
  - &ci <CI_PUBKEY>
creation_rules:
  - path_regex: secrets\.yaml$
    key_groups:
      - age: [*ws, *ci]
```

```bash
cd /home/slowking/Github/homelab/external && sops updatekeys -y secrets.yaml
grep -c 'recipient: age1' secrets.yaml
```

Expected: sops reports the `ci` key added to group 1 and the file synced; the count is `2`.

- [ ] **Step 5: Verify both keys decrypt and the values are unchanged**

```bash
cd /home/slowking/Github/homelab/external
sops exec-env secrets.yaml "python3 -I $S/values.py" | sha256sum | diff - "$S/values.before" && echo "ws: same values"
SOPS_AGE_KEY="$(grep '^AGE-SECRET-KEY-' "$S/ci-age.txt")" HOME="$S/empty" XDG_CONFIG_HOME="$S/empty" \
  sops exec-env secrets.yaml "python3 -I $S/values.py" | sha256sum | diff - "$S/values.before" && echo "ci: same values"
```

Expected: `ws: same values` and `ci: same values`. `SOPS_AGE_KEY=…` is a shell assignment, so
the key is in sops' environment, not in any argv.

- [ ] **Step 6: Create the GitHub Environment with a `main`-only branch policy**

```bash
gh api -X PUT repos/Slowbro213/homelab/environments/external --input - <<'EOF'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
EOF
gh api -X POST repos/Slowbro213/homelab/environments/external/deployment-branch-policies \
  -f name=main -f type=branch
gh api repos/Slowbro213/homelab/environments/external --jq '{name, protection_rules, deployment_branch_policy}'
gh api repos/Slowbro213/homelab/environments/external/deployment-branch-policies --jq '[.branch_policies[].name]'
```

Expected: `protection_rules: []` (no reviewers), `custom_branch_policies: true`, policies `["main"]`.

- [ ] **Step 7: Store the private key in the environment, then delete it locally**

```bash
grep '^AGE-SECRET-KEY-' "$S/ci-age.txt" | gh secret set SOPS_AGE_KEY --env external --repo Slowbro213/homelab
gh secret list --env external --repo Slowbro213/homelab
shred -u "$S/ci-age.txt" && ls "$S/ci-age.txt" 2>&1
```

Expected: `SOPS_AGE_KEY` is listed with today's date. `ls` reports `No such file or directory`.

- [ ] **Step 8: Log entry, scan, commit**

Append to the spec's Project log:

```markdown
### 2026-12-11 — Task 1: CI age identity

- Generated the `ci` age key on the workstation and added its public key to
  `external/.sops.yaml`. `sops updatekeys` re-wrapped `secrets.yaml` for `ws` and `ci`, and
  both keys decrypted to the same values (fingerprint compared before and after). A decrypt with
  neither key failed, which proved the test isolated the `ws` key.
- Created the GitHub Environment `external` (branch policy `main`, no reviewers), stored the
  private key as `SOPS_AGE_KEY` from stdin, and shredded the local copy.
```

```bash
cd /home/slowking/Github/homelab
git add external/.sops.yaml external/secrets.yaml docs/superpowers/specs/2026-12-11-external-ci-design.md
"$S/scan.sh"
git diff --cached --stat
git commit -q -F - <<'EOF'
external: add a ci age recipient to secrets.yaml

GitHub Actions will decrypt external/secrets.yaml with its own age key
instead of the workstation's. The private half exists only as the
SOPS_AGE_KEY secret of the GitHub Environment "external", whose branch
policy allows only main, so runs from other branches or forks never see
it. Values are unchanged; only the data key was re-wrapped.
EOF
```

Expected: `pattern hits: 0`, `literal hits: 0`; three files staged.

---

### Task 2: Workflows in plan-only mode

**Files:**
- Create: `.github/workflows/terraform.yml`
- Create: `.github/workflows/external-cloudflare.yml`
- Create: `.github/workflows/external-tailscale.yml`
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (log entry)

**Interfaces:**
- Consumes: Environment `external` / `SOPS_AGE_KEY` (Task 1), `$S/scan.sh` (Task 1).
- Produces: reusable workflow inputs `stack` (string), `mode` (`plan` | `apply` | `drift`),
  `allow_destroy` (boolean). Plan step output `exitcode` (`0` | `2`). Callers'
  `workflow_dispatch` inputs `mode`, `allow_destroy`. Task 4 changes the push mapping from
  `'plan'` to `'apply'`.

- [ ] **Step 1: Test the two jq programs the workflow embeds**

```bash
printf '%s' '{"A":"tok1","TF_VAR_chess_allowed_emails":"[\"a@x.com\",\"b@y.com\"]"}' \
  | jq -r 'to_entries[] | ((.value | tostring), (select(.key == "TF_VAR_chess_allowed_emails") | .value | fromjson[])) | "::add-mask::" + .'
g='[.resource_changes[]? | select(.change.actions | index("delete"))] | length'
for p in '{"resource_changes":[{"change":{"actions":["create"]}},{"change":{"actions":["update"]}}]}' \
         '{"resource_changes":[{"change":{"actions":["delete","create"]}}]}' \
         '{"resource_changes":[{"change":{"actions":["delete"]}},{"change":{"actions":["create","delete"]}}]}' \
         '{"format_version":"1.2"}' \
         '{"resource_changes":[{"change":{"actions":["no-op"]}}]}'; do printf '%s' "$p" | jq "$g"; done
```

Expected: four `::add-mask::` lines (`tok1`, the whole list, `a@x.com`, `b@y.com`), then
`0 1 2 0 0`.

Then run the mask program over the real file and count the lines it emits, without printing them:

```bash
cd "$R/external"
m=$(sops -d --output-type json secrets.yaml | jq -r 'to_entries[] | ((.value | tostring), (select(.key == "TF_VAR_chess_allowed_emails") | .value | fromjson[])) | "::add-mask::" + .' | wc -l)
v=$(sops exec-env secrets.yaml "python3 -I $S/values.py" | wc -l)
echo "mask lines: $m, expected: $((v + 1))"
```

Expected: the two numbers are equal (every value and every email, plus the email list as one
string). The decrypted JSON goes only into jq, and jq's output only into `wc`.

- [ ] **Step 2: Write `.github/workflows/terraform.yml`**

```yaml
name: terraform

on:
  workflow_call:
    inputs:
      stack:
        type: string
        required: true
      mode:
        type: string
        required: true
      allow_destroy:
        type: boolean
        default: false

permissions:
  contents: read

jobs:
  terraform:
    name: ${{ inputs.stack }} (${{ inputs.mode }})
    runs-on: ubuntu-24.04
    environment: external
    timeout-minutes: 20
    defaults:
      run:
        shell: bash
        working-directory: external/${{ inputs.stack }}
    env:
      STACK: ${{ inputs.stack }}
      MODE: ${{ inputs.mode }}
      SOPS_VERSION: 3.11.0
      SOPS_SHA256: 775f1384d55decfad228e7196a3f683791914f92a473f78fc47700531c29dfef
      TF_IN_AUTOMATION: "1"
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
        with:
          terraform_version: 1.12.0
          terraform_wrapper: false

      - name: Install sops
        run: |
          cd "$RUNNER_TEMP"
          curl -fsSLo sops "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.amd64"
          echo "${SOPS_SHA256}  sops" | sha256sum -c -
          sudo install -m 0755 sops /usr/local/bin/sops

      - name: Mask secret values
        env:
          SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
        run: |
          sops -d --output-type json ../secrets.yaml \
            | jq -r 'to_entries[] | ((.value | tostring), (select(.key == "TF_VAR_chess_allowed_emails") | .value | fromjson[])) | "::add-mask::" + .' 2>/dev/null

      - name: Format
        run: terraform fmt -check -recursive -no-color

      - name: Plan
        id: plan
        env:
          SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
        run: |
          sops exec-env ../secrets.yaml 'terraform init -input=false -no-color'
          terraform validate -no-color
          set +e
          sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -lock-timeout=5m -detailed-exitcode -out=tfplan' | tee "$RUNNER_TEMP/plan.txt"
          code=${PIPESTATUS[0]}
          set -e
          echo "exitcode=$code" >> "$GITHUB_OUTPUT"
          {
            echo "### external/$STACK ($MODE)"
            grep -E '^(Plan:|No changes\.)' "$RUNNER_TEMP/plan.txt" || echo "Plan failed (exit $code)."
          } >> "$GITHUB_STEP_SUMMARY"
          case "$code" in 0|2) ;; *) exit 1 ;; esac

      - name: Report drift
        if: inputs.mode == 'drift' && steps.plan.outputs.exitcode == '2'
        run: |
          echo "::error title=Drift detected::external/$STACK no longer matches git. The Plan step's output is the diff."
          exit 1

      - name: Destroy guard
        if: inputs.mode == 'apply' && steps.plan.outputs.exitcode == '2'
        env:
          SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
          ALLOW_DESTROY: ${{ inputs.allow_destroy }}
        run: |
          deletes=$(sops exec-env ../secrets.yaml 'terraform show -json tfplan' | jq '[.resource_changes[]? | select(.change.actions | index("delete"))] | length' 2>/dev/null)
          [[ "$deletes" =~ ^[0-9]+$ ]] || { echo "::error title=Destroy guard::Could not count deletions in the plan."; exit 1; }
          echo "Resources to delete or replace: $deletes"
          if [ "$deletes" -gt 0 ] && [ "$ALLOW_DESTROY" != "true" ]; then
            echo "::error title=Destroy guard::The plan deletes or replaces $deletes resource(s). Re-run from Run workflow with mode apply and allow_destroy ticked."
            exit 1
          fi

      - name: Apply
        if: inputs.mode == 'apply' && steps.plan.outputs.exitcode == '2'
        env:
          SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
        run: sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan'
```

Notes for the implementer:
- GitHub's default bash is `bash -eo pipefail`. In the mask step, a sops failure fails the step.
  jq's stderr is discarded because a jq error message can quote its input.
- The guard pipes `terraform show -json` (plaintext sensitive values) straight into jq, which
  prints only a count. Any failure in that pipeline, or a non-numeric result, fails the step:
  the guard fails closed.
- An `if:` without a status function implies `success() &&`, so Apply never runs after a failed
  guard.

- [ ] **Step 3: Write `.github/workflows/external-cloudflare.yml`**

```yaml
name: external/cloudflare

on:
  push:
    branches: [main]
    paths:
      - external/cloudflare/**
      - external/secrets.yaml
      - external/.sops.yaml
      - .github/workflows/terraform.yml
      - .github/workflows/external-cloudflare.yml
  schedule:
    - cron: "17 5 * * *"
  workflow_dispatch:
    inputs:
      mode:
        type: choice
        options: [plan, apply, drift]
        default: plan
      allow_destroy:
        type: boolean
        default: false

permissions:
  contents: read

concurrency:
  group: terraform-cloudflare
  cancel-in-progress: false

jobs:
  terraform:
    uses: ./.github/workflows/terraform.yml
    with:
      stack: cloudflare
      mode: ${{ github.event_name == 'push' && 'plan' || github.event_name == 'schedule' && 'drift' || inputs.mode }}
      allow_destroy: ${{ github.event_name == 'workflow_dispatch' && inputs.allow_destroy }}
```

- [ ] **Step 4: Write `.github/workflows/external-tailscale.yml`**

```yaml
name: external/tailscale

on:
  push:
    branches: [main]
    paths:
      - external/tailscale/**
      - external/secrets.yaml
      - external/.sops.yaml
      - .github/workflows/terraform.yml
      - .github/workflows/external-tailscale.yml
  schedule:
    - cron: "47 5 * * *"
  workflow_dispatch:
    inputs:
      mode:
        type: choice
        options: [plan, apply, drift]
        default: plan
      allow_destroy:
        type: boolean
        default: false

permissions:
  contents: read

concurrency:
  group: terraform-tailscale
  cancel-in-progress: false

jobs:
  terraform:
    uses: ./.github/workflows/terraform.yml
    with:
      stack: tailscale
      mode: ${{ github.event_name == 'push' && 'plan' || github.event_name == 'schedule' && 'drift' || inputs.mode }}
      allow_destroy: ${{ github.event_name == 'workflow_dispatch' && inputs.allow_destroy }}
```

- [ ] **Step 5: Lint**

```bash
cd /home/slowking/Github/homelab
nix shell nixpkgs#actionlint nixpkgs#shellcheck -c actionlint -color=never .github/workflows/*.yml; echo "actionlint exit $?"
```

Expected: no findings, `actionlint exit 0`. Fix any finding in the workflow files and re-run
until clean.

- [ ] **Step 6: Log entry, scan, commit**

Append to the spec's Project log:

```markdown
### 2026-12-11 — Task 2: workflows in plan-only mode

- Added `terraform.yml` (reusable) and the two per-stack callers, with push mapped to `plan`
  for the staged rollout. Tested the mask and destroy-guard jq programs against sample inputs;
  actionlint (with shellcheck) reported nothing.
```

```bash
git add .github/workflows/terraform.yml .github/workflows/external-cloudflare.yml \
  .github/workflows/external-tailscale.yml docs/superpowers/specs/2026-12-11-external-ci-design.md
"$S/scan.sh"
git commit -q -F - <<'EOF'
ci: plan external/ stacks on push and check them for drift nightly

terraform.yml is a reusable workflow holding the logic; external-cloudflare
and external-tailscale only set triggers. Push runs in plan mode for now:
the first runs must show "No changes." before push is switched to apply.

The repo is public, so its run logs are too. Every decrypted value is
registered with ::add-mask:: before Terraform runs, the plan file is never
uploaded as an artifact (it holds sensitive values in plaintext), and the
workflow token is read-only. Actions are pinned to commit SHAs and the sops
binary to its release checksum, because CI holds admin-level Cloudflare
credentials.

Scheduled runs use mode drift, which fails on any diff so GitHub emails
the failure; nothing is reverted. Apply mode refuses deletes and
replacements unless dispatched with allow_destroy.
EOF
```

Expected: both scans 0.

---

### Task 3: First push and plan-mode verification

**Files:**
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (log entry)

**Interfaces:**
- Consumes: Tasks 1–2 commits; `$S/scan.sh`.
- Produces: `origin/main` containing everything; two green plan-mode runs.

- [ ] **Step 1: Ask the user for permission to push**

Show `git log --oneline origin/main..main` and say that pushing publishes every unpushed commit:
the Terraform phases, the encrypted `external/secrets.yaml`, both specs, this plan, and the workflows, and
that both stacks will then run in plan mode. Ask whether the remaining pushes in this plan
(Tasks 4–6) are approved too. Do not push without a yes.

- [ ] **Step 2: Scan everything about to be published**

```bash
cd /home/slowking/Github/homelab
git log -p origin/main..main > "$S/outgoing.patch"
"$S/scan.sh" "$S/outgoing.patch"
```

Expected: `literal hits: 0`. Pattern hits may be non-zero only from the `@` pattern matching
non-secret text such as an email-shaped string in the specs. Inspect any hit with
`grep -nE '…' "$S/outgoing.patch"` before pushing. A real secret means stop.

- [ ] **Step 3: Push and watch both runs**

```bash
git push origin main
sleep 15
gh run list --repo Slowbro213/homelab --limit 4
```

Then, for each of the two new run IDs:

```bash
gh run watch <RUN_ID> --repo Slowbro213/homelab --exit-status
```

Expected: both `external/cloudflare` and `external/tailscale` complete successfully.

Troubleshooting:
- `Failed to get the data key`: `SOPS_AGE_KEY` is missing or wrong. Check
  `gh secret list --env external`.
- Cloudflare `Cannot use the access token from location`, or R2 `AccessDenied`: the token has
  client-IP filtering. Tell the user; do not work around it.
- Provider checksum mismatch: the lock file lacks `linux_amd64` hashes. Run
  `terraform providers lock -platform=linux_amd64` in that stack and commit.

- [ ] **Step 4: Verify "No changes." and masking in the real logs**

```bash
mkdir -p "$S/logs"
gh run view <CLOUDFLARE_RUN_ID> --repo Slowbro213/homelab --log > "$S/logs/cloudflare-plan.log"
gh run view <TAILSCALE_RUN_ID> --repo Slowbro213/homelab --log > "$S/logs/tailscale-plan.log"
grep -hE 'No changes\.|^.*Plan:' "$S/logs/"*-plan.log
"$S/scan.sh" "$S/logs/cloudflare-plan.log" "$S/logs/tailscale-plan.log"
```

Expected: each log contains `No changes.`; `literal hits: 0`. If a stack shows changes, stop:
CI's view differs from the workstation's, and push must not be switched to apply until that is
explained.

- [ ] **Step 5: Log entry and commit** (pushed with Task 4)

Append to the spec's Project log, filling in the observed run URLs:

```markdown
### 2026-12-11 — Task 3: first push, plan mode

- Pushed main (first publication of the Terraform commits and the encrypted secrets file).
- `external/cloudflare` run <URL> and `external/tailscale` run <URL> both reported
  `No changes.` A literal-value scan of both downloaded logs found 0 secret values.
```

```bash
git add docs/superpowers/specs/2026-12-11-external-ci-design.md && "$S/scan.sh"
git commit -q -m "docs: log the first plan-mode CI runs"
```

---

### Task 4: Enable applies; test automatic apply and the destroy guard

**Files:**
- Modify: `.github/workflows/external-cloudflare.yml` (mode line)
- Modify: `.github/workflows/external-tailscale.yml` (mode line)
- Modify (then revert): `external/cloudflare/dns.tf`
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (log entry)

**Interfaces:**
- Consumes: green plan-mode runs (Task 3).
- Produces: push → apply live on both stacks.

- [ ] **Step 1: Switch push to apply in both callers**

In both caller files, replace

```yaml
      mode: ${{ github.event_name == 'push' && 'plan' || github.event_name == 'schedule' && 'drift' || inputs.mode }}
```

with

```yaml
      mode: ${{ github.event_name == 'push' && 'apply' || github.event_name == 'schedule' && 'drift' || inputs.mode }}
```

```bash
cd /home/slowking/Github/homelab
nix shell nixpkgs#actionlint nixpkgs#shellcheck -c actionlint -color=never .github/workflows/*.yml; echo "actionlint exit $?"
git add .github/workflows/external-cloudflare.yml .github/workflows/external-tailscale.yml && "$S/scan.sh"
git commit -q -F - <<'EOF'
ci: apply external/ stacks on push

Both stacks' first CI plans showed "No changes." and their logs contained
no secret values, so push now applies, as decided in the CI spec: no
approval step, the same way Argo CD deploys clusters/. Deletes and
replacements still need a manual run with allow_destroy.
EOF
git push origin main
```

Watch both new runs (`gh run list`, `gh run watch <ID> --exit-status`). Expected: both green,
job name `<stack> (apply)`, Plan reports `No changes.`, and Destroy guard and Apply are skipped.

- [ ] **Step 2: Add a throwaway TXT record and plan it locally**

Append to `external/cloudflare/dns.tf`:

```hcl

resource "cloudflare_dns_record" "ci_test" {
  zone_id = local.zone_id
  name    = "ci-test.${local.zone_name}"
  type    = "TXT"
  content = "\"ci-test\""
  ttl     = 300
}
```

```bash
cd /home/slowking/Github/homelab/external/cloudflare
terraform fmt -check && sops exec-env ../secrets.yaml 'terraform plan -no-color' | grep -E '^Plan:|will be'
```

Expected: `cloudflare_dns_record.ci_test will be created`, `Plan: 1 to add, 0 to change, 0 to destroy.`

- [ ] **Step 3: Push it and confirm CI created it**

```bash
cd /home/slowking/Github/homelab
git add external/cloudflare/dns.tf && "$S/scan.sh"
git commit -q -m "external/cloudflare: add a throwaway TXT record to test CI applies"
git push origin main
```

Watch the run. Expected: only `external/cloudflare` runs (not Tailscale), and the log shows
`Apply complete! Resources: 1 added, 0 changed, 0 destroyed.`

```bash
dig +short TXT ci-test.thanaspapa.com @"$(dig +short NS thanaspapa.com | head -1)"
```

Expected: `"ci-test"`.

- [ ] **Step 4: Remove it and confirm the guard blocks the push**

Delete the `ci_test` block (and the blank line before it) from `external/cloudflare/dns.tf`.

```bash
cd /home/slowking/Github/homelab
git diff --stat
git add external/cloudflare/dns.tf && "$S/scan.sh"
git commit -q -m "external/cloudflare: remove the CI test TXT record"
git push origin main
```

Watch the run (`gh run watch <ID> --exit-status` exits non-zero). Expected: it fails at
Destroy guard with `Resources to delete or replace: 1`, Apply is skipped, and the record still
resolves:

```bash
dig +short TXT ci-test.thanaspapa.com @"$(dig +short NS thanaspapa.com | head -1)"
```

- [ ] **Step 5: Override with allow_destroy**

```bash
gh workflow run external-cloudflare.yml --repo Slowbro213/homelab -f mode=apply -f allow_destroy=true
sleep 10 && gh run list --repo Slowbro213/homelab --workflow external-cloudflare.yml --limit 1
```

Watch it. Expected: green; `Apply complete! Resources: 0 added, 0 changed, 1 destroyed.`
The `dig` above returns nothing.

- [ ] **Step 6: Log entry and commit**

Append to the spec's Project log with the observed run URLs:

```markdown
### 2026-12-11 — Task 4: applies enabled

- Switched push to apply; both stacks' next runs were green with `No changes.`
- Automatic apply: pushed a throwaway `ci-test` TXT record; CI created it (<URL>), and only the
  Cloudflare workflow ran.
- Destroy guard: removing it from git made the push run fail at the guard (<URL>) with the
  record still live. A manual run with `allow_destroy` deleted it (<URL>).
```

```bash
git add docs/superpowers/specs/2026-12-11-external-ci-design.md && "$S/scan.sh"
git commit -q -m "docs: log the apply and destroy-guard tests"
```

---

### Task 5: Drift detection and the failure email

**Files:**
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (log entry)

**Interfaces:**
- Consumes: push → apply live (Task 4). Record `cloudflare_dns_record.google_site_verification`,
  ID `694ddab61a9893865bcf638bd960e964`, zone `beff018ce5b72d119e49437846d57c6a`, TTL 3600 in git.

- [ ] **Step 1: Create drift — TTL 3600 → 7200 through the API**

```bash
cd /home/slowking/Github/homelab/external
sops exec-env secrets.yaml 'printf "Authorization: Bearer %s\n" "$CLOUDFLARE_API_TOKEN" | curl -sS -X PATCH -H @- -H "Content-Type: application/json" --data "{\"ttl\":7200}" https://api.cloudflare.com/client/v4/zones/beff018ce5b72d119e49437846d57c6a/dns_records/694ddab61a9893865bcf638bd960e964' \
  | jq '{success, ttl: .result.ttl}'
```

Expected: `{"success": true, "ttl": 7200}`. The token reaches curl as a header on stdin, not argv.

- [ ] **Step 2: Run the drift check**

```bash
gh workflow run external-cloudflare.yml --repo Slowbro213/homelab -f mode=drift
sleep 10 && gh run list --repo Slowbro213/homelab --workflow external-cloudflare.yml --limit 1
gh run watch <RUN_ID> --repo Slowbro213/homelab --exit-status; echo "exit $?"
gh run view <RUN_ID> --repo Slowbro213/homelab --log | grep -E 'ttl|Drift detected|Plan:'
```

Expected: non-zero exit. The log shows `~ ttl = 7200 -> 3600`,
`Plan: 0 to add, 1 to change, 0 to destroy.`, and the `Drift detected` annotation.

- [ ] **Step 3: Ask the user to confirm GitHub's failure email arrived**

Expected: an email for the failed `external/cloudflare` run. If none arrived, ask them to check
GitHub → Settings → Notifications → Actions ("Email", "Only notify for failed workflows"),
then repeat Step 2.

- [ ] **Step 4: Revert the drift from git and confirm green**

```bash
gh workflow run external-cloudflare.yml --repo Slowbro213/homelab -f mode=apply
```

Watch it. Expected: green, `Resources: 0 added, 1 changed, 0 destroyed.` Then:

```bash
gh workflow run external-cloudflare.yml --repo Slowbro213/homelab -f mode=drift
gh workflow run external-tailscale.yml --repo Slowbro213/homelab -f mode=drift
```

Watch both. Expected: both green with `No changes.` Confirm the TTL:

```bash
cd /home/slowking/Github/homelab/external
sops exec-env secrets.yaml 'printf "Authorization: Bearer %s\n" "$CLOUDFLARE_API_TOKEN" | curl -sS -H @- https://api.cloudflare.com/client/v4/zones/beff018ce5b72d119e49437846d57c6a/dns_records/694ddab61a9893865bcf638bd960e964' | jq .result.ttl
```

Expected: `3600`.

- [ ] **Step 5: Final log scan, log entry, commit**

```bash
for id in <ALL_RUN_IDS_FROM_TASKS_4_AND_5>; do gh run view "$id" --repo Slowbro213/homelab --log; done > "$S/logs/all.log"
"$S/scan.sh" "$S/logs/all.log"
```

Expected: `literal hits: 0`.

Append to the spec's Project log:

```markdown
### 2026-12-11 — Task 5: drift detection

- Set the Google verification TXT record's TTL to 7200 through the API. A `drift` run failed
  (<URL>) with `~ ttl = 7200 -> 3600` and the `Drift detected` annotation, and the user
  confirmed GitHub's failure email arrived.
- An `apply` run put 3600 back (<URL>); `drift` runs on both stacks were then green.
- A literal-value scan over every run log from Tasks 3–5 found 0 secret values.
```

```bash
git add docs/superpowers/specs/2026-12-11-external-ci-design.md && "$S/scan.sh"
git commit -q -m "docs: log the drift-detection test"
```

---

### Task 6: Docs and wrap-up

**Files:**
- Modify: `CLAUDE.md` (index copy and working copy; never stage the roadmap line)
- Modify: `docs/superpowers/specs/2026-12-11-external-terraform-design.md` (decision 10)
- Modify: `docs/superpowers/specs/2026-12-11-external-ci-design.md` (status + log)
- Modify (unstaged, the user's WIP): `docs/roadmap.md`
- Modify (outside the repo): memory `external-ci-project.md`, `MEMORY.md`

- [ ] **Step 1: Write the CLAUDE.md replacement script**

`$S/claude_md.py` (applies to the file path given as argv[1]; asserts each old string occurs
exactly once):

````python
import sys

p = sys.argv[1]
s = open(p).read()

reps = [
    (
        "so publishing a new app = add its label there, `terraform plan`, `terraform apply`\n  (plus its Ingress in the cluster).",
        "so publishing a new app = add its label there and push (CI applies it), plus its Ingress\n  in the cluster.",
    ),
    (
        "a dashboard change shows up as drift in the next\n  `terraform plan`.",
        "a dashboard change fails the next nightly drift run.",
    ),
    (
        "**Rotating the access key ID means updating\n  `TF_VAR_vault_kms_access_key_id` in `external/secrets.yaml` and applying `external/cloudflare`\n  first**",
        "**Rotating the access key ID means updating\n  `TF_VAR_vault_kms_access_key_id` in `external/secrets.yaml` and pushing it, so CI applies\n  `external/cloudflare` first**",
    ),
    (
        "This repo has no CI workflows of its own. Application source repos",
        "This repo's own CI covers only `external/` (see External services). Application source repos",
    ),
    (
        "Two Terraform root modules manage what lives outside the cluster. They are applied by hand from\nthe workstation; unlike `clusters/`, committing them deploys nothing.",
        "Two Terraform root modules manage what lives outside the cluster. GitHub Actions applies them:\na push to `main` that touches a stack plans and applies it, the way Argo CD deploys `clusters/`.",
    ),
    (
        "are in `external/secrets.yaml` (sops + age, `ws` key only), and reach Terraform as environment\nvariables:\n\n```\ncd external/cloudflare      # or external/tailscale\nsops exec-env ../secrets.yaml 'terraform plan -out=tfplan'\nsops exec-env ../secrets.yaml 'terraform apply tfplan'\n```\n\n- Never change a Terraform-managed resource in the Cloudflare or Tailscale dashboard; the next\n  apply would silently revert it.\n- Run `terraform plan` before starting any change. An unexpected diff means someone edited a\n  dashboard, and it gets resolved first.\n- Always plan to a file and apply that file. Read every plan for replace/destroy before applying.\n",
        "are in `external/secrets.yaml` (sops + age, recipients `ws` and `ci`), and reach Terraform as\nenvironment variables.\n\nCI is `.github/workflows/terraform.yml`, called by `external-cloudflare.yml` and\n`external-tailscale.yml`:\n\n- Push to `main` runs `fmt`, `validate`, `plan`, then `apply` of that same plan, with no approval\n  step. Terraform converges the whole stack, so a push also reverts any dashboard drift in it.\n- Nightly at 05:17 (Cloudflare) and 05:47 (Tailscale) UTC, `plan` only: any diff fails the run\n  and GitHub emails the failure. Drift is never reverted automatically.\n- Deletes and replacements are refused on push (the destroy guard). To make one: push, read the\n  plan in the failed run, then Actions → Run workflow with `mode: apply` and `allow_destroy`.\n  Run workflow also offers `plan` and `drift` for on-demand checks.\n- CI decrypts with the `ci` age key, stored only as `SOPS_AGE_KEY` in the GitHub Environment\n  `external` (deployment branch `main` only). To replace it: generate a key, swap the `ci`\n  recipient in `external/.sops.yaml`, run `sops updatekeys secrets.yaml` from `external/` (needs\n  the `ws` key), and pipe the new private key into `gh secret set SOPS_AGE_KEY --env external`.\n- The repo is public, so run logs are public: every decrypted value is masked, and the plan file\n  is never uploaded.\n- GitHub disables scheduled workflows after 60 days without a commit; any commit re-enables them.\n\nWorking rules:\n\n```\ncd external/cloudflare      # or external/tailscale\nsops exec-env ../secrets.yaml 'terraform plan'\n```\n\n- Before pushing a change, run a local `plan` and check that the stack's last nightly run is\n  green. The push applies whatever that plan shows, so an unexpected diff (someone edited a\n  dashboard) gets resolved first.\n- Local apply is break-glass only (GitHub unavailable): `plan -out=tfplan`, `apply tfplan`, then\n  push the same state so CI agrees.\n- Never change a Terraform-managed resource in the Cloudflare or Tailscale dashboard; the next\n  push reverts it, and the nightly run reports it.\n",
    ),
    (
        "- Design, decisions, and the full project log:\n  `docs/superpowers/specs/2026-12-11-external-terraform-design.md`.",
        "- Design, decisions, and project logs: `docs/superpowers/specs/2026-12-11-external-terraform-design.md`\n  (the stacks) and `docs/superpowers/specs/2026-12-11-external-ci-design.md` (CI).",
    ),
]

for old, new in reps:
    n = s.count(old)
    assert n == 1, (n, old[:60])
    s = s.replace(old, new)

open(p, "w").write(s)
````

- [ ] **Step 2: Apply it to the working copy and the index copy**

```bash
cd /home/slowking/Github/homelab
python3 -I "$S/claude_md.py" CLAUDE.md
git show :CLAUDE.md > "$S/CLAUDE.index.md"
python3 -I "$S/claude_md.py" "$S/CLAUDE.index.md"
git update-index --cacheinfo "100644,$(git hash-object -w "$S/CLAUDE.index.md"),CLAUDE.md"
git diff --cached --stat
git diff CLAUDE.md
```

Expected: `git diff --cached` shows only this task's changes. `git diff CLAUDE.md` (working
copy vs index) shows only the user's single roadmap line.

- [ ] **Step 3: Supersede decision 10 and close the CI spec**

In `docs/superpowers/specs/2026-12-11-external-terraform-design.md`, replace

```
    `terraform plan -out=tfplan`, review, `terraform apply tfplan`. Rejected CI applies for now.
```

with

```
    `terraform plan -out=tfplan`, review, `terraform apply tfplan`. Rejected CI applies for now.
    Superseded 2026-12-11 by [CI for the `external/` Terraform stacks](2026-12-11-external-ci-design.md):
    GitHub Actions applies on push, and local apply is break-glass only.
```

and replace the follow-up line `- Run \`terraform plan\` on a schedule (CI) to catch dashboard drift.` with
`- Run \`terraform plan\` on a schedule (CI) to catch dashboard drift. Done 2026-12-11 (CI spec).`

In `docs/superpowers/specs/2026-12-11-external-ci-design.md`, change
`Status: design approved, not yet implemented` to `Status: implemented 2026-12-11 · Plan:
[\`docs/superpowers/plans/2026-12-11-external-ci.md\`](../plans/2026-12-11-external-ci.md)`, and
append:

```markdown
### 2026-12-11 — Task 6: docs

- CLAUDE.md's External services section now describes CI: push applies, the nightly drift
  check, the destroy-guard procedure, the `ci` key and how to replace it, and the 60-day
  schedule rule. Local apply is break-glass only. The Networking, Vault and CI/CD sections
  were updated to match.
- Decision 10 of the Terraform spec is marked superseded.
```

- [ ] **Step 4: Update the roadmap row (unstaged) and memory**

In `docs/roadmap.md` (do not stage it):
- in the IaC row, replace `put the operator-oauth Secret in Vault, scheduled drift plan.` with
  `put the operator-oauth Secret in Vault. CI (push applies, nightly drift) done 2026-12-11.`;
- in the IaC section's description, replace `and applies are manual.` with
  `and GitHub Actions applies on push, with a nightly drift check.`

Memory (outside the repo):
- `external-ci-project.md`: mark DONE with the commit range and the run URLs from the log.
- Its `MEMORY.md` line: say done.
- `pqc-migration-project.md`, item 1 (sops/age P0): add that `external/secrets.yaml` (X25519,
  recipients `ws` + `ci`; Cloudflare token, R2 key, Tailscale OAuth client) has been public on
  GitHub since the Task 3 push.

- [ ] **Step 5: Scan, commit, push**

```bash
cd /home/slowking/Github/homelab
git add docs/superpowers/specs/2026-12-11-external-terraform-design.md docs/superpowers/specs/2026-12-11-external-ci-design.md
git diff --cached --stat
"$S/scan.sh"
git commit -q -F - <<'EOF'
docs: document CI for external/ in CLAUDE.md and close the CI spec

CLAUDE.md now says what changed for anyone editing external/: a push
applies the whole stack (and so reverts drift in it), local apply is for
when GitHub is unavailable, deletions go through Run workflow with
allow_destroy, and the ci age key lives only in the GitHub Environment.
The Networking, Vault and CI/CD sections still described manual applies.
EOF
git status --short
git push origin main
```

Expected: staged = `CLAUDE.md` + the two specs; scans 0. `git status` still shows the user's
WIP (`M CLAUDE.md` for the roadmap line, three untracked docs). The push triggers no workflow,
because no path filter matches.
