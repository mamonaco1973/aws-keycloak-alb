# ==============================================================================
# File: cert.tf
# ==============================================================================
#
# Purpose:
#   One public ACM certificate covering both host names, validated through
#   Route 53, and the two alias records that point the names at the ALB.
#
#   ALB authentication actions only work on an HTTPS listener, and the ALB
#   only talks to an identity provider over https://, so both Apache and
#   Keycloak need real names and a real certificate.
# ==============================================================================

resource "aws_acm_certificate" "lab" {
  domain_name               = local.keycloak_fqdn
  subject_alternative_names = [local.app_fqdn]
  validation_method         = "DNS"

  tags = {
    Name = "${var.name}-cert"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.lab.domain_validation_options :
    dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  }

  zone_id         = data.aws_route53_zone.zone.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 60
  records         = [each.value.record]
  allow_overwrite = true
}

# Waits until ACM reports the certificate ISSUED; the HTTPS listener needs that.
resource "aws_acm_certificate_validation" "lab" {
  certificate_arn         = aws_acm_certificate.lab.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

resource "aws_route53_record" "host" {
  for_each = toset([local.keycloak_fqdn, local.app_fqdn])

  zone_id = data.aws_route53_zone.zone.zone_id
  name    = each.key
  type    = "A"

  alias {
    name                   = aws_lb.this.dns_name
    zone_id                = aws_lb.this.zone_id
    evaluate_target_health = false
  }
}
