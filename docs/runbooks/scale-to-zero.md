# Scale to zero

Run the kubectl commands on the control plane. A zero replica count is healthy for these workloads.

| Workload | Wakes on | Idle period | Awake replicas |
| --- | --- | --- | --- |
| pgAdmin | Tailscale | 15 min | 1 |
| Website | HTTP | 60 min | 2 |
| Chess | HTTP | 30 min | 2 |
| Programming Club web | HTTP on either hostname | 30 min | 1 |
| Grafana | Tailscale or LAN UI/API | 30 min | 1 |
| Argo CD server | Tailscale | 30 min | 1 |
| Dedup pipeline | Unacknowledged JetStream work | 5 min | 1 |
| Dedup graph | Collection/API requests or running pipeline | 30 min | 1 |
| Dedup Neo4j | Same as graph | 35 min | 1 |

## HTTP traffic

The Sablier process runs in `pgadmin/pgadmin-wake`. Each local `http-wake` proxy
first requests a fixed session from the internal Caddy listener in that pod.
The original request stays at the local proxy until Sablier reports a ready
Service endpoint. The first routed replica can serve requests while the second
starts. Network policies limit the listeners by source namespace and pod.
The local proxies have no Kubernetes API token. Keep port 10000 private.

The timer is renewed by requests. A crawler can keep a public site running.
A long-lived stream or a background Chess analysis alone won't extend the
timer. Chess can resume queued work when it wakes. Programming Club retains
its read-only proxy, queue and direct Reverb routes.

Grafana uses `emptyDir`. Its sidecars provision dashboards and data sources on
every start. Store permanent changes in Git. Sessions and UI-only edits can
disappear when the pod stops. The LAN `/metrics` path and ServiceMonitor use
the backend directly. Prometheus and Alertmanager continue running.

Argo CD's controller, repository server and image updater stay up. Kubernetes
API access works even if the UI is asleep. The Argo CD installation itself
is managed outside this repository. After reinstalling the server, restore
its opt-in label before using the Tailscale route.

```sh
kubectl -n argocd label deployment argocd-server sablierapp.dev/enable=true --overwrite
```

## Dedup

KEDA watches only `dedup`. Every five seconds the operator reads NATS monitoring
on port 8222. The work stream keeps a message until it is acknowledged, so
its depth includes queued and in-flight work across 128 durable consumers.
The scaler selects the account, stream name and WorkQueue retention explicitly.
If the lookup fails, investigate the metric before treating the queue as idle.
The HPA can show an unknown target at zero while KEDA handles activation.

The pipeline's native sidecar starts Neo4j, then graph, before the worker
starts. It renews both sessions every minute. The graph init container checks
Bolt from its own pod before migrations. The database PVC is retained on
scale-down. Requests for `/api/collections` and `/v1` use the same session
listener. Static pages, session checks, the outbox and the result processor
stay available independently.

## Diagnose a failed wake

```sh
kubectl get deploy,sts -A -l sablierapp.dev/enable=true
kubectl get deploy -A -l app.kubernetes.io/name=http-wake
kubectl -n pgadmin logs deployment/pgadmin-wake -c sablier --tail=40
kubectl -n dedup describe scaledobject pipeline
kubectl -n dedup get deploy pipeline graph
kubectl -n dedup get sts neo4j
kubectl -n keda logs deployment/keda-operator --tail=40
kubectl -n dedup logs deployment/pipeline -c graph-session --tail=10
```

Check that Argo CD ignores only the managed replica counts and respects those
exceptions during sync. The external Git repositories still supply the app
images. Their workload and route patches live in `clusters/gentoo/apps`.

To test the worker without publishing a message, use
[KEDA forced activation](https://keda.sh/docs/2.21/concepts/scaling-deployments/).
Remove the temporary annotation even if the rollout fails.

```sh
(
  set -e
  kubectl -n dedup annotate scaledobject pipeline autoscaling.keda.sh/force-activation=true --overwrite
  trap 'kubectl -n dedup annotate scaledobject pipeline autoscaling.keda.sh/force-activation-' EXIT
  kubectl -n dedup wait --for=jsonpath='{.spec.replicas}'=1 deployment/pipeline --timeout=60s
  kubectl -n dedup rollout status deployment/pipeline --timeout=3m
)
```

If the shared proxy is unavailable, recover Argo CD through the control plane
while repairing the proxy. Keep the port forward on loopback.

```sh
kubectl -n argocd scale deployment/argocd-server --replicas=1
kubectl -n argocd port-forward service/argocd-server 8080:80
```
