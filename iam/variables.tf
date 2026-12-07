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
  description = "GitHub repos as \"owner/repo\", or \"owner@<owner_id>/repo@<repo_id>\" when GitHub's OIDC subject includes IDs (e.g. \"Oscarozo@67239856/example-cicd-app@1482537537\")."
}
