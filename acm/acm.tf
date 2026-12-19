# HTTPS certificate for the app's load balancer. It is kept apart from the cluster so it survives a
# cluster rebuild: the DNS validation record is added once, and ACM then renews the certificate by itself.
#
# The domain's DNS is in Cloudflare, not Route 53, so the validation record is added there by hand (see outputs.tf).
resource "aws_acm_certificate" "app" {
  domain_name       = var.app_domain
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}
