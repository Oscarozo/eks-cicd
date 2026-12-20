# Postmortem: requests dropped during rollouts and node drains

| | |
|---|---|
| **Date** | 18 December 2026 (all times in UTC) |
| **Environment** | `dev-main`, a personal EKS project. Test traffic only, no real users |
| **Impact** | About 30 seconds of failed requests during a routine rollout |
| **Cause** | Kubernetes removed old pods before the load balancer was ready to use the new ones |
| **Status** | Fixed and retested. Retested again on 19 December 2026, after moving to an ALB |

> The incident happened with a Network Load Balancer (NLB). The app now uses an
> [Application Load Balancer (ALB)](alb-https.md). The original text is unchanged, and the new results are in
> [Retest with the ALB](#retest-with-the-alb).

## Summary

While testing how `my-app` behaves during a node drain, a simple request loop showed failures during an ordinary
`kubectl rollout restart`. The app had two replicas, health probes and a PodDisruptionBudget (PDB).

Kubernetes and the Network Load Balancer (NLB) each decide separately whether a pod is healthy, and the NLB takes
about 30 seconds longer. Kubernetes didn't wait for it. The fix makes Kubernetes wait, keeps old pods serving for a
while after they are told to stop, and runs a second copy of the controller that connects the two.

## Background: two separate health checks

```mermaid
flowchart LR
    user([Users]) --> nlb["NLB"]
    nlb -- "traffic" --> pod["my-app pod"]

    k8s["Kubernetes"] -- "readiness probe<br/>ready in about 10 s" --> pod
    nlb -- "health check<br/>3 passes, 10 s apart" --> pod

    k8s -. "pod changes" .-> lbc["AWS Load Balancer<br/>Controller"]
    lbc -- "adds and removes<br/>pod IPs" --> nlb
```

- **Kubernetes** uses its own readiness result to decide when it can stop an old pod.
- **The NLB** uses its own health check to decide when to send traffic to a new pod.
- **The AWS Load Balancer Controller** tells the NLB which pods exist. If it is down, the NLB's list goes stale.

## What happened

The failed requests come from a loop calling `/version` about twice a second, with a 2-second timeout.

| Time | Event |
|---|---|
| 17:56:58 | Rollout starts and creates the first new pod |
| 17:57:09 | Kubernetes stops the first old pod. The first new pod is only now being registered in the NLB |
| **17:57:18** | **Requests start failing** |
| 17:57:20 | Kubernetes stops the last old pod. The NLB doesn't trust either new pod yet |
| **17:57:43** | **Requests succeed again**, about 33 seconds after the first new pod was registered |
| 17:57:47 to 17:57:52 | A second, shorter gap. Its exact cause was not confirmed |

In total, 12 requests failed: 10 in the first gap and 2 in the second.

```mermaid
sequenceDiagram
    participant U as Users
    participant N as NLB
    participant O as Old pods
    participant P as New pods
    participant K as Kubernetes

    U->>N: requests
    N->>O: traffic
    K->>P: create
    P-->>K: readiness probe passes
    N->>P: starts its own health checks
    K->>O: stop, without asking the NLB
    Note over U,P: About 25 s with no usable pod, requests time out
    P-->>N: 3rd health check passes
    N->>P: traffic
```

### The node drain had the same problem

A node drain three minutes earlier (17:54) moved both pods to another node. It also evicted the only replica of the
Load Balancer Controller, so the new pods weren't registered until 17:54:32, 19 seconds after the last old pod was told
to stop. Adding 30 seconds of health checks gives an **estimated** 50 seconds of downtime. The request log for that
period was not kept, so this is not a measurement.

## Root causes

1. **Kubernetes didn't wait for the NLB.** Passing the readiness probe was enough to let a rollout or drain continue.
2. **Old pods stopped immediately.** The NLB needs time to stop sending traffic to a pod after it is removed. The first
   failure came while one old pod was still running, which suggests the NLB was still using the pod that had stopped.
3. **The controller was a single point of failure.** With one replica, draining its node paused all NLB updates.

**Why the PDB didn't help:** a PDB limits how many pods an eviction can take down, but it counts pods that *Kubernetes*
considers Ready. It also doesn't apply to rollouts.

## The fix

| Change | File | Effect |
|---|---|---|
| Pod readiness gate | `apps/my-app/base/namespace.yml` | A new pod is Ready only once the NLB reports it healthy |
| 60 s `preStop` sleep, 90 s grace period | `apps/my-app/base/deployment.yml` | An old pod keeps serving while the NLB stops using it |
| Two controller replicas and a PDB | `envs/dev/eks/lbc.tf` | A drain can't evict both at once |

```mermaid
sequenceDiagram
    participant U as Users
    participant N as NLB
    participant O as Old pod
    participant P as New pod
    participant K as Kubernetes

    U->>N: requests
    N->>O: traffic
    K->>P: create
    P-->>K: readiness probe passes
    Note over K: Gate not passed yet, keep the old pod
    N->>P: 3 health checks pass
    N-->>K: target healthy, reported by the controller
    N->>P: traffic
    K->>O: stop
    Note over N,O: preStop, the old pod serves for 60 s more<br/>while the NLB stops using it
    O->>O: shuts down
```

The PDB now protects drains as intended too, because "Ready" includes the NLB's view.

## Verification

The rollout and both node drains were repeated with the same kind of request loop, with no failed requests.
The cluster events show each part working:

- **Readiness gate:** one new pod passed its own probe at 18:42:11, but only became Ready at 18:42:46, when the NLB
  reported it healthy. Kubernetes stopped an old pod only then. Before the fix, it didn't wait for those 35 seconds.
- **PDB:** in the second drain, the second pod was evicted 71 seconds after the first.
- **`preStop`:** in the same drain, a different controller replica had to take over, so the first pod was only removed
  from the NLB 39 seconds after it was told to stop. The 60-second sleep covered that delay.

**The cost:** rollouts are slower. Each new pod now takes about 45 seconds to become Ready, instead of about 10.

## Retest with the ALB

On 19 December 2026 the NLB was replaced by an ALB with HTTPS. The fix doesn't depend on the type of load balancer, but
the health check settings and the deregistration delay changed, so the rollout was tested again.

**Method:** `kubectl rollout restart` while three loops called `https://lab.hospedajeysabel.lat/version`, with a 2-second
timeout. Two opened a new connection for each request, and one reused its connection. Traffic continued until the old
pods were completely gone.

**Result: 1,095 requests in 2 min 25 s, no failures.** The slowest took 0.7 seconds, measured from a laptop outside AWS.

| Time (UTC) | Event |
|---|---|
| 21:05:57 | First new pod created |
| 21:06:08 | Its own readiness probe passes |
| 21:06:28 | The ALB reports it healthy, so it becomes Ready. Only now is the first old pod told to stop |
| 21:07:00 | The second new pod becomes Ready, and the second old pod is told to stop |
| 21:08:00 | Both old pods are gone |

| | NLB | ALB |
|---|---|---|
| Health checks needed | 3 passes, 10 s apart | 2 passes, 10 s apart |
| New pod becomes Ready after | About 45 s | About 31 s |

The old pods left the ALB about 30 seconds after they were told to stop, and kept serving for 60. That leaves about
30 seconds of margin.

**A real release behaved the same.** Later that day, `v0.1.6` was released through the whole pipeline while the same three
loops ran: 2,593 requests, no failures. It took 4 min 48 s from merging the pull request to both new pods serving.

**Not retested:** node drains, and losing a controller replica during a rollout.

**What the test also showed:** before it, the running pods had no readiness gate. The controller only adds the gate when a
pod is created, and only if the load balancer setup already exists. On a new cluster, the pods are created first. One
`kubectl rollout restart` after the first deployment fixes it.

## Lessons learned

- **"Healthy" depends on who you ask.** What matters to users is the load balancer's view, not only the pod's.
- **A PDB is not a zero-downtime guarantee.** It is only as good as the readiness signal it relies on.
- **Test with traffic.** The pods became Ready as expected. The request loop is what exposed the problem.
- **Cluster add-ons need availability too.** The app had two replicas, but the controller it relied on had one.

## Follow-ups

- [ ] **Add monitoring:** an external check on `/healthz` with an alert. This problem was found by hand.
- [ ] **Keep the controller replicas on different nodes.** After the drains, both ended up on the same one, because the
      default rule is only a preference. Losing that node would pause NLB updates again.
- [ ] **Tune the 60-second `preStop`.** It is a cautious starting value. With the ALB, pods finished deregistering in about
      30 seconds, so it could be shorter.
- [ ] **Alert on pods without a readiness gate.** If the controller is down when a pod is created, the pod starts
      without one and nothing blocks it. The same happens on the first deployment to a new cluster, as seen in the retest.
- [ ] **Repeat the node drain test with the ALB.** Only the rollout was retested.
- [ ] **Use more than one AZ in production.** This environment uses one to save cost, so it would not survive an AZ failure.
