output "validation_record" {
  description = "CNAME to create in Cloudflare (DNS only, not proxied). Keep it: ACM also needs it for renewals."
  value = [for o in aws_acm_certificate.app.domain_validation_options : {
    name  = o.resource_record_name
    type  = o.resource_record_type
    value = o.resource_record_value
  }]
}

output "certificate_arn" {
  description = "ARN of the certificate."
  value       = aws_acm_certificate.app.arn
}
