# Autoscaling with the HPA

`my-app` runs between 2 and 6 pods. A HorizontalPodAutoscaler (HPA) picks the number based on CPU usage.

## How it works

```mermaid
flowchart LR
    pods["my-app pods"] -- "CPU usage" --> ms["metrics-server"]
    ms --> hpa["HPA<br/>target 70%<br/>2 to 6 pods"]
    hpa -- "sets replicas" --> dep["Deployment"]
    dep -- "adds or removes" --> pods
```

| Piece | File |
|---|---|
| metrics-server (EKS add-on) | `envs/dev/eks/metrics-server.tf` |
| HPA | `apps/my-app/base/hpa.yml` |
| CPU request | `apps/my-app/base/deployment.yml` |

The target is a percentage of the CPU **request**, not of the node or of a limit. With a request of 100m and a target of
70%, the HPA adds pods when the average goes above about 70m per pod.

## Decisions

- **CPU request of 100m.** The first value, 50m, would have added pods at only 35m. The app uses little CPU (about
  0.17 ms per request in a local test), so a much higher request would rarely trigger scaling.
- **No `replicas` in Git.** With `selfHeal` on, Argo CD would keep resetting the count to the value in Git.
- **70%, not higher.** A new pod takes about 45 seconds to become Ready, because it waits for the load balancer's health
  check (see the [postmortem](postmortem-rollout-downtime.md)). The running pods need spare capacity until then.
- **No node autoscaler.** Six pods request 600m of CPU in total, which fits on the two existing nodes. Cluster Autoscaler
  or Karpenter would be needed if the maximum could outgrow them.

## Load test

**18 December 2026** (times in UTC). Pods in the cluster called `/version` in a loop.

| Time | Pods | Reason reported by the HPA |
|---|---|---|
| 20:14:28 | 2 to 4 | CPU above target |
| 20:14:43 | 4 to 6 | CPU above target |
| 20:22:13 | 6 to 2 | All metrics below target, after the load stopped |

- **Scaling up was fast:** the HPA went from 2 to 6 in 15 seconds. The new pods still needed time to become Ready.
- **Scaling down is slow on purpose:** by default, the HPA waits 5 minutes so that short dips don't remove pods.

### Run it again

```bash
kubectl get hpa my-app -n my-app -w      # in another terminal

kubectl create deployment load --image=busybox --replicas=3 -- \
  sh -c 'while true; do wget -q -O /dev/null http://my-app.my-app:8080/version; done'

kubectl scale deployment load --replicas=8   # if CPU stays under 70%
kubectl delete deployment load               # when finished
```
