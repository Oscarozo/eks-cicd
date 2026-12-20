# GitOps structure: Kustomize and Argo CD

How the Kubernetes manifests in this repo are organised, and how Argo CD turns them into running apps.

## Layout

```text
apps/                         what each app is made of
  my-app/
    base/                     shared by every environment
      deployment.yml  hpa.yml  ingress.yml  namespace.yml  pdb.yml  service.yml
      kustomization.yml       lists the files above
    overlays/
      dev/
        kustomization.yml     base + what is specific to dev (image tag)
        ingress-host.yml      hostname for dev
        new-relic.yml         app name in New Relic for dev

argocd/                       what Argo CD deploys, and where
  bootstrap/
    dev.yml                   root Application, applied once by hand
  dev/
    my-app.yml                Application: deploy apps/my-app/overlays/dev
    my-app-image-updater.yml  ImageUpdater: keep the image tag up to date
```

Terraform stays in `s3/`, `iam/`, `ecr/`, `acm/` and `envs/dev/`.

## How it works

```mermaid
flowchart LR
    root["apps-dev<br/>argocd/bootstrap/dev.yml"] -- "watches" --> dir["argocd/dev/"]
    dir -- "creates" --> app["Application<br/>my-app"]
    dir -- "creates" --> iu["ImageUpdater<br/>my-app"]
    app -- "builds" --> overlay["apps/my-app/overlays/dev"]
    overlay -- "starts from" --> base["apps/my-app/base"]
    app -- "applies the result" --> cluster[("EKS cluster")]
    iu -- "commits newTag" --> overlay
```

Two separate ideas are combined here:

- **Kustomize base and overlays** decide *what* gets deployed. The base defines the app once. Each overlay points to
  the base and holds only the differences for one environment.
- **App of apps** decides *which* apps a cluster runs. One root Application creates all the others, so a new app is
  added with a commit instead of a manual `kubectl apply`.

To see exactly what Argo CD will apply:

```bash
kubectl kustomize apps/my-app/overlays/dev
```

## What it looks like in Argo CD

The first two were taken on 18 December 2026, after the `v0.1.5` release. The third is from 19 December, after `v0.1.7`.

**Both Applications.** Each one shows the folder it reads: `argocd/dev` and `apps/my-app/overlays/dev`.

![Argo CD applications list, with apps-dev and my-app healthy and synced](images/argocd-applications.png)

**The root Application, `apps-dev`.** It creates the `my-app` Application and its ImageUpdater. Its last sync is an older
commit than `main` because the newer commits didn't change anything in its folder.

![apps-dev resource tree, with an ImageUpdater and an Application](images/argocd-apps-dev.png)

**The app, `my-app`.** Everything from the base, deployed by the Image Updater's commit. The older ReplicaSets have no pods
and are kept as rollout history.

![my-app resource tree, with namespace, service, deployment, HPA, ingress, PDB and two running pods](images/argocd-my-app.png)

## Common changes

**Add an app to dev**
1. Create `apps/<app>/base/` and `apps/<app>/overlays/dev/`.
2. Add `argocd/dev/<app>.yml`, an Application pointing to the overlay.

**Add an environment, such as prod**
1. Create `apps/my-app/overlays/prod/` with its own image tag and patches, for example different HPA limits.
2. Create `argocd/prod/` with its Applications, and `argocd/bootstrap/prod.yml` pointing to that folder.

## Why this structure

There is no single official layout, but this one combines two widely used conventions: `base/` and `overlays/<env>/` is
the layout used in the Kustomize documentation, and app of apps is a pattern described in the Argo CD documentation.

The first version of this repo used the same ideas with its own folder names:

| Before | Now |
|---|---|
| `envs/manifests-base/` | `apps/my-app/base/` |
| `envs/dev/manifests/my-app/` | `apps/my-app/overlays/dev/` |
| `envs/dev/manifests/apps/` | `argocd/dev/` |
| `application.yml`, kept outside the repo | `argocd/bootstrap/dev.yml` |

What improved:
- **Room for more apps.** The old base folder could only hold one app.
- **Manifests are separate from Terraform.** Both used to live under `envs/dev/`.
- **The root Application is in Git,** so recreating the cluster doesn't depend on a file on one laptop.

## Tradeoffs

- **Terraform and manifests share one repo.** Many teams split them, so a deployment bot can't write to the
  infrastructure code. One repo is simpler for a project this size.
- **The root Application is applied by hand.** Changes to `argocd/bootstrap/` need another `kubectl apply`.
- **Everything uses Argo CD's `default` project,** which allows any source and destination. A shared cluster should use
  one `AppProject` per team or environment.
