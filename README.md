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
        gha["GitHub Actions<br/>build.yaml"]
        gitops["eks-cicd<br/>(this repo)"]
    end

    subgraph AWS["AWS (us-east-1)"]
        iam["IAM role github-actions<br/>(OIDC trust)"]
        ecr[("ECR<br/>oscarozo/example-cicd-app")]

        subgraph VPC
            nlb["NLB :8080<br/>(public subnets)"]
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
    lbc -- "creates / registers pod IPs" --> nlb

    user -- "HTTP :8080" --> nlb
    nlb -- "TCP to pod IPs" --> pods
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
    App->>GHA: trigger build.yaml
    GHA->>GHA: assume IAM role via OIDC
    GHA->>App: create and push tag v0.1.N+1
    GHA->>ECR: build and push image :v0.1.N+1
    loop periodically
        IU->>ECR: list tags (semver, vX.Y.Z only)
    end
    IU->>Repo: commit newTag: v0.1.N+1 to my-app/kustomization.yaml
    loop every ~3 min
        Argo->>Repo: poll for changes
    end
    Argo->>K8s: rolling update to :v0.1.N+1
    Note over K8s: NLB sends traffic to new pods<br/>once /healthz passes
```

## How Argo CD finds the app ("app of apps")

```mermaid
flowchart TD
    root["Application apps-dev<br/>(applied once by hand)"]
    apps["envs/dev/manifests/apps/"]
    myapp["Application my-app"]
    iu["ImageUpdater my-app"]
    overlay["envs/dev/manifests/my-app/<br/>kustomization.yaml<br/>namespace, replicas, image tag"]
    base["envs/manifests-base/<br/>deployment, service, namespace"]
    res["Namespace my-app<br/>Deployment my-app<br/>Service my-app (NLB)"]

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
| `iam/` | GitHub OIDC provider + `github-actions` role (push to this app's ECR repo only; trusted for any branch of the app repo) |
| `ecr/` | ECR repositories, one per app, with a lifecycle rule keeping the last 30 tagged images |
| `envs/dev/vpc/` | VPC, public/private subnets, single NAT gateway |
| `envs/dev/eks/` | EKS cluster, node group, Pod Identity, AWS Load Balancer Controller, Argo CD, Image Updater |
| `envs/manifests-base/` | Base Kubernetes manifests for the app |
| `envs/dev/manifests/my-app/` | Dev overlay (namespace, replicas, image tag updated by the Image Updater) |
| `envs/dev/manifests/apps/` | Argo CD `Application` and `ImageUpdater` resources, deployed by the root app |

Shared values: `global.tfvars` (for `s3`, `iam`, `ecr`) and `envs/dev/dev.tfvars` (for `vpc`, `eks`).

## Setup order

1. `s3` → `iam` → `ecr` (global, once)
2. `envs/dev/vpc` → `envs/dev/eks`
3. Create the Argo CD repository secret (see below)
4. Create the root Argo CD Application `apps-dev` (see below)

After that, Argo CD manages everything under `envs/dev/manifests/`.

### Manual step: repository secret and root Application

Terraform installs Argo CD but **does not** create these two resources. They have to be applied by hand with
`kubectl` once the cluster is up, using manifests like the ones below. They are kept **outside this repo**
because the secret holds a private key, and the root Application is what bootstraps Argo CD to read this repo.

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

**2. Root Application (app of apps).** Points Argo CD at `envs/dev/manifests/apps`. Every Application and
ImageUpdater in that folder is then created automatically (e.g. `application.yml`):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: apps-dev
  namespace: argocd
  finalizers:
  - resources-finalizer.argocd.argoproj.io/foreground
spec:
  project: default
  source:
    repoURL: git@github.com:Oscarozo/eks-cicd.git
    targetRevision: HEAD
    path: envs/dev/manifests/apps
  destination:
    server: https://kubernetes.default.svc
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
      allowEmpty: false
    syncOptions:
    - Validate=true
    - CreateNamespace=false
    - PrunePropagationPolicy=foreground
    - PruneLast=true
```

Apply both, secret first:

```bash
kubectl apply -f repo-secret.yml
kubectl apply -f application.yml
```

Check Argo CD's UI → Settings → Repositories: the connection should show **Successful**.

> If the cluster is recreated (e.g. `terraform destroy` + `apply` of `envs/dev/eks`), these two resources
> must be applied again.

> The Image Updater commits to `main` in this repo on every release, so always `git pull` before making changes.
