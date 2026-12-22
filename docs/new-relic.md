# Monitoring with New Relic

New Relic watches the project at two levels: the **cluster** (nodes, pods, events, logs) and the **app** (requests, errors,
response times). Each level has its own agent.

## How it works

```mermaid
flowchart LR
    subgraph EKS["EKS cluster dev-main"]
        bundle["Cluster agents<br/>namespace newrelic"]
        pods["my-app pods<br/>with the Python agent"]
        hook["Metadata injection"]
    end

    bundle -- "reads nodes, pods,<br/>events and logs" --> pods
    hook -- "adds cluster and<br/>pod names" --> pods
    bundle -- "metrics, events, logs" --> nr["New Relic"]
    pods -- "transactions, errors" --> nr
```

| Piece | Where |
|---|---|
| Cluster agents (`nri-bundle` Helm chart) | `envs/dev/new-relic/new-relic.tf`, settings in `envs/dev/new-relic/values/new-relic.yml` |
| App agent settings | `apps/my-app/base/deployment.yml` |
| App name for dev (`my-app-dev`) | `apps/my-app/overlays/dev/new-relic.yml` |
| App agent itself | `Dockerfile`, `requirements.txt` and `app.py` in `example-cicd-app` |
| License key Secrets (both namespaces) | `newrelic-license-secret.yml`, kept outside this repo next to `repo-secret.yml` |

## Setting it up

The cluster agents have their own Terraform folder, applied after `envs/dev/eks` and after Argo CD has created the
`my-app` namespace:

1. Create a key in New Relic under **API keys**, with type **Ingest - License**.
2. Apply the Secret manifest, filling in the key from the shell with `envsubst`. It creates the `newrelic` namespace and
   the `newrelic-license` Secret in `newrelic` and `my-app`.
3. Restart `my-app`, because its pods only read the key at startup.
4. Apply `envs/dev/new-relic`.

The exact commands are in the [README](../README.md#new-relic-license-key). To tear down, destroy `envs/dev/new-relic`
before `envs/dev/eks`.

## The cluster

| Part of the chart | What it sends |
|---|---|
| `newrelic-infrastructure` | CPU, memory, disk and network of nodes, pods and containers |
| `kube-state-metrics` | State of deployments, pods and HPAs |
| `nri-kube-events` | Kubernetes events, such as failed probes and scaling |
| `newrelic-logging` | Logs of every pod |
| `nri-metadata-injection` | Nothing. It adds the cluster and pod names to new pods, which links the app to the cluster |

## The app

`example-cicd-app` is now a small demo shop, so there is something worth measuring:

| Transaction | Responses that are not failures |
|---|---|
| `POST /login` | 400, 401 |
| `GET /products`, `GET /products/<int:product_id>` | 404 |
| `GET /cart`, `POST /cart` | 400, 404, 409 |
| `POST /checkout` | 400, 401 |
| `GET /version` | |

- **Transactions are named after the endpoint.** By default, New Relic would show the Python function name.
- **A wrong password or an unknown product isn't an error.** Only a real failure counts, such as a checkout that ends in
  a 500.
- **`/healthz` isn't reported.** The probes and the load balancer call it all day, which would hide real traffic and make
  the success rate look better than it is.

## Decisions

- **The license key is added by hand.** It never reaches Git, the Terraform state or the image.
- **The cluster agents are in their own Terraform folder, not in `envs/dev/eks`.** The agents can't start without the
  license key Secret, and that Secret can only be created once the cluster exists. Inside `envs/dev/eks`, `terraform
  apply` waited 5 minutes for agents that couldn't start, then failed. As a separate step, the Secret is always there
  first. The folder finds the cluster by name (`dev-main`), so it doesn't read the `eks` state.
- **The Secret manifest has a placeholder, not the key.** `${NEW_RELIC_LICENSE_KEY}` is filled in by `envsubst` at apply
  time, from a variable read with `read -s`, so the key isn't in the file, on screen or in the shell history.
- **The key is optional for the app.** Without it, the pods still start and serve traffic, just unmonitored. A monitoring
  problem shouldn't take the app down.
- **Only the cluster agent sends logs.** The app agent can do it too, but then every line would arrive twice.
- **Low data mode is on,** to stay inside New Relic's free data allowance.
- **No control plane metrics.** AWS runs the EKS control plane, so there is nothing to collect on the nodes.
- **The region is set to US.** The chart can't work it out from a Secret created by hand.

**Tradeoff:** the same key is in two Secrets, one per namespace, so rotating it means updating both. External Secrets
Operator with AWS Secrets Manager would keep a single copy.

## What was checked

**19 December 2026**, with the app on `v0.1.7`:

| Check | Result |
|---|---|
| Cluster agents | All 8 pods running, and `dev-main` visible in New Relic |
| App agent | `my-app-dev` visible in APM, with transactions named after the endpoints |
| Shop traffic | About 1,700 requests in two one-minute runs. No 5xx responses in the first, the only one broken down by status |
| What gets reported (local test) | A failed checkout is an error. A 401 and a 404 aren't. `/healthz` is ignored |
| Memory per app pod | 87 MiB of the 256 MiB limit, up from 63 MiB without the agent |

**22 December 2026**, after moving the cluster agents to `envs/dev/new-relic` on a new cluster:

| Check | Result |
|---|---|
| Helm release | `newrelic-bundle` (`nri-bundle` 9.0.5) `deployed`, and in the `envs/dev/new-relic` state |
| Cluster agents | All 8 pods running and ready, no restarts |
| Secrets | `newrelic-license` in `newrelic` and `my-app`, each with a 40-character key ending in `NRAL` |

## What it looks like in New Relic

Taken on 19 December 2026, after the two traffic runs.

**The cluster.** Each hexagon is a pod, grouped by namespace, and green means healthy. `my-app` shows four pods because the
time range includes the `v0.1.7` rollout, when two old pods were replaced.

![New Relic Kubernetes view of dev-main, with every pod green](images/newrelic-cluster.png)

**The app.** Responses take about 2.3 ms on average, measured inside the app, so network time isn't included. The Apdex
score, which rates how satisfied users would be with the response times, is a perfect 1.

![APM summary of my-app-dev, with response time and Apdex](images/newrelic-apm-summary.png)

**Throughput, errors and transactions.** The peak is the test traffic. The error rate stays at 0%, even though the traffic
included wrong passwords and unknown products.

![APM throughput, error rate and the five slowest transactions](images/newrelic-apm-transactions.png)

## Useful queries

Requests, error rate and response time per endpoint:

```sql
SELECT count(*), percentage(count(*), WHERE error IS true) AS 'error %', average(duration * 1000) AS 'avg ms'
FROM Transaction WHERE appName = 'my-app-dev' FACET name SINCE 30 minutes ago
```

Pods seen in each namespace:

```sql
SELECT uniqueCount(podName) FROM K8sPodSample WHERE clusterName = 'dev-main' FACET namespaceName
```

## Not done yet: service levels

A service level sets a target, such as "99.5% of checkouts succeed", and tracks how much failure is still allowed (the
error budget). The shop was built with this in mind:

1. **Steady traffic.** Run a small load generator. A success rate means little with only a few requests.
2. **Targets.** A starting point is 99.9% for login, products and cart, and 99.5% for checkout. They can be written in
   Terraform, which needs a New Relic **User** key instead of the license key.
3. **A failure test.** Set `CHECKOUT_ERROR_RATE` on the pods, watch the service level drop, then roll back. Check how the
   Image Updater reacts first: it looks for the newest tag, so it may undo a rollback made in Git.

## Troubleshooting

| Symptom | Check |
|---|---|
| `my-app-dev` isn't in APM | It needs traffic first. Then check the Secret: `kubectl get secret newrelic-license -n my-app` |
| The Secret was added later | Restart the pods, because they only read it at startup: `kubectl rollout restart deployment my-app -n my-app` |
| Cluster agents stuck in `CreateContainerConfigError` | The Secret is missing in the `newrelic` namespace |
| Agents in `CrashLoopBackOff` with `invalid license`, logging gets `403` | The Secret holds something other than the key. A real one is 40 characters and ends in `NRAL`. If it holds the text `${NEW_RELIC_LICENSE_KEY}`, the manifest was applied without `envsubst`. Apply it again as in the README, then `kubectl rollout restart deployment,daemonset -n newrelic` |
| `terraform apply` hangs for 5 minutes, then fails | The agents aren't becoming ready. Check `kubectl get pods -n newrelic` and the logs of the failing container |
| `cannot re-use a name that is still in use` | An earlier failed install is still in Helm but not in the Terraform state. Run `helm uninstall newrelic-bundle -n newrelic`, then apply again. The Secret and the namespace stay |
| The key is right but nothing arrives | The region. Keys that start with `eu` need `region: EU` in `values/new-relic.yml` |
