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

## Limits

- A failed check doesn't block merging unless branch protection on `main` requires it. In this repo, the rule would also
  have to let the Image Updater push.
- The release job rebuilds the image after the scan. The result should be the same, but it isn't the exact image that
  was scanned.
- Images are scanned only when they are built. A vulnerability published later is found on the next build.
