#!/bin/bash
# Installs Keycloak's quadlet (keycloak.container) and what every deploy refreshes for it; the
# database, its password, keycloak.env and the themes come from setup-keycloak.sh, run first.
# Keycloak listens with HTTPS only, on 127.0.0.1, with a certificate from a small CA of this
# server's own; nginx (proxy_ssl_verify) and kcadm trust that CA alone. This creates the CA
# (keycloak-ca/, root only) and Keycloak's certificate (keycloak-tls/, renewed 30 days before it
# expires) in /etc/mariadb-shell-workbench, writes the nginx snippet the vhosts include for /sso/,
# has systemd hold MariaDB's sockets (mariadb-socket.sh), creates the database account the quadlet
# uses, restarts Keycloak when the certificate or the quadlet changed (always with --restart), and
# waits until it is ready. Run as root by
# setup-keycloak.sh and by setup-workbench.sh of both setups. Idempotent.
#
#   ./install-keycloak.sh [--restart]
set -euo pipefail
cd "$(dirname "$0")"
CONF=/etc/mariadb-shell-workbench
CA=$CONF/keycloak-ca
TLS=$CONF/keycloak-tls
# The certificate's name (proxy_ssl_name); kcadm and the health check use its IP address.
NAME=keycloak.workbench.internal
# KC_HTTPS_PORT and KC_HTTP_MANAGEMENT_PORT in keycloak.container.
PORT=843
MANAGEMENT_PORT=844
restart=${1:-}

./mariadb-socket.sh

install -d -m 700 "$CONF" "$CA"
# A new CA when there is none, or when it would expire before a certificate issued now (3650 days,
# plus the 30 of the renewal): the certificate below is then issued again, as it no longer verifies.
if [ ! -f "$CA/ca.key" ] ||
   ! openssl x509 -in "$CA/ca.crt" -noout -checkend $(((3650 + 30) * 86400)) >/dev/null 2>&1; then
  (umask 077; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 7300 \
    -subj "/CN=MariaDB Shell Workbench Keycloak CA" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$CA/ca.key" -out "$CA/ca.crt" 2>/dev/null)
fi

# Mounted into Keycloak's container, whose user is 1000 with group 0: root:root, readable by group
# 0, so no account on the host owns the key (on a Raspberry Pi, UID 1000 is a person's account).
install -d -m 750 -o root -g root "$TLS"
# A new certificate too when the key is missing or not the certificate's (a run stopped between the
# two moves below).
key_matches() {
  [ -f "$TLS/tls.key" ] &&
    [ "$(openssl pkey -in "$TLS/tls.key" -pubout 2>/dev/null)" = \
      "$(openssl x509 -in "$TLS/tls.crt" -noout -pubkey 2>/dev/null)" ]
}
if ! openssl verify -CAfile "$CA/ca.crt" "$TLS/tls.crt" >/dev/null 2>&1 ||
   ! openssl x509 -in "$TLS/tls.crt" -noout -checkend 2592000 >/dev/null || ! key_matches; then
  (umask 077; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -subj "/CN=$NAME" -CA "$CA/ca.crt" -CAkey "$CA/ca.key" -days 3650 \
    -addext "subjectAltName=DNS:$NAME,IP:127.0.0.1" -addext extendedKeyUsage=serverAuth \
    -addext basicConstraints=CA:FALSE -keyout "$TLS/tls.key.new" -out "$TLS/tls.crt.new" 2>/dev/null)
  chmod 440 "$TLS/tls.key.new"
  chmod 444 "$TLS/tls.crt.new"
  mv "$TLS/tls.key.new" "$TLS/tls.key"
  mv "$TLS/tls.crt.new" "$TLS/tls.crt"
  restart=--restart
fi
# What nginx trusts, and kcadm inside the container (setup-keycloak-realm.sh).
install -m 444 "$CA/ca.crt" "$TLS/ca.crt"

# How the vhosts reach Keycloak: "include snippets/workbench-keycloak.conf;" in location /sso/.
install -d /etc/nginx/snippets
cat > /etc/nginx/snippets/workbench-keycloak.conf <<EOF
# Written by install-keycloak.sh: Keycloak's HTTPS on the loopback, only with its own certificate.
proxy_pass https://127.0.0.1:$PORT;
proxy_ssl_verify on;
proxy_ssl_trusted_certificate $TLS/ca.crt;
proxy_ssl_name $NAME;
EOF

# keycloak.container connects through MariaDB's Unix socket, as 'keycloak'@'localhost'. An install
# of 26.12.1 or earlier connected over TCP as 'keycloak'@'127.0.0.1': that account goes.
DBPW=$(cat "$CONF/keycloak-db-password")
mariadb <<EOF
CREATE USER IF NOT EXISTS 'keycloak'@'localhost' IDENTIFIED BY '$DBPW';
ALTER USER 'keycloak'@'localhost' IDENTIFIED BY '$DBPW';
GRANT ALL PRIVILEGES ON keycloak.* TO 'keycloak'@'localhost';
DROP USER IF EXISTS 'keycloak'@'127.0.0.1';
EOF

if ! cmp -s keycloak.container /etc/containers/systemd/keycloak.container; then
  install -m 644 keycloak.container /etc/containers/systemd/keycloak.container
  systemctl daemon-reload
  restart=--restart
fi
# Keycloak stopped (a run of mariadb-socket.sh that stopped MariaDB and failed before starting it
# again): start it, as nothing else here would.
systemctl is-active -q keycloak || restart=--restart
[ -z "$restart" ] || systemctl restart keycloak

# The management port (health) uses Keycloak's certificate too, and answers 400 to a Host header
# with the certificate's name.
ready() { curl -sf -o /dev/null --cacert "$CA/ca.crt" https://127.0.0.1:$MANAGEMENT_PORT/sso/health/ready; }
echo -n "waiting for Keycloak"
for _ in $(seq 1 90); do ready && break; echo -n .; sleep 2; done
ready || { echo " not ready; journalctl -u keycloak" >&2; exit 1; }
echo " ready"

# A vhost of 26.12.1 or earlier still proxies to Keycloak's former plain HTTP port (until
# setup-workbench.sh replaces it): point it at the snippet.
V=/etc/nginx/sites-available/workbench
if grep -q 'proxy_pass http://127.0.0.1:8080;' "$V" 2>/dev/null; then
  sed -i 's|proxy_pass http://127.0.0.1:8080;|include snippets/workbench-keycloak.conf;|' "$V"
  nginx -t -q && systemctl reload nginx
fi
