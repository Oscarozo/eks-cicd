variable "region" {
  type        = string
  description = "AWS region to provision infrastructure."
}

variable "bucket" {
  type        = string
  description = "S3 bucket for terraform state."
}

variable "github_repos" {
  type        = list(string)
  description = "GitHub repos as \"owner/repo\" or \"owner@<owner_id>/repo@<repo_id>\" (IDs are ignored for ECR names)."
}
