# Homelab roadmap

Future work for the `gentoo` cluster. Add an entry when a project comes up, then update its status and next step as decisions are made. Keep detailed designs in their own notes and link them here.

| Project | Status | Next step or decision |
| --- | --- | --- |
| Post-quantum cryptography (PQC) migration | Baseline measured in December 2026. Scope open. | Decide whether the internal CA migration belongs in the implementation or the research write-up. Recheck component support before drafting the rollout. |
| Cloudflare R2 disaster recovery | Weekly backups live since 2026-12-14. Full restore tested 2026-12-15 ([runbook](runbooks/restore-from-r2.md)). | After the 2026-12-20 run, measure the storage a second restore point adds. |
| Replace MinIO with RustFS | Phases 1 and 2 done 2026-12-15: images saved, Postgres archives to R2 ([spec](superpowers/specs/2026-12-15-minio-to-rustfs-design.md), [plan](superpowers/plans/2026-12-15-images-and-postgres-archive-to-r2.md)). Phase 3 is planned ([plan](superpowers/plans/2026-12-15-rustfs-trial-in-vm.md)). | Run phase 3, the RustFS trial in a VM. MinIO can be removed on 2027-01-14 at the earliest. |
| UPS-backed wired cluster LAN | Hardware plan recorded in August 2026. Installation status unverified. | Confirm hardware status, then plan the node networking cutover and how to test it. |
| Automatic recovery after power loss | Vault auto-unseal done 2026-12-10 (Cloudflare Worker KMS, see `CLAUDE.md`). Host auto-boot on AC return unverified. | Check the cachyos BIOS for an AC-recovery setting. |
| Tailscale and Cloudflare infrastructure as code (IaC) | Done 2026-12-11. | Follow-ups (spec): lock the Tailscale policy editor (aclsExternallyManagedOn), tighten the allow-all policy, put the operator-oauth Secret in Vault, scheduled drift plan. |
| Vault token lifetimes | Pinned 2026-12-12 after the chapter 06 review; not started. | Set `token_max_ttl` (and a 1h `token_ttl`) on the 16 Kubernetes-auth roles still on the 32-day default, and lower the `token/` and `kubernetes/` mount `max_lease_ttl`. Check VSO re-login behaviour on one role first. |

## Post-quantum cryptography migration

Move supported parts of the cluster to post-quantum cryptography and use the migration as material for a separate write-up. The saved investigation proposed migrating SOPS/age recipients and rotating the affected secrets first, then tackling PostgreSQL TLS, Tailscale, Authentik TLS, and node-to-node traffic. Decide separately whether to implement an ML-DSA internal CA or cover it as research, based on issuer and client support.

Detailed baseline and phase order are in `pqc-migration-project.md` in the local Claude project memory for this repo.

## Cloudflare R2 disaster recovery

Keep weekly offsite restore points for Kubernetes resources, persistent volumes, and K3s server state. The first full backup stored 10.29 GB in R2. The second weekly run will show how much storage changes between weeks and help set retention. Modest R2 storage overage is acceptable.

[Design and project log](superpowers/specs/2026-12-14-r2-backups-design.md)

[R2 feasibility and full-backup measurements](r2-disaster-recovery-feasibility.md)

## Replace MinIO with RustFS

MinIO is abandoned upstream and its images can no longer be pulled. Postgres now archives straight to R2, and RustFS will serve Zot and Loki with encryption keys in Vault. RustFS has to pass a trial in a VM first; a single Garage instance is the fallback.

[Design and project log](superpowers/specs/2026-12-15-minio-to-rustfs-design.md)

## Power and networking

Move node-to-node traffic to a dedicated wired LAN. The saved hardware plan puts the switch and home modem/router on a UPS. For an outage that outlasts the UPS and laptop batteries, the separate recovery plan aims to bring the cluster back without manual steps. The open questions are whether the control-plane host can boot automatically and which Vault unseal approach makes sense when internet access may still be down.

Detailed plans are in `multi-node-lan-power-backup-plan.md` and `cluster-self-healing-power-loss-plan.md` in the local Claude project memory for this repo.

## Tailscale and Cloudflare infrastructure as code

Bring the homelab's external network configuration into version control with Terraform, in `external/cloudflare/` and `external/tailscale/`. Scope is the `thanaspapa.com` zone (settings, DNS, tunnel routes, Access, the vault-kms WAF rules) and the tailnet's policy file and DNS settings. State lives in a private R2 bucket, credentials in a sops file, and applies are manual. Existing resources are imported in four phases, lowest risk first, each gated on a plan with no changes. The design doubles as the project log.

[Design and project log](superpowers/specs/2026-12-11-external-terraform-design.md)

[Tailscale Terraform provider](https://tailscale.com/docs/integrations/terraform-provider) · [Cloudflare Terraform provider](https://developers.cloudflare.com/terraform/)

## Vault token lifetimes

Sixteen of Vault's Kubernetes-auth roles issue tokens with `token_ttl: 0`, which falls through to the mount and system default of 768 hours. No role sets `token_max_ttl`. VSO renews and logs in again on its own, so a one-hour TTL on every role costs nothing in normal operation and shortens the life of a token leaked from VSO's memory from a month to an hour. Left out of the 2026-12-12 hardening on purpose, to change one variable at a time.

[Hardening plan](superpowers/plans/2026-12-12-vault-secrets-hardening.md)
