# Kubernetes API audit log and alerts

Date: 2026-12-31 · Status: live, alerts on trial until 2027-01-04

## Goal

Know who did what through the Kubernetes API, and hear about the few things that should never happen.

## Design

1. The API server on cachyos writes `/var/log/kubernetes/audit.log` (`nixos/modules/k3s-audit.nix`): 100 MB files, at most
   five old ones, 7 days. The policy is `nixos/assets/k3s-audit-policy.yaml`.
2. Alloy reads the file as a member of the journal group, drops routine reads by service accounts, and sends the rest to
   Loki as `{job="kube-audit"}`. Loki keeps it for its usual 7 days.
3. Loki's ruler raises the alerts (`kube-audit.yaml` in `apps/logging/config/loki-ruler-rules.yaml`).
   `KubeAuditWriteErrors` comes from Prometheus.

Decisions:

- Its own file, not the journal: `log-window` shows parts of `k3s.service`'s journal to strangers. The audit stream has
  only a `job` label, so none of `log-window`'s questions can match it.
- Contents of secrets are never logged. Permission changes include what they grant. The command line of every
  `kubectl exec` is logged, so don't put a password in one.
- `kubectl exec` arrives as a `get`, because it uses WebSockets. A rule that looks for `create` misses it.
- k3s refuses requests without a login. The audit log has those with an empty user, in the stage `ResponseStarted` only.
- Audit policies don't know a wildcard for API groups. `*/status` has to be listed for each.
- After a restart Alloy reads the file again from the start, but only sends the last hour, which Loki deduplicates.

## Tests

- `nix build .#checks.x86_64-linux.k3s-audit` in `nixos/` runs the policy in a VM: permissions, rotation, and what is and
  isn't logged. Run it before changing the policy, because k3s doesn't start with an invalid one.
- The Alloy pipeline and every rule ran locally against real events from cachyos and invented ones for each alert.

## Trial

All alerts but `KubeAuditLogStopped` and `KubeAuditWriteErrors` start at `severity: warning`, which doesn't reach Discord.
By 2027-01-04 they have seen the Sunday backups and the Monday password rotation. Then:

1. Look at what fired: `ALERTS` doesn't have them, so run each expression over 7 days in Grafana.
2. Add what's legitimate to the rule, and set the rest to `severity: critical`.

## Known limits

- When Loki or tux is down, none of the Loki alerts can fire.
- Root on cachyos can change the file, but not what Loki already has.
- A service account that may read secrets isn't noticed when it reads more of them than usual.
- For about two seconds after k3s starts, permissions aren't loaded and accounts are refused. `KeyholeOutOfBounds` can fire then.

## Log

- 2026-12-31: cachyos switched to generation 25. The API was unreachable for under 25 seconds; 14 controllers restarted because
  they lost their leader election, and all recovered.
- 2026-12-31: before this, the API counters showed a RoleBinding created every three seconds. It was the CNPG operator retrying the
  broken `postgres-ha-9` 20 times a minute, each time trying to create a RoleBinding that exists (409). It stopped when that instance was
  replaced at 11:27 UTC.
