variable "env" {
  type        = string
  description = "Environment name."
}

variable "region" {
  type        = string
  description = "AWS region to provision infrastructure."
}

variable "eks_cluster_name" {
  type        = string
  description = "Name of the Amazon EKS cluster."
}

variable "terraform_s3_bucket" {
  type        = string
  description = "An S3 bucket to store the Terraform state."
}
