# Cloudflare and Tailscale under Terraform Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring the `thanaspapa.com` Cloudflare configuration and the Tailscale policy and DNS preferences under Terraform in `external/`, adopting every live resource without changing live behaviour.

**Architecture:** Two Terraform root modules, `external/cloudflare` and `external/tailscale`, each with its own state object in the R2 bucket `homelab-tfstate` (S3 backend). Credentials and the two values that must not be public live in `external/secrets.yaml` (sops + age, `ws` only) and reach Terraform as environment variables through `sops exec-env`. Existing resources are adopted with `import` blocks in four phases ordered by risk, each gated on a plan that changes nothing live.

**Tech Stack:** Terraform 1.12.0, `cloudflare/cloudflare` 5.30.x, `tailscale/tailscale` 0.30.x, Cloudflare R2 (S3 API), sops 3.11.0 + age, curl 8.14 and jq for verification.

**Spec (design + project log):** `docs/superpowers/specs/2026-12-11-external-terraform-design.md`

## Global Constraints

- Committing `external/` deploys nothing; only `terraform apply` changes Cloudflare or Tailscale. Commit locally to `main`. **Do not push**: the repo is public on GitHub, so pushing publishes the encrypted secrets file and the IDs. That is the user's call.
- No `Co-Authored-By` or other attribution trailer in commit messages (CLAUDE.md).
- No explanatory comments in `.tf`, `.hujson`, or `.yaml` files. Reasoning goes in commit messages and the spec's Project log.
- The repo is public, so never commit the Vault KMS access key ID or the chess Access emails. They exist only in `external/secrets.yaml` (encrypted) and in Terraform state (R2).
- Never put a credential in a command-line argument or in printed output. Pipe values in: `printf '%s' "$v" | jq -R . | sops set --value-stdin secrets.yaml '["KEY"]'`. Never `sops -d` to stdout. Never print `terraform show -json` or `terraform state pull` unfiltered, because JSON output contains sensitive values in plaintext. Always pipe it through a `jq` filter that selects named, non-sensitive fields.
- Every `terraform` command runs as `sops exec-env ../secrets.yaml '<command>'` from the stack directory (`external/cloudflare` or `external/tailscale`).
- Always `terraform plan -input=false -out=tfplan`, inspect it, then `terraform apply -input=false tfplan`. Never use `-auto-approve`, and never apply without a saved plan.
- **Import gate** (spec, "Phases"):
  - The import plan shows exactly the task's expected `Plan:` line.
  - No replacement: no `-/+`, no `must be replaced`.
  - The only `~` lines are the ones the task lists.
  - After the apply, `terraform plan` prints `No changes.`
  - Anything else: stop, don't apply, record it in the Project log, and fix the HCL.
- The tree contains uncommitted user work: `CLAUDE.md` (one added roadmap-link line near line 16), `docs/roadmap.md`, `docs/falco-runtime-detection.md`, `docs/r2-disaster-recovery-feasibility.md`.
  - Never stage them. Edits to `docs/roadmap.md` stay uncommitted.
  - Stage CLAUDE.md edits with the index-copy steps in each task, so the user's line is never committed.
- IDs below are identifiers, not secrets, and are committed:
  - account `78672f558d5cdf011519e9dc5f777314`
  - zone `beff018ce5b72d119e49437846d57c6a` (`thanaspapa.com`)
  - tunnel `2f301070-f52f-48cb-8270-11ab160f3a9c`
- Cluster commands run as `ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 '<cmd>'`. No `sudo` over SSH.
- Commands start from the repo root `/home/slowking/Github/homelab`. `SCRATCH` is the session's scratchpad directory (the Claude Code system prompt names it). Without one, use `SCRATCH=$(mktemp -d)`. Set it at the start of each task.
- Before every commit, run the secret scan in that task's commit step. Expected result: `scan exit=1` (no match).

## Facts verified by prototype (2026-12-11)

A throwaway copy of both stacks was run against the live APIs: local state, read-only plans, nothing applied. Details are in the spec's Project log.

- **Cloudflare:** the HCL in Tasks 2, 3 and 5 planned together as `Plan: 17 to import, 0 to add, 2 to change, 0 to destroy`.
  - Both changes are sensitivity-only: the Access policy's `include` and the firewall rule's `expression`, each shown as `(sensitive value)` under "The value is unchanged".
  - The live Access policy has `connection_rules = { rdp = {} }`. The HCL must declare it, or the plan removes it.
- **Tailscale:** the HCL in Task 4 planned as `Plan: 2 to import, 0 to add, 1 to change, 0 to destroy`.
  - The change drops only the default template's `//` comments and blank lines.
  - The live policy as JSON is identical to `policy.hujson` parsed.
- **Tooling:**
  - The S3 backend block parses on Terraform 1.12.0 and reaches R2.
  - An empty-config `terraform apply tfplan` writes a state file.
  - `sops set --value-stdin` needs a JSON value: use `jq -R .`, not `jq -j`.
- **Baselines (2026-12-11):**
  - `http://git.thanaspapa.com` returns `301` with `Location: https://git.thanaspapa.com/`.
  - HTTPS responses carry `strict-transport-security: max-age=15552000; includeSubDomains; preload`.
  - `https://{git,cntdwn,pclub,spyal}.thanaspapa.com/` return `200`. `https://chess.thanaspapa.com/` returns `302` to `https://thanaspapa.cloudflareaccess.com/...`.
  - An unsigned `POST https://kms.thanaspapa.com/` returns `403`.
  - 10 tagged Tailscale devices exist, all `connectedToControl: true`.
  - `https://argocd-argocd-tailscale.tail27527e.ts.net/` from cachyos returns `200`.
  - The Tailscale operator log has no error lines.

## File Structure

| File | Task | Responsibility |
| --- | --- | --- |
| `external/.gitignore` | 1 | Keep `.terraform/`, plan files, generated config and any local state out of git |
| `external/.sops.yaml` | 1 | Creation rule: `secrets.yaml` → age `ws` |
| `external/secrets.yaml` | 1 | Encrypted env vars for providers, backend, and the two sensitive inputs |
| `external/cloudflare/versions.tf` | 1 | Terraform and provider pins; S3 backend, key `cloudflare/terraform.tfstate` |
| `external/tailscale/versions.tf` | 1 | Same, key `tailscale/terraform.tfstate` |
| `external/*/.terraform.lock.hcl` | 1 | Provider checksums (generated by `terraform init`) |
| `external/cloudflare/locals.tf` | 2 | IDs, origin URL, public hostname list |
| `external/cloudflare/zone-settings.tf` | 2 | Five simple zone settings and HSTS |
| `external/cloudflare/dns.tf` | 2 | One CNAME per public hostname, apex TXT |
| `external/cloudflare/imports.tf` | 2, 3, 5; deleted in 6 | Import blocks |
| `external/cloudflare/variables.tf` | 3, 5 | Sensitive inputs |
| `external/cloudflare/tunnel.tf` | 3 | Tunnel ingress, one rule per public hostname |
| `external/cloudflare/access.tf` | 3 | Chess Access policy and application |
| `external/tailscale/policy.hujson` | 4 | Tailnet policy |
| `external/tailscale/acl.tf` | 4 | `tailscale_acl` from the policy file |
| `external/tailscale/dns.tf` | 4 | DNS preferences |
| `external/tailscale/imports.tf` | 4; deleted in 6 | Import blocks |
| `external/cloudflare/rulesets.tf` | 5 | `vault-kms` WAF custom rule and rate limit |
| `CLAUDE.md` | 2, 3, 5, 6 | Networking, KMS rotation, new `external/` section |
| `docs/superpowers/specs/2026-12-11-external-terraform-design.md` | all | Project log, status |
| `docs/roadmap.md` | all (uncommitted) | Status row |

---

### Task 1: Phase 0 — state bucket, secrets file, both stacks initialised

**Files:**
- Create: `external/.gitignore`, `external/.sops.yaml`, `external/secrets.yaml`, `external/cloudflare/versions.tf`, `external/cloudflare/.terraform.lock.hcl` (generated), `external/tailscale/versions.tf`, `external/tailscale/.terraform.lock.hcl` (generated)
- Modify: spec Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Produces:
  - `external/secrets.yaml` with exactly these keys: `CLOUDFLARE_API_TOKEN`, `TAILSCALE_OAUTH_CLIENT_ID`, `TAILSCALE_OAUTH_CLIENT_SECRET`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `TF_VAR_vault_kms_access_key_id`, `TF_VAR_chess_allowed_emails` (an HCL/JSON list literal string).
  - Both stacks are initialised against R2, and each has a state object.

- [ ] **Step 1: Write `external/.gitignore`**

```
.terraform/
tfplan
generated.tf
*.tfstate
*.tfstate.*
```

- [ ] **Step 2: Write `external/.sops.yaml`**

```yaml
keys:
  - &ws age12lk6x3ugvxxmst4dvtpfc6mwjazr6ayrth000rtfe9uc4lyrjduqx62tfs
creation_rules:
  - path_regex: secrets\.yaml$
    key_groups:
      - age: [*ws]
```

- [ ] **Step 3: Create the empty encrypted secrets file**

sops looks for `.sops.yaml` from the current directory upwards, so run it inside `external/`:

```bash
cd external && printf '{}\n' | sops encrypt --filename-override secrets.yaml /dev/stdin > secrets.yaml && grep -c 'age12lk6x3ugvxxmst4dvtpfc6mwjazr6ayrth000rtfe9uc4lyrjduqx62tfs' secrets.yaml
```

Expected: `1`.

- [ ] **Step 4: Create the R2 bucket `homelab-tfstate`**

Use the Cloudflare connection. Load `mcp__plugin_cloudflare_cloudflare__execute` with ToolSearch and call `POST /accounts/78672f558d5cdf011519e9dc5f777314/r2/buckets` with body `{"name": "homelab-tfstate"}`. The other route is `r2_bucket_create` on the Workers Bindings connector. Then read the bucket back (`GET .../r2/buckets/homelab-tfstate` or `r2_bucket_get`).

Expected: the bucket exists, `name` is `homelab-tfstate`, and the location is the default (automatic).

If neither tool may create buckets, the user creates it in Step 5: dashboard → R2 Object Storage → Create bucket → name `homelab-tfstate`, location Automatic, storage class Standard.

- [ ] **Step 5: User — create the bucket-scoped R2 token and enter the five user-held credentials**

The executor waits for this step. Tell the user:

> Cloudflare dashboard → R2 Object Storage → **Manage API tokens** → **Create Account API token**:
> - name `terraform-state-homelab`
> - permission **Object Read & Write**
> - **Apply to specific buckets only** → `homelab-tfstate`
> - TTL forever
>
> The next page shows the **Access Key ID** and **Secret Access Key** once. Keep it open.
>
> If you want to rotate the Cloudflare API token and the Tailscale OAuth client secret (they were pasted into the 2026-12-11 transcript), now is the time: enter the new values below. You can delete the old ones afterwards.
>
> In **your own terminal** (not with the `!` prefix, which would record input in the transcript), run this. Paste each value at its prompt and press Enter; input is hidden:
>
> ```zsh
> cd ~/Github/homelab/external
> for k in CLOUDFLARE_API_TOKEN TAILSCALE_OAUTH_CLIENT_ID TAILSCALE_OAUTH_CLIENT_SECRET AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
>   printf '%s: ' "$k"; read -rs v; echo
>   printf '%s' "$v" | jq -R . | sops set --value-stdin secrets.yaml "[\"$k\"]"
> done; unset v
> ```

- [ ] **Step 6: Add the two private values**

The KMS access key ID comes from `.env`. The chess emails are read from the live Access policy with the token the user just stored. Neither value is printed:

```bash
cd external
grep '^VAULT_KMS_ACCESS_KEY_ID=' ../.env | cut -d= -f2- | tr -d '"\n' | jq -R . | sops set --value-stdin secrets.yaml '["TF_VAR_vault_kms_access_key_id"]'
sops exec-env secrets.yaml 'printf "header = \"Authorization: Bearer %s\"\n" "$CLOUDFLARE_API_TOKEN" | curl -sf -K - https://api.cloudflare.com/client/v4/accounts/78672f558d5cdf011519e9dc5f777314/access/policies/756167ee-b5c1-4bb6-a44f-62595d001d12' \
  | jq -c '[.result.include[].email.email]' | jq -R . | sops set --value-stdin secrets.yaml '["TF_VAR_chess_allowed_emails"]'
```

Expected: no output, exit 0.

- [ ] **Step 7: Verify the secrets file without revealing values**

```bash
cd external
grep -E '^[A-Za-z_]+:' secrets.yaml | cut -d: -f1
sops exec-env secrets.yaml 'echo "${#CLOUDFLARE_API_TOKEN} ${#TAILSCALE_OAUTH_CLIENT_ID} ${#TAILSCALE_OAUTH_CLIENT_SECRET} ${#AWS_ACCESS_KEY_ID} ${#AWS_SECRET_ACCESS_KEY} ${#TF_VAR_vault_kms_access_key_id}"; printf "%s\n" "$TF_VAR_chess_allowed_emails" | jq length'
```

Expected:
- The first command lists the 7 key names, then `sops`.
- The second prints six non-zero lengths, where `AWS_ACCESS_KEY_ID` is `32` and `AWS_SECRET_ACCESS_KEY` is `64`, then `2`.

- [ ] **Step 8: Write `external/cloudflare/versions.tf`**

```hcl
terraform {
  required_version = "~> 1.12"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.30.0"
    }
  }

  backend "s3" {
    bucket = "homelab-tfstate"
    key    = "cloudflare/terraform.tfstate"
    region = "auto"

    endpoints = {
      s3 = "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com"
    }

    use_path_style              = true
    use_lockfile                = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }
}
```

- [ ] **Step 9: Write `external/tailscale/versions.tf`**

```hcl
terraform {
  required_version = "~> 1.12"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }

  backend "s3" {
    bucket = "homelab-tfstate"
    key    = "tailscale/terraform.tfstate"
    region = "auto"

    endpoints = {
      s3 = "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com"
    }

    use_path_style              = true
    use_lockfile                = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }
}
```

- [ ] **Step 10: Initialise both stacks**

```bash
(cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform init -input=false -no-color') | grep -E 'Successfully configured|Installed|Error'
(cd external/tailscale && sops exec-env ../secrets.yaml 'terraform init -input=false -no-color') | grep -E 'Successfully configured|Installed|Error'
```

Expected:
- `Successfully configured the backend "s3"!`, then `- Installed cloudflare/cloudflare v5.30.x`.
- The same backend line for the second stack, then `- Installed tailscale/tailscale v0.30.x`.
- No `Error`.

- [ ] **Step 11: Empty plan and apply in both stacks (creates the state objects, exercises the lock)**

```bash
for s in cloudflare tailscale; do (cd external/$s && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -out=tfplan' | grep -E 'No changes|Error'); done
```

Expected, twice: `No changes. Your infrastructure matches the configuration.` Only then apply:

```bash
for s in cloudflare tailscale; do (cd external/$s && sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan' | grep -E 'Apply complete|Error'); done
```

Expected, twice: `Apply complete! Resources: 0 added, 0 changed, 0 destroyed.`

If either command fails with a state-lock error that mentions a precondition, `If-None-Match`, or `NotImplemented`, R2 rejected the lock's conditional write. In that case:
1. Set `use_lockfile = false` in both `versions.tf`.
2. Run `terraform init -reconfigure` in both stacks.
3. Re-run this step.
4. Record it in the log.

- [ ] **Step 12: Check the bucket contents and versioning**

```bash
cd external
sops exec-env secrets.yaml 'printf "user = \"%s:%s\"\naws-sigv4 = \"aws:amz:auto:s3\"\n" "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" | curl -s -K - "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com/homelab-tfstate?list-type=2"' | grep -oE '<Key>[^<]+</Key>'
sops exec-env secrets.yaml 'printf "user = \"%s:%s\"\naws-sigv4 = \"aws:amz:auto:s3\"\n" "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" | curl -s -K - "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com/homelab-tfstate?versioning="'
```

Expected:
- The listing shows exactly `<Key>cloudflare/terraform.tfstate</Key>` and `<Key>tailscale/terraform.tfstate</Key>`. A leftover `.tflock` key would mean the lock was not released.
- The versioning query returns either a `VersioningConfiguration` with no `<Status>`, or a `NotImplemented` error. Both mean R2 keeps no old versions of the state, so re-import is the recovery path.
- Record the exact response in the log.

- [ ] **Step 13: Project log and roadmap**

Append to the spec a `### <date from date +%F> — Phase 0: state bucket, secrets, stacks` entry recording:
1. How the bucket was created (which tool or the dashboard).
2. The R2 token's name and scope (never its values), and whether the Cloudflare and Tailscale credentials were rotated.
3. The seven secrets-file keys and where each value came from.
4. The installed provider versions.
5. The init and empty-apply result.
6. The bucket listing.
7. The locking result (on, or turned off and why).
8. The versioning response.
9. Anything that went wrong and its fix.

In `docs/roadmap.md` line 11, replace the status and next-step cells with:

```
| Tailscale and Cloudflare infrastructure as code (IaC) | In progress: phase 0 (state bucket, secrets, both stacks) done <date>. | Phase 1: import the `thanaspapa.com` zone settings and DNS records. |
```

- [ ] **Step 14: Commit**

```bash
git add external/.gitignore external/.sops.yaml external/secrets.yaml external/cloudflare/versions.tf external/cloudflare/.terraform.lock.hcl external/tailscale/versions.tf external/tailscale/.terraform.lock.hcl docs/superpowers/specs/2026-12-11-external-terraform-design.md
git status --short external/ | grep -v '^A ' ; echo "unstaged-check exit=$?"
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external: bootstrap Terraform state, secrets, and both stacks" -m "State for both stacks lives in the private R2 bucket homelab-tfstate (S3 backend, one key per stack), reached with an R2 token scoped to that bucket. In-cluster MinIO would die with the cluster, which has no backups, and local state can't go in a public repo.

Credentials live in external/secrets.yaml (sops, age recipient ws only) and reach the providers and the backend as environment variables through sops exec-env, so none appear in code or state. The Vault KMS access key ID and the chess Access emails come in the same way as sensitive TF_VARs, because this repo is public.

Providers are pinned to cloudflare 5.30.x and tailscale 0.30.x, the versions the import HCL was prototyped against."
```

Expected:
- `unstaged-check exit=1`: everything under `external/` is staged, and `tfplan` and `.terraform/` are ignored.
- `scan exit=1`.
- The commit succeeds.

---

### Task 2: Phase 1 — zone settings and DNS records

**Files:**
- Create: `external/cloudflare/locals.tf`, `external/cloudflare/zone-settings.tf`, `external/cloudflare/dns.tf`, `external/cloudflare/imports.tf`
- Modify: `CLAUDE.md` Networking section (the "Neither this repo nor the in-cluster Traefik" and "HSTS is also enabled" bullets), spec Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Consumes: the initialised `external/cloudflare` stack from Task 1.
- Produces:
  - Locals: `local.account_id`, `local.zone_id`, `local.zone_name` (`"thanaspapa.com"`), `local.tunnel_id`, `local.traefik` (origin URL), `local.tunnel_hostnames` (list of the 5 subdomain labels, in live ingress order), `local.zone_settings` (map).
  - Resources: `cloudflare_zone_setting.this["<setting>"]`, `cloudflare_zone_setting.security_header`, `cloudflare_dns_record.tunnel["<label>"]`, `cloudflare_dns_record.google_site_verification`.

- [ ] **Step 1: Confirm a clean starting point**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
```

Expected: `No changes. Your infrastructure matches the configuration.`

- [ ] **Step 2: Write `external/cloudflare/locals.tf`**

```hcl
locals {
  account_id = "78672f558d5cdf011519e9dc5f777314"
  zone_id    = "beff018ce5b72d119e49437846d57c6a"
  zone_name  = "thanaspapa.com"
  tunnel_id  = "2f301070-f52f-48cb-8270-11ab160f3a9c"

  traefik = "http://traefik.kube-system.svc.cluster.local:80"

  tunnel_hostnames = ["git", "cntdwn", "pclub", "spyal", "chess"]
}
```

- [ ] **Step 3: Write `external/cloudflare/zone-settings.tf`**

```hcl
locals {
  zone_settings = {
    always_use_https         = "on"
    automatic_https_rewrites = "on"
    ssl                      = "full"
    min_tls_version          = "1.2"
    tls_1_3                  = "on"
  }
}

resource "cloudflare_zone_setting" "this" {
  for_each = local.zone_settings

  zone_id    = local.zone_id
  setting_id = each.key
  value      = each.value
}

resource "cloudflare_zone_setting" "security_header" {
  zone_id    = local.zone_id
  setting_id = "security_header"
  value = {
    strict_transport_security = {
      enabled            = true
      max_age            = 15552000
      include_subdomains = true
      preload            = true
      nosniff            = true
    }
  }
}
```

- [ ] **Step 4: Write `external/cloudflare/dns.tf`**

```hcl
resource "cloudflare_dns_record" "tunnel" {
  for_each = toset(local.tunnel_hostnames)

  zone_id = local.zone_id
  name    = "${each.key}.${local.zone_name}"
  type    = "CNAME"
  content = "${local.tunnel_id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}

resource "cloudflare_dns_record" "google_site_verification" {
  zone_id = local.zone_id
  name    = local.zone_name
  type    = "TXT"
  content = "\"google-site-verification=YPM0F1XmQ87MegmtATkBOp-PunSQ2R1stx-V9dCgeSE\""
  ttl     = 3600
}
```

- [ ] **Step 5: Write `external/cloudflare/imports.tf`**

```hcl
locals {
  tunnel_record_ids = {
    git    = "0cdac644ac7429e2593fe367ab11e46d"
    cntdwn = "9a2d1060e1b1ee54ab95da7c47f28008"
    pclub  = "0dcfaf91430d080c0ba12fd0252682ef"
    spyal  = "0877a0420c886b6f82f093e75cbc64e2"
    chess  = "34b705763dafbc1a64e5cad5308a5458"
  }
}

import {
  for_each = local.zone_settings
  to       = cloudflare_zone_setting.this[each.key]
  id       = "${local.zone_id}/${each.key}"
}

import {
  to = cloudflare_zone_setting.security_header
  id = "${local.zone_id}/security_header"
}

import {
  for_each = local.tunnel_record_ids
  to       = cloudflare_dns_record.tunnel[each.key]
  id       = "${local.zone_id}/${each.value}"
}

import {
  to = cloudflare_dns_record.google_site_verification
  id = "${local.zone_id}/694ddab61a9893865bcf638bd960e964"
}
```

- [ ] **Step 6: Format and validate**

```bash
cd external/cloudflare && terraform fmt -check -diff && sops exec-env ../secrets.yaml 'terraform validate -no-color'
```

Expected: no `fmt` output, then `Success! The configuration is valid.`

- [ ] **Step 7: Plan the import (gate, part 1)**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -out=tfplan' | grep -E '^Plan:|Error'
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -E '^\s+[~+-] |-/\+|must be replaced'; echo "diff-lines exit=$?"
```

Expected: `Plan: 12 to import, 0 to add, 0 to change, 0 to destroy.` and `diff-lines exit=1` (no `~`, `+`, `-` or replace lines). Anything else: stop (Global Constraints, import gate).

- [ ] **Step 8: Apply**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan' | grep -E 'Apply complete|Error'
```

Expected: `Apply complete! Resources: 12 imported, 0 added, 0 changed, 0 destroyed.`

- [ ] **Step 9: Re-plan (gate, part 2)**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
```

Expected: `No changes. Your infrastructure matches the configuration.`

- [ ] **Step 10: Verify live behaviour**

```bash
curl -sI --max-time 10 http://git.thanaspapa.com | grep -iE '^(HTTP|location)'
curl -sI --max-time 10 https://git.thanaspapa.com | grep -iE '^(HTTP|strict-transport-security)'
for h in git cntdwn pclub spyal chess; do printf '%s ' "$h"; curl -s -o /dev/null -w '%{http_code}\n' --max-time 15 "https://$h.thanaspapa.com/"; done
```

Expected:
- `HTTP/1.1 301 Moved Permanently` with `Location: https://git.thanaspapa.com/`.
- `HTTP/2 200` with `strict-transport-security: max-age=15552000; includeSubDomains; preload`.
- `git 200`, `cntdwn 200`, `pclub 200`, `spyal 200`, `chess 302`.

- [ ] **Step 11: Update CLAUDE.md (working tree)**

With the Edit tool, in `CLAUDE.md`, replace:

```
- Neither this repo nor the in-cluster Traefik enforces HTTP→HTTPS redirects — no Middleware
  CRD, no HelmChartConfig override of k3s's bundled Traefik. That guarantee instead comes from
  Cloudflare's zone-level **"Always Use HTTPS"** setting (SSL/TLS → Edge Certificates), which is
  turned on for both tunneled domains: `thanaspapa.com` (git/test subdomains, `apps/cloudflared/`)
  and `epokaprogramming.com` (`apps/cloudflared-friend/`). This is an out-of-band dashboard
  setting with no GitOps tracking — if it's ever found off, that's a live gap, not a git diff.
- HSTS is also enabled (same Cloudflare dashboard, same out-of-band caveat) on both domains:
  max-age 6 months, includeSubDomains on, preload on. Note the Cloudflare "Preload" toggle only
```

with:

```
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
```

- [ ] **Step 12: Stage only this CLAUDE.md edit**

```bash
git diff --quiet HEAD -- CLAUDE.md; echo "claude-dirty exit=$?"
git show :CLAUDE.md > "$SCRATCH/CLAUDE.index.md"
```

If `claude-dirty exit=0` came out before Step 11's edit, the user has committed their line, and `git add CLAUDE.md` is enough. Otherwise:
1. Apply the same Step 11 replacement to `$SCRATCH/CLAUDE.index.md` with the Edit tool.
2. Stage the result:

```bash
git update-index --cacheinfo "100644,$(git hash-object -w "$SCRATCH/CLAUDE.index.md"),CLAUDE.md"
git diff --cached CLAUDE.md | grep -c 'docs/roadmap.md'
```

Expected: `0` (the user's roadmap line is not staged), and `git diff --cached CLAUDE.md` shows only the Step 11 hunk.

- [ ] **Step 13: Project log and roadmap**

Append a `### <date> — Phase 1: zone settings and DNS` entry to the spec. Record:
1. The files added.
2. The plan line, the apply line, and the re-plan result.
3. The three verification results.
4. Anything that differed from the prototype.

In `docs/roadmap.md` line 11, set the status cell to `In progress: phases 0–1 done <date>.` and the next-step cell to `Phase 2: import the gentoo tunnel ingress and the chess Access app and policy.`

- [ ] **Step 14: Commit**

```bash
git add external/cloudflare/locals.tf external/cloudflare/zone-settings.tf external/cloudflare/dns.tf external/cloudflare/imports.tf docs/superpowers/specs/2026-12-11-external-terraform-design.md
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external/cloudflare: import thanaspapa.com zone settings and DNS records" -m "Imports the five HTTPS/TLS zone settings, the HSTS security header, the five tunnel CNAMEs and the apex google-site-verification TXT. The import plan was 12 to import and nothing else, and the plan after the apply showed no changes.

Always Use HTTPS and HSTS for thanaspapa.com stop being out-of-band dashboard settings: a dashboard edit now shows up as drift in terraform plan. epokaprogramming.com is still dashboard-only (friend's account).

The tunnel CNAMEs come from local.tunnel_hostnames, which the tunnel ingress will reuse in phase 2, so a public hostname is one list entry. The kms record is left to wrangler (Worker custom domain, read-only)."
```

Expected: `scan exit=1`; commit succeeds.

---

### Task 3: Phase 2 — tunnel ingress and the chess Access app and policy

**Files:**
- Create: `external/cloudflare/variables.tf`, `external/cloudflare/tunnel.tf`, `external/cloudflare/access.tf`
- Modify: `external/cloudflare/imports.tf` (append), `CLAUDE.md` Networking (the "Public-facing services go through Cloudflare Tunnel" bullet), spec Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Consumes: `local.account_id`, `local.zone_name`, `local.tunnel_id`, `local.traefik`, `local.tunnel_hostnames` (Task 2), and `TF_VAR_chess_allowed_emails` (Task 1).
- Produces:
  - `var.chess_allowed_emails` (`list(string)`, sensitive).
  - `cloudflare_zero_trust_tunnel_cloudflared_config.gentoo`, `cloudflare_zero_trust_access_policy.chess_owner`, `cloudflare_zero_trust_access_application.chess`.

- [ ] **Step 1: Confirm a clean starting point**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
```

Expected: `No changes. Your infrastructure matches the configuration.`

- [ ] **Step 2: Write `external/cloudflare/variables.tf`**

```hcl
variable "chess_allowed_emails" {
  type      = list(string)
  sensitive = true
}
```

- [ ] **Step 3: Write `external/cloudflare/tunnel.tf`**

```hcl
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "gentoo" {
  account_id = local.account_id
  tunnel_id  = local.tunnel_id
  source     = "cloudflare"

  config = {
    ingress = concat(
      [for h in local.tunnel_hostnames : {
        hostname = "${h}.${local.zone_name}"
        service  = local.traefik
      }],
      [{ service = "http_status:404" }],
    )
  }
}
```

- [ ] **Step 4: Write `external/cloudflare/access.tf`**

```hcl
resource "cloudflare_zero_trust_access_policy" "chess_owner" {
  account_id = local.account_id
  name       = "Chess owner"
  decision   = "allow"
  include    = [for e in var.chess_allowed_emails : { email = { email = e } }]

  connection_rules = {
    rdp = {}
  }
}

resource "cloudflare_zero_trust_access_application" "chess" {
  account_id       = local.account_id
  name             = "chess"
  type             = "self_hosted"
  domain           = "chess.${local.zone_name}"
  session_duration = "730h"

  destinations = [{
    type = "public"
    uri  = "chess.${local.zone_name}"
  }]

  policies = [{
    id         = cloudflare_zero_trust_access_policy.chess_owner.id
    precedence = 1
  }]
}
```

- [ ] **Step 5: Append to `external/cloudflare/imports.tf`**

```hcl

import {
  to = cloudflare_zero_trust_tunnel_cloudflared_config.gentoo
  id = "${local.account_id}/${local.tunnel_id}"
}

import {
  to = cloudflare_zero_trust_access_policy.chess_owner
  id = "${local.account_id}/756167ee-b5c1-4bb6-a44f-62595d001d12"
}

import {
  to = cloudflare_zero_trust_access_application.chess
  id = "accounts/${local.account_id}/bb1316da-b2f6-4c21-8389-b7e06dff8212"
}
```

- [ ] **Step 6: Format and validate**

```bash
cd external/cloudflare && terraform fmt -check -diff && sops exec-env ../secrets.yaml 'terraform validate -no-color'
```

Expected: no `fmt` output, then `Success! The configuration is valid.`

- [ ] **Step 7: Plan the import (gate, part 1)**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -out=tfplan' | grep -E '^Plan:|Error'
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -E '^\s+[~+-] |-/\+|must be replaced'
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -c 'The value is unchanged'
sops exec-env ../secrets.yaml 'terraform show -json tfplan' | jq -r '.resource_changes[] | select(.address == "cloudflare_zero_trust_access_policy.chess_owner") | .change.before.updated_at'
```

Expected:
- `Plan: 3 to import, 0 to add, 1 to change, 0 to destroy.`
- Exactly these three diff lines (column spacing may differ):
  ```
    ~ update in-place
    ~ resource "cloudflare_zero_trust_access_policy" "chess_owner" {
        ~ include          = (sensitive value)
  ```
- `1` (the sensitivity-only note).
- `2026-11-29T19:33:36Z` (or whatever it prints; note it for Step 9).

Any other `~` line, or a `- connection_rules` line, means stop.

- [ ] **Step 8: Apply**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan' | grep -E 'Apply complete|Error'
```

Expected: `Apply complete! Resources: 3 imported, 0 added, 1 changed, 0 destroyed.`

- [ ] **Step 9: Prove the sensitivity-only update did not write to Cloudflare, then re-plan (gate, part 2)**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform state show -no-color cloudflare_zero_trust_access_policy.chess_owner' | grep -E '^\s+updated_at\s'
sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
```

Expected:
- `updated_at = "2026-11-29T19:33:36Z"`, the same value as in Step 7.
- `No changes. Your infrastructure matches the configuration.`

If `updated_at` is today, Terraform did call the API. That is harmless (same content), but record it in the log, and correct the spec's gate note and its "Import applies only write state" bullet.

- [ ] **Step 10: Verify live behaviour**

```bash
for h in git cntdwn pclub spyal chess; do printf '%s ' "$h"; curl -s -o /dev/null -w '%{http_code}\n' --max-time 15 "https://$h.thanaspapa.com/"; done
curl -sI --max-time 10 https://chess.thanaspapa.com/ | grep -i '^location' | cut -d/ -f1-3
ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 'kubectl -n cloudflare logs deploy/cloudflared --since=15m | grep -c "Updated to new configuration"'
```

Expected:
- `git 200`, `cntdwn 200`, `pclub 200`, `spyal 200`, `chess 302`.
- `location: https://thanaspapa.cloudflareaccess.com`.
- `0`: the tunnel did not receive a new config version.

- [ ] **Step 11: Update CLAUDE.md (working tree)**

With the Edit tool, in `CLAUDE.md`, replace:

```
  `apps/cloudflared-friend/` tunneling a separate domain for a friend). Both tunnels are
  remotely managed (`TUNNEL_TOKEN`, no local ingress config), so hostname routing rules live in
  each Cloudflare Zero Trust dashboard, not in this repo.
```

with:

```
  `apps/cloudflared-friend/` tunneling a separate domain for a friend). Both tunnels are
  remotely managed (`TUNNEL_TOKEN`, no local ingress config). The `gentoo` tunnel's hostname
  routes and their proxied CNAMEs on `thanaspapa.com` are managed by Terraform:
  `external/cloudflare/tunnel.tf` and `dns.tf` both iterate over `local.tunnel_hostnames` in
  `locals.tf`, so publishing a new app = add its label there, `terraform plan`, `terraform apply`
  (plus its Ingress in the cluster). The chess Access app and policy are in `access.tf`. The
  friend's tunnel is still routed in that account's Zero Trust dashboard.
```

- [ ] **Step 12: Stage only this CLAUDE.md edit**

```bash
git diff --quiet HEAD -- CLAUDE.md; echo "claude-dirty exit=$?"
git show :CLAUDE.md > "$SCRATCH/CLAUDE.index.md"
```

`git show :CLAUDE.md` is the staged copy, which already holds Task 2's edit but not the user's line.

If the user's roadmap line is no longer in `git diff HEAD -- CLAUDE.md`, `git add CLAUDE.md` is enough. Otherwise:
1. Apply the same Step 11 replacement to `$SCRATCH/CLAUDE.index.md` with the Edit tool.
2. Stage the result:

```bash
git update-index --cacheinfo "100644,$(git hash-object -w "$SCRATCH/CLAUDE.index.md"),CLAUDE.md"
git diff --cached CLAUDE.md | grep -c 'docs/roadmap.md'
```

Expected: `0`, and `git diff --cached CLAUDE.md` shows only the Step 11 hunk.

- [ ] **Step 13: Project log and roadmap**

Append a `### <date> — Phase 2: tunnel ingress and Access` entry to the spec. Record:
1. The plan line and the three diff lines.
2. The `updated_at` values before and after (the proof that no API call was made, or not).
3. The apply line and the re-plan result.
4. The verification results.
5. Any differences.

In `docs/roadmap.md` line 11, set the status to `In progress: phases 0–2 done <date>.` and the next step to `Phase 3: import the Tailscale policy file and DNS preferences.`

- [ ] **Step 14: Commit**

```bash
git add external/cloudflare/variables.tf external/cloudflare/tunnel.tf external/cloudflare/access.tf external/cloudflare/imports.tf docs/superpowers/specs/2026-12-11-external-terraform-design.md
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external/cloudflare: import gentoo tunnel ingress and chess Access" -m "The gentoo tunnel's hostname routes now come from the same local.tunnel_hostnames list as the CNAMEs, so a new public app on thanaspapa.com is one list entry instead of two dashboard edits. Only the ingress config is managed; the tunnel object carries the tunnel secret and stays out of Terraform state.

The chess Access policy's emails come from the sensitive variable chess_allowed_emails because this repo is public. The live policy carries an empty connection_rules.rdp block, which is declared so the plan doesn't remove it.

The import plan's one in-place update was sensitivity-only (include, 'The value is unchanged'); updated_at did not move, so Terraform only rewrote the sensitivity marks in state. The plan after the apply showed no changes."
```

Expected: `scan exit=1`; commit succeeds.

---

### Task 4: Phase 3 — Tailscale policy file and DNS preferences

**Files:**
- Create: `external/tailscale/policy.hujson`, `external/tailscale/acl.tf`, `external/tailscale/dns.tf`, `external/tailscale/imports.tf`
- Modify: spec Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Consumes: the initialised `external/tailscale` stack and `TAILSCALE_OAUTH_CLIENT_ID` / `TAILSCALE_OAUTH_CLIENT_SECRET` (Task 1).
- Produces: `tailscale_acl.this`, `tailscale_dns_preferences.this`.

- [ ] **Step 1: Confirm a clean starting point and record the live policy as JSON**

```bash
cd external/tailscale && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
sops exec-env ../secrets.yaml 'tok=$(printf "user = \"%s:%s\"\n" "$TAILSCALE_OAUTH_CLIENT_ID" "$TAILSCALE_OAUTH_CLIENT_SECRET" | curl -sf -K - -d grant_type=client_credentials https://api.tailscale.com/api/v2/oauth/token | jq -r .access_token); printf "header = \"Authorization: Bearer %s\"\nheader = \"Accept: application/json\"\n" "$tok" | curl -sf -K - https://api.tailscale.com/api/v2/tailnet/-/acl' | jq -S . > "$SCRATCH/ts-live-before.json"
jq -c .tagOwners "$SCRATCH/ts-live-before.json"
```

Expected: `No changes. Your infrastructure matches the configuration.`, then `{"tag:k8s":["tag:k8s-operator"],"tag:k8s-operator":[]}`.

- [ ] **Step 2: Write `external/tailscale/policy.hujson`** (tabs for indentation, as Tailscale's editor uses)

```
{
	"tagOwners": {
		"tag:k8s-operator": [],
		"tag:k8s":          ["tag:k8s-operator"],
	},

	"grants": [
		{"src": ["*"], "dst": ["*"], "ip": ["*"]},
	],

	"ssh": [
		{
			"action": "check",
			"src":    ["autogroup:member"],
			"dst":    ["autogroup:self"],
			"users":  ["autogroup:nonroot", "root"],
		},
	],
}
```

- [ ] **Step 3: Write `external/tailscale/acl.tf`**

```hcl
resource "tailscale_acl" "this" {
  acl = file("${path.module}/policy.hujson")
}
```

- [ ] **Step 4: Write `external/tailscale/dns.tf`**

```hcl
resource "tailscale_dns_preferences" "this" {
  magic_dns = true
}
```

- [ ] **Step 5: Write `external/tailscale/imports.tf`**

```hcl
import {
  to = tailscale_acl.this
  id = "acl"
}

import {
  to = tailscale_dns_preferences.this
  id = "dns_preferences"
}
```

- [ ] **Step 6: The file parses to exactly the live policy**

```bash
python3 -I -c '
import json, re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"^\s*//.*$", "", s, flags=re.M)
s = re.sub(r",(\s*[}\]])", r"\1", s)
print(json.dumps(json.loads(s), sort_keys=True, indent=2))' external/tailscale/policy.hujson > "$SCRATCH/ts-file.json"
diff "$SCRATCH/ts-live-before.json" "$SCRATCH/ts-file.json" && echo IDENTICAL
```

Expected: `IDENTICAL`.

- [ ] **Step 7: Format and validate**

```bash
cd external/tailscale && terraform fmt -check -diff && sops exec-env ../secrets.yaml 'terraform validate -no-color'
```

Expected: no `fmt` output, then `Success! The configuration is valid.`

- [ ] **Step 8: Plan the import (gate, part 1) and back up the live policy text**

```bash
cd external/tailscale && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -out=tfplan' | grep -E '^Plan:|Error'
sops exec-env ../secrets.yaml 'terraform show -json tfplan' | jq -r '.resource_changes[] | select(.address == "tailscale_acl.this") | .change.before.acl' > "$SCRATCH/tailscale-policy-before.hujson"
diff <(grep -vE '^\s*(//.*)?$' "$SCRATCH/tailscale-policy-before.hujson") <(grep -vE '^\s*(//.*)?$' policy.hujson) && echo ONLY-COMMENTS-AND-BLANKS
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -E '^\s+\+|-/\+|must be replaced|will be (created|destroyed)'; echo "add-lines exit=$?"
```

Expected:
- `Plan: 2 to import, 0 to add, 1 to change, 0 to destroy.`
- `ONLY-COMMENTS-AND-BLANKS`: every non-comment, non-blank line is unchanged.
- `add-lines exit=1`: the policy diff only removes lines.

`$SCRATCH/tailscale-policy-before.hujson` is the rollback copy. If the apply ever has to be undone, paste it into the admin console's policy editor, then make `policy.hujson` match it.

- [ ] **Step 9: Apply**

```bash
cd external/tailscale && sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan' | grep -E 'Apply complete|Error'
```

Expected: `Apply complete! Resources: 2 imported, 0 added, 1 changed, 0 destroyed.`

- [ ] **Step 10: Re-plan (gate, part 2) and re-read the live policy**

```bash
cd external/tailscale && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
sops exec-env ../secrets.yaml 'tok=$(printf "user = \"%s:%s\"\n" "$TAILSCALE_OAUTH_CLIENT_ID" "$TAILSCALE_OAUTH_CLIENT_SECRET" | curl -sf -K - -d grant_type=client_credentials https://api.tailscale.com/api/v2/oauth/token | jq -r .access_token); printf "header = \"Authorization: Bearer %s\"\nheader = \"Accept: application/json\"\n" "$tok" | curl -sf -K - https://api.tailscale.com/api/v2/tailnet/-/acl' | jq -S . > "$SCRATCH/ts-live-after.json"
diff "$SCRATCH/ts-live-before.json" "$SCRATCH/ts-live-after.json" && echo IDENTICAL
```

Expected: `No changes. Your infrastructure matches the configuration.` and `IDENTICAL`.

- [ ] **Step 11: Verify the tailnet and the operator**

```bash
cd external/tailscale && sops exec-env ../secrets.yaml 'tok=$(printf "user = \"%s:%s\"\n" "$TAILSCALE_OAUTH_CLIENT_ID" "$TAILSCALE_OAUTH_CLIENT_SECRET" | curl -sf -K - -d grant_type=client_credentials https://api.tailscale.com/api/v2/oauth/token | jq -r .access_token); printf "header = \"Authorization: Bearer %s\"\n" "$tok" | curl -sf -K - https://api.tailscale.com/api/v2/tailnet/-/devices' \
  | jq -r '.devices[] | select(.tags != null) | [.hostname, (.tags | join(",")), (.connectedToControl | tostring)] | @tsv' | sort
ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 'kubectl -n tailscale logs deploy/operator --since=10m | grep -ciE "error|unauthori|forbidden"; curl -s -o /dev/null -w "%{http_code}\n" --max-time 10 https://argocd-argocd-tailscale.tail27527e.ts.net/'
```

Expected:
- These 10 rows, all `true`:
  ```
  argocd-argocd-tailscale	tag:k8s	true
  authentik-authentik-tailscale	tag:k8s	true
  gitea-gitea-tailscale	tag:k8s	true
  longhorn-system-longhorn-tailscale	tag:k8s	true
  minio-minio-tailscale	tag:k8s	true
  monitoring-alertmanager-tailscale	tag:k8s	true
  monitoring-grafana-tailscale	tag:k8s	true
  pgadmin-pgadmin-tailscale	tag:k8s	true
  tailscale-operator	tag:k8s-operator	true
  vault-vault-tailscale	tag:k8s	true
  ```
- Then `0` (no operator errors) and `200` (Argo CD over Tailscale).

- [ ] **Step 12: Project log and roadmap**

Append a `### <date> — Phase 3: Tailscale` entry to the spec. Record:
1. The plan line.
2. The comment-only check and the before/after JSON identity.
3. The apply line and the re-plan result.
4. The device, operator and Argo CD checks.
5. Where the rollback copy was kept.

In `docs/roadmap.md` line 11, set the status to `In progress: phases 0–3 done <date>.` and the next step to `Phase 4: import the two vault-kms rulesets.`

- [ ] **Step 13: Commit**

```bash
git add external/tailscale/policy.hujson external/tailscale/acl.tf external/tailscale/dns.tf external/tailscale/imports.tf docs/superpowers/specs/2026-12-11-external-terraform-design.md
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external/tailscale: import the tailnet policy and DNS preferences" -m "policy.hujson is the live policy without Tailscale's template comments. The tagOwners the Kubernetes operator depends on (tag:k8s-operator owns tag:k8s), the allow-all grant and the SSH check rule are unchanged; the live policy read back as JSON is identical before and after the apply.

The import plan had one in-place change, the comment removal, and nothing else. The plan after the apply showed no changes. All 10 operator-managed devices stayed connected, the operator logged no errors, and Argo CD still loads over Tailscale.

Devices and OAuth clients stay out of Terraform: the operator owns its devices, and OAuth clients would put secrets in state."
```

Expected: `scan exit=1`; commit succeeds.

---

### Task 5: Phase 4 — the two vault-kms rulesets

**Files:**
- Create: `external/cloudflare/rulesets.tf`
- Modify: `external/cloudflare/variables.tf` (append), `external/cloudflare/imports.tf` (append), `CLAUDE.md` (Vault auto-unseal paragraph), spec Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Consumes: `local.zone_id`, `local.zone_name` (Task 2), and `TF_VAR_vault_kms_access_key_id` (Task 1).
- Produces: `var.vault_kms_access_key_id` (string, sensitive), `cloudflare_ruleset.firewall_custom`, `cloudflare_ruleset.ratelimit`.

- [ ] **Step 1: Confirm a clean starting point and record the Vault baseline**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
curl -s -o /dev/null -w '%{http_code}\n' -X POST --max-time 10 https://kms.thanaspapa.com/
for p in vault-0 vault-1; do ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "kubectl -n vault exec $p -- env VAULT_SKIP_VERIFY=true vault status -format=json" | jq -c --arg p "$p" '{pod: $p, type, recovery_seal, sealed}'; done
for p in vault-0 vault-1; do echo "$p: $(ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "kubectl -n vault logs $p --since=20m" | grep -iE 'kms|seal' | grep -ciE 'error|fail|unhealthy')"; done
```

Expected:
- `No changes. Your infrastructure matches the configuration.`
- `403`.
- `{"pod":"vault-0","type":"awskms","recovery_seal":true,"sealed":false}`, and the same for `vault-1`.
- `vault-0: 0` and `vault-1: 0`.

If the Vault baseline is not clean, stop. Phase 4 must not start on an unhealthy seal.

- [ ] **Step 2: Append to `external/cloudflare/variables.tf`**

```hcl

variable "vault_kms_access_key_id" {
  type      = string
  sensitive = true
}
```

- [ ] **Step 3: Write `external/cloudflare/rulesets.tf`**

```hcl
resource "cloudflare_ruleset" "firewall_custom" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_request_firewall_custom"

  rules = [{
    ref         = "vault_kms_allow_only_signed_kms"
    description = "vault-kms: block anything that is not a SigV4 KMS call with Vault's access key ID"
    action      = "block"
    enabled     = true
    expression  = "(http.host eq \"kms.${local.zone_name}\") and not (http.request.method eq \"POST\" and http.request.uri eq \"/\" and any(http.request.headers[\"x-amz-target\"][*] in {\"TrentService.DescribeKey\" \"TrentService.Encrypt\" \"TrentService.Decrypt\"}) and any(starts_with(http.request.headers[\"authorization\"][*], \"AWS4-HMAC-SHA256 Credential=${var.vault_kms_access_key_id}/\")))"
  }]
}

resource "cloudflare_ruleset" "ratelimit" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_ratelimit"

  rules = [{
    ref         = "vault_kms_rate_limit"
    description = "vault-kms: rate limit per IP"
    action      = "block"
    enabled     = true
    expression  = "(http.host eq \"kms.${local.zone_name}\")"
    ratelimit = {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = 10
      requests_per_period = 20
      mitigation_timeout  = 10
      requests_to_origin  = false
    }
  }]
}
```

- [ ] **Step 4: Append to `external/cloudflare/imports.tf`**

```hcl

import {
  to = cloudflare_ruleset.firewall_custom
  id = "zones/${local.zone_id}/52a71d772ab64ece9a561ed42f860a89"
}

import {
  to = cloudflare_ruleset.ratelimit
  id = "zones/${local.zone_id}/7ba5644490d6442ea364f29052f04874"
}
```

- [ ] **Step 5: Format and validate**

```bash
cd external/cloudflare && terraform fmt -check -diff && sops exec-env ../secrets.yaml 'terraform validate -no-color'
```

Expected: no `fmt` output, then `Success! The configuration is valid.`

- [ ] **Step 6: Plan the import (gate, part 1)**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color -out=tfplan' | grep -E '^Plan:|Error'
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -E '^\s+[~+-] |-/\+|must be replaced'
sops exec-env ../secrets.yaml 'terraform show -no-color tfplan' | grep -c 'The value is unchanged'
sops exec-env ../secrets.yaml 'terraform show -json tfplan' | jq -c '.resource_changes[] | select(.address == "cloudflare_ruleset.firewall_custom") | .change.before | {version, last_updated}'
```

Expected:
- `Plan: 2 to import, 0 to add, 1 to change, 0 to destroy.`
- Exactly these five diff lines (column spacing may differ):
  ```
    ~ update in-place
    ~ resource "cloudflare_ruleset" "firewall_custom" {
        ~ rules        = [
            ~ {
                ~ expression        = (sensitive value)
  ```
- `1`.
- A `{"version":"…","last_updated":"…"}` object. Note it for Step 8.

Anything else: stop. This rule gates Vault's unseal.

- [ ] **Step 7: Apply**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform apply -input=false -no-color tfplan' | grep -E 'Apply complete|Error'
date +%T
```

Expected: `Apply complete! Resources: 2 imported, 0 added, 1 changed, 0 destroyed.`, then the apply time. The Vault log check in Step 11 must run at least 15 minutes after this time.

- [ ] **Step 8: Prove no write to Cloudflare, re-plan (gate, part 2), and check the edge**

```bash
cd external/cloudflare && sops exec-env ../secrets.yaml 'terraform state show -no-color cloudflare_ruleset.firewall_custom' | grep -E '^\s+(version|last_updated)\s'
sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'
curl -s -o /dev/null -w '%{http_code}\n' -X POST --max-time 10 https://kms.thanaspapa.com/
for p in vault-0 vault-1; do ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "kubectl -n vault exec $p -- env VAULT_SKIP_VERIFY=true vault status -format=json" | jq -c --arg p "$p" '{pod: $p, type, recovery_seal, sealed}'; done
```

Expected:
- `version` and `last_updated` equal to the values from Step 6.
- `No changes. Your infrastructure matches the configuration.`
- `403`: unsigned calls are still blocked.
- Both pods print `"type":"awskms","recovery_seal":true,"sealed":false`.

If `version` changed, Terraform rewrote the rule. Then:
1. Check right away that Vault's calls still pass: Step 11 must come out clean.
2. If Vault logs KMS errors, compare the live rule (dashboard → Security → WAF → Custom rules) with `VAULT_KMS_ACCESS_KEY_ID` in `.env`, and fix it in the dashboard first, because Vault must keep unsealing.
3. Then reconcile the HCL.

- [ ] **Step 9: Update CLAUDE.md (working tree)**

With the Edit tool, in `CLAUDE.md`, replace:

```
  domain; `workers.dev` is disabled so the zone's WAF can't be bypassed). Two zone rules on
  `thanaspapa.com` guard it: the WAF custom rule "vault-kms: block anything that is not a SigV4
```

with:

```
  domain; `workers.dev` is disabled so the zone's WAF can't be bypassed). Two zone rules on
  `thanaspapa.com` guard it, both managed by Terraform in `external/cloudflare/rulesets.tf`:
  the WAF custom rule "vault-kms: block anything that is not a SigV4
```

and replace:

```
  and a rate limit of 20 requests / 10 s per IP. **Rotating the access key ID means editing that
  WAF rule first**, or Vault's requests are blocked at the edge.
```

with:

```
  and a rate limit of 20 requests / 10 s per IP. **Rotating the access key ID means updating
  `TF_VAR_vault_kms_access_key_id` in `external/secrets.yaml` and applying `external/cloudflare`
  first**, or Vault's requests are blocked at the edge.
```

- [ ] **Step 10: Stage only these CLAUDE.md edits**

```bash
git show :CLAUDE.md > "$SCRATCH/CLAUDE.index.md"
```

If the user's roadmap line is no longer in `git diff HEAD -- CLAUDE.md`, `git add CLAUDE.md` is enough. Otherwise:
1. Apply both Step 9 replacements to `$SCRATCH/CLAUDE.index.md` with the Edit tool.
2. Stage the result:

```bash
git update-index --cacheinfo "100644,$(git hash-object -w "$SCRATCH/CLAUDE.index.md"),CLAUDE.md"
git diff --cached CLAUDE.md | grep -c 'docs/roadmap.md'
```

Expected: `0`, and `git diff --cached CLAUDE.md` shows only the two Step 9 hunks.

- [ ] **Step 11: Vault seal health, at least 15 minutes after the apply**

The Worker's Encrypt/Decrypt health-check pair runs every 10 minutes. A 15-minute window contains at least one pair under the imported rule.

```bash
for p in vault-0 vault-1; do echo "$p: $(ssh -F /dev/null -i ~/.ssh/id_ed25519 -o BatchMode=yes slowking@192.168.1.31 "kubectl -n vault logs $p --since=20m" | grep -iE 'kms|seal' | grep -ciE 'error|fail|unhealthy')"; done
```

Expected: `vault-0: 0` and `vault-1: 0`.

- [ ] **Step 12: Project log and roadmap**

Append a `### <date> — Phase 4: vault-kms rulesets` entry to the spec. Record:
1. The Vault baseline.
2. The plan line and the five diff lines.
3. `version`/`last_updated` before and after.
4. The apply line and the re-plan result.
5. The 403 check, the seal status, and the 15-minute log check (with times).
6. Any differences.

In `docs/roadmap.md` line 11, set the status to `In progress: phases 0–4 done <date>.` and the next step to `Wrap-up: remove import blocks, CLAUDE.md section for external/.`

- [ ] **Step 13: Commit**

```bash
git add external/cloudflare/variables.tf external/cloudflare/rulesets.tf external/cloudflare/imports.tf docs/superpowers/specs/2026-12-11-external-terraform-design.md
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external/cloudflare: import the vault-kms WAF and rate-limit rulesets" -m "The two zone rulesets that gate Vault's auto-unseal are now in rulesets.tf. The WAF rule embeds Vault's KMS access key ID, which comes from the sensitive variable vault_kms_access_key_id because this repo is public. Rotating that key now means updating the secrets file and applying this stack before switching Vault.

This phase ran last because a bad apply here stops Vault from unsealing at its next restart. The import plan's one in-place update was sensitivity-only (the rule expression, 'The value is unchanged'). The ruleset version did not move, so nothing was written to Cloudflare, and the plan after the apply showed no changes.

Verified: unsigned POSTs to kms.thanaspapa.com still get 403, both Vault pods report awskms and unsealed, and Vault logged no seal or KMS errors in the 15 minutes after the apply."
```

Expected: `scan exit=1`; commit succeeds.

---

### Task 6: Wrap-up — remove import blocks, document `external/`, close the project

**Files:**
- Delete: `external/cloudflare/imports.tf`, `external/tailscale/imports.tf`
- Modify: `CLAUDE.md` (Repository layout bullet, new `## External services` section), spec status line and Project log, `docs/roadmap.md` line 11 (uncommitted)

**Interfaces:**
- Consumes: everything from Tasks 1–5.
- Produces: the final committed state of the project.

- [ ] **Step 1: Delete the import blocks and confirm both stacks are clean**

The resources are in state, so the import blocks are history now (they stay in git history).

```bash
git rm -q external/cloudflare/imports.tf external/tailscale/imports.tf
for s in cloudflare tailscale; do (cd external/$s && sops exec-env ../secrets.yaml 'terraform plan -input=false -no-color' | grep -E 'No changes|Plan:|Error'); done
```

Expected: `No changes. Your infrastructure matches the configuration.` twice.

- [ ] **Step 2: Add the Repository layout bullet to CLAUDE.md (working tree)**

With the Edit tool, in `CLAUDE.md`, replace:

```
  actually applies when the source is manifests-only (not every `apps/<x>` dir has one — e.g.
  `apps/minio` and `apps/redis/manifests` are consumed directly, without kustomize).
```

with:

```
  actually applies when the source is manifests-only (not every `apps/<x>` dir has one — e.g.
  `apps/minio` and `apps/redis/manifests` are consumed directly, without kustomize).
- `external/` — Terraform for what lives outside the cluster: the `thanaspapa.com` Cloudflare
  zone, tunnel routes, Access and WAF rules (`external/cloudflare`), and the Tailscale policy and
  DNS preferences (`external/tailscale`). Outside Argo CD's watched path; see
  [External services](#external-services-external) below.
```

- [ ] **Step 3: Add the External services section to CLAUDE.md (working tree)**

With the Edit tool, in `CLAUDE.md`, replace:

```
## Git commit conventions
```

with:

````
## External services (`external/`)

Two Terraform root modules manage what lives outside the cluster. They are applied by hand from
the workstation; unlike `clusters/`, committing them deploys nothing.

- `external/cloudflare` — the `thanaspapa.com` zone settings, DNS records, the `gentoo` tunnel's
  ingress routes, the chess Access app and policy, and the two `vault-kms` rulesets. Not the
  tunnel object or its token (Vault), not the `kms` record or the Worker (wrangler, in
  `vault-kms-worker`), and nothing for `curepharm.org` (unrelated site in the same account).
- `external/tailscale` — the tailnet policy (`policy.hujson`) and DNS preferences. Not devices
  (the operator owns its own) and not OAuth clients (their secrets would land in state).

State is in the R2 bucket `homelab-tfstate`, one key per stack. Credentials and the two values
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

## Git commit conventions
````

- [ ] **Step 4: Stage only these CLAUDE.md edits**

```bash
git show :CLAUDE.md > "$SCRATCH/CLAUDE.index.md"
```

If the user's roadmap line is no longer in `git diff HEAD -- CLAUDE.md`, `git add CLAUDE.md` is enough. Otherwise:
1. Apply the Step 2 and Step 3 replacements to `$SCRATCH/CLAUDE.index.md` with the Edit tool.
2. Stage the result:

```bash
git update-index --cacheinfo "100644,$(git hash-object -w "$SCRATCH/CLAUDE.index.md"),CLAUDE.md"
git diff --cached CLAUDE.md | grep -c 'docs/roadmap.md'
```

Expected: `0`, and `git diff --cached CLAUDE.md` shows only the Step 2 and Step 3 hunks.

- [ ] **Step 5: Close the spec, the log, and the roadmap**

In the spec:
1. Change the status line to `Date: 2026-12-11 · Status: implemented <date> · Plan:` (keep the plan link on the next line).
2. Append a `### <date> — Wrap-up` entry. Record:
   - The removal of the import blocks and the two clean plans.
   - The CLAUDE.md section.
   - A short end-to-end summary: what is now managed, what stayed out and why, the gate exceptions met along the way, and the open follow-ups.

In `docs/roadmap.md` line 11, set the status to `Done <date>.` and the next step to `Follow-ups (spec): lock the Tailscale policy editor (aclsExternallyManagedOn), tighten the allow-all policy, put the operator-oauth Secret in Vault, scheduled drift plan.` Leave the section text below it unchanged.

- [ ] **Step 6: Commit**

```bash
git add docs/superpowers/specs/2026-12-11-external-terraform-design.md
git diff --cached | grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|Credential=[A-Z0-9]{8}|cfut_|tskey-'; echo "scan exit=$?"
git commit -m "external: drop import blocks and document the stacks in CLAUDE.md" -m "Every resource is in state, so the import blocks have done their job; they remain in the history of the phase commits. Both stacks plan clean without them.

CLAUDE.md gets an External services section: what each stack manages and what it deliberately leaves out, how to run it with sops exec-env, and the working rules (no dashboard edits to managed resources, plan before every change, apply only saved plans, never print JSON plans or decrypted secrets)."
```

Expected: `scan exit=1`; commit succeeds. `git status --short` still shows the user's own uncommitted `CLAUDE.md` line and untracked docs.

- [ ] **Step 7: Update the project memory and hand back**

1. Update `/home/slowking/.claude/projects/-home-slowking-Github-homelab/memory/external-terraform-project.md`: the status becomes done (with the date), and add the pointer that the spec's Project log is the start-to-finish record to teach from.
2. Update its line in `MEMORY.md`.
3. Tell the user: nothing was pushed; the commits are on local `main`; pushing publishes `external/secrets.yaml` (ciphertext) and the committed IDs to the public repo.
