terraform {
  backend "s3" {
    region       = ""
    bucket       = ""
    key          = "dev/new-relic/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
