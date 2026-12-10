# Keycloak in Front of an AWS ALB, Federated to Active Directory

An **Application Load Balancer** that won't let anyone through to **Apache**
until they sign in with their **Active Directory** password. The ALB's
`authenticate-oidc` action uses **Keycloak** as its identity provider, and
Keycloak checks the password, and membership of the `apache-users` AD group,
against a **Samba 4** domain controller (mini-AD) over LDAPS. Apache never
sees a request from someone who hasn't signed in. Not for production.

| Piece | Where | Role |
|---|---|---|
| **ALB** `keycloak-alb` | public subnets | one HTTPS listener, two host names: `keycloak-alb.<zone>` goes straight to Keycloak, `apache-alb.<zone>` passes only after sign-in |
| **Keycloak 26** | `ad-subnet` (private) | Ubuntu 26.04, `t3.medium`, official container; realm `mcloud` with LDAP federation to AD and an OIDC client for the ALB |
| **Apache** | `ad-subnet` (private) | Ubuntu 26.04, `t3.micro`; a CGI page that verifies the ALB's signed header and shows who signed in |
| **mini-AD** (Samba DC) | `ad-subnet` (private) | domain `mcloud.mikecloud.com`: users, groups, LDAPS; built by [`module-aws-mini-ad`](https://github.com/mamonaco1973/module-aws-mini-ad) |
| **ACM + Route 53** | your public zone | one certificate for both names, two alias records |
| **Secrets Manager** | regional | AD passwords, the Keycloak admin password, the ALB's client secret |
| **NAT gateway** | public subnet | outbound internet for the private subnet |

## Architecture

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="architecture-dark.svg">
  <img alt="A browser reaches one Application Load Balancer over HTTPS on two host names. Requests for the Keycloak name go straight to Keycloak, which shows the login page and answers the ALB's token and userinfo calls; it checks passwords and apache-users group membership against a Samba domain controller over LDAPS and reads its admin password, client secret and bind password from Secrets Manager at boot. Requests for the Apache name pass only after the ALB's authenticate-oidc sign-in, carrying an x-amzn-oidc-data header whose signature Apache verifies with the ALB public-key endpoint. A NAT gateway carries outbound traffic from the private subnet." src="architecture-light.svg">
</picture>

Regenerate with `python3 make_diagram.py`.

- **`lab.env`**: your Route 53 zone, the two host names, and `ADMIN_CIDR`
  (who may open the Keycloak admin console; empty means this machine's
  public IP).
- **`01-directory/`**: the VPC (`keycloak-vpc`, 10.0.0.0/24), the NAT
  gateway, the AD passwords in Secrets Manager, and the DC with the users
  and groups in `scripts/users.json.template`, including the `apache-users`
  group and the `svc-keycloak` bind account.
- **`02-servers/`**: the ALB and its listener rules, the certificate and DNS
  records, the Keycloak and Apache instances, their IAM role (SSM plus read
  access to three secrets), and the Keycloak secrets.

## How a sign-in works

1. The browser asks for `https://apache-alb.<zone>/`. The ALB has no
   session cookie for it, so it redirects to Keycloak's authorization
   endpoint for the `apache-alb` client.
2. Keycloak shows its login page. The username and password are checked
   against AD with an LDAP bind over LDAPS (`ad1.mcloud.mikecloud.com:636`).
3. Keycloak's browser flow then checks the user's AD groups, which it maps to
   realm roles. Someone who isn't in `apache-users` gets **Access denied**
   and never goes back to the ALB.
4. A member is redirected to `/oauth2/idpresponse` with a code. The ALB
   swaps it for tokens at Keycloak's token endpoint using the client secret,
   calls userinfo, and sets its own session cookie
   (`AWSELBAuthSessionCookie-*`). The browser never holds a Keycloak token.
5. Every request after that is forwarded to Apache with
   `x-amzn-oidc-identity`, `x-amzn-oidc-accesstoken` and `x-amzn-oidc-data`
   (the userinfo claims in a JWT the ALB signs with ES256). `whoami.py`
   checks the signer is this ALB, verifies the signature with the ALB's
   public key, and shows the claims, including the AD groups.
6. **Sign out** (`/logout`) expires the ALB cookies and sends the browser to
   Keycloak's end-session endpoint, then back to `/signed-out`. Clearing
   only the ALB cookie isn't enough: Keycloak would sign the user straight
   back in.

| User | Groups | Reaches Apache |
|---|---|---|
| jsmith | mcloud-users, us, linux-admins, Domain Admins, **apache-users** | yes |
| edavis | mcloud-users, us, **apache-users** | yes |
| rpatel | mcloud-users, india, linux-admins, Domain Admins | no, Keycloak denies |
| akumar | mcloud-users, india | no, Keycloak denies |
| svc-keycloak | mcloud-users | no; Keycloak's LDAP bind account |

## ALB listener rules

| Priority | Host | Path | Action |
|---|---|---|---|
| 10 | keycloak-alb | `/admin*`, `/realms/master/*` | forward to Keycloak, only from `ADMIN_CIDR` |
| 11 | keycloak-alb | `/admin*`, `/realms/master/*` | fixed 403 |
| 20 | keycloak-alb | anything else | forward to Keycloak |
| 30 | apache-alb | `/signed-out`, `/logout`, `/favicon.ico` | forward to Apache, no sign-in |
| 40 | apache-alb | anything else | `authenticate-oidc` (Keycloak), then forward to Apache |
| default | | | fixed 404 |

Keycloak itself has to be public: the browser is sent to its login page, and
the ALB calls its token and userinfo endpoints over the internet. Only the
admin console and the `master` realm, where the admin signs in, are
limited to `ADMIN_CIDR`.

## What Keycloak is configured with

Keycloak's first boot (`02-servers/scripts/keycloak.sh`) does all of the
setup, so there is nothing to click in the admin console:

- **Trust for LDAPS.** Samba signs its LDAPS certificate with its own CA. The
  script takes the certificate the DC presents on port 636 and gives it to
  Keycloak as its trust store (`--truststore-paths`).
- **Realm import** (`scripts/realm.json.tpl`): the `mcloud` realm, the
  `mini-ad` LDAP provider (vendor Active Directory, read-only, bind as
  `CN=Keycloak Service,CN=Users,...`, username `sAMAccountName`), mappers for
  name and email, a `role-ldap-mapper` that turns AD groups into realm
  roles, and the confidential `apache-alb` client, whose redirect URI is
  `https://apache-alb.<zone>/oauth2/idpresponse` and whose `groups` mapper
  puts the roles into userinfo.
- **The gate**, added with `kcadm.sh` after start-up and made the realm's
  browser flow:

  ```
  ad-gated-browser
    Cookie                         ALTERNATIVE
    ad-gated-forms                 ALTERNATIVE
      Username Password Form       REQUIRED
      apache-users-gate            CONDITIONAL
        Condition - user role      REQUIRED   (NOT apache-users)
        Deny access                REQUIRED
  ```

  It isn't part of the realm import because an import that lists any
  authentication flows replaces Keycloak's built-in ones, including the
  client authentication the ALB's token call depends on.

## Security groups

```
internet ─443, 80─▶ ALB ─8080, 9000─▶ Keycloak ─636─▶ mini-AD
                        └─80────────▶ Apache
```

Keycloak and Apache accept traffic only from the ALB's security group and
have no public address. Neither has SSH: use **SSM Session Manager**.

## Prerequisites

* [An AWS Account](https://aws.amazon.com/console/)
* [Install AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
* [Install Terraform](https://developer.hashicorp.com/terraform/install)
* [Install jq](https://jqlang.github.io/jq/download/)
* A **public Route 53 hosted zone** in the account (set `ZONE_NAME` in
  `lab.env`)

If this is your first time watching our content, we recommend starting with
this video: [AWS + Terraform: Easy Setup](https://youtu.be/BCMQo0CB9wk).

## Deploy

```bash
git clone https://github.com/mamonaco1973/aws-keycloak-alb.git
cd aws-keycloak-alb
vi lab.env       # your zone; host names and ADMIN_CIDR are optional
./apply.sh       # 1: VPC + mini-AD + secrets  2: Keycloak, Apache, ALB, certificate
```

Everything deploys to `us-east-1`. Keycloak finishes its own set-up a few
minutes after Terraform returns; `apply.sh` ends by running `validate.sh`,
which waits for it and then signs in as jsmith (allowed) and rpatel
(refused) with curl. The summary prints rpatel's password, so you can see
the refusal for yourself:

```
  PASS  http -> https                  301 https://apache-alb.example.com:443/
  PASS  GET / -> Keycloak login        302 https://keycloak-alb.example.com/realms/mcloud/protocol/openid-connect/auth
  PASS  OIDC discovery issuer          https://keycloak-alb.example.com/realms/mcloud
  PASS  admin console from 203.0.113.10/32 200
  PASS  jsmith reaches Apache          200 https://apache-alb.example.com/
  PASS  jsmith AD groups in claims     apache-users Domain Admins linux-admins mcloud-users us
  PASS  rpatel refused by Keycloak     401 https://keycloak-alb.example.com/realms/mcloud/login-actions/authenticate
  PASS  logout ends the ALB session    302 -> end-session, then / 302

====================================================================================
BUILD VALIDATION RESULTS
====================================================================================
  Checks passed   : 8
  Checks failed   : 0
  Apache          : https://apache-alb.example.com
  Keycloak        : https://keycloak-alb.example.com
  Admin console   : https://keycloak-alb.example.com/admin/master/console/
  rpatel password : Xq4!rT9@kLm2#vB7$wN5%pZ8
====================================================================================
Sign in with an AD username (no domain).
Allowed: jsmith, edavis    Refused: rpatel, akumar
Passwords: <user>_ad_credentials and keycloak_admin_credentials in Secrets Manager.
====================================================================================
```

## Try it

1. Get a user's password:

   ```bash
   aws secretsmanager get-secret-value --secret-id jsmith_ad_credentials \
     --query SecretString --output text | jq -r .password
   ```

2. Open `https://apache-alb.<zone>/` and sign in as `jsmith` (no domain
   prefix). Apache shows the claims the ALB passed on, with `apache-users`
   among the AD groups.
3. Sign out, then sign in as `rpatel`: the password is right, but Keycloak
   answers **Access denied: you are not a member of the AD group
   apache-users.**
4. Open the admin console at `https://keycloak-alb.<zone>/admin/` as `admin`
   (password in `keycloak_admin_credentials`). **User federation → mini-AD**
   shows the LDAP settings, **Users** lists the AD users who have signed in,
   and **Authentication** shows the `ad-gated-browser` flow. From any other
   address the console answers 403.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `https://keycloak-alb.<zone>` answers 502/503 | Keycloak is still starting. `aws ssm start-session --target <keycloak instance id>`, then `sudo tail -f /root/userdata.log` and `sudo docker logs keycloak`. |
| Correct AD password rejected (**Invalid username or password**) | LDAPS from Keycloak to the DC is failing. In the admin console, **User federation → mini-AD → Test connection / Test authentication**. The certificate Keycloak trusts is `/opt/keycloak/truststore/ad.pem` on the Keycloak host. |
| ALB answers **561 Unauthorized** after the login page | The ALB couldn't redeem the code: client secret mismatch or Keycloak unreachable from the ALB. Check the `apache-alb` client's secret against `keycloak_client_secret`. |
| Admin console answers 403 | Your public IP isn't `ADMIN_CIDR`. Set `ADMIN_CIDR` in `lab.env` and run `./apply.sh` again. |
| Signed out but signed straight back in | Use `/logout`, not just clearing cookies; it ends the Keycloak session too. |

## Teardown

```bash
./destroy.sh     # destroys Keycloak, Apache and the ALB, deletes the AD secrets, destroys the DC and VPC
```

The Route 53 hosted zone is left alone; only the lab's records are removed.

## Notes

- **Lab only.** Keycloak stores its data in a file inside the container
  (`--db=dev-file`), so a rebuilt instance starts from scratch; use a real
  database for anything more. jsmith and rpatel are Domain Admins.
- **The ALB authenticates, it doesn't authorize.** Restricting Apache to one
  AD group is Keycloak's job here (the conditional deny in the browser flow).
  Without it, every AD user would get through.
- **Trust on first use.** Keycloak trusts whatever certificate the DC
  presents at first boot. That's fine inside one VPC; elsewhere, distribute
  the Samba CA (`/var/lib/samba/private/tls/ca.pem`) properly.
