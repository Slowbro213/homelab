# R2 Restore Test Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild Vault, MinIO, Postgres, Gitea's repositories and Zot from the weekly R2 backup in an isolated VM, and turn the steps into a runbook.

**Architecture:** A NixOS VM on the workstation runs a one-node k3s with Longhorn and Velero. Both read a local copy of the three buckets. Firewall rules outside the guest block the LAN and the tailnet. Velero restores a short list of namespaces, so nothing that acts on the outside world is started.

**Tech Stack:** NixOS 26.05, qemu, pasta, nftables, k3s 1.35.6, Longhorn 1.11.1, Velero 1.18.5, rclone.

**Spec:** [R2 backups design](../specs/2026-12-14-r2-backups-design.md), section "Restore test".

## Global Constraints

- The VM is never given an R2 credential. `velero` and `longhorn-system`, whose Secrets hold one, are not restored.
- Never restored: `argocd`, `cloudflared`, `cloudflared-friend`, `tailscale`, `monitoring`, `gitea-runners`, `cert-manager`, `kyverno`, `velero`, `longhorn-system`, `kube-system`.
- Gitea is checked through its volume. The server is not started, because it could send webhooks, mail or mirror pushes.
- Secret values are compared by hash and never printed. Tokens go through stdin.
- The local copy, the VM disk and the baseline are deleted at the end: they hold every Secret in plain text.

## Change from the spec

The spec has the VM read R2 with a read-only token. Longhorn writes lock files into the backup store during a restore, so that token would fail, and a read-write token would let the VM change the real backups. The VM restores from a downloaded copy instead. Longhorn and Velero reading straight from R2 was already shown by the round trip on 2026-12-14.

## Files

| File | Purpose |
| --- | --- |
| `nixos/restore-test/vm.nix` | The VM: k3s, iSCSI, and an S3 server over the copied buckets |
| `nixos/restore-test/fw.nft` | Drops traffic to private, tailnet and multicast ranges |
| `nixos/restore-test/run.sh` | Builds the VM and starts it inside the isolated network |
| `nixos/flake.nix` | Adds the `restore-test` configuration |
| `docs/runbooks/restore-from-r2.md` | The steps, the order and the time each took |

### Task 1: Isolated VM

- [x] **Step 1:** Download the buckets with `rclone copy` and compare sizes with `rclone check`. Expected: 0 differences.
- [x] **Step 2:** `nix build .#nixosConfigurations.restore-test.config.system.build.vm`. Expected: success, `flake.lock` unchanged.
- [x] **Step 3:** Start it with `nixos/restore-test/run.sh <share>`. From inside, connect to `192.168.1.31:6443`, `192.168.1.25:443`, `192.168.1.1:80` and `100.67.45.100:22`. Expected: all blocked, `kms.thanaspapa.com:443` reachable.

### Task 2: k3s datastore copy

- [x] **Step 1:** Stop k3s. Unpack the archive into a separate data directory and start `k3s server --disable-agent --secrets-encryption` there with the saved token.
- [x] **Step 2:** Count the Secrets and read one through the API. Expected: 138 Secrets, readable values. Stop it and delete the directory.

### Task 3: Storage and Velero

- [x] **Step 1:** Install the snapshot controller and snapshot class from `apps/snapshot-controller`, then Longhorn 1.11.1 with the repo's values and the target `s3://homelab-longhorn@auto/`, using a local dummy key. Expected: `BackupTarget` `available: true` and 8 backup volumes listed.
- [x] **Step 2:** Install Velero from `apps/velero/values.yaml` with the endpoint changed and the storage location set to `ReadOnly`. Expected: `velero-weekly-20261214224223` is listed.

### Task 4: Restore

- [x] **Step 1: Vault.** Restore the `vault` namespace and put `vault-kms-credentials` in place. Expected: `vault-0` unseals by itself. List every secret path on both Vaults and compare a hash of each value.
- [x] **Step 2: MinIO.** Restore `minio`. Expected: the pod is Ready, and the Barman and Zot buckets list their objects. Record the volume's real size before and after `fstrim`.
- [x] **Step 3: Postgres.** Restore `cnpg-system` and the Secrets and object store in `databases`, then create a one-instance cluster with `bootstrap.recovery` from the Barman archive. Expected: it becomes healthy, and its row counts match the baseline, apart from Authentik's task log.
- [x] **Step 4: Gitea.** Restore only Gitea's volume and mount it in a pod with no network access. Expected: `git fsck --full` passes on every repository.
- [x] **Step 5: Zot.** Restore `registry`. Start a pod from `registry.gentoo.lan/frontends/cntdwn`. Expected: the image is pulled from the restored registry.

### Task 5: Records

- [x] **Step 1:** Write `docs/runbooks/restore-from-r2.md` from the commands that worked. Update the spec log, the roadmap and `CLAUDE.md`.
- [x] **Step 2:** Delete the VM disk, the local copy and the baseline. Commit and push.
