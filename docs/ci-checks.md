# CI checks and security scanning

What is checked automatically before code is merged or released.

| Repo | Workflow | Checks |
|---|---|---|
| `eks-cicd` | `.github/workflows/terraform.yml` | Terraform formatting and validation, TFLint, Trivy configuration scan |
| `example-cicd-app` | `.github/workflows/build.yml` | Trivy image scan, before the version tag and the push to ECR |

```mermaid
flowchart LR
    pr["Pull request"] --> checks{"Checks pass?"}
    checks -- "no" --> fix["Fix the code, or accept<br/>the finding with a reason"]
    fix --> pr
    checks -- "yes" --> merge["Merge to main"]
    merge --> scan{"App repo:<br/>image scan again"}
    scan -- "fails" --> stop["No tag, nothing pushed"]
    scan -- "passes" --> ecr["Tag and push to ECR"]
```

## Rules

- **Only HIGH and CRITICAL findings fail the build.**
- **Image vulnerabilities fail only if a fix exists.** The first scan found 60 HIGH issues, and only 6 had a fix.
  Failing on the rest would block releases with nothing to do about it.
- **Accepted configuration findings need a written reason** in `.trivyignore.yml`, and apply only to the file they name.
- **The checks have no AWS access.** Only the release job can assume the AWS role, and that role trusts only `main`.
- **Tools are pinned:** Trivy and TFLint by digest, and the Terraform setup action by commit. They can't change without
  a commit here.

## What each check does

| Check | Job | What it catches |
|---|---|---|
| `terraform fmt` | `validate` | Inconsistent formatting |
| `terraform validate` | `validate` | Wrong references, types or arguments, in each folder |
| TFLint | `lint` | Missing variable types and versions, invalid AWS values |
| Trivy `config` | `security-scan` | Insecure settings in Terraform and the Kubernetes manifests |
| Trivy `image` | `scan` (app repo) | Known vulnerabilities in Debian and Python packages |

## What the first scans found

- **Image:** 60 HIGH issues and no CRITICAL ones. The 6 with a fix were solved by installing Debian updates during the
  build and removing `pip` from the final image.
- **Configuration:** 5 kinds of finding, all accepted for dev with a reason, such as the public cluster endpoint, which is
  limited to one IP. Some would need a different answer in production, such as a customer managed KMS key.
- **AWS role:** separately from the scans, the GitHub Actions role trusted every branch. It now trusts only `main`.

## First release through the new pipeline

Version `v0.1.5`, 18 December 2026 (times in UTC):

| Time | Event |
|---|---|
| 21:26:33 | Merge to `main` starts the workflow: scan, then build |
| 21:27:50 | Image pushed to ECR |
| 21:28:53 | Image Updater commits the new tag |
| 21:33:01 | Argo CD starts the rollout |
| 21:34:37 | Both new pods are Ready and the last old pod starts shutting down |

About 8 minutes from merge to live. Half of that is the wait between the commit and the rollout, because Argo CD checks
the repo periodically. A GitHub webhook would shorten it.

## When a check fails

- **On a pull request:** fix it before merging.
- **On `main` in this repo:** it is only a warning. Argo CD doesn't look at GitHub checks, and Terraform is applied by hand,
  so don't apply until it is fixed.
- **On `main` in the app repo:** the release stops, because the build job needs the scan to pass.
- **If Trivy couldn't run:** this is different from a finding. The first run hit the 5-minute limit, most likely because a
  Terraform module download from GitHub hung. The scan now stops each attempt after 90 seconds and tries up to 3 times.

## Limits

- A failed check doesn't block merging unless branch protection on `main` requires it. In this repo, the rule would also
  have to let the Image Updater push.
- The release job rebuilds the image after the scan. The result should be the same, but it isn't the exact image that
  was scanned.
- Images are scanned only when they are built. A vulnerability published later is found on the next build.
