# ==============================================================================
# File: outputs.tf
# ==============================================================================

output "app_url" {
  value = local.app_url
}

output "keycloak_url" {
  value = local.keycloak_url
}

output "issuer" {
  value = local.issuer
}

output "admin_console" {
  value = "${local.keycloak_url}/admin/master/console/"
}

output "admin_cidr" {
  value = var.admin_cidr
}

output "alb_arn" {
  value = aws_lb.this.arn
}

output "keycloak_instance_id" {
  value = aws_instance.keycloak.id
}

output "apache_instance_id" {
  value = aws_instance.apache.id
}
