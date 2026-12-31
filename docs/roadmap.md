# Homelab roadmap

Future work for the `gentoo` cluster. Add an entry when a project comes up, then update its status and next step as decisions are made. Keep detailed designs in their own notes and link them here.

| Project | Status | Next step or decision |
| --- | --- | --- |
| Post-quantum cryptography (PQC) migration | Baseline measured in December 2026. Scope open. | Decide whether the internal CA migration belongs in the implementation or the research write-up. Recheck component support before drafting the rollout. |
| Cloudflare R2 disaster recovery | Weekly backups live since 2026-12-14. Full restore tested 2026-12-15 ([runbook](runbooks/restore-from-r2.md)). | After the 2026-12-20 run, measure the storage a second restore point adds. |
| Replace MinIO with RustFS | Done 2026-12-15: Postgres archives to R2, Zot and Loki run on RustFS, MinIO is removed ([spec](superpowers/specs/2026-12-15-minio-to-rustfs-design.md)). | Test a restore of RustFS and Zot from a weekly backup. |
| UPS-backed wired cluster LAN | Hardware plan recorded in August 2026. Installation status unverified. | Confirm hardware status, then plan the node networking cutover and how to test it. |
| Automatic recovery after power loss | Vault auto-unseal done 2026-12-10 (Cloudflare Worker KMS, see `CLAUDE.md`). Host auto-boot on AC return unverified. | Check the cachyos BIOS for an AC-recovery setting. |
| Tailscale and Cloudflare infrastructure as code (IaC) | Done 2026-12-11. | Follow-ups (spec): lock the Tailscale policy editor (aclsExternallyManagedOn), tighten the allow-all policy, put the operator-oauth Secret in Vault, scheduled drift plan. |
| Vault configuration as code | Done 2026-12-15, with one-hour tokens and a daily snapshot to R2 ([spec](superpowers/specs/2026-12-15-vault-as-code-and-sso-design.md)). | Test a restore from a daily snapshot. |
| Single sign-on for admin dashboards | Done 2026-12-15 ([spec](superpowers/specs/2026-12-15-vault-as-code-and-sso-design.md)). | Decide whether Gitea and Zot also need a group restriction. |
| Secret rotation with Vault | Database credentials done 2026-12-15 ([spec](superpowers/specs/2026-12-15-vault-database-credentials-design.md)). | Check the first scheduled rotation on 2026-12-21, then decide on Redis and pgAdmin. |
| Kubernetes API audit log | Live since 2026-12-31, alerts on trial ([spec](superpowers/specs/2026-12-31-kube-audit-log-design.md)). | On 2027-01-04, sort out false alarms and set the alerts to critical. |
| Private file sharing with Hoodik | Paused 2026-12-16 as a possible future project. Design outlined, not approved. | Approve or change the outline below, then write the spec. |
| Jellyfin media server | Paused 2026-12-16 as a possible future project. | Get a USB drive for the media, then test GPU transcoding on cachyos. |

## Post-quantum cryptography migration

Move supported parts of the cluster to post-quantum cryptography and use the migration as material for a separate write-up. The saved investigation proposed migrating SOPS/age recipients and rotating the affected secrets first, then tackling PostgreSQL TLS, Tailscale, Authentik TLS, and node-to-node traffic. Decide separately whether to implement an ML-DSA internal CA or cover it as research, based on issuer and client support.

Detailed baseline and phase order are in `pqc-migration-project.md` in the local Claude project memory for this repo.

## Cloudflare R2 disaster recovery

Keep weekly offsite restore points for Kubernetes resources, persistent volumes, and K3s server state. The first full backup stored 10.29 GB in R2. The second weekly run will show how much storage changes between weeks and help set retention. Modest R2 storage overage is acceptable.

[Design and project log](superpowers/specs/2026-12-14-r2-backups-design.md)

[R2 feasibility and full-backup measurements](r2-disaster-recovery-feasibility.md)

## Replace MinIO with RustFS

MinIO is abandoned upstream and its images can no longer be pulled. Postgres now archives straight to R2, and RustFS serves Zot and Loki with encryption keys in Vault.

[Design and project log](superpowers/specs/2026-12-15-minio-to-rustfs-design.md)

## Power and networking

Move node-to-node traffic to a dedicated wired LAN. The saved hardware plan puts the switch and home modem/router on a UPS. For an outage that outlasts the UPS and laptop batteries, the separate recovery plan aims to bring the cluster back without manual steps. The open questions are whether the control-plane host can boot automatically and which Vault unseal approach makes sense when internet access may still be down.

Detailed plans are in `multi-node-lan-power-backup-plan.md` and `cluster-self-healing-power-loss-plan.md` in the local Claude project memory for this repo.

## Tailscale and Cloudflare infrastructure as code

Bring the homelab's external network configuration into version control with Terraform, in `external/cloudflare/` and `external/tailscale/`. Scope is the `thanaspapa.com` zone (settings, DNS, tunnel routes, Access, the vault-kms WAF rules) and the tailnet's policy file and DNS settings. State lives in a private R2 bucket, credentials in a sops file, and applies are manual. Existing resources are imported in four phases, lowest risk first, each gated on a plan with no changes. The design doubles as the project log.

[Design and project log](superpowers/specs/2026-12-11-external-terraform-design.md)

[Tailscale Terraform provider](https://tailscale.com/docs/integrations/terraform-provider) · [Cloudflare Terraform provider](https://developers.cloudflare.com/terraform/)

## Vault and single sign-on

Vault's configuration is in Terraform, and Authentik is the one login for the admin dashboards. Vault also rotates the application database passwords and gives chess temporary users.

[Design and project log](superpowers/specs/2026-12-15-vault-as-code-and-sso-design.md), [database credentials](superpowers/specs/2026-12-15-vault-database-credentials-design.md)

## Private file sharing with Hoodik

Goal: reach personal files from every device, and send expiring links to people without an account. [Hoodik](https://github.com/hudikhq/hoodik) is written in Rust, encrypts files end to end and has phone apps. It doesn't support Authentik.

Outline, based on v2.6.2:

- The full app is reachable only over Tailscale. Login is a password plus TOTP. The first account becomes admin, then sign-ups are turned off.
- `files.thanaspapa.com` goes through the tunnel to an allowlist proxy, like `apps/gitea/public-readonly-proxy.yaml`. It permits the link page, its static files, `GET /api/links/{id}/metadata`, `HEAD` and `POST /api/links/{id}`, and nothing else.
- One pod on cachyos with a 50 Gi `longhorn-replicated` volume. SQLite stays on the same volume so files and database are restored together. `JWT_SECRET` comes from Vault.
- Links use the hostname the app is opened on, so the public hostname has to be swapped in before sending one.
- Volume backups are weekly, so it shouldn't hold the only copy of a file.

To check before building: the image running as a non-root user, the proxy allowlist against a real link, and a stable image tag. The license is CC BY-NC 4.0.

Rejected on 2026-12-16: FileBrowser Quantum (at least 50 security advisories since August 2026, many about share links) and public links from OxiCloud (its visitors need the main API). OxiCloud supports Authentik and remains the alternative if single sign-on matters more than encryption and phone apps.

## Jellyfin media server

- Each node has under 200 GB free, shared with everything else, so the media needs its own drive. Leave it out of the Velero backups.
- LAN and Tailscale only. Jellyfin published 15 security advisories in 2026, two of them critical, and video shouldn't go through the Cloudflare tunnel.
- Direct play needs little CPU. Transcoding would use cachyos's Radeon GPU, which is untested and needs a device plugin, because the restricted Pod Security level forbids `hostPath`.
- For Authentik, use the official LDAP plugin. The popular SSO plugin is archived.
