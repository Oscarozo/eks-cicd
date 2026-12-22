# eks-cicd

Infrastructure (Terraform) and GitOps manifests (Argo CD + Kustomize) for deploying
[example-cicd-app](https://github.com/Oscarozo/example-cicd-app) to Amazon EKS.

Every push to the app's `main` branch builds a new versioned image, and the new version is deployed to the
cluster automatically. Nobody edits manifests by hand.

## Architecture

```mermaid
flowchart LR
    dev([Developer])
    user([Users])

    subgraph GH[GitHub]
        app["example-cicd-app<br/>(app code)"]
        gha["GitHub Actions<br/>build.yml"]
        gitops["eks-cicd<br/>(this repo)"]
    end

    subgraph AWS["AWS (us-east-1)"]
        iam["IAM role github-actions<br/>(OIDC trust)"]
        acm["ACM certificate"]
        ecr[("ECR<br/>oscarozo/example-cicd-app")]

        subgraph VPC
            alb["ALB :443<br/>(public subnets)"]
            nat["NAT gateway"]

            subgraph EKS["EKS cluster dev-main (private subnets)"]
                argocd["Argo CD"]
                updater["Argo CD Image Updater"]
                lbc["AWS Load Balancer Controller"]
                pods["my-app pods x2"]
            end
        end
    end

    dev -- "git push" --> app
    app -- "push to main" --> gha
    gha -- "OIDC token" --> iam
    gha -- "docker push vX.Y.Z" --> ecr
    gha -- "git tag vX.Y.Z" --> app

    updater -- "list tags (Pod Identity)" --> ecr
    updater -- "commit newTag (deploy key)" --> gitops
    argocd -- "pull manifests (deploy key)" --> gitops
    argocd -- "sync" --> pods
    pods -- "pull image (node role, via NAT)" --> ecr
    lbc -- "creates / registers pod IPs" --> alb
    acm -- "TLS certificate" --> alb

    pods -- "transactions (APM agent)" --> nr["New Relic"]
    EKS -- "metrics, events, logs" --> nr

    user -- "HTTPS :443" --> alb
    alb -- "HTTP to pod IPs" --> pods
```

## Release flow

```mermaid
sequenceDiagram
    autonumber
    actor Dev as Developer
    participant App as example-cicd-app
    participant GHA as GitHub Actions
    participant ECR as Amazon ECR
    participant IU as Image Updater
    participant Repo as eks-cicd
    participant Argo as Argo CD
    participant K8s as my-app pods

    Dev->>App: push to main
    App->>GHA: trigger build.yml
    GHA->>GHA: assume IAM role via OIDC
    GHA->>App: create and push tag v0.1.N+1
    GHA->>ECR: build and push image :v0.1.N+1
    loop periodically
        IU->>ECR: list tags (semver, vX.Y.Z only)
    end
    IU->>Repo: commit newTag: v0.1.N+1 to my-app/kustomization.yml
    loop every ~3 min
        Argo->>Repo: poll for changes
    end
    Argo->>K8s: rolling update to :v0.1.N+1
    Note over K8s: ALB sends traffic to new pods<br/>once /healthz passes
```

## How Argo CD finds the app ("app of apps")

```mermaid
flowchart TD
    root["Application apps-dev<br/>argocd/bootstrap/dev.yml<br/>(applied once by hand)"]
    apps["argocd/dev/"]
    myapp["Application my-app"]
    iu["ImageUpdater my-app"]
    overlay["apps/my-app/overlays/dev/<br/>kustomization.yml<br/>namespace, image tag"]
    base["apps/my-app/base/<br/>deployment, service, ingress,<br/>namespace, hpa, pdb"]
    res["Namespace my-app<br/>Deployment my-app<br/>Service my-app<br/>Ingress my-app (ALB)"]

    root --> apps
    apps --> myapp
    apps --> iu
    myapp --> overlay
    overlay -- "resources" --> base
    overlay -- "kustomize build" --> res
    iu -. "updates newTag" .-> overlay
```

## Repository layout

| Path | What it is |
|---|---|
| `s3/` | S3 bucket for Terraform remote state (uses **local** state, keep `terraform.tfstate` backed up) |
| `iam/` | GitHub OIDC provider + `github-actions` role (push to this app's ECR repo only; trusted only for the app repo's `main` branch) |
| `ecr/` | ECR repositories, one per app, with a lifecycle rule keeping the last 30 tagged images |
| `acm/` | HTTPS certificate for the app's hostname, validated through a DNS record in Cloudflare |
| `envs/dev/vpc/` | VPC, public/private subnets, single NAT gateway |
| `envs/dev/eks/` | EKS cluster, node group, Pod Identity, AWS Load Balancer Controller, Argo CD, Image Updater |
| `envs/dev/new-relic/` | New Relic cluster agents, applied after the license key Secret exists |
| `apps/my-app/base/` | Kubernetes manifests shared by every environment |
| `apps/my-app/overlays/dev/` | What is specific to dev (namespace, hostname, APM name, image tag updated by the Image Updater) |
| `argocd/bootstrap/dev.yml` | Root Application for dev, applied once by hand |
| `argocd/dev/` | Argo CD `Application` and `ImageUpdater` resources, deployed by the root app |
| `docs/` | One page per topic: [GitOps structure](docs/gitops-structure.md), [autoscaling](docs/autoscaling.md), [ALB and HTTPS](docs/alb-https.md), [monitoring](docs/new-relic.md), [CI checks](docs/ci-checks.md), [rollout postmortem](docs/postmortem-rollout-downtime.md) |

Shared values: `global.tfvars` (for `s3`, `iam`, `ecr`, `acm`) and `envs/dev/dev.tfvars` (for `vpc`, `eks`, `new-relic`).

## Setup order

1. `s3` → `iam` → `ecr` → `acm` (global, once; `acm` also needs a DNS record, see below)
2. `envs/dev/vpc` → `envs/dev/eks`
3. Create the Argo CD repository secret (see below)
4. Create the root Argo CD Application `apps-dev` (see below)
5. Create the New Relic license key Secrets, then apply `envs/dev/new-relic`, see
   [New Relic license key](#new-relic-license-key)
6. Point the hostname to the new load balancer (see below)

After that, Argo CD manages everything under `argocd/dev/` and `apps/`.

### Manual step: repository secret and root Application

Terraform installs Argo CD but **does not** create these two resources. They have to be applied by hand with
`kubectl` once the cluster is up. The secret is kept **outside this repo** because it holds a private key. The root
Application is in this repo, but Argo CD can't read the repo until both exist.

**1. Repository secret.** Lets Argo CD clone this repo and lets the Image Updater push tag updates to it.

```bash
# Generate a key just for this repo (no passphrase)
ssh-keygen -t ed25519 -C "argocd-eks-cicd" -N "" -f ~/.ssh/argocd-eks-cicd
```

Add `~/.ssh/argocd-eks-cicd.pub` in GitHub → this repo → Settings → Deploy keys, with **Allow write access**
checked. Then create the secret (e.g. `repo-secret.yml`):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: eks-cicd-repo
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository   # Argo CD only picks up secrets with this label
type: Opaque
stringData:
  type: git
  url: git@github.com:Oscarozo/eks-cicd.git      # must match the repoURL of the Applications
  sshPrivateKey: |
    -----BEGIN OPENSSH PRIVATE KEY-----
    <contents of ~/.ssh/argocd-eks-cicd>
    -----END OPENSSH PRIVATE KEY-----
  insecure: "false"
  enableLfs: "true"
```

> ⚠️ Never commit this file with the real key in it.

**2. Root Application (app of apps).** [`argocd/bootstrap/dev.yml`](argocd/bootstrap/dev.yml) points Argo CD at
`argocd/dev`. Every Application and ImageUpdater in that folder is then created automatically.

Apply both, secret first:

```bash
kubectl apply -f repo-secret.yml   # kept outside this repo
kubectl apply -f argocd/bootstrap/dev.yml
```

Check Argo CD's UI → Settings → Repositories: the connection should show **Successful**.

> If the cluster is recreated (e.g. `terraform destroy` + `apply` of `envs/dev/eks`), these two resources
> must be applied again.

### New Relic license key

The New Relic agents are installed by `envs/dev/new-relic`, a separate folder from `envs/dev/eks`: the agents can't start
until the license key Secret exists, and that Secret can only be created once the cluster is up. The key is added by hand
so it never ends up in Git or in the Terraform state.

Create the key in New Relic under **API keys**, with type **Ingest - License**. The Secret is needed in two namespaces,
because pods can't read Secrets from other namespaces: `newrelic` for the cluster agents and `my-app` for the app's own
agent (APM). Both are in `newrelic-license-secret.yml`, kept outside this repo next to `repo-secret.yml`. Its placeholder
is filled in from your shell, so the key isn't shown or saved in the shell history. Run this once Argo CD has created the
`my-app` namespace:

```bash
printf 'License key: '; read -rs NEW_RELIC_LICENSE_KEY; echo; export NEW_RELIC_LICENSE_KEY
envsubst '${NEW_RELIC_LICENSE_KEY}' < newrelic-license-secret.yml | kubectl apply -f -
unset NEW_RELIC_LICENSE_KEY
kubectl rollout restart deployment my-app -n my-app   # pods only read the key when they start
```

Then install the agents:

```bash
terraform -chdir=envs/dev/new-relic init -backend-config=../state.config
terraform -chdir=envs/dev/new-relic apply -var-file=../dev.tfvars
```

> Before destroying `envs/dev/eks`, destroy `envs/dev/new-relic` first, because it needs the cluster to uninstall the
> agents.

### HTTPS and DNS

The AWS Load Balancer Controller creates an ALB from [`ingress.yml`](apps/my-app/base/ingress.yml). The ALB redirects
HTTP to HTTPS, ends TLS with the ACM certificate that matches the Ingress host, and sends plain HTTP to the pods.

DNS is in Cloudflare, so two records are added there by hand. Set both to **DNS only**:

| Record | Points to | When |
|---|---|---|
| Validation CNAME | `terraform -chdir=acm output validation_record` | Once. Keep it, because ACM also uses it for renewals |
| CNAME for the app's hostname | `kubectl get ingress my-app -n my-app` (ADDRESS) | Every time the load balancer is recreated |

The certificate must show **Issued** in ACM before the app is deployed. Until then the controller can't create the ALB.

```bash
terraform -chdir=acm init -backend-config=../state.config
terraform -chdir=acm apply -var-file=../global.tfvars -var-file=acm.tfvars
```

> Before destroying the cluster, delete the `apps-dev` Application and wait for the ALB to disappear. Terraform doesn't
> know about the ALB, and a leftover one keeps costing money and blocks deleting the VPC.

> The Image Updater commits to `main` in this repo on every release, so always `git pull` before making changes.
