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

variable "app_domain" {
  type        = string
  description = "Public hostname of the app. Must match the Ingress host in apps/my-app/overlays/dev/ingress-host.yml."
}
