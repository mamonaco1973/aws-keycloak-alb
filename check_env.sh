#!/bin/bash
# ==============================================================================
# check_env.sh - Environment Validation
# ------------------------------------------------------------------------------
# Purpose:
#   - Checks the tools apply.sh needs, the AWS credentials, and that the
#     Route 53 zone named in lab.env exists in this account.
# ==============================================================================

set -euo pipefail

source "$(dirname "$0")/lab.env"

# ------------------------------------------------------------------------------
# Required Commands
# ------------------------------------------------------------------------------
echo "NOTE: Validating required commands in PATH."

commands=("aws" "terraform" "jq" "curl")

for cmd in "${commands[@]}"; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: ${cmd}"
    exit 1
  fi

  echo "NOTE: Found required command: ${cmd}"
done

echo "NOTE: All required commands are available."

# ------------------------------------------------------------------------------
# AWS Connectivity Check
# ------------------------------------------------------------------------------
echo "NOTE: Verifying AWS CLI connectivity..."

aws sts get-caller-identity --query "Account" --output text >/dev/null

echo "NOTE: AWS CLI authentication successful."

# ------------------------------------------------------------------------------
# Route 53 Zone Check
# ------------------------------------------------------------------------------
echo "NOTE: Checking Route 53 hosted zone ${ZONE_NAME}."

ZONE_ID=$(aws route53 list-hosted-zones-by-name \
  --dns-name "${ZONE_NAME}." \
  --query "HostedZones[?Name=='${ZONE_NAME}.' && Config.PrivateZone==\`false\`].Id | [0]" \
  --output text)

if [[ -z "${ZONE_ID}" || "${ZONE_ID}" == "None" ]]; then
  echo "ERROR: No public hosted zone named ${ZONE_NAME} in this account."
  echo "       Set ZONE_NAME in lab.env to a zone you own."
  exit 1
fi

echo "NOTE: Found zone ${ZONE_NAME} (${ZONE_ID##*/})."
echo "NOTE: Keycloak: https://${KEYCLOAK_HOST}.${ZONE_NAME}"
echo "NOTE: Apache:   https://${APP_HOST}.${ZONE_NAME}"
