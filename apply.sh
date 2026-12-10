#!/bin/bash
# ==============================================================================
# apply.sh - Keycloak + ALB lab deployment
# ------------------------------------------------------------------------------
# Purpose:
#   - Provisions the lab in two ordered phases:
#       1. 01-directory: VPC, NAT and the mini-AD (Samba 4) domain controller
#          with demo users, the apache-users group and the svc-keycloak
#          bind account.
#       2. 02-servers: Keycloak (federated to AD), Apache, the ALB, the ACM
#          certificate and the two Route 53 names.
#   - Runs validate.sh, which signs in as an allowed and a refused AD user.
#
# Requirements:
#   - AWS CLI with sufficient permissions, Terraform, jq, curl.
#   - A public Route 53 hosted zone named in lab.env.
# ==============================================================================

set -euo pipefail

export AWS_DEFAULT_REGION="us-east-1"

cd "$(dirname "$0")"
source ./lab.env

# ------------------------------------------------------------------------------
# Environment Pre-Check
# ------------------------------------------------------------------------------
echo "NOTE: Running environment validation..."
./check_env.sh

# ------------------------------------------------------------------------------
# Phase 1: Active Directory
# ------------------------------------------------------------------------------
echo "NOTE: Deploying Active Directory resources..."

cd 01-directory
terraform init
terraform apply -auto-approve
cd ..

# ------------------------------------------------------------------------------
# Phase 2: Keycloak, Apache and the ALB
# ------------------------------------------------------------------------------
# The certificate waits for DNS validation, and Keycloak finishes its own
# bootstrap a few minutes after Terraform returns; validate.sh waits for it.
# ------------------------------------------------------------------------------
echo "NOTE: Deploying Keycloak, Apache and the load balancer..."
echo "NOTE: Keycloak admin console limited to ${ADMIN_CIDR}"

cd 02-servers
terraform init
terraform apply -auto-approve
cd ..

# ------------------------------------------------------------------------------
# Build Validation
# ------------------------------------------------------------------------------
echo "NOTE: Running post-build validation..."
./validate.sh
