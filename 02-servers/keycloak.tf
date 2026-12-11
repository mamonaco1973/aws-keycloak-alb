# ==============================================================================
# File: keycloak.tf
# ==============================================================================
#
# Purpose:
#   The Keycloak server: Ubuntu 26.04 in the private subnet, running the
#   official Keycloak container behind the ALB (HTTP on 8080, health on 9000).
#
#   At first boot (scripts/keycloak.sh) it:
#     - reads the admin password, client secret and svc-keycloak bind
#       password from Secrets Manager
#     - pins the domain controller's LDAPS certificate as Keycloak's trust
#       store (the Samba DC signs it with its own CA)
#     - starts Keycloak with --import-realm on scripts/realm.json.tpl:
#       realm, LDAP federation to mini-AD, mappers and the ALB's client
#     - adds the "apache-users" gate to the realm's browser login flow with
#       kcadm.sh (see keycloak.sh for why that part is not in the import)
# ==============================================================================

resource "aws_security_group" "keycloak" {
  name        = "${var.name}-keycloak-sg"
  description = "Keycloak: HTTP and health from the ALB only"
  vpc_id      = data.aws_vpc.ad_vpc.id

  ingress {
    description     = "Keycloak HTTP from the ALB"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description     = "Keycloak health from the ALB"
    from_port       = 9000
    to_port         = 9000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name}-keycloak-sg"
  }
}

locals {
  realm_json = templatefile("${path.module}/scripts/realm.json.tpl", {
    realm        = var.realm_name
    client_id    = local.client_id
    app_url      = local.app_url
    ldap_url     = "ldaps://${local.dc_fqdn}:636"
    user_base_dn = var.user_base_dn
    gate_group   = var.gate_group
    session_secs = var.session_timeout
  })
}

resource "aws_instance" "keycloak" {
  ami                    = data.aws_ssm_parameter.ubuntu_26_04.value
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.keycloak.id]
  iam_instance_profile   = aws_iam_instance_profile.servers.name

  metadata_options {
    http_tokens = "required"
  }

  # Gzipped: with the realm JSON inside, the script is close to the 16 KB
  # user-data limit. cloud-init unpacks it.
  user_data_base64 = base64gzip(templatefile("${path.module}/scripts/keycloak.sh", {
    keycloak_version = var.keycloak_version
    keycloak_url     = local.keycloak_url
    realm            = var.realm_name
    gate_group       = var.gate_group
    dc_fqdn          = local.dc_fqdn
    region           = data.aws_region.current.region
    realm_json_b64   = base64encode(local.realm_json)
    admin_secret     = aws_secretsmanager_secret.keycloak_admin.name
    client_secret    = aws_secretsmanager_secret.client_secret.name
    bind_secret      = data.aws_secretsmanager_secret.svc_keycloak.name
  }))

  user_data_replace_on_change = true

  # The secret values must exist before the instance reads them at boot.
  depends_on = [
    aws_secretsmanager_secret_version.keycloak_admin,
    aws_secretsmanager_secret_version.client_secret,
    aws_iam_role_policy.secrets
  ]

  tags = {
    Name = "keycloak"
  }
}
