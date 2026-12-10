# ==============================================================================
# File: secrets.tf
# ==============================================================================
#
# Purpose:
#   The two secrets this stage creates. The Keycloak host reads both (and the
#   svc-keycloak bind password from 01-directory) from Secrets Manager at
#   boot, so none of them appear in the instance user data.
#
#     keycloak_admin_credentials   bootstrap "admin" user of the master realm
#     keycloak_client_secret       secret of the OIDC client the ALB uses
#
#   recovery_window_in_days = 0 lets destroy remove them at once, so the
#   fixed names are free for the next build.
# ==============================================================================

resource "random_password" "keycloak_admin" {
  length  = 24
  special = false
}

resource "random_password" "client_secret" {
  length  = 40
  special = false
}

resource "aws_secretsmanager_secret" "keycloak_admin" {
  name                    = "keycloak_admin_credentials"
  description             = "Keycloak master-realm admin credentials"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "keycloak_admin" {
  secret_id = aws_secretsmanager_secret.keycloak_admin.id

  secret_string = jsonencode({
    username = "admin"
    password = random_password.keycloak_admin.result
  })
}

resource "aws_secretsmanager_secret" "client_secret" {
  name                    = "keycloak_client_secret"
  description             = "Secret of the Keycloak OIDC client used by the ALB"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "client_secret" {
  secret_id = aws_secretsmanager_secret.client_secret.id

  secret_string = jsonencode({
    client_id     = local.client_id
    client_secret = random_password.client_secret.result
  })
}
