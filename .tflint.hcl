plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}

# global.tfvars and dev.tfvars are shared by several folders, so each folder declares variables it doesn't use.
rule "terraform_unused_declarations" {
  enabled = false
}
