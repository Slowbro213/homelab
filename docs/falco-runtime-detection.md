# Falco runtime detection in the homelab

Live cluster observations are from December 10, 2026. The manifests and upstream references explain how the deployment is wired.

## Where Falco fits

Pod Security Admission and Kyverno evaluate Kubernetes objects at admission time. NetworkPolicies control which pod connections are allowed. Falco adds **runtime detection**. It observes what Linux processes do on each node and emits an alert when an enabled rule matches. Falco's rules identify behavior worth investigating. They do not stop the underlying syscall. [Falco kernel events](https://falco.org/docs/concepts/event-sources/kernel/) · [Falco rule elements](https://falco.org/docs/concepts/rules/basic-elements/)

```mermaid
flowchart TD
    A[Host and container processes] --> B[Linux syscall tracepoints]
    B --> C[Modern eBPF probe]
    C -->|Ring buffers| D[Falco libscap and libsinsp]
    E[K3s containerd CRI socket] -->|Container and pod metadata| D
    D --> F[Falco rules engine]
    F -->|JSON stdout| G[Pod logs]
    G -->|Alloy| H[Loki]
    F -->|JSON HTTP 2801| I[Falcosidekick]
    I -->|Warning or higher, HTTP 9093| J[Alertmanager]
    J -->|Critical severity| K[Discord]
    D -->|Counters over HTTP 8765| L[Metrics endpoints]
```

Argo CD's `falco` Application in the `infra` project renders upstream Helm chart `9.2.0` with the repo's values. The live Application was Synced and Healthy. There was one ready Falco `0.45.0` pod on each node, `cachyos` and `registry.gentoo.lan`. Both nodes reported Linux `7.2.2` and K3s containerd. A separate Deployment ran two Falcosidekick `2.32.0` replicas, both on `cachyos` at the time of inspection. [Argo CD Application](../clusters/gentoo/apps/infra/falco.yaml) · [Falco values](../apps/falco/values.yaml)

## From a syscall to an enriched event

1. **A process calls into Linux.** A process might ask the kernel to execute a program, open a file, or connect a socket. Containers on a node share that node's kernel. A Falco DaemonSet pod can observe host and container processes by instrumenting that kernel, and each node needs its own sensor. [Falco FAQ](https://falco.org/about/faq/) · [Kernel events architecture](https://falco.org/docs/concepts/event-sources/kernel/architecture/)
2. **Falco attaches an eBPF probe.** The `modern_ebpf` probe ships in the Falco binary. At startup `libscap` loads it using libbpf. CO-RE uses BTF type information from the running kernel to adjust references to kernel data structures. Linux's verifier checks the program before permitting it to run. Falco attaches to syscall tracepoints such as syscall entry and exit, where the probe can capture selected arguments and return values. [Falco drivers](https://falco.org/docs/setup/download/#drivers) · [Linux CO-RE](https://docs.kernel.org/bpf/libbpf/libbpf_overview.html) · [Linux eBPF verifier](https://docs.kernel.org/bpf/verifier.html) · [Falco supported events](https://falco.org/docs/rules/supported-events/)
3. **The probe hands events to userspace.** Falco selects syscalls needed for active rules and internal state. The probe writes event records to bounded ring buffers in BPF maps, and `libscap` reads them. The live configuration uses the buffer size preset `4` and two CPUs per buffer. A buffer can fill if event production exceeds consumption. Falco exposes event and drop counters so that a quiet alert stream can be interpreted alongside sensor health. [Adaptive syscall selection](https://falco.org/blog/adaptive-syscalls-selection/) · [Event drops](https://falco.org/docs/troubleshooting/dropping/)
4. **Userspace reconstructs context.** `libsinsp` keeps state about threads, processes, file descriptors, and connections, using earlier events to interpret later ones. An event with a file descriptor can then be associated with the underlying file or socket. This cluster's `base_syscalls.repair: true` helps include supporting syscalls needed for state tracking. The rule engine evaluates the enriched event in userspace. [Kernel events architecture](https://falco.org/docs/concepts/event-sources/kernel/architecture/) · [Falco 0.45 configuration](https://github.com/falcosecurity/falco/blob/0.45.0/falco.yaml#L1294) · [Falco values](../apps/falco/values.yaml#L30)
5. **The container plugin resolves workload identity.** Falco associates the process with a container ID using its Linux cgroups. The plugin uses that ID to look up and cache runtime metadata via CRI. K3s exposes that interface at `/run/k3s/containerd/containerd.sock` on each host. The chart mounts the parent directory under `/host`, so the Falco container can see a new socket if containerd replaces it. The lookup supplies fields such as the image, Kubernetes pod, and namespace. Recent live syscall alerts contained `k8s.ns.name`. The chart's Kubernetes API metadata collector is disabled and the only loaded plugin is `container`. [Falco values](../apps/falco/values.yaml#L12) · [Falco chart socket mounts](https://github.com/falcosecurity/charts/blob/falco-9.2.0/charts/falco/templates/_helpers.tpl#L449) · [Container plugin 0.7.4 architecture](https://github.com/falcosecurity/plugins/blob/efa4416/plugins/container/README.md#architecture)

## Sensor access and namespace policy

The rendered Falco container adds `BPF`, `PERFMON`, `SYS_RESOURCE`, and `SYS_PTRACE`. These support eBPF tracing, resource-limit handling, and inspection of host process information. The sensor also mounts host paths including `/proc`, `/etc`, `/sys/kernel`, and the containerd socket directory. Neither `hostPID` nor `hostNetwork` is enabled on the live DaemonSet. The chart uses granular capabilities without setting `privileged: true`. These permissions and mounts still give Falco substantial access to the node. [Falco capabilities](https://falco.org/docs/concepts/event-sources/kernel/#least-privileged-mode) · [Falco values](../apps/falco/values.yaml#L3)

The `falco` namespace sets PSA `restricted` to audit and warn, and the Kyverno restricted-policy bundle uses Audit mode there. Falcosidekick has a stricter container configuration because forwarding an HTTP event requires no access to the host kernel or container runtime. It runs as UID `1234`, drops all capabilities, sets `RuntimeDefault` seccomp, and disables privilege escalation. [Namespace labels](../apps/security-baseline/namespaces.yaml#L159) · [Kyverno overrides](../clusters/gentoo/apps/infra/kyverno/kyverno-policies.yaml#L36) · [Sidekick values](../apps/falco/values.yaml#L89)

## Rule loading and behavior

The `falcoctl-artifact-install` init container fetches the upstream `falco-rules:5` artifact and container plugin `0.7.4` before Falco starts. The follow sidecar is disabled, so running pods do not continuously follow upstream artifact updates. The rules reference is a major-version tag and can resolve differently when an init container runs again. At inspection time both sensors exposed matching SHA-256 values for the upstream and local rule files. Local rules are loaded from `/etc/falco/rules.d` following the stock rules. [Falco values](../apps/falco/values.yaml#L72) · [Chart artifact configuration](https://github.com/falcosecurity/charts/blob/falco-9.2.0/charts/falco/values.yaml#L580) · [Falco rule overrides](https://falco.org/docs/concepts/rules/overriding/)

A rule has a source, condition, output, and priority. Conditions can reuse macros and lists. The live configuration uses `rule_matching: first` and sets `priority: notice`. Recent logs contained `Contact K8S API Server From Container` and `Redirect STDOUT/STDIN to Network Connection in Container`, both at Notice. For the API example, a syscall event can identify the process and connection. An API audit event would be needed to describe the Kubernetes request itself. This Falco deployment does not subscribe to the Kubernetes audit event source. [Falco rule elements](https://falco.org/docs/concepts/rules/basic-elements/) · [Falco event sources](https://falco.org/docs/concepts/event-sources/) · [Kubernetes auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)

The local Buildah rule override illustrates why a behavioral rule needs workload context. Buildah in the Gitea CI runner executes a helper from an anonymous memory-backed file during normal image builds. The upstream Critical rule `Fileless execution via memfd_create` matches execution from such a file. The override appends a condition that excludes the expected Buildah process pattern only in the designated runner image. The upstream rule remains active for other matches. [Upstream rule](https://github.com/falcosecurity/rules/blob/falco-rules-5.2.0/rules/falco_rules.yaml#L1255-L1278) · [Buildah rule override](../apps/falco/values.yaml#L65)

## Alert delivery and logs

| Stage | Cluster behavior |
| --- | --- |
| Falco | Notice and higher matches go to JSON stdout and by HTTP to `falco-falcosidekick:2801`. The chart's Sidekick helper enables HTTP output in the rendered configuration. |
| Falcosidekick | Sends Warning and higher to the monitoring namespace's Alertmanager Service on `9093` at `/api/v2/alerts`. It maps Warning and Error to Alertmanager `severity=warning`, and Critical, Alert, and Emergency to `severity=critical`. |
| Alertmanager | The Discord route matches `severity=critical`, groups by severity and identifying labels including Falco's `rule` and `k8s_ns_name`, and waits 30 seconds before the first group notification. The route uses a 5-minute group interval and a 4-hour repeat interval. |
| Alloy and Loki | Alloy discovers Kubernetes pod logs and forwards them to Loki, where Falco's stdout has a configured collection path independent of Sidekick. Querying the live Loki store was outside this inspection. |

[Falco Helm Sidekick helper](https://github.com/falcosecurity/charts/blob/falco-9.2.0/charts/falco/templates/_helpers.tpl#L142) · [Sidekick values](../apps/falco/values.yaml#L89) · [Sidekick severity and labels](https://github.com/falcosecurity/falcosidekick/blob/2.32.0/outputs/alertmanager.go) · [Discord route](../apps/monitoring/config/alertmanagerconfig-discord.yaml#L8) · [Alloy pod logging](../clusters/gentoo/apps/infra/logging/alloy-logs.yaml#L70)

Falcosidekick transforms the event into Alertmanager labels and annotations and normalizes dotted label keys such as `k8s.ns.name` to `k8s_ns_name`. The Prometheus Operator's matcher strategy is `None`, so the Discord route can match these alerts without an injected `namespace=monitoring` condition. Recent Sidekick logs showed `POST OK (200)` from Alertmanager. This verifies that Alertmanager accepted events. Discord receipt of a specific Falco event was outside this inspection. [Sidekick Alertmanager integration](https://github.com/falcosecurity/falcosidekick/blob/2.32.0/outputs/alertmanager.go) · [Alertmanager configuration](../clusters/gentoo/apps/infra/monitoring.yaml#L137)

A one-off alert can expire. Falcosidekick defaults to leaving the end time unset, so Alertmanager can apply its five-minute `resolve_timeout`. A Discord `RESOLVED` notification can therefore indicate alert expiration. [Sidekick expiry configuration](https://github.com/falcosecurity/falcosidekick/blob/2.32.0/config_example.yaml#L86-L95) · [Alertmanager alert lifecycle](https://github.com/prometheus/alertmanager/blob/v0.32.1/api/v2/api.go#L366-L382) · [Monitoring values](../clusters/gentoo/apps/infra/monitoring.yaml#L140)

The `falco` namespace defaults to denying ingress and egress. Rules permit DNS, Falco-to-Sidekick traffic on TCP `2801`, and Sidekick-to-Alertmanager traffic on TCP `9093`. The receiving sides allow each alert hop. Separate rules permit the metrics path on TCP `8765` and HTTPS egress for fetching upstream artifacts. These policies govern pod network traffic. Falco reads the host kernel and CRI socket locally on each node. [Falco NetworkPolicies](../apps/security-baseline/network-policies/falco.yaml) · [Monitoring NetworkPolicies](../apps/security-baseline/network-policies/monitoring.yaml#L112) · [Alertmanager ingress policy](../apps/security-baseline/network-policies/monitoring.yaml#L312)

## Metrics and live health

Both Falco pods served metrics on `:8765/metrics` when queried directly from the Prometheus pod. Metrics included the Falco version, rule-file hashes, rule matches, captured events, and several classes of drops. The live `falco-metrics` ClusterIP Service selected both sensor pods. [Falco metrics configuration](../apps/falco/values.yaml#L45) · [Falco metrics source](https://github.com/falcosecurity/falco/blob/0.45.0/userspace/falco/falco_metrics.cpp)

Prometheus had zero Falco scrape targets and no Falco ServiceMonitor or PodMonitor existed. The repo puts the intended ServiceMonitor under `metrics.serviceMonitor`, while chart `9.2.0` reads the top-level `serviceMonitor` key. The intended 30-second scrape interval would belong to that ServiceMonitor. Falco takes a fresh snapshot for each `/metrics` request. Its separate 15-minute setting governs periodic internal metric output. Falcosidekick's direct HTTP alert path uses a separate Service. [Repository values](../apps/falco/values.yaml#L50) · [Chart ServiceMonitor template](https://github.com/falcosecurity/charts/blob/falco-9.2.0/charts/falco/templates/serviceMonitor.yaml#L1) · [Falco metric snapshots](https://github.com/falcosecurity/falco/blob/0.45.0/userspace/falco/falco_metrics.cpp#L308-L318)

Both sensors were ready at inspection time. The sensor on `registry.gentoo.lan` had 221 historical restarts and last exited with code `139`. The cause was undetermined. Runtime coverage depends on the sensor being present and healthy on each node. Dropped events, ruleset coverage, and enrichment availability also affect what Falco can report. [Falco event drops](https://falco.org/docs/troubleshooting/dropping/) · [Falco event tables](https://falco.org/docs/rules/supported-events/)
