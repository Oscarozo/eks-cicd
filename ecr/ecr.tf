module "ecr" {
  source  = "terraform-aws-modules/ecr/aws"
  version = "3.1.0"

  # github_repos entries may include GitHub IDs ("owner@<owner_id>/repo@<repo_id>") for the IAM trust policy.
  # Strip them here: ECR names can't contain "@". Keeping the original casing keeps the for_each keys stable.
  for_each = toset([for item in var.github_repos : replace(item, "/@[0-9]+/", "")])

  repository_name = lower(each.key)

  repository_lifecycle_policy = jsonencode({
    rules = [
      {
        rulePriority = 1,
        description  = "Keep last 30 images",
        selection = {
          tagStatus = "tagged",
          tagPatternList : ["v"]
          countType   = "imageCountMoreThan",
          countNumber = 30
        },
        action = {
          type = "expire"
        }
      }
    ]
  })
}
