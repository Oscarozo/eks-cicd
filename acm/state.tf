terraform {
  backend "s3" {
    region       = ""
    bucket       = ""
    key          = "global/acm/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
