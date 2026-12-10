#!/bin/bash
# ==============================================================================
# validate.sh - Keycloak + ALB lab validation
# ------------------------------------------------------------------------------
# Purpose:
#   Checks the gate from outside, the way a browser meets it:
#
#     1. http:// redirects to https://
#     2. GET / on Apache redirects to Keycloak's login (no session)
#     3. Keycloak's OIDC discovery document names the expected issuer
#     4. The admin console answers from ADMIN_CIDR (this machine)
#     5. jsmith (in apache-users) signs in with his AD password and reaches
#        Apache, which verified the ALB's signature
#     6. jsmith's AD groups reached Apache in the token claims
#     7. rpatel (not in apache-users) signs in and is refused by Keycloak
#     8. /logout clears the ALB session and hands off to Keycloak's
#        end-session endpoint; the next visit is sent to sign in again
#
#   The two sign-ins drive Keycloak's login form with curl and a cookie jar.
# ==============================================================================

set -uo pipefail

export AWS_DEFAULT_REGION="us-east-1"

cd "$(dirname "$0")"
source ./lab.env

# One "terraform output" call: each one costs a few seconds.
OUTPUTS=$(terraform -chdir=02-servers output -json 2>/dev/null || echo '{}')
tf_out() { jq -r --arg k "$1" '.[$k].value // empty' <<< "${OUTPUTS}"; }

APP_URL=$(tf_out app_url)
KC_URL=$(tf_out keycloak_url)
ISSUER=$(tf_out issuer)
ADMIN_CONSOLE=$(tf_out admin_console)

if [[ -z "${APP_URL}" || -z "${ISSUER}" ]]; then
  echo "ERROR: Could not read Terraform outputs from 02-servers. Run ./apply.sh first."
  exit 1
fi

APP_HOST_FQDN="${APP_URL#https://}"
WORK=$(mktemp -d)
trap 'rm -rf -- "${WORK:?}"' EXIT

PASS=0
FAIL=0

result() {
  # result <ok 0|1> <label> <detail>
  if [[ "$1" -eq 0 ]]; then
    PASS=$((PASS + 1)); printf "  PASS  %-30s %s\n" "$2" "$3"
  else
    FAIL=$((FAIL + 1)); printf "  FAIL  %-30s %s\n" "$2" "$3"
  fi
}

probe() {
  # probe <url> [cookie jar] -> "<code> <redirect url>"
  local jar=()
  [[ -n "${2:-}" ]] && jar=(-b "$2" -c "$2")
  curl -s -o /dev/null --max-time 10 "${jar[@]}" -w '%{http_code} %{redirect_url}' "$1" || echo "000 "
}

ad_password() {
  aws secretsmanager get-secret-value --secret-id "$1_ad_credentials" \
    --query SecretString --output text | jq -r .password
}

# ------------------------------------------------------------------------------
# Wait for Keycloak (it finishes its own bootstrap after Terraform returns)
# and for the ALB to report the Apache target.
# ------------------------------------------------------------------------------
echo "NOTE: Waiting for Keycloak and Apache to answer through the ALB..."
waited=false
for i in $(seq 1 90); do
  kc=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "${ISSUER}/.well-known/openid-configuration" || true)
  ap=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "${APP_URL}/signed-out" || true)
  [[ "${kc}" == "200" && "${ap}" == "200" ]] && break
  waited=true
  sleep 10
done
# Keycloak reports ready a few seconds before keycloak.sh adds the gate
# flow. Only a fresh build can be in that window; a rerun skips the pause.
if [[ "${waited}" == true ]]; then
  sleep 20
fi

# ------------------------------------------------------------------------------
# sign_in <user> <password> <jar> <body file> -> prints "<code> <final url>"
# Follows the ALB to Keycloak, posts the login form, follows the redirects
# back through /oauth2/idpresponse.
# ------------------------------------------------------------------------------
sign_in() {
  local user="$1" pass="$2" jar="$3" out="$4" action
  curl -s -L --max-time 20 -c "${jar}" -b "${jar}" -o "${WORK}/login.html" "${APP_URL}/"
  action=$(grep -oE '<form[^>]*id="kc-form-login"[^>]*>' "${WORK}/login.html" \
    | grep -oE 'action="[^"]*"' | head -1 | sed -e 's/^action="//' -e 's/"$//' -e 's/&amp;/\&/g')
  if [[ -z "${action}" ]]; then
    echo "000 no-login-form"
    return
  fi
  curl -s -L --max-time 20 -c "${jar}" -b "${jar}" -o "${out}" \
    -w '%{http_code} %{url_effective}' \
    --data-urlencode "username=${user}" \
    --data-urlencode "password=${pass}" \
    --data "credentialId=" \
    "${action}" || echo "000 curl-failed"
}

# 1. http -> https
read -r code loc <<< "$(probe "http://${APP_HOST_FQDN}/")"
[[ "${code}" == "301" && "${loc}" == https://${APP_HOST_FQDN}* ]]
result $? "http -> https" "${code} ${loc}"

# 2. No session -> Keycloak login
read -r code loc <<< "$(probe "${APP_URL}/")"
[[ "${code}" == "302" && "${loc}" == "${ISSUER}/protocol/openid-connect/auth"* ]]
result $? "GET / -> Keycloak login" "${code} ${loc%%\?*}"

# 3. Discovery
disc_iss=$(curl -s --max-time 10 "${ISSUER}/.well-known/openid-configuration" | jq -r .issuer 2>/dev/null)
[[ "${disc_iss}" == "${ISSUER}" ]]
result $? "OIDC discovery issuer" "${disc_iss}"

# 4. Admin console from ADMIN_CIDR
read -r code loc <<< "$(probe "${ADMIN_CONSOLE}")"
[[ "${code}" == "200" ]]
result $? "admin console from ${ADMIN_CIDR}" "${code}"

# 5-6. Allowed user
JS_JAR="${WORK}/jsmith.jar"
JSMITH_PW="$(ad_password jsmith)"
read -r code url <<< "$(sign_in jsmith "${JSMITH_PW}" "${JS_JAR}" "${WORK}/jsmith.html")"
[[ "${code}" == "200" && "${url}" == "${APP_URL}/" ]] \
  && grep -q "ALB signature on x-amzn-oidc-data verified" "${WORK}/jsmith.html" \
  && grep -q "<td>jsmith</td>" "${WORK}/jsmith.html"
result $? "jsmith reaches Apache" "${code} ${url}"

grep -q '&quot;apache-users&quot;' "${WORK}/jsmith.html"
result $? "jsmith AD groups in claims" \
  "$(grep -oE "class='tag[^']*'>[^<]+" "${WORK}/jsmith.html" | sed 's/.*>//' | sort -u | xargs)"

# 7. Refused user
read -r code url <<< "$(sign_in rpatel "$(ad_password rpatel)" "${WORK}/rpatel.jar" "${WORK}/rpatel.html")"
[[ "${url}" == "${KC_URL}"* ]] && grep -q "not a member of the AD group" "${WORK}/rpatel.html"
result $? "rpatel refused by Keycloak" "${code} ${url%%\?*}"

# 8. Logout
read -r code loc <<< "$(probe "${APP_URL}/logout" "${JS_JAR}")"
[[ "${code}" == "302" && "${loc}" == "${ISSUER}/protocol/openid-connect/logout"* ]]
logout_ok=$?
read -r code2 loc2 <<< "$(probe "${APP_URL}/" "${JS_JAR}")"
[[ "${logout_ok}" -eq 0 && "${code2}" == "302" && "${loc2}" == "${ISSUER}/protocol/openid-connect/auth"* ]]
result $? "logout ends the ALB session" "${code} -> end-session, then / ${code2}"

# ------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------
# The rule is as wide as the longest line (the admin console URL).

DETAILS=(
  "  Checks passed   : ${PASS}"
  "  Checks failed   : ${FAIL}"
  "  Apache          : ${APP_URL}"
  "  Keycloak        : ${KC_URL}"
  "  Admin console   : ${ADMIN_CONSOLE}"
  "  jsmith password : ${JSMITH_PW}"
)
NOTES=(
  "Sign in with an AD username (no domain)."
  "Allowed: jsmith, edavis    Refused: rpatel, akumar"
  "Passwords: <user>_ad_credentials and keycloak_admin_credentials in Secrets Manager."
)

width=40
for line in "${DETAILS[@]}" "${NOTES[@]}"; do
  (( ${#line} > width )) && width=${#line}
done
RULE="$(printf '%*s' "${width}" '' | tr ' ' '=')"

echo ""
echo "${RULE}"
echo "BUILD VALIDATION RESULTS"
echo "${RULE}"
printf '%s\n' "${DETAILS[@]}"
echo "${RULE}"
printf '%s\n' "${NOTES[@]}"
echo "${RULE}"

[[ "${FAIL}" -eq 0 ]]
