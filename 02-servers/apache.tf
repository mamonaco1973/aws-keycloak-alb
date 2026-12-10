# ==============================================================================
# File: apache.tf
# ==============================================================================
#
# Purpose:
#   The protected web server: Apache on Ubuntu 26.04 in the private subnet,
#   reachable only from the ALB's security group.
#
#     /             whoami.py   checks the ALB's signature on
#                               x-amzn-oidc-data and shows who signed in
#     /logout       logout.py   clears the ALB session cookies and sends the
#                               browser to Keycloak's end-session endpoint
#     /signed-out   static page (also the target group health check)
#
#   The ALB ARN is written into whoami.py: the page only accepts tokens whose
#   "signer" is this load balancer.
# ==============================================================================

resource "aws_security_group" "apache" {
  name        = "${var.name}-apache-sg"
  description = "Apache: HTTP from the ALB only"
  vpc_id      = data.aws_vpc.ad_vpc.id

  ingress {
    description     = "HTTP from the ALB"
    from_port       = 80
    to_port         = 80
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
    Name = "${var.name}-apache-sg"
  }
}

resource "aws_instance" "apache" {
  ami                    = data.aws_ssm_parameter.ubuntu_26_04.value
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.apache.id]
  iam_instance_profile   = aws_iam_instance_profile.servers.name

  metadata_options {
    http_tokens = "required"
  }

  user_data = templatefile("${path.module}/scripts/apache.sh", {
    whoami_b64 = base64encode(templatefile("${path.module}/scripts/whoami.py", {
      alb_arn    = aws_lb.this.arn
      region     = data.aws_region.current.region
      issuer     = local.issuer
      gate_group = var.gate_group
    }))
    logout_b64 = base64encode(templatefile("${path.module}/scripts/logout.py", {
      end_session = local.end_session
    }))
    signed_out_b64 = base64encode(file("${path.module}/scripts/signed-out.html"))
  })

  user_data_replace_on_change = true

  tags = {
    Name = "apache"
  }
}
