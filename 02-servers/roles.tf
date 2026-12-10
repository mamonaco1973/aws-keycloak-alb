# ==============================================================================
# File: roles.tf
# ==============================================================================
#
# Purpose:
#   One instance role for both servers: Session Manager access (neither host
#   has SSH or a public IP) and read access to the three secrets the
#   Keycloak bootstrap needs.
# ==============================================================================

resource "random_id" "iam_suffix" {
  byte_length = 3
}

resource "aws_iam_role" "servers" {
  name = "${var.name}-servers-${random_id.iam_suffix.hex}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "secrets" {
  name = "read-keycloak-secrets"
  role = aws_iam_role.servers.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      Resource = [
        aws_secretsmanager_secret.keycloak_admin.arn,
        aws_secretsmanager_secret.client_secret.arn,
        data.aws_secretsmanager_secret.svc_keycloak.arn
      ]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.servers.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "servers" {
  name = "${var.name}-servers-${random_id.iam_suffix.hex}"
  role = aws_iam_role.servers.name
}
