#!/usr/bin/env python3
# ==============================================================================
# logout.py - sign out of both the ALB and Keycloak
# ------------------------------------------------------------------------------
# Expiring the ALB cookies alone is not enough: the browser still holds a
# Keycloak session, so the next visit would be signed straight back in.
# Send it on to Keycloak's end-session endpoint, which returns it to
# /signed-out (a path the ALB serves without sign-in).
#
# The ALB splits a large session into AWSELBAuthSessionCookie-0, -1, ...;
# expire the plain name and the first few parts.
# ==============================================================================

END_SESSION = "${end_session}"

names = ["AWSELBAuthSessionCookie"] + [f"AWSELBAuthSessionCookie-{i}" for i in range(4)]

print("Status: 302 Found")
print(f"Location: {END_SESSION}")
for name in names:
    print(f"Set-Cookie: {name}=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure; HttpOnly")
print("Cache-Control: no-store")
print("Content-Type: text/plain")
print()
print("Signing out...")
