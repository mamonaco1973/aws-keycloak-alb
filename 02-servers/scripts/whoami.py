#!/usr/bin/env python3
# ==============================================================================
# whoami.py - show who the ALB signed in
# ------------------------------------------------------------------------------
# The ALB only forwards "/" after a Keycloak sign-in, and adds:
#   x-amzn-oidc-identity     the user's "sub" in Keycloak
#   x-amzn-oidc-accesstoken  Keycloak's access token
#   x-amzn-oidc-data         the userinfo claims in a JWT the ALB signs (ES256)
#
# Apache also sits behind a security group that only admits the ALB, but the
# page does not rely on that alone: it checks that the JWT names this ALB as
# its signer and verifies the signature with the ALB's public key before
# trusting any claim.
# ==============================================================================

import html
import json
import os
import sys
import urllib.request

import jwt

ALB_ARN = "${alb_arn}"
REGION = "${region}"
ISSUER = "${issuer}"
GATE_GROUP = "${gate_group}"
KEY_URL = f"https://public-keys.auth.elb.{REGION}.amazonaws.com/"

# Realm roles every Keycloak user has; not AD groups.
DEFAULT_ROLES = {"offline_access", "uma_authorization"}

STYLE = """
  body { font-family: system-ui, sans-serif; max-width: 52rem; margin: 3rem auto; padding: 0 1rem; color: #1f2937; }
  table { border-collapse: collapse; margin: 1rem 0; }
  th, td { text-align: left; padding: .35rem .9rem .35rem 0; vertical-align: top; }
  th { color: #6b7280; font-weight: 500; }
  .ok { color: #15803d; }
  .bad { color: #b91c1c; }
  .tag { display: inline-block; background: #eef2ff; border-radius: .3rem; padding: .05rem .45rem; margin: 0 .25rem .25rem 0; }
  .gate { background: #dcfce7; }
  pre { background: #f3f4f6; padding: 1rem; overflow-x: auto; font-size: .85rem; }
  a.button { display: inline-block; background: #1f2937; color: #fff; padding: .45rem 1rem; border-radius: .3rem; text-decoration: none; }
"""


def page(status, title, body):
    print(f"Status: {status}")
    print("Content-Type: text/html; charset=utf-8")
    print("Cache-Control: no-store")
    print()
    print(f"<!DOCTYPE html><html lang='en'><head><meta charset='utf-8'><title>{html.escape(title)}</title>")
    print(f"<style>{STYLE}</style></head><body>{body}</body></html>")
    sys.exit(0)


def refuse(reason):
    page("401 Unauthorized", "Not signed in",
         f"<h1 class='bad'>Request refused</h1><p>{html.escape(reason)}</p>")


token = os.environ.get("HTTP_X_AMZN_OIDC_DATA", "")
if not token:
    refuse("No x-amzn-oidc-data header: this request did not come through the load balancer's sign-in.")

try:
    header = jwt.get_unverified_header(token)
except jwt.PyJWTError as exc:
    refuse(f"Malformed x-amzn-oidc-data header: {exc}")

if header.get("signer") != ALB_ARN:
    refuse("x-amzn-oidc-data was not signed by this lab's load balancer.")

try:
    with urllib.request.urlopen(KEY_URL + header["kid"], timeout=5) as resp:
        public_key = resp.read()
    claims = jwt.decode(token, public_key, algorithms=["ES256"])
except Exception as exc:  # unknown kid (403), bad signature, expired, ...
    refuse(f"Signature check failed: {exc}")

username = claims.get("preferred_username", "")
groups = sorted(g for g in claims.get("groups", [])
                if g not in DEFAULT_ROLES and not g.startswith("default-roles-"))


def tag(g):
    cls = "tag gate" if g == GATE_GROUP else "tag"
    return f"<span class='{cls}'>{html.escape(g)}</span>"


rows = [
    ("Username", html.escape(username)),
    ("Name", html.escape(claims.get("name", ""))),
    ("Email", html.escape(claims.get("email", ""))),
    ("AD groups", "".join(tag(g) for g in groups) or "<em>none</em>"),
    ("Keycloak sub", html.escape(os.environ.get("HTTP_X_AMZN_OIDC_IDENTITY", ""))),
    ("Issuer", html.escape(header.get("iss", ""))),
    ("Signed by", html.escape(header.get("signer", ""))),
]
table = "".join(f"<tr><th>{k}</th><td>{v}</td></tr>" for k, v in rows)

issuer_note = ""
if header.get("iss") != ISSUER:
    issuer_note = f"<p class='bad'>Unexpected issuer (expected {html.escape(ISSUER)}).</p>"

body = f"""
<h1>Hello, {html.escape(claims.get("given_name") or username)}</h1>
<p>You signed in with your Active Directory password through Keycloak, and the
load balancer let you through to Apache because you are in
<span class='tag gate'>{html.escape(GATE_GROUP)}</span>.</p>
<p class='ok'>&#10003; ALB signature on x-amzn-oidc-data verified (ES256, key {html.escape(header["kid"])}).</p>
{issuer_note}
<table>{table}</table>
<p><a class='button' href='/logout'>Sign out</a></p>
<h2>Claims the ALB passed to Apache</h2>
<pre>{html.escape(json.dumps(claims, indent=2, sort_keys=True))}</pre>
"""

page("200 OK", f"Signed in as {username}", body)
