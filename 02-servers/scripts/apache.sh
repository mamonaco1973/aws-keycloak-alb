#!/bin/bash
# ==============================================================================
# apache.sh - Apache bootstrap (Terraform templatefile)
# ------------------------------------------------------------------------------
# Installs Apache with CGI and the three pages the ALB forwards to.
# Log: /root/userdata.log
# ==============================================================================

set -euo pipefail

LOG=/root/userdata.log
touch "$LOG"
chmod 600 "$LOG"
exec > >(tee -a "$LOG" | logger -t user-data -s 2>/dev/console) 2>&1
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND"' ERR

echo "user-data start: $(date -Is)"

export DEBIAN_FRONTEND=noninteractive
for i in 1 2 3 4 5; do
  apt-get update -y && apt-get install -y apache2 python3-jwt python3-cryptography && break
  echo "apt attempt $i failed; retrying"; sleep 15
done

echo "${whoami_b64}" | base64 -d > /usr/lib/cgi-bin/whoami.py
echo "${logout_b64}" | base64 -d > /usr/lib/cgi-bin/logout.py
chmod 755 /usr/lib/cgi-bin/whoami.py /usr/lib/cgi-bin/logout.py
echo "${signed_out_b64}" | base64 -d > /var/www/html/signed-out.html

cat > /etc/apache2/sites-available/000-default.conf <<'CONF'
<VirtualHost *:80>
    DocumentRoot /var/www/html

    # The ALB terminates TLS; it signs users in before forwarding "/".
    ScriptAliasMatch "^/$" "/usr/lib/cgi-bin/whoami.py"
    ScriptAlias "/logout" "/usr/lib/cgi-bin/logout.py"
    Alias "/signed-out" "/var/www/html/signed-out.html"

    ErrorLog $${APACHE_LOG_DIR}/error.log
    CustomLog $${APACHE_LOG_DIR}/access.log combined
</VirtualHost>
CONF

a2enmod cgid
systemctl restart apache2

echo "user-data complete: $(date -Is)"
