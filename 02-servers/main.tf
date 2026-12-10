# ==============================================================================
# File: main.tf
# ==============================================================================
#
# Purpose:
#   Provider, inputs, lookups and shared values for the Keycloak + Apache
#   stage. 01-directory must already be applied: this stage finds its VPC,
#   subnets and the svc-keycloak bind secret by name.
#
#   What this stage builds:
#     keycloak.tf   Keycloak 26 (Docker) federated to mini-AD over LDAPS
#     apache.tf     Apache with a CGI page that shows who signed in
#     alb.tf        one ALB, two host names: Keycloak open, Apache behind
#                   authenticate-oidc
#     cert.tf       ACM certificate for both names + Route 53 records
#     secrets.tf    Keycloak admin password and the OIDC client secret
#     roles.tf      instance role (SSM + the three secrets)
# ==============================================================================

terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    random = {
      source = "hashicorp/random"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_region" "current" {}

# ==============================================================================
# INPUTS
# ==============================================================================

variable "zone_name" {
  description = "Existing public Route 53 hosted zone. Set in lab.env (TF_VAR_zone_name)."
  type        = string
}

variable "keycloak_host" {
  description = "Host label for Keycloak inside the zone. Set in lab.env."
  type        = string
  default     = "keycloak-alb"
}

variable "app_host" {
  description = "Host label for the protected Apache site. Set in lab.env."
  type        = string
  default     = "apache-alb"
}

variable "admin_cidr" {
  description = "CIDR allowed to reach the Keycloak admin console. Set in lab.env."
  type        = string
}

variable "name" {
  description = "Prefix for resource names."
  type        = string
  default     = "keycloak-alb"
}

variable "keycloak_version" {
  description = "quay.io/keycloak/keycloak image tag."
  type        = string
  default     = "26.8.2"
}

variable "realm_name" {
  description = "Keycloak realm the ALB signs users in to."
  type        = string
  default     = "mcloud"
}

variable "gate_group" {
  description = "AD group whose members may reach Apache."
  type        = string
  default     = "apache-users"
}

variable "session_timeout" {
  description = "Seconds the ALB keeps a signed-in session before sending the user back to Keycloak."
  type        = number
  default     = 3600
}

variable "dns_zone" {
  description = "AD DNS domain (matches 01-directory)."
  type        = string
  default     = "mcloud.mikecloud.com"
}

variable "user_base_dn" {
  description = "Where the AD users and groups live (matches 01-directory)."
  type        = string
  default     = "CN=Users,DC=mcloud,DC=mikecloud,DC=com"
}

variable "vpc_name" {
  description = "Name of the VPC built by 01-directory."
  type        = string
  default     = "keycloak-vpc"
}

# ==============================================================================
# LOOKUPS
# ==============================================================================

data "aws_vpc" "ad_vpc" {
  filter {
    name   = "tag:Name"
    values = [var.vpc_name]
  }
}

# Public subnets (two AZs) for the ALB; the private subnet (NAT egress) for
# the two servers. Subnet Name tags are not unique, so scope to the VPC.
data "aws_subnet" "public" {
  for_each = toset(["vm-subnet-1", "vm-subnet-2"])

  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.ad_vpc.id]
  }

  filter {
    name   = "tag:Name"
    values = [each.key]
  }
}

data "aws_subnet" "private" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.ad_vpc.id]
  }

  filter {
    name   = "tag:Name"
    values = ["ad-subnet"]
  }
}

data "aws_secretsmanager_secret" "svc_keycloak" {
  name = "svc_keycloak_ad_credentials"
}

data "aws_route53_zone" "zone" {
  name         = var.zone_name
  private_zone = false
}

data "aws_ssm_parameter" "ubuntu_26_04" {
  name = "/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# ==============================================================================
# SHARED VALUES
# ==============================================================================

locals {
  keycloak_fqdn = "${var.keycloak_host}.${var.zone_name}"
  app_fqdn      = "${var.app_host}.${var.zone_name}"
  keycloak_url  = "https://${local.keycloak_fqdn}"
  app_url       = "https://${local.app_fqdn}"

  # OIDC endpoints of the realm, as the ALB and the logout page use them.
  issuer      = "${local.keycloak_url}/realms/${var.realm_name}"
  oidc_base   = "${local.issuer}/protocol/openid-connect"
  client_id   = "apache-alb"
  dc_fqdn     = "ad1.${var.dns_zone}"
  signed_out  = "${local.app_url}/signed-out"
  end_session = "${local.oidc_base}/logout?client_id=${local.client_id}&post_logout_redirect_uri=${urlencode(local.signed_out)}"
}
