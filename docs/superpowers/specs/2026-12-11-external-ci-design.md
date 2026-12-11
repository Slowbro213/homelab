# CI for the `external/` Terraform stacks

Date: 2026-12-11 · Status: design approved, not yet implemented · Follows:
[`2026-12-11-external-terraform-design.md`](2026-12-11-external-terraform-design.md)

This file is both the design and the running record of the project, like the Terraform spec it
follows. Every step appends an entry to the [Project log](#project-log).

## Problem

`external/cloudflare` and `external/tailscale` are applied by hand from the workstation. Nothing
notices when someone changes a managed setting in the Cloudflare dashboard or the Tailscale admin
console, and a pushed change does nothing until someone remembers to run `terraform apply`. The
cluster side of this repo already deploys on push through Argo CD; the external side does not.

## Goal and scope

- **In scope:** GitHub Actions workflows that apply both stacks on push to `main`, check them for
  drift every night, and run `fmt`/`validate` first.
- **Out of scope:**
  - Plans on pull requests. Changes are pushed straight to `main`.
  - Discord notifications. GitHub's failure email is the alert channel.
  - CI checks for the Kubernetes manifests under `apps/` and `clusters/`.
  - Keyless (OIDC) authentication. Cloudflare API tokens and R2 keys don't support it.

## Context

- The repo is public on GitHub, and Actions is enabled with no workflows yet. Run logs of a public
  repo are readable by anyone, and anyone signed in to GitHub can download its artifacts.
- The in-cluster Gitea runner serves only Gitea repos, and its egress is limited to in-cluster
  services.
- The stacks' credentials are in `external/secrets.yaml` (sops, recipient `ws` only). Until this
  project, that file and the eight Terraform commits had never been pushed.
- Both stacks' variables (`chess_allowed_emails`, `vault_kms_access_key_id`) have no defaults.
  The account ID, zone ID and tunnel ID are already committed.

## Decisions

1. **CI applies.** This supersedes decision 10 of the Terraform spec ("Rejected CI applies for
   now"). The user chose CI applies over plan-only CI and over CI checks for the Kubernetes
   manifests.
2. **Fully automatic: a push to `main` plans and applies in one job, with no approval step.**
   Rejected:
   - a GitHub Environment that needs a click before each apply;
   - plan on push, apply only by pressing "Run workflow".
3. **Drift is reported, never reverted, by the nightly run.** The run fails, the plan in its log
   is the diff, and the user decides whether to copy the change into git or re-apply git's
   version. Rejected self-heal: an emergency dashboard change, such as disabling a WAF rule
   mid-incident, would be undone overnight.
4. **Alerts are GitHub's failure emails.** Rejected Discord (a new webhook in the Alertmanager
   channel) and auto-opened GitHub issues.
5. **CI decrypts the same `external/secrets.yaml` with its own age key.** A new key `ci` becomes
   the file's second recipient, and its private key is the only GitHub secret. Rejected separate
   CI-only credentials stored as GitHub secrets: more dashboard work, and GitHub secrets can't be
   read back, so `secrets.yaml` would stop being the one readable copy.
6. **Structure: one reusable workflow plus one small caller per stack.** Rejected a single matrix
   workflow (per-stack path filtering would have to be done in shell) and a shared shell script
   run by both CI and the workstation (one more thing to maintain).

## Design

### Files

| File | Role |
|---|---|
| `.github/workflows/terraform.yml` | Reusable workflow (`workflow_call`). All the logic. Inputs: `stack`, `mode` (`plan` / `apply` / `drift`), `allow_destroy` (boolean, default `false`). |
| `.github/workflows/external-cloudflare.yml` | Caller for `external/cloudflare`: triggers, concurrency, mode mapping. |
| `.github/workflows/external-tailscale.yml` | Caller for `external/tailscale`, same shape. |
| `external/.sops.yaml` | Gains the `ci` recipient. |
| `external/secrets.yaml` | Re-wrapped for `ws` and `ci` by `sops updatekeys`. Values unchanged. |

### Triggers and modes (callers)

- `push` to `main`, with `paths:` limited to the stack's own directory plus the shared files
  `external/secrets.yaml`, `external/.sops.yaml`, `.github/workflows/terraform.yml` and the
  caller itself. A credential rotation re-applies both stacks. A Tailscale-only commit runs only
  Tailscale.
- `schedule`: Cloudflare at `17 5 * * *`, Tailscale at `47 5 * * *` (UTC). Off the hour because
  GitHub delays `:00` cron jobs under load.
- `workflow_dispatch` with inputs `mode` (`plan` / `apply` / `drift`) and `allow_destroy`
  (boolean). `drift` lets the nightly check run on demand.
- Mode by event: `push` → `apply`, `schedule` → `drift`, `workflow_dispatch` → the chosen
  input. During the staged rollout, `push` maps to `plan`.
- `concurrency: { group: terraform-<stack>, cancel-in-progress: false }`. A running apply is
  never cancelled. If several pushes queue up, GitHub keeps only the newest pending run, which
  carries the full state anyway.
- The caller passes no secrets. The reusable job declares `environment: external` and reads
  `SOPS_AGE_KEY` from that environment directly (environment secrets can't be passed through
  `workflow_call`).

### The job (reusable workflow)

One job, `runs-on: ubuntu-24.04`, `environment: external`, `permissions: contents: read`,
working directory `external/<stack>`. Steps:

1. `actions/checkout`, pinned to a commit SHA.
2. `hashicorp/setup-terraform`, pinned to a commit SHA, `terraform_version: 1.12.0`,
   `terraform_wrapper: false`.
3. Download sops 3.11.0 (`sops-v3.11.0.linux.amd64` from the getsops/sops release) and check it
   against a SHA-256 pinned in the workflow before installing it.
4. **Mask:** decrypt `external/secrets.yaml` and send every value to `::add-mask::`, plus each
   element of `TF_VAR_chess_allowed_emails` on its own. Nothing else is printed in this step.
5. `terraform fmt -check -recursive`.
6. Under `sops exec-env ../secrets.yaml '…'`: `terraform init -input=false`, then
   `terraform validate`, then
   `terraform plan -input=false -lock-timeout=5m -detailed-exitcode -out=tfplan`.
   Exit 0 = no changes, 2 = changes, anything else = error (the run fails).
7. By mode:
   - `drift`: exit 2 fails the run with `drift detected` (the plan printed above is the diff).
   - `plan`: stop.
   - `apply`, exit 2: run the destroy guard, then `terraform apply -input=false tfplan` under
     `sops exec-env`.
8. Append the plan's summary line (`Plan: N to add, N to change, N to destroy.` or
   `No changes.`) to `$GITHUB_STEP_SUMMARY`.

`SOPS_AGE_KEY` is set from `secrets.SOPS_AGE_KEY` on the steps that decrypt.

### Secrets and log safety

- **CI key.** Generated on the workstation with `age-keygen`. The public key is added to
  `external/.sops.yaml` as `&ci`, and `sops updatekeys external/secrets.yaml` re-wraps the data
  key for both recipients. The private key goes into GitHub over stdin
  (`gh secret set SOPS_AGE_KEY --env external`), and the local copy is then deleted. It is
  kept nowhere else. If it is lost or leaked, generate a new one, swap the recipient, run
  `updatekeys` with the `ws` key, and replace the GitHub secret.
- **Only `main` can decrypt.** `SOPS_AGE_KEY` is an environment secret of the GitHub Environment
  `external`, whose deployment branch policy allows only `main`, not a repository secret. The
  environment has no required reviewers (decision 2). Runs from other branches and forks never
  receive it, and no workflow triggers on `pull_request`.
- **Masking.** Every decrypted value is registered with the log masker before Terraform runs, so
  any appearance in output prints as `***`. This is in addition to Terraform's redaction of
  `sensitive` variables. It covers output Terraform doesn't control, such as a provider error
  that echoes a request.
- **No artifacts.** `tfplan` holds the sensitive variable values in plaintext. Plan and apply
  run in the same job, and the plan file is never uploaded.
- **Supply chain.** CI holds admin-level Cloudflare credentials, so:
  - the only actions used are `actions/checkout` and `hashicorp/setup-terraform`, pinned by SHA;
  - sops is checksum-verified;
  - providers are verified against the committed `.terraform.lock.hcl` files;
  - the workflow token is read-only.
- **First publication of `secrets.yaml`.** It is age (X25519), already the PQC migration's first
  priority (harvest-now-decrypt-later). The contents are rotatable API credentials. Add the file
  to that inventory.

### Safety rails

- **Fail closed on missing values.** No variable has a default, and every command uses
  `-input=false`. A broken decryption ends in `No value for required variable`, not a plan
  against empty values.
- **Destroy guard.** In `apply` mode, if
  `terraform show -json tfplan | jq '[.resource_changes[] | select(.change.actions | index("delete"))] | length'`
  is above 0 (deletes and replacements), the run fails before applying, unless the run was
  started from "Run workflow" with `allow_destroy` ticked. Procedure for an intentional removal:
  1. Push the change. The run fails at the guard and nothing changes.
  2. Read the plan in the log.
  3. Run the workflow with `mode: apply` and `allow_destroy`.
- **A push applies the whole stack.** `terraform apply` converges every resource in the stack,
  so a push also reverts any drift in that stack. The full plan is printed before the apply, so
  the log shows what was reverted. Working rule: before pushing to a stack, check that its last
  nightly run is green, or run a local `plan`.
- **Local apply is break-glass only** (GitHub unavailable). After one, push the same state so CI
  agrees. Local `plan` remains the normal way to review a change before pushing. The R2 lockfile
  keeps a local run and CI from colliding, and `-lock-timeout=5m` makes CI wait for a held lock
  instead of failing.
- **Scheduled workflows stop after 60 days without repository activity** (GitHub's rule for
  public repos). Any commit re-enables them.

## Rollout

1. **Local prep:** generate the `ci` key, update `external/.sops.yaml`, run `updatekeys`, and
   write the three workflows with `push` mapped to `plan`. Run the pattern scan and the
   literal-value scan over every staged file.
2. **GitHub setup** with `gh`: create the `external` environment with a `main`-only branch
   policy, set `SOPS_AGE_KEY` from stdin, and delete the local private key.
3. **First push**, after asking the user. It publishes the eight Terraform commits,
   `secrets.yaml`, this spec and the workflows. Both stacks run in plan mode.
4. **Verify:** both runs report `No changes.` Download both logs (`gh run view --log`) and run
   the literal-value scan against every decrypted value. Expected: 0 hits.
5. **Enable applies:** a second commit maps `push` to `apply`.

## Testing

All tests are harmless to live traffic.

| Test | Action | Expected |
|---|---|---|
| Automatic apply | Push a TXT record `ci-test.thanaspapa.com` | Run applies `1 to add`; `dig TXT ci-test.thanaspapa.com` returns it |
| Destroy guard | Remove it from git and push | Run fails at the guard; the record still resolves |
| Override | Run workflow: `apply` + `allow_destroy` | Record deleted |
| Drift detection | Change the `google_site_verification` TXT record's TTL from 3600 to 7200 through the API, then Run workflow with `mode: drift` | Run fails with `drift detected`, the diff shows `ttl = 7200 -> 3600`, and the user confirms GitHub's failure email arrived |
| Drift recovery | Run workflow: `apply` | TTL back to 3600; the next drift run passes |
| Log masking | Literal-value scan over every downloaded log | 0 hits |

## Docs to update

- **CLAUDE.md, `## External services (external/)`:**
  - CI applies on push.
  - Local apply is break-glass only.
  - Check the nightly run before pushing.
  - The intentional-delete procedure.
  - The `ci` key and how to replace it.
  - The 60-day schedule rule.
- **Terraform spec, decision 10:** add a note that this spec supersedes it.
- **Roadmap row** (`docs/roadmap.md`, the user's uncommitted file) and local Claude memory.

## Risks

- **A bad commit goes live within a minute.** Accepted with decision 2. Mitigations: the destroy
  guard, local `plan` before pushing, `fmt`/`validate` before every plan.
- **A leaked `SOPS_AGE_KEY` exposes every credential**, because the encrypted file is public.
  Mitigations: environment branch policy, SHA-pinned actions, read-only token, no artifacts.
  Response: rotate the three credentials and replace the `ci` key.
- **Masking misses a value** that appears in a transformed form (for example base64). Terraform
  redacts sensitive variables itself, and the rollout checks the real logs.
- **The `ws` key has no off-machine backup yet.** The user plans a USB backup. Until then, losing
  the workstation means CI can still decrypt, but nobody can change recipients or edit
  `secrets.yaml`.

## Project log

### 2026-12-11 — Design

- Before starting, audited whether every secret the stacks need is stored and reachable. All
  seven values in `external/secrets.yaml` decrypt. Gaps found:
  - the `ws` age key has no backup off the workstation (the user will copy it to a USB stick);
  - `secrets.yaml` had not been pushed;
  - the credentials pasted earlier are in the session transcript;
  - `operator-oauth` exists only in the cluster.
- Scope options offered: Terraform drift + checks, adding Kubernetes manifest checks, or adding
  CI applies. The user chose CI applies (decision 1).
- Apply gate: offered approve-each-apply, fully automatic, and apply-by-hand. The user chose
  fully automatic (decision 2).
- Drift handling: explained what drift is, using an emergency WAF change and a forgotten
  dashboard toggle as examples. The user chose report-only (decision 3).
- Alerts: GitHub email only (decision 4). Credentials: a CI age key reusing `secrets.yaml`
  (decision 5). Structure: reusable workflow plus per-stack callers (decision 6).
- Approved the four design sections: triggers and job flow, secrets and log safety, safety
  rails, rollout and tests.
