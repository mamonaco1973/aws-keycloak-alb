#!/bin/bash
# ==============================================================================
# destroy.sh - Keycloak + ALB lab teardown
# ------------------------------------------------------------------------------
# Purpose:
#   - Destroys the lab in reverse order:
#       1. 02-servers: ALB, Keycloak, Apache, certificate, DNS records and
#          the Keycloak secrets (created with no recovery window).
#       2. The AD user secrets, force-deleted so the fixed names are free.
#       3. 01-directory: domain controller, NAT and VPC.
#   - The Route 53 hosted zone itself is never touched.
#
# WARNING:
#   - Secrets are deleted with NO recovery window.
# ==============================================================================

set -euo pipefail

export AWS_DEFAULT_REGION="us-east-1"

cd "$(dirname "$0")"
source ./lab.env

# ------------------------------------------------------------------------------
# Phase 1: Keycloak, Apache and the ALB
# ------------------------------------------------------------------------------
echo "NOTE: Destroying Keycloak, Apache and the load balancer..."

cd 02-servers
terraform init
terraform destroy -auto-approve
cd ..

# ------------------------------------------------------------------------------
# Phase 2: AD Secrets
# ------------------------------------------------------------------------------
echo "NOTE: Deleting Active Directory Secrets Manager entries..."

for secret in akumar jsmith edavis rpatel admin svc_keycloak; do
  aws secretsmanager delete-secret \
    --secret-id "${secret}_ad_credentials" \
    --force-delete-without-recovery > /dev/null || true
done

# ------------------------------------------------------------------------------
# Phase 3: Active Directory Infrastructure
# ------------------------------------------------------------------------------
echo "NOTE: Destroying Active Directory resources..."

cd 01-directory
terraform init
terraform destroy -auto-approve
cd ..

echo "NOTE: Infrastructure destruction complete."
