# Cloudflare and Tailscale under Terraform (`external/`)

Date: 2026-12-11 · Status: implemented 2026-12-11 · Plan:
[`docs/superpowers/plans/2026-12-11-external-terraform.md`](../plans/2026-12-11-external-terraform.md)

This file is both the design and the running record of the project. Every phase appends an
entry to the [Project log](#project-log) with what was done, what the plan showed, what went
wrong, and how the result was verified, so the whole project can be retold from this file.

## Problem

The homelab's external network configuration exists only in two dashboards:

- **Cloudflare (`thanaspapa.com`)**: the `gentoo` tunnel's hostname routes, the proxied DNS
  records pointing at it, the chess Access app, the zone's HTTPS/HSTS settings, and the two
  `vault-kms` WAF rules that gate Vault's auto-unseal.
- **Tailscale (`tail27527e.ts.net`)**: the access policy (including the `tag:k8s*` owners the
  Kubernetes operator depends on) and DNS preferences.

None of it is versioned, reviewable, or reproducible. CLAUDE.md has to describe several of these
as "out-of-band dashboard setting with no GitOps tracking", and publishing a new public app
needs a manual dashboard step in addition to the in-repo manifests.

## Goal and scope

- **In scope:** Cloudflare resources for the `thanaspapa.com` zone and the tunnel/Access
  objects that serve it; the Tailscale policy file and DNS preferences.
- **Out of scope:**
  - `curepharm.org` and everything else in the account that serves it (Workers `curepharm`
    and `curepharm-fe`, R2 bucket `curepharm-images`, Access app "CurePharm Admin"). It is the
    user's mother's website and unrelated to the homelab.
  - `epokaprogramming.com`. It lives in a friend's Cloudflare account; only its tunnel
    connector (`apps/cloudflared-friend/`) runs here.
  - The `vault-kms` Worker and its `kms.thanaspapa.com` custom-domain record. Wrangler in
    `github.com/Slowbro213/vault-kms-worker` owns them; Cloudflare marks the record
    `read_only` with an `origin_worker_id`.
  - The tunnel object itself and its connector token (token lives in Vault at
    `secret/cloudflare/tunnel`, synced by VSO into `cloudflare/cloudflared-tunnel-token`).
  - Tailscale devices. The 10 `tag:k8s` / `tag:k8s-operator` devices are created and removed
    by the operator; user devices are enrolled by hand.
  - The Tailscale operator's `operator-oauth` Secret (see [Follow-ups](#follow-ups)).
- **Constraint:** no plan may change live behaviour while existing resources are being brought
  in. Every import phase must end with `terraform plan` reporting **No changes**.

## Inventory (2026-12-11)

Read with the Cloudflare API (both the MCP connection and the new API token) and the Tailscale
API (the new OAuth client). Read-only.

| Resource | Live state | Owner after this project |
| --- | --- | --- |
| Zone settings | `always_use_https` on, `automatic_https_rewrites` on, `ssl` full, `min_tls_version` 1.2, `tls_1_3` on, `security_header` HSTS (max-age 15552000, includeSubDomains, preload, nosniff) | `external/cloudflare`, phase 1 |
| DNS CNAMEs | `chess`, `cntdwn`, `git`, `pclub`, `spyal`, all proxied to the tunnel | `external/cloudflare`, phase 1 |
| DNS TXT | apex `google-site-verification` | `external/cloudflare`, phase 1 |
| DNS AAAA `kms` | Worker custom domain, `read_only` | wrangler (excluded) |
| Tunnel `gentoo` | `2f301070-f52f-48cb-8270-11ab160f3a9c`, remotely managed, healthy | object and token excluded |
| Tunnel ingress | the 5 hostnames above → `http://traefik.kube-system.svc.cluster.local:80`, catch-all `http_status:404` | `external/cloudflare`, phase 2 |
| Access app `chess` | self-hosted, session 730h, one-time PIN as the only IdP | `external/cloudflare`, phase 2 |
| Access policy `Chess owner` | reusable, allow, two email includes, used by 1 app | `external/cloudflare`, phase 2 |
| Ruleset `http_request_firewall_custom` | 1 rule: "vault-kms: block anything that is not a SigV4 KMS call with Vault's access key ID" | `external/cloudflare`, phase 4 |
| Ruleset `http_ratelimit` | 1 rule: "vault-kms: rate limit per IP" | `external/cloudflare`, phase 4 |
| Tailscale policy file | Tailscale's default template: one allow-all grant; `tagOwners` `tag:k8s-operator: []`, `tag:k8s: [tag:k8s-operator]`; SSH `check` from `autogroup:member` to `autogroup:self` | `external/tailscale`, phase 3 |
| Tailscale DNS | MagicDNS on; no nameservers, search paths, or split DNS | `external/tailscale`, phase 3 (preferences only) |
| Tailscale setting `aclsExternallyManagedOn` | `false` | not managed (see Follow-ups) |

Credentials tested the same day:

- **Cloudflare API token:** reads every resource type above. It can also see `curepharm.org`
  (accepted: Terraform only touches resources it declares). It has no R2 permission, which is
  fine because state uses its own token. Import applies only write state, so write permissions
  are first exercised by the first real change after phase 4.
- **Tailscale OAuth client:** scopes `devices:core:read`, `devices:posture_attributes`,
  `policy_file`, `dns`. Reading auth keys returns 403, as expected.

## Decision record

Each decision lists what was chosen, what was rejected, and why.

1. **Tool: Terraform** (1.12.0, already on the workstation). Rejected OpenTofu, whose
   native state encryption was the argument for it. Chosen because Terraform is the industry
   standard. Consequence: state is stored unencrypted, which drives decision 7.
2. **Scope: `thanaspapa.com` and the tailnet only.** See Goal and scope.
3. **Directory: `external/`.** Top-level directories here are named after what they describe
   (`clusters/`, `apps/`, and `nixos/` for the node OS). Rejected `terraform/` (names the tool;
   "like calling `apps/` `yaml/`"), `cloud/` (suggests cloud compute), `network/` (confusable
   with `apps/security-baseline/network-policies/`), `edge/`. Like `nixos/`, it is outside Argo
   CD's watched path (`clusters/gentoo/apps`), so committing it deploys nothing.
4. **Two root modules with separate state: `external/cloudflare/` and `external/tailscale/`.**
   Rejected a single module. Why: blast radius. A Tailscale policy change and the WAF rules
   guarding Vault's unseal never appear in the same plan, and either stack can be refreshed or
   repaired without touching the other.
5. **State: private R2 bucket `homelab-tfstate`, Terraform's S3 backend, one key per stack,
   accessed with an R2 token limited to that bucket.** Rejected:
   - in-cluster MinIO: it dies with the cluster, and the cluster has no backups since
     2026-12-04;
   - local state committed to git: the repo is public on GitHub, and state contains the
     sensitive variables from decision 8.

   If state is ever lost, nothing breaks: every managed resource can be imported again from the
   committed code.
6. **Credentials: `external/secrets.yaml`, sops + age, recipient `ws` only, with its own
   `external/.sops.yaml`.** Terraform runs under `sops exec-env`, which puts the values into
   the environment variables the providers and backend already read, so no credential appears
   in code or state. Rejected:
   - Vault: Vault's unseal depends on Cloudflare (the KMS Worker and its WAF rules). If a
     Cloudflare change broke the unseal, the credentials needed to fix it would be locked in the
     sealed Vault.
   - the `carlpett/sops` Terraform provider: it decrypts into Terraform data, which lands in
     state.
   - adding the nodes as recipients: they never run Terraform.

   Note: this adds another age-encrypted file to a public repo, which the PQC migration already
   ranks as its first priority (`pqc-migration-project.md` in local Claude memory).
7. **Never manage a resource whose state carries a secret.** This excludes the tunnel object
   (tunnel secret), OAuth clients, and auth keys. Consequence of decision 1.
8. **Values that must not be public go in as sensitive variables from the secrets file:** the
   Vault KMS access key ID embedded in the WAF rule expression, and the two chess Access
   emails. Account ID, zone ID, and tunnel ID are identifiers, not credentials, and are
   committed.
9. **Bringing resources in: `import` blocks plus `terraform plan -generate-config-out`,** then
   the generated HCL is trimmed into the final files. Rejected `cf-terraforming` (extra tool,
   Cloudflare only) and hand-written HCL (slower, more chance of a silent difference).
10. **Applies are manual from the workstation and always use a saved plan:**
    `terraform plan -out=tfplan`, review, `terraform apply tfplan`. Rejected CI applies for now.
11. **Cloudflare token scope stays account-wide.** Narrowing it to `thanaspapa.com` was offered
    and declined.

## Design

### Layout

```
external/
├── .gitignore            .terraform/, tfplan, generated.tf, local state files
├── .sops.yaml            creation rule: secrets.yaml → age [ws]
├── secrets.yaml          sops-encrypted, flat keys (below)
├── cloudflare/
│   ├── versions.tf       required_version, provider pin, S3 backend (key cloudflare/terraform.tfstate)
│   ├── locals.tf         account, zone and tunnel IDs; the origin URL; the public hostname list
│   ├── variables.tf      the two sensitive inputs
│   ├── zone-settings.tf
│   ├── dns.tf            one CNAME per public hostname, plus the apex TXT
│   ├── tunnel.tf         ingress config only, one rule per public hostname
│   ├── access.tf
│   ├── rulesets.tf
│   ├── imports.tf        import blocks, added per phase, deleted at wrap-up
│   └── .terraform.lock.hcl
└── tailscale/
    ├── versions.tf       provider pin, S3 backend (key tailscale/terraform.tfstate)
    ├── policy.hujson     the policy file, without the template's comments
    ├── acl.tf            tailscale_acl from file("policy.hujson")
    ├── dns.tf
    ├── imports.tf        import blocks, deleted at wrap-up
    └── .terraform.lock.hcl
```

`dns.tf` and `tunnel.tf` both iterate over `local.tunnel_hostnames`, so publishing a new app on
`thanaspapa.com` is one list entry, and a CNAME without an ingress rule (or the reverse) cannot
happen. The IDs are `locals`, not variables: they are fixed facts about the account, not inputs.

Resource types intended (confirmed against the pinned provider versions in phase 0):
`cloudflare_zone_setting`, `cloudflare_dns_record`,
`cloudflare_zero_trust_tunnel_cloudflared_config`, `cloudflare_zero_trust_access_application`,
`cloudflare_zero_trust_access_policy`, `cloudflare_ruleset`, `tailscale_acl`,
`tailscale_dns_preferences`.

No explanatory comments in these files; reasoning goes in commit messages and this document.

### Secrets file keys

| Key | Read by |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare provider |
| `TAILSCALE_OAUTH_CLIENT_ID`, `TAILSCALE_OAUTH_CLIENT_SECRET` | Tailscale provider |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | S3 backend (R2 token for `homelab-tfstate`) |
| `TF_VAR_vault_kms_access_key_id` | `rulesets.tf` |
| `TF_VAR_chess_allowed_emails` | `access.tf` (HCL list literal) |

Both stacks receive all keys. With one operator that is accepted.

Running a stack:

```
cd external/cloudflare
sops exec-env ../secrets.yaml 'terraform plan -out=tfplan'
sops exec-env ../secrets.yaml 'terraform apply tfplan'
```

Never `sops -d` the file to stdout (see the 2026-12-10 cachyos host-key exposure); edit it with
`sops ../secrets.yaml` or set single keys with `sops set`.

### State backend

S3 backend pointed at `https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com`, region `auto`, path-style
addressing, and the AWS-only checks (credentials, region, account ID, checksum) disabled.
`use_lockfile = true` if R2 accepts Terraform's conditional-write lock; verified in phase 0.
Locking is a nicety with a single operator. Whether R2 keeps old state versions is checked in
phase 0; if it does not, re-import is the recovery path.

## Phases

Every import phase uses the same gate: the import plan shows only imports
(`N to import, 0 to add, 0 to change, 0 to destroy`); after applying it, `terraform plan` shows
**No changes**. Any planned replace or destroy stops the phase.

Two exceptions, both found while prototyping (see the Project log):

- **Sensitivity-only updates (phases 2 and 4).** A resource whose attribute is built from a
  sensitive variable is imported unmarked, so the plan shows one `update in-place` whose only
  changed attribute reads `(sensitive value)` with Terraform's note "The value is unchanged":
  the Access policy's `include` (phase 2) and the firewall rule's `expression` (phase 4).
  Terraform applies these by rewriting the sensitivity marks in state, without calling the
  provider. Each phase checks this by comparing the resource's `updated_at` / `version` before
  and after the apply.
- **The Tailscale policy text (phase 3).** One in-place change, removing only comments and
  blank lines.

Anything else in the `~` lines stops the phase.

| Phase | Work | Verification | Doc updates |
| --- | --- | --- | --- |
| 0. Bootstrap | Create R2 bucket `homelab-tfstate` (via the Cloudflare connection). The user creates an R2 token (Object Read & Write, that bucket only) and types the key pair into the secrets file. Write `.sops.yaml`, `secrets.yaml`, backends, provider pins; `terraform init` both stacks; commit lock files. | Empty-config plan and apply succeed in both stacks, which creates both state objects in R2; lockfile and versioning behaviour checked. An empty config never configures the providers, so their credentials are first exercised by the phase 1 and 3 plans (they were proven read-only on 2026-12-11). | Log entry. |
| 1. Zone settings and DNS | Import 6 zone settings and 6 DNS records. | Gate. `curl -sI http://git.thanaspapa.com` redirects to HTTPS; HTTPS response carries the HSTS header; the 5 hostnames resolve and serve. | CLAUDE.md Networking: `thanaspapa.com` HTTPS/HSTS move from "out-of-band" to `external/cloudflare` (`epokaprogramming.com` stays out-of-band). |
| 2. Tunnel ingress and Access | Import the tunnel ingress config (tunnel referenced by ID) and the chess Access app and policy. | Gate, with the one sensitivity-only update to the policy's `include`. All 5 hostnames serve; `chess` still redirects to the Access login; the policy's `updated_at` is unchanged. | CLAUDE.md: hostname routing for the `gentoo` tunnel lives in `external/cloudflare`, not the dashboard; a new public app = one entry in `local.tunnel_hostnames`. |
| 3. Tailscale | Import the policy file and DNS preferences. `policy.hujson` is the live policy minus Tailscale's template comments. | Gate, except at most one in-place change to the policy text (comments removed); `tagOwners`, grants, and SSH rules identical. After apply: `tailscale status` still lists the 10 tagged devices; the operator logs no auth errors; a Tailscale Ingress (e.g. Argo CD) loads. | Log entry. |
| 4. vault-kms rules | Import both zone ruleset entrypoints; the expression references `var.vault_kms_access_key_id`. | Gate, with the one sensitivity-only update to the rule's `expression`; the ruleset's `version` is unchanged. Both Vault pods report `type: awskms`, `sealed: false`; the Worker's 10-minute Encrypt/Decrypt pair continues. | CLAUDE.md: rotating the KMS access key ID now means updating `TF_VAR_vault_kms_access_key_id` and applying `external/cloudflare` before switching Vault. |
| Wrap-up | — | — | CLAUDE.md section for `external/` (how to run, working rules); roadmap status; final log entry. |

## Working rules (go into CLAUDE.md at wrap-up)

- Never change a Terraform-managed resource in the Cloudflare or Tailscale dashboard; the next
  apply would silently revert it.
- Always plan to a file and apply that file. Read every plan for replace/destroy before applying.
- Run `terraform plan` before starting any change; an unexpected diff means someone edited a
  dashboard, and it gets resolved first.
- Committing `external/` deploys nothing. Only `terraform apply` changes Cloudflare or
  Tailscale.

## Risks

- **vault-kms rules.** A wrong apply blocks Vault's KMS calls, and Vault cannot unseal at its
  next restart. Mitigation: last phase, zero-diff gate, Vault seal check after any change.
- **Tailscale policy is one document.** An apply replaces it entirely. Dropping the
  `tag:k8s-operator` owner breaks the operator's ability to create or refresh Tailscale Ingress
  devices. Mitigation: phase 3 checks `tagOwners` field by field before applying.
- **Generated config drift.** Cloudflare provider v5 import output can include computed or
  default attributes that cause a diff. Mitigation: trim until the gate passes; never apply a
  plan that changes anything during an import phase.
- **State loss.** Recovered by re-importing.

## Follow-ups

Not part of this project:

- Lock the Tailscale admin console's policy editor (`aclsExternallyManagedOn`); needs an OAuth
  client with the feature-settings scope.
- Tighten the Tailscale policy from its allow-all default, as a normal Terraform change.
- The operator's `operator-oauth` Secret was created by hand and last restored by Velero on
  2026-08-03; it is in neither git nor Vault.
- Run `terraform plan` on a schedule (CI) to catch dashboard drift.
- `epokaprogramming.com` (friend's account).

## Project log

### 2026-12-11 — Inventory and design

- Picked up the roadmap entry "Tailscale and Cloudflare infrastructure as code".
- Inventoried the live Cloudflare account and tailnet read-only (tables above). Found that the
  account also holds `curepharm.org`, that `epokaprogramming.com` is in a different account,
  that the `kms` record is Worker-owned and read-only, and that the Tailscale policy is still
  the default template.
- Found that the homelab repo is public on GitHub, which led to decision 8.
- Found that the operator's `operator-oauth` Secret is untracked (Follow-ups).
- The user created a Cloudflare API token and a Tailscale OAuth client; both were tested with
  read-only calls, passing the values on stdin so they never appeared in command arguments or
  output.
- Decisions 1–11 agreed with the user. The directory name went through `terraform/` (rejected)
  to `external/`.

### 2026-12-11 — Prototype and implementation plan

- Before writing the plan, built throwaway copies of both stacks in a scratch directory (local
  state, read-only `terraform plan`, nothing applied) to test the HCL against the live APIs.
  Credentials were read from stdin into environment variables, never passed as arguments.
- Ran `terraform plan -generate-config-out=generated.tf` with 13 Cloudflare import blocks. Every
  import ID format worked on the first try: zone setting `<zone_id>/<setting>`, DNS record
  `<zone_id>/<record_id>`, tunnel config `<account_id>/<tunnel_id>`, Access app
  `accounts/<account_id>/<app_id>`, Access policy `<account_id>/<policy_id>`, ruleset
  `zones/<zone_id>/<ruleset_id>`; Tailscale `acl` and `dns_preferences`.
- Trimmed the generated HCL: removed every `= null` attribute, computed attributes (`id`,
  `editable`, `reusable`, `updated_at`), and provider defaults (`include_shadow_metadata`,
  DNS `settings`, `tags`, ruleset `action_parameters`). Replaced the five copy-pasted CNAMEs and
  ingress rules with one `local.tunnel_hostnames` list used by both `dns.tf` and `tunnel.tf`, and
  the five simple zone settings with one `for_each` map.
- The full Cloudflare set planned as `17 to import, 0 to add, 2 to change, 0 to destroy`. Two
  findings:
  - The live Access policy carries an empty `connection_rules = { rdp = {} }` block. Without it
    in HCL the plan removes it, so it is declared.
  - The other two changes were sensitivity-only (see the gate exceptions under Phases). Making
    the two variables non-sensitive for one run made both disappear, which proved the values
    match.
- The Tailscale stack planned as `2 to import, 0 to add, 1 to change, 0 to destroy`. The change
  only drops the template's `//` comments and blank lines. The live policy fetched as JSON and
  `policy.hujson` parsed to JSON are identical.
- The S3 backend block parses on Terraform 1.12.0 and reaches R2 (rejected only for dummy
  credentials). An empty-config `terraform apply` writes a state file, so phase 0 creates both
  state objects.
- `sops set --value-stdin` expects a JSON value on stdin: `jq -R .` produces one, `jq -j` does
  not (it prints the string raw, without quotes).
- Recorded the live baselines each phase is checked against (in the plan).

### 2026-12-11 — Phase 0: state bucket, secrets, stacks

- Created the R2 bucket `homelab-tfstate` through the Cloudflare API connection
  (`POST /accounts/<id>/r2/buckets`). Automatic placement put it in `EEUR`, storage class
  Standard, default jurisdiction. Checked that it is private: the public `r2.dev` URL is off and
  it has no custom domain. Its only lifecycle rule is R2's default (abort incomplete multipart
  uploads after 7 days), so nothing expires the state files.
- The user created the R2 Account API token `terraform-state-homelab` in the dashboard: Object
  Read & Write, restricted to `homelab-tfstate`, no expiry. The S3 backend needs only its
  Access Key ID and Secret Access Key, not its `cfat_` token value.
- Wrote `external/.gitignore`, `external/.sops.yaml` (age recipient `ws`, same key as
  `nixos/.sops.yaml`) and an empty encrypted `external/secrets.yaml`
  (`sops encrypt --filename-override secrets.yaml /dev/stdin`, run inside `external/` so sops
  finds the creation rule).
- Filled the secrets file with `sops set --value-stdin`, one key at a time, values on stdin as
  JSON strings:
  - `CLOUDFLARE_API_TOKEN`, `TAILSCALE_OAUTH_CLIENT_ID`, `TAILSCALE_OAUTH_CLIENT_SECRET`: the
    credentials created on 2026-12-11, not rotated. The plan offered a typed-in-your-own-terminal
    loop to keep values out of the session transcript; the user chose to paste them into the
    session instead.
  - `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`: the R2 token's key pair (32 and 64 characters).
  - `TF_VAR_vault_kms_access_key_id`: copied from `VAULT_KMS_ACCESS_KEY_ID` in `.env`.
  - `TF_VAR_chess_allowed_emails`: read from the live chess Access policy with the stored token,
    turned into a JSON list (2 entries).
  - Checked by listing key names and value lengths only.
- Wrote `versions.tf` for both stacks and ran `terraform init`: the S3 backend configured, and
  it installed `cloudflare/cloudflare v5.30.0` and `tailscale/tailscale v0.30.0`. The lock files
  pin those versions with their checksums.
- An empty-config `terraform plan -out=tfplan` printed `No changes` in both stacks, then
  `terraform apply tfplan` printed `Apply complete! Resources: 0 added, 0 changed, 0 destroyed.`
  Each run printed "Acquiring state lock" and "Releasing state lock": R2 accepts the
  conditional write behind `use_lockfile`, so locking stays on.
- The bucket now holds exactly `cloudflare/terraform.tfstate` and `tailscale/terraform.tfstate`
  (181 bytes each, empty state) and no leftover `.tflock`.
- Versioning: `GET ?versioning` with the bucket token returns `AccessDenied` (the token has
  object permissions only), `GET ?versions` returns `501 NotImplemented: ListObjectVersions not
  implemented`, and the Cloudflare R2 API has no versioning endpoint. R2 keeps no old versions
  of the state, so a lost or corrupted state file is recovered by re-importing, as planned.

### 2026-12-11 — Phase 1: zone settings and DNS

- Added `external/cloudflare/locals.tf` (account, zone and tunnel IDs, the Traefik origin URL,
  `tunnel_hostnames`), `zone-settings.tf` (a `for_each` over the five simple settings, plus
  `security_header` for HSTS), `dns.tf` (one proxied CNAME per entry in `tunnel_hostnames`,
  plus the apex `google-site-verification` TXT) and `imports.tf` (12 import blocks; the
  `for_each` imports map each hostname label to its live record ID). The three resource files
  are byte-identical to the prototype.
- `terraform fmt -check` and `terraform validate` passed.
- Import plan: `Plan: 12 to import, 0 to add, 0 to change, 0 to destroy.` with no `~`, `+`,
  `-` or replace lines in `terraform show tfplan`. Every resource was listed as "will be
  imported" and nothing else.
- `terraform apply tfplan`: `Apply complete! Resources: 12 imported, 0 added, 0 changed,
  0 destroyed.` Re-plan: `No changes.`
- Live checks, all equal to the baselines: `http://git.thanaspapa.com` → `301` to
  `https://git.thanaspapa.com/`; HTTPS carries
  `strict-transport-security: max-age=15552000; includeSubDomains; preload`; git, cntdwn,
  pclub and spyal return `200`; chess returns `302` (Access login).
- CLAUDE.md Networking: Always Use HTTPS and HSTS for `thanaspapa.com` now point at
  `external/cloudflare/zone-settings.tf` instead of being called out-of-band;
  `epokaprogramming.com` stays a dashboard setting. Staged without the user's uncommitted
  roadmap line by editing a copy of the index version and writing it back with
  `git update-index --cacheinfo`.
- Nothing differed from the prototype.

### 2026-12-11 — Phase 2: tunnel ingress and Access

- Added `variables.tf` (`chess_allowed_emails`, `list(string)`, sensitive), `tunnel.tf` (the
  `gentoo` tunnel's ingress: one rule per entry in `local.tunnel_hostnames` to Traefik, then the
  `http_status:404` catch-all), `access.tf` (the "Chess owner" policy with
  `connection_rules = { rdp = {} }`, and the `chess` self-hosted app pointing at it), and three
  import blocks. All identical to the prototype.
- Before planning, recorded three "untouched" markers from the API: policy `updated_at`
  `2026-11-29T19:33:36Z`, app `updated_at` `2026-11-25T13:03:21Z`, tunnel configuration
  `version` 7.
- Import plan: `Plan: 3 to import, 0 to add, 1 to change, 0 to destroy.` The only diff lines:
  ```
    ~ update in-place
    ~ resource "cloudflare_zero_trust_access_policy" "chess_owner" {
        ~ include          = (sensitive value)
  ```
  with one "The value is unchanged" note. No `connection_rules` removal; the tunnel config and
  the app imported without a diff.
- `terraform apply tfplan`: `Apply complete! Resources: 3 imported, 0 added, 1 changed,
  0 destroyed.` Terraform printed "Modifying... Modifications complete after 0s" for the policy.
  That is the UI hook it emits for every update, so it doesn't by itself show an API call.
- Proof that the update did not write to Cloudflare: `updated_at` in state is still
  `2026-11-29T19:33:36Z`, and the three live markers read back identical (policy and app
  `updated_at`, tunnel config `version` 7). Terraform core skips the provider when an update
  only changes sensitivity marks and just rewrites the state. Re-plan: `No changes.`
- Live checks: git, cntdwn, pclub, spyal `200`; chess `302` to
  `https://thanaspapa.cloudflareaccess.com`. Both cloudflared pods logged no
  "Updated to new configuration" and no `ERR` lines in the 20 minutes around the apply.
- CLAUDE.md Networking: the `gentoo` tunnel's routes and CNAMEs live in `external/cloudflare`,
  and a new public app on `thanaspapa.com` is one entry in `local.tunnel_hostnames`; the friend's
  tunnel is still dashboard-routed.

### 2026-12-11 — Phase 3: Tailscale

- Starting plan for `external/tailscale`: `No changes.` Recorded the live policy as sorted JSON
  through the API (OAuth client-credentials token, then `GET /api/v2/tailnet/-/acl` with
  `Accept: application/json`). Top-level keys `grants`, `ssh`, `tagOwners`; `tagOwners` is
  `{"tag:k8s":["tag:k8s-operator"],"tag:k8s-operator":[]}`.
- Added `policy.hujson` (the live policy without Tailscale's template comments, tab-indented),
  `acl.tf` (`tailscale_acl.this`, `acl = file("${path.module}/policy.hujson")`), `dns.tf`
  (`tailscale_dns_preferences.this`, `magic_dns = true`) and `imports.tf` (IDs `acl` and
  `dns_preferences`). All four identical to the prototype.
- Before planning, proved the file is the same policy: stripping `//` lines and trailing commas
  from `policy.hujson` and parsing it gave JSON identical to the live policy.
- Import plan: `Plan: 2 to import, 0 to add, 1 to change, 0 to destroy.` The DNS preferences
  import as a no-op; the one update is `tailscale_acl.this`. Two checks on that update:
  - removing comment and blank lines from both the live policy text (71 lines, taken from the
    plan's `before.acl`) and `policy.hujson` left them identical, so the update only drops
    comments and blank lines;
  - no `+` lines anywhere in the plan.
- The live policy text from the plan is the rollback copy, kept outside the repo in the session
  scratchpad as `tailscale-policy-before.hujson`. To undo: paste it into the admin console's
  policy editor, then make `policy.hujson` match it. It is Tailscale's default template plus the
  operator's `tagOwners`, so the template in the admin console's docs is a fallback copy.
- `terraform apply tfplan` at 15:24:10Z: `Apply complete! Resources: 2 imported, 0 added,
  1 changed, 0 destroyed.` Unlike phase 2 this was a real write: the policy text in Tailscale
  is now `policy.hujson`. Re-plan: `No changes.` The live policy read back as JSON is identical
  to the one recorded before.
- Verification:
  - all 10 tagged devices still connected to control (`argocd`, `authentik`, `gitea`,
    `longhorn-system`, `minio`, `monitoring-alertmanager`, `monitoring-grafana`, `pgadmin`,
    `vault` tailscale proxies as `tag:k8s`, and `tailscale-operator` as `tag:k8s-operator`);
  - the operator logged no `error`/`unauthorized`/`forbidden` lines in the 10 minutes around
    the apply;
  - Argo CD answered `200` over Tailscale from the control-plane node.
- Devices and OAuth clients stay out of Terraform: the operator creates and owns its devices,
  and OAuth client secrets would land in state.

### 2026-12-11 — Phase 4: vault-kms rulesets

- Vault baseline at 15:26:16Z: starting plan `No changes.`; an unsigned `POST` to
  `https://kms.thanaspapa.com/` got `403`; both pods `{"type":"awskms","recovery_seal":true,"sealed":false}`;
  no `kms`/`seal` log lines with `error`/`fail`/`unhealthy` in the previous 20 minutes on
  either pod.
- Added `var.vault_kms_access_key_id` (string, sensitive) to `variables.tf`, `rulesets.tf`
  (`cloudflare_ruleset.firewall_custom`, the block rule whose expression embeds the access key
  ID, and `cloudflare_ruleset.ratelimit`, 20 requests / 10 s per IP and colo) and two import
  blocks. All identical to the prototype.
- Independent before-markers from the rulesets API: both rulesets at `version` `1` with one
  rule each; `last_updated` `2026-12-11T08:14:07.458479Z` (firewall) and
  `2026-12-11T08:14:08.367169Z` (rate limit).
- Import plan: `Plan: 2 to import, 0 to add, 1 to change, 0 to destroy.` The only diff lines:
  ```
    ~ update in-place
    ~ resource "cloudflare_ruleset" "firewall_custom" {
        ~ rules        = [
            ~ {
                ~ expression        = (sensitive value)
  ```
  with one "The value is unchanged" note; the rate limit imported as a no-op. The plan's
  `before` was `{"version":"1","last_updated":"2026-12-11T08:14:07Z"}`.
- Extra check, because this rule gates Vault's unseal: compared the plan JSON's `before` and
  `after` for the rule with jq, printing only booleans. The expression is byte-identical
  (`expression_equal: true`, and action, description, enabled, expression and ref all equal).
  It was not sensitive before and is sensitive after. So the update is sensitivity-only, like
  the chess policy in phase 2.
- `terraform apply tfplan` from 15:26:58Z to 15:27:01Z: `Apply complete! Resources: 2 imported,
  0 added, 1 changed, 0 destroyed.`
- No write to Cloudflare: state shows `version = "1"` and `last_updated = "2026-12-11T08:14:07Z"`,
  and both rulesets read back from the API identical to the before-markers. Re-plan:
  `No changes.` An unsigned `POST` still got `403`; both pods still awskms and unsealed.
- Vault seal health at 15:42:30Z, more than 15 minutes after the apply (so at least one 10-minute
  Encrypt+Decrypt seal health check ran under the imported rule): `vault-0: 0`, `vault-1: 0` error
  lines in the last 20 minutes; both unsealed; neither pod restarted (restart count 0, running
  since 08:20Z).
- CLAUDE.md, Vault auto-unseal paragraph: both rules are managed in
  `external/cloudflare/rulesets.tf`. Rotating the access key ID now means updating
  `TF_VAR_vault_kms_access_key_id` in `external/secrets.yaml` and applying `external/cloudflare`
  before switching Vault.
- Differences from the plan: none. The independent API markers and the boolean expression
  comparison were added on top of the plan's checks.

### 2026-12-11 — Wrap-up

- Deleted `external/cloudflare/imports.tf` and `external/tailscale/imports.tf`. Every resource
  is in state, so the import blocks had done their job; they stay in the history of the phase
  commits. Both stacks planned `No changes.` without them.
- CLAUDE.md:
  - an `external/` bullet under Repository layout;
  - a new `## External services (`external/`)` section, covering what each stack manages, what it
    leaves out, how to run it with `sops exec-env`, and the working rules from this spec;
  - the earlier phases had already updated the Networking bullets (HTTPS/HSTS, tunnel routes) and
    the Vault auto-unseal paragraph (WAF rule, key rotation).
- End to end:
  - **Managed now, 19 resources.** `external/cloudflare` (17): five zone settings, the HSTS
    security header, five tunnel CNAMEs, the google-site-verification TXT, the `gentoo` tunnel's
    ingress, the chess Access policy and app, and the two `vault-kms` rulesets.
    `external/tailscale` (2): the tailnet policy and the DNS preferences. State is in R2
    (`homelab-tfstate`, one key per stack, lockfile locking, no versioning). Credentials and the
    two non-public values are in `external/secrets.yaml` (sops + age).
  - **Left out on purpose:**
    - the tunnel object and its token (secret in state; the token lives in Vault);
    - the `kms` record and the Worker (wrangler owns them);
    - `curepharm.org` (unrelated site in the same account) and `epokaprogramming.com` (friend's
      account);
    - Tailscale devices (the operator owns them) and OAuth clients (secrets in state).
  - **Method.** The HCL was prototyped read-only against the live APIs before the plan was
    written, so every phase had an exact expected plan line. Each import ran as plan-to-file,
    gate check, apply that file, then a re-plan that had to show `No changes.`
  - **Gate exceptions.** The Risks section's "never apply a plan that changes anything during an
    import phase" was met with three planned exceptions, each proven harmless before the apply:
    - phase 2, the chess policy's `include`: sensitivity-only, `updated_at` and the tunnel config
      version unchanged;
    - phase 3, the Tailscale policy text: comment and blank lines removed, the policy JSON
      identical before and after;
    - phase 4, the WAF rule's `expression`: sensitivity-only, byte-identical by jq comparison,
      ruleset `version` unchanged.

    Nothing else changed on Cloudflare or Tailscale. No credential was rotated.
  - **Verification at each step:** the public hostnames, chess's Access redirect, cloudflared
    logs, the tagged devices, the Tailscale operator, Argo CD over Tailscale, and Vault's seal
    (status before and after the apply, plus a 15-minute log window).
  - **Open follow-ups:** see Follow-ups above. Lock the policy editor, tighten the allow-all
    policy, put `operator-oauth` in Vault, run a scheduled drift plan. Rotating the Cloudflare
    and Tailscale credentials that were pasted into the session transcript was suggested
    earlier and is the user's call.
