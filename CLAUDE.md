# aws-keycloak-alb

ALB `authenticate-oidc` with Keycloak 26 as the IdP; Keycloak federates the mini-AD (Samba) over LDAPS and only lets the AD group `apache-users` through to Apache. Seeded from aws-mini-ad.

## Layout

- `lab.env`: ZONE_NAME (existing public Route 53 zone), KEYCLOAK_HOST, APP_HOST, ADMIN_CIDR (empty = this machine's public IP /32). Exported as TF_VAR_*.
- `01-directory/`: VPC `keycloak-vpc`, NAT, mini-AD module, AD secrets. `users.json.template` adds group `apache-users` (jsmith, edavis) and bind user `svc-keycloak` (CN=Keycloak Service,CN=Users,...).
- `02-servers/`: ALB + rules (`alb.tf`), ACM/Route 53 (`cert.tf`), Keycloak (`keycloak.tf`, `scripts/keycloak.sh`, `scripts/realm.json.tpl`), Apache (`apache.tf`, `scripts/apache.sh`, `whoami.py`, `logout.py`, `signed-out.html`), secrets, IAM role.
- `validate.sh`: 8 checks; drives the Keycloak login form with curl (jsmith allowed, rpatel refused) and tests logout.

## Gotchas

- The gate flow is built with `kcadm.sh` after start-up, not in the realm import: an import listing `authenticationFlows` replaces the built-in flows (incl. client authentication the ALB's token call needs).
- LDAPS trust: the AWS mini-AD module has no `/ca.pem`; keycloak.sh pins whatever cert the DC presents on 636 (`/opt/keycloak/truststore/ad.pem`, `--truststore-paths`). Hostname verification passes for `ad1.mcloud.mikecloud.com`.
- Keycloak user data is gzipped (`user_data_base64 = base64gzip(...)`): with the realm JSON inside it is ~16 KB, the EC2 limit.
- Realm import needs explicit LDAP mappers (import does not create the default ones).
- `role-ldap-mapper` maps all groups in CN=Users to realm roles; the client's `groups` mapper (realm roles → userinfo) puts them in `x-amzn-oidc-data`. whoami.py filters out `default-roles-*`, `offline_access`, `uma_authorization`.
- Logout must also hit Keycloak's end-session endpoint (no id_token_hint available from the ALB, so Keycloak shows a confirm page).
- Admin console limited by ALB rules (prio 10/11) on `/admin*` and `/realms/master/*`; verified 403 from the NAT IP via SSM.
- Do not put `<...>` in make_diagram.py node text (unescaped in SVG).
