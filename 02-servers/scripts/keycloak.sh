#!/bin/bash
# ==============================================================================
# keycloak.sh - Keycloak server bootstrap (Terraform templatefile)
# ------------------------------------------------------------------------------
#   1. Docker, jq, the AWS CLI.
#   2. Secrets: admin password, ALB client secret, svc-keycloak bind password.
#   3. Pin the domain controller's LDAPS certificate as the trust store.
#   4. Write the realm import (LDAP federation, mappers, client) and start
#      Keycloak with --import-realm.
#   5. Build the gated browser flow with kcadm.sh and make it the realm's
#      browser flow.
#
# Why step 5 is not in the realm import: a realm JSON that lists any
# authenticationFlows replaces Keycloak's built-in flows instead of adding
# to them, and the token endpoint the ALB calls needs the built-in client
# authentication flow. Building the extra flow through the admin API keeps
# every default in place.
#
# Log: /root/userdata.log
# ==============================================================================

set -euo pipefail

LOG=/root/userdata.log
touch "$LOG"
chmod 600 "$LOG"
exec > >(tee -a "$LOG" | logger -t user-data -s 2>/dev/console) 2>&1
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND"' ERR

echo "user-data start: $(date -Is)"

KC_IMAGE="quay.io/keycloak/keycloak:${keycloak_version}"
KC_URL="${keycloak_url}"
REALM="${realm}"
GATE_GROUP="${gate_group}"
DC_FQDN="${dc_fqdn}"
export AWS_DEFAULT_REGION="${region}"

# ------------------------------------------------------------------------------
# 1. Packages
# ------------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
for i in 1 2 3 4 5; do
  apt-get update -y && apt-get install -y docker.io jq openssl && break
  echo "apt attempt $i failed; retrying"; sleep 15
done
systemctl enable --now docker

for i in 1 2 3 4 5; do
  snap install aws-cli --classic && break
  echo "aws-cli snap attempt $i failed; retrying"; sleep 15
done
export PATH="$PATH:/snap/bin"

# ------------------------------------------------------------------------------
# 2. Secrets
# ------------------------------------------------------------------------------
secret() {
  aws secretsmanager get-secret-value --secret-id "$1" \
    --query SecretString --output text | jq -r "$2"
}

ADMIN_PW="$(secret '${admin_secret}' .password)"
CLIENT_SECRET="$(secret '${client_secret}' .client_secret)"
BIND_PW="$(secret '${bind_secret}' .password)"

# ------------------------------------------------------------------------------
# 3. Trust the DC's LDAPS certificate
# ------------------------------------------------------------------------------
# Samba generates a self-signed CA and server certificate at provisioning.
# Keycloak only connects over LDAPS, so it must trust that certificate; the
# DC is in this VPC, so take what it presents on 636 and pin it.
# ------------------------------------------------------------------------------
mkdir -p /opt/keycloak/truststore /opt/keycloak/import

for i in $(seq 1 60); do
  if openssl s_client -connect "$DC_FQDN:636" -servername "$DC_FQDN" -showcerts \
       </dev/null 2>/dev/null \
     | awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' > /opt/keycloak/truststore/ad.pem \
     && [ -s /opt/keycloak/truststore/ad.pem ]; then
    echo "LDAPS certificate from $DC_FQDN after $i attempt(s):"
    openssl x509 -in /opt/keycloak/truststore/ad.pem -noout -subject -issuer -ext subjectAltName || true
    break
  fi
  echo "waiting for LDAPS on $DC_FQDN:636"; sleep 10
done
[ -s /opt/keycloak/truststore/ad.pem ] || { echo "no LDAPS certificate from $DC_FQDN"; exit 1; }

# ------------------------------------------------------------------------------
# 4. Realm import + start Keycloak
# ------------------------------------------------------------------------------
echo "${realm_json_b64}" | base64 -d \
  | jq --arg bind "$BIND_PW" --arg secret "$CLIENT_SECRET" '
      .clients[0].secret = $secret
      | .components["org.keycloak.storage.UserStorageProvider"][0].config.bindCredential = [$bind]
    ' > /opt/keycloak/import/realm.json

# The container runs as uid 1000.
chown -R 1000:1000 /opt/keycloak
chmod 600 /opt/keycloak/import/realm.json

for i in 1 2 3 4 5; do
  docker pull "$KC_IMAGE" && break
  echo "docker pull attempt $i failed; retrying"; sleep 15
done

docker rm -f keycloak >/dev/null 2>&1 || true
docker run -d --name keycloak --restart unless-stopped \
  -p 8080:8080 -p 9000:9000 \
  -v /opt/keycloak/import:/opt/keycloak/data/import:ro \
  -v /opt/keycloak/truststore:/opt/keycloak/conf/truststores:ro \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin \
  -e KC_BOOTSTRAP_ADMIN_PASSWORD="$ADMIN_PW" \
  "$KC_IMAGE" start \
    --db=dev-file \
    --http-enabled=true \
    --http-port=8080 \
    --proxy-headers=xforwarded \
    --hostname="$KC_URL" \
    --health-enabled=true \
    --truststore-paths=/opt/keycloak/conf/truststores/ad.pem \
    --import-realm

echo "waiting for Keycloak to report ready"
for i in $(seq 1 90); do
  if curl -fsS http://localhost:9000/health/ready >/dev/null 2>&1; then
    echo "Keycloak ready after $((i * 5))s"
    break
  fi
  sleep 5
done
curl -fsS http://localhost:9000/health/ready >/dev/null

# ------------------------------------------------------------------------------
# 5. Gated browser flow
# ------------------------------------------------------------------------------
#   ad-gated-browser                    (realm browser flow)
#     Cookie                            ALTERNATIVE
#     ad-gated-forms                    ALTERNATIVE
#       Username Password Form          REQUIRED   (checked against AD)
#       apache-users-gate               CONDITIONAL
#         Condition - user role         REQUIRED   NOT ${gate_group}
#         Deny access                   REQUIRED
#
# A user who signs in correctly but is not in the AD group gets Keycloak's
# "access denied" page and never returns to the ALB with a code.
# ------------------------------------------------------------------------------
kcadm() { docker exec keycloak /opt/keycloak/bin/kcadm.sh "$@"; }

kcadm config credentials --server http://localhost:8080 --realm master \
  --user admin --password "$ADMIN_PW"

FLOW=ad-gated-browser

if ! kcadm get "authentication/flows/$FLOW" -r "$REALM" >/dev/null 2>&1; then
  kcadm create authentication/flows -r "$REALM" \
    -s alias="$FLOW" -s providerId=basic-flow -s topLevel=true -s builtIn=false \
    -s description="Browser login that only lets $GATE_GROUP through"

  kcadm create "authentication/flows/$FLOW/executions/execution" -r "$REALM" -s provider=auth-cookie
  kcadm create "authentication/flows/$FLOW/executions/flow" -r "$REALM" \
    -s alias=ad-gated-forms -s type=basic-flow -s provider=registration-page-form

  kcadm create authentication/flows/ad-gated-forms/executions/execution -r "$REALM" \
    -s provider=auth-username-password-form
  kcadm create authentication/flows/ad-gated-forms/executions/flow -r "$REALM" \
    -s alias=apache-users-gate -s type=basic-flow -s provider=registration-page-form

  kcadm create authentication/flows/apache-users-gate/executions/execution -r "$REALM" \
    -s provider=conditional-user-role
  kcadm create authentication/flows/apache-users-gate/executions/execution -r "$REALM" \
    -s provider=deny-access-authenticator

  # Executions are created DISABLED; set each requirement. Match on the
  # provider id for authenticators and on the alias for sub-flows.
  EXECS="$(kcadm get "authentication/flows/$FLOW/executions" -r "$REALM")"

  exec_json() {
    echo "$EXECS" | jq -c --arg m "$1" \
      '.[] | select(.providerId == $m or (.authenticationFlow == true and .displayName == $m))'
  }

  require() {
    local body
    body="$(exec_json "$1" | jq -c --arg r "$2" '.requirement = $r')"
    kcadm update "authentication/flows/$FLOW/executions" -r "$REALM" -b "$body"
  }

  require auth-cookie                 ALTERNATIVE
  require ad-gated-forms              ALTERNATIVE
  require auth-username-password-form REQUIRED
  require apache-users-gate           CONDITIONAL
  require conditional-user-role       REQUIRED
  require deny-access-authenticator   REQUIRED

  COND_ID="$(exec_json conditional-user-role | jq -r .id)"
  DENY_ID="$(exec_json deny-access-authenticator | jq -r .id)"

  kcadm create "authentication/executions/$COND_ID/config" -r "$REALM" -b "$(jq -nc \
    --arg role "$GATE_GROUP" \
    '{alias: "not-in-gate-group", config: {condUserRole: $role, negate: "true"}}')"

  kcadm create "authentication/executions/$DENY_ID/config" -r "$REALM" -b "$(jq -nc \
    --arg msg "Access denied: you are not a member of the AD group $GATE_GROUP." \
    '{alias: "gate-deny-message", config: {denyErrorMessage: $msg}}')"

  kcadm update "realms/$REALM" -s browserFlow="$FLOW"
fi

echo "flow in place:"
kcadm get "authentication/flows/$FLOW/executions" -r "$REALM" \
  | jq -r '.[] | "  \("  " * .level)\(.displayName)  \(.requirement)"'

echo "user-data complete: $(date -Is)"
