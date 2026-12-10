#!/bin/bash
# ==============================================================================
# get_password.sh - print a lab password from Secrets Manager
# ------------------------------------------------------------------------------
# Usage:
#   ./get_password.sh <user>     print that user's password
#   ./get_password.sh            print every lab user and password
#
# Users:
#   jsmith, edavis, rpatel, akumar   AD users (<user>_ad_credentials)
#   svc-keycloak                     Keycloak's LDAP bind account
#   keycloak-admin (or admin,        Keycloak admin console, user "admin"
#   keycloak)                        (keycloak_admin_credentials)
#   ad-admin                         AD "Admin" domain admin
#                                    (admin_ad_credentials)
# ==============================================================================

set -euo pipefail

export AWS_DEFAULT_REGION="us-east-1"

USERS=(jsmith edavis rpatel akumar svc-keycloak keycloak-admin ad-admin)
ALIASES=(admin keycloak)

secret_for() {
  case "$1" in
    keycloak-admin|admin|keycloak) echo "keycloak_admin_credentials" ;;
    ad-admin) echo "admin_ad_credentials" ;;
    *)        echo "${1//-/_}_ad_credentials" ;;
  esac
}

password_for() {
  aws secretsmanager get-secret-value --secret-id "$(secret_for "$1")" \
    --query SecretString --output text | jq -r .password
}

if [[ $# -eq 0 ]]; then
  for user in "${USERS[@]}"; do
    printf "%-15s %s\n" "${user}" "$(password_for "${user}" 2>/dev/null || echo '(not found)')"
  done
  exit 0
fi

user="$1"
if [[ ! " ${USERS[*]} ${ALIASES[*]} " == *" ${user} "* ]]; then
  echo "ERROR: Unknown user '${user}'. Known users: ${USERS[*]}" >&2
  exit 1
fi

password_for "${user}"
