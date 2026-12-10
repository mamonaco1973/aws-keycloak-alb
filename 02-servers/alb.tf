# ==============================================================================
# File: alb.tf
# ==============================================================================
#
# Purpose:
#   One Application Load Balancer serving two host names on :443.
#
#     prio  host            path                         action
#     ----  --------------  ---------------------------  ------------------------
#     10    keycloak-alb    /admin*, /realms/master/*     forward to Keycloak, only
#                                                         from admin_cidr
#     11    keycloak-alb    /admin*, /realms/master/*     fixed 403 (everyone else)
#     20    keycloak-alb    anything else                 forward to Keycloak
#     30    apache-alb      /signed-out, /logout,         forward to Apache, no
#                           /favicon.ico                  sign-in
#     40    apache-alb      anything else                 authenticate-oidc with
#                                                         Keycloak, then forward
#     default               -                             fixed 404
#
#   Keycloak itself has to be public: the browser is redirected to its login
#   page, and the ALB calls its token and userinfo endpoints over the
#   internet. Only the admin console and the master realm (where the admin
#   signs in) are limited to admin_cidr.
#
#   On a signed-in request the ALB adds x-amzn-oidc-identity,
#   x-amzn-oidc-accesstoken and x-amzn-oidc-data (the userinfo claims in a
#   JWT signed by the ALB) before forwarding to Apache.
# ==============================================================================

resource "aws_security_group" "alb" {
  name        = "${var.name}-alb-sg"
  description = "keycloak-alb load balancer"
  vpc_id      = data.aws_vpc.ad_vpc.id

  ingress {
    description = "HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP (redirects to HTTPS)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Open egress: the ALB reaches the targets, and Keycloak's token and
  # userinfo endpoints through its public name.
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name}-alb-sg"
  }
}

resource "aws_lb" "this" {
  name               = var.name
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in data.aws_subnet.public : s.id]

  tags = {
    Name = var.name
  }
}

# ------------------------------------------------------------------------------
# Target groups
# ------------------------------------------------------------------------------
# Keycloak answers on 8080 and reports health on its management port 9000.
resource "aws_lb_target_group" "keycloak" {
  name     = "${var.name}-kc"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = data.aws_vpc.ad_vpc.id

  health_check {
    port                = "9000"
    path                = "/health/ready"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group_attachment" "keycloak" {
  target_group_arn = aws_lb_target_group.keycloak.arn
  target_id        = aws_instance.keycloak.id
  port             = 8080
}

resource "aws_lb_target_group" "apache" {
  name     = "${var.name}-apache"
  port     = 80
  protocol = "HTTP"
  vpc_id   = data.aws_vpc.ad_vpc.id

  health_check {
    path                = "/signed-out"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group_attachment" "apache" {
  target_group_arn = aws_lb_target_group.apache.arn
  target_id        = aws_instance.apache.id
  port             = 80
}

# ------------------------------------------------------------------------------
# Listeners
# ------------------------------------------------------------------------------
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      protocol    = "HTTPS"
      port        = "443"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.lab.certificate_arn

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

# ------------------------------------------------------------------------------
# Keycloak host
# ------------------------------------------------------------------------------
locals {
  admin_paths = ["/admin", "/admin/*", "/realms/master/*"]
}

resource "aws_lb_listener_rule" "keycloak_admin_allow" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    host_header {
      values = [local.keycloak_fqdn]
    }
  }

  condition {
    path_pattern {
      values = local.admin_paths
    }
  }

  condition {
    source_ip {
      values = [var.admin_cidr]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.keycloak.arn
  }
}

resource "aws_lb_listener_rule" "keycloak_admin_deny" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 11

  condition {
    host_header {
      values = [local.keycloak_fqdn]
    }
  }

  condition {
    path_pattern {
      values = local.admin_paths
    }
  }

  action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "The Keycloak admin console is only open to the lab's admin_cidr."
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "keycloak" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 20

  condition {
    host_header {
      values = [local.keycloak_fqdn]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.keycloak.arn
  }
}

# ------------------------------------------------------------------------------
# Apache host
# ------------------------------------------------------------------------------
resource "aws_lb_listener_rule" "apache_public" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 30

  condition {
    host_header {
      values = [local.app_fqdn]
    }
  }

  condition {
    path_pattern {
      values = ["/signed-out", "/logout", "/favicon.ico"]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.apache.arn
  }
}

resource "aws_lb_listener_rule" "apache_signed_in" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 40

  condition {
    host_header {
      values = [local.app_fqdn]
    }
  }

  action {
    type  = "authenticate-oidc"
    order = 1

    authenticate_oidc {
      issuer                     = local.issuer
      authorization_endpoint     = "${local.oidc_base}/auth"
      token_endpoint             = "${local.oidc_base}/token"
      user_info_endpoint         = "${local.oidc_base}/userinfo"
      client_id                  = local.client_id
      client_secret              = random_password.client_secret.result
      scope                      = "openid profile email"
      session_timeout            = var.session_timeout
      on_unauthenticated_request = "authenticate"
    }
  }

  action {
    type             = "forward"
    order            = 2
    target_group_arn = aws_lb_target_group.apache.arn
  }
}
