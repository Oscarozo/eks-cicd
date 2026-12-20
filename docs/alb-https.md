# ALB and HTTPS

How users reach `my-app` over HTTPS, and where the certificate comes from.

## How it works

```mermaid
flowchart LR
    user([Users]) -- "HTTPS :443" --> alb["ALB<br/>public subnets"]
    alb -- "HTTP :8080<br/>to pod IPs" --> pods["my-app pods<br/>private subnets"]
    acm["ACM certificate"] -- "used by" --> alb
    dns["Cloudflare DNS"] -. "hostname points to" .-> alb
    lbc["AWS Load Balancer<br/>Controller"] -- "creates from<br/>the Ingress" --> alb
```

1. The hostname `lab.hospedajeysabel.lat` points to the ALB.
2. The ALB redirects HTTP to HTTPS.
3. The ALB decrypts the request and sends plain HTTP straight to a pod. This last step stays inside the VPC.

| Piece | File |
|---|---|
| Certificate | `acm/acm.tf`, hostname in `acm/acm.tfvars` |
| ALB settings | `apps/my-app/base/ingress.yml` |
| Hostname for dev | `apps/my-app/overlays/dev/ingress-host.yml` |
| Internal Service | `apps/my-app/base/service.yml` |
| Controller and its AWS permissions | `envs/dev/eks/lbc.tf` |

The setup commands are in the [README](../README.md#https-and-dns).

## The certificate

```mermaid
sequenceDiagram
    participant T as Terraform
    participant A as ACM
    participant C as Cloudflare DNS
    participant L as Load Balancer Controller

    T->>A: request a certificate for the hostname
    A-->>T: validation record (CNAME)
    Note over T,C: The record is added in Cloudflare by hand, once
    A->>C: look up the record
    Note over A: Certificate issued
    L->>A: find a certificate that matches the Ingress host
    Note over L: Adds it to the ALB's HTTPS listener
```

- **The validation record proves who controls the domain.** Keep it: ACM checks it again to renew the certificate
  automatically.
- **Git has no certificate ARN.** The controller finds the certificate by hostname, so `app_domain` in
  `acm/acm.tfvars` and the host in `ingress-host.yml` must match.
- **The private key never reaches the cluster.** ACM keeps it, so there is no TLS Secret to protect or rotate.

## Decisions

- **ALB, not NLB.** The app is plain HTTP, and the ALB handles HTTPS, redirects and routing by hostname or path. It can
  also use AWS WAF. An NLB suits non-HTTP traffic, or sits in front of a gateway running in the cluster.
- **ACM, not cert-manager.** An ALB can't read certificates from Kubernetes Secrets. cert-manager fits when TLS ends
  inside the cluster.
- **No ingress-nginx.** The project is retired, and one app doesn't need a second layer of routing.
- **The certificate has its own Terraform folder.** It survives a cluster rebuild, so it doesn't need validating again.
- **Cloudflare records are "DNS only".** Users connect straight to the ALB. If the Cloudflare proxy is ever turned on, set
  its SSL mode to **Full (strict)**. "Flexible" would cause an endless redirect.

**Tradeoffs:** traffic between the ALB and the pods isn't encrypted, which some security standards require. The DNS
records are also manual, so the hostname must be updated whenever the ALB is recreated. ExternalDNS could automate that.

## What was checked

**19 December 2026**, on the `dev-main` cluster:

| Check | Result |
|---|---|
| `https://lab.hospedajeysabel.lat/version` | 200, over TLS 1.3 |
| The same address with `http://` | 301 redirect to HTTPS |
| The ALB's own `amazonaws.com` address | 404, because only the app's hostname is routed |
| Certificate | Issued by Amazon, valid until 5 July 2027, eligible for automatic renewal |
| Rollout under traffic | 1,095 requests, none failed ([details](postmortem-rollout-downtime.md#retest-with-the-alb)) |

The app in a browser, over HTTPS:

![The version page of the app, showing v0.1.7 on a purple background](images/app-version.png)

## Moving from the NLB

Merging the change was enough: Argo CD synced it at 20:54:25 UTC. The controller deleted the NLB one second later, and
had requested the ALB and registered the pods by 20:54:30.

**The move was not zero-downtime.** The NLB was deleted before the ALB existed, a new ALB takes time to become active, and
the address changed. The length of the outage wasn't measured. To avoid one in production, do it in two steps: add the ALB
next to the NLB and move DNS, then remove the NLB once its traffic stops.

**Known issue: controller errors after the move.** Controller v2.13.4 has a bug that appears when a Service changes from
`LoadBalancer` to `ClusterIP`. It cleans up the NLB correctly, then crashes while handling the same Service, recovers and
tries again later. The app isn't affected, but the logs show `Observed a panic`, and the Service keeps the finalizer
`service.k8s.aws/resources`. A new cluster won't have the problem, because the Service starts as `ClusterIP`. In the
upstream code, v3.3.0 still has the bug and v3.4.3 doesn't.

## Troubleshooting

| Symptom | Check |
|---|---|
| The Ingress has no address | `kubectl describe ingress my-app -n my-app`. Usually the certificate isn't issued, or its hostname doesn't match |
| Certificate stuck in "Pending validation" | The validation CNAME in Cloudflare: name, target and "DNS only" |
| 404 from the ALB | The request's hostname doesn't match the Ingress host |
| 503 from the ALB | There are no pods registered: `kubectl get pods -n my-app` |
| Pods have no readiness gate | They were created before the load balancer. Run `kubectl rollout restart deployment my-app -n my-app` |
