#!/bin/bash
# The certificate nginx serves <host> and webview.<host> with. Run as root by setup-keycloak.sh and by
# setup-workbench.sh of both setups; the kind chosen once is kept in
# /etc/mariadb-shell-workbench/certificate for later runs. Idempotent.
#
#   [CERTIFICATE=letsencrypt|own|files] ./setup-certificate.sh <host>
#
# letsencrypt  (default) From Let's Encrypt: <host> and webview.<host> are public DNS names that lead
#              here, and port 80 is reachable.
# own          From a CA of this server's own, for a server without a public name. Browsers have to trust
#              own-ca/ca.crt once. Renewed by workbench-certificate.timer.
# files        One you bring, such as from your organization's CA: TLS_CERT (with its chain) and TLS_KEY,
#              and TLS_CA unless a public CA issued it. Run this again with new files to renew it.
#
# With own and files, names that do not resolve here are added to /etc/hosts, and oauth2-proxy, which reads
# Keycloak's settings at https://<host>/sso, is told to trust the CA.
set -euo pipefail
HOST=${1:?usage: $0 <host>}
CONF=/etc/mariadb-shell-workbench
CA=$CONF/own-ca
TLS=$CONF/tls
QUADLET=/etc/containers/systemd/oauth2-proxy.container
MARK="# The CA of the site's certificate (setup-certificate.sh)."
NAMES=("$HOST" "webview.$HOST")
# Apple's limit for certificates of a CA that a user added.
DAYS=825
RENEW_SECONDS=$((60 * 86400))

install -d -m 700 "$CONF"
KIND=${CERTIFICATE:-$(cat "$CONF/certificate" 2>/dev/null || echo letsencrypt)}
case $KIND in letsencrypt|own|files) ;; *) echo "CERTIFICATE is letsencrypt, own or files, not $KIND" >&2; exit 1 ;; esac

# Runs openssl, which reports its progress as errors: those are shown when it fails.
quiet() {
  local output
  output=$("$@" 2>&1) || { echo "$output" >&2; return 1; }
}

# install-keycloak.sh does much the same for Keycloak's certificate, from a CA only nginx trusts.
# Whether a certificate is for both names, good for a while and issued by the CA given.
good() {   # <certificate> <key> <seconds> [<CA>]
  [ -f "$1" ] && [ -f "$2" ] && openssl x509 -in "$1" -noout -checkend "$3" >/dev/null || return 1
  local name
  for name in "${NAMES[@]}"; do
    openssl x509 -in "$1" -noout -checkhost "$name" | grep -q 'does match' || return 1
  done
  [ "$(openssl pkey -in "$2" -pubout 2>/dev/null)" = "$(openssl x509 -in "$1" -noout -pubkey)" ] || return 1
  [ -z "${4:-}" ] || openssl verify -CAfile "$4" -untrusted "$1" "$1" >/dev/null 2>&1
}

# Puts a key and a certificate in place; nginx reads both when it is reloaded.
place() {   # <certificate> <key>
  install -d -m 700 "$TLS"
  install -m 600 "$2" "$TLS/privkey.pem.new"
  install -m 644 "$1" "$TLS/fullchain.pem.new"
  mv "$TLS/privkey.pem.new" "$TLS/privkey.pem"
  mv "$TLS/fullchain.pem.new" "$TLS/fullchain.pem"
}

# The CA oauth2-proxy has to trust, in tls/ca.crt; none for a public one.
ca_changed=
publish_ca() {   # [<CA>]
  if [ -n "${1:-}" ]; then
    cmp -s "$1" "$TLS/ca.crt" && return
    install -d -m 700 "$TLS"
    install -m 444 "$1" "$TLS/ca.crt"
  else
    [ -f "$TLS/ca.crt" ] || return 0
    rm "$TLS/ca.crt"
  fi
  ca_changed=1
}

# Port 80: the ACME challenge, and a redirect to HTTPS.
install -d /var/www/acme
cat > /etc/nginx/sites-available/workbench-http <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $HOST webview.$HOST;
    location /.well-known/acme-challenge/ { root /var/www/acme; }
    location / { return 301 https://\$host\$request_uri; }
}
EOF
ln -sf ../sites-available/workbench-http /etc/nginx/sites-enabled/workbench-http
rm -f /etc/nginx/sites-enabled/default

case $KIND in
letsencrypt)
  FOLDER=/etc/letsencrypt/live/$HOST
  if [ ! -d "$FOLDER" ]; then
    nginx -t -q && systemctl reload nginx
    certbot certonly --webroot -w /var/www/acme -d "$HOST" -d "webview.$HOST" \
      --non-interactive --agree-tos --register-unsafely-without-email \
      --deploy-hook "systemctl reload nginx"
  fi
  publish_ca   # only now: until here the certificate before it stays in use
  ;;
own)
  FOLDER=$TLS
  install -d -m 700 "$CA"
  # A new CA has to be trusted by every browser again: only where there is none, or it ends before a
  # certificate issued now would, or it is for another name.
  if [ ! -f "$CA/ca.key" ] ||
     [ "$(cat "$CA/host" 2>/dev/null)" != "$HOST" ] ||
     ! openssl x509 -in "$CA/ca.crt" -noout -checkend $((DAYS * 86400)) >/dev/null 2>&1; then
    # pathlen and the name constraints: browsers that trust it trust it for this server's names only.
    # Addresses are excluded by themselves: a constraint leaves the kinds of names it does not list alone.
    # The name is cut: X.509 allows 64 characters.
    rm -f "$CA/host"
    (umask 077; quiet openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 7300 \
      -subj "/CN=Workbench CA ${HOST:0:50}" \
      -addext basicConstraints=critical,CA:TRUE,pathlen:0 -addext keyUsage=critical,keyCertSign,cRLSign \
      -addext "nameConstraints=critical,permitted;DNS:$HOST,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0" \
      -keyout "$CA/ca.key" -out "$CA/ca.crt")
    echo "$HOST" > "$CA/host"
  fi
  if ! good "$TLS/fullchain.pem" "$TLS/privkey.pem" "$RENEW_SECONDS" "$CA/ca.crt"; then
    NEW=$(mktemp -d)
    trap 'rm -rf "$NEW"' EXIT
    quiet openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days "$DAYS" \
      -subj "/CN=${HOST:0:64}" -CA "$CA/ca.crt" -CAkey "$CA/ca.key" \
      -addext "subjectAltName=DNS:$HOST,DNS:webview.$HOST" -addext extendedKeyUsage=serverAuth \
      -addext keyUsage=critical,digitalSignature -addext basicConstraints=critical,CA:FALSE \
      -keyout "$NEW/key" -out "$NEW/crt"
    place "$NEW/crt" "$NEW/key"
    echo "issued a certificate for ${NAMES[*]}"
  fi
  publish_ca "$CA/ca.crt"
  ;;
files)
  FOLDER=$TLS
  if [ -n "${TLS_CERT:-}${TLS_KEY:-}" ]; then
    for file in "${TLS_CERT:?needed with TLS_KEY}" "${TLS_KEY:?needed with TLS_CERT}" ${TLS_CA:+"$TLS_CA"}; do
      [ -f "$file" ] || { echo "there is no file $file" >&2; exit 1; }
    done
    good "$TLS_CERT" "$TLS_KEY" 0 "${TLS_CA:-}" ||
      { echo "$TLS_CERT is not a valid certificate for ${NAMES[*]}, with $TLS_KEY as its key${TLS_CA:+ and issued by $TLS_CA}" >&2; exit 1; }
    place "$TLS_CERT" "$TLS_KEY"
    publish_ca "${TLS_CA:-}"
  fi
  [ -f "$TLS/fullchain.pem" ] || { echo "CERTIFICATE=files needs TLS_CERT and TLS_KEY" >&2; exit 1; }
  ;;
esac
echo "$KIND" > "$CONF/certificate"

# What the vhosts include.
install -d /etc/nginx/snippets
cat > /etc/nginx/snippets/workbench-tls.conf <<EOF
# Written by setup-certificate.sh ($KIND).
ssl_certificate     $FOLDER/fullchain.pem;
ssl_certificate_key $FOLDER/privkey.pem;
EOF
nginx -t -q && systemctl reload nginx

if [ "$KIND" != letsencrypt ]; then
  for name in "${NAMES[@]}"; do
    getent hosts "$name" >/dev/null || echo "127.0.0.1 $name" >> /etc/hosts
  done
fi

# oauth2-proxy's image knows the public CAs only. Into the quadlet setup-workbench.sh wrote before it calls
# this, not a drop-in: podman 4 (Ubuntu 24.04) reads none.
if [ -f "$QUADLET" ]; then
  NEW_QUADLET=$(sed "/$MARK\$/,+2d" "$QUADLET")
  [ ! -f "$TLS/ca.crt" ] || NEW_QUADLET=$(sed "/^\[Container\]\$/a\\
$MARK\\
Volume=$TLS/ca.crt:/etc/oauth2-proxy-ca.crt:ro\\
Environment=OAUTH2_PROXY_PROVIDER_CA_FILES=/etc/oauth2-proxy-ca.crt" <<<"$NEW_QUADLET")
  if [ -n "$ca_changed" ] || [ "$NEW_QUADLET" != "$(cat "$QUADLET")" ]; then
    echo "$NEW_QUADLET" > "$QUADLET"
    systemctl daemon-reload
    systemctl try-restart oauth2-proxy.service 2>/dev/null || true
  fi
fi

# Renewal of the server's own certificate, without anyone running a setup script.
if [ "$KIND" = own ]; then
  cat > /etc/systemd/system/workbench-certificate.service <<EOF
[Unit]
Description=Renew the MariaDB Shell Workbench's certificate where it is due

[Service]
Type=oneshot
ExecStart=/opt/mariadb-shell-workbench/deploy/Debian/setup-certificate.sh $HOST
EOF
  cat > /etc/systemd/system/workbench-certificate.timer <<EOF
[Unit]
Description=Check the MariaDB Shell Workbench's certificate

[Timer]
OnCalendar=weekly
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable -q --now workbench-certificate.timer
  echo "browsers have to trust $CA/ca.crt ($(openssl x509 -in "$CA/ca.crt" -noout -fingerprint -sha256))"
elif [ -f /etc/systemd/system/workbench-certificate.timer ]; then
  systemctl disable -q --now workbench-certificate.timer
  rm -f /etc/systemd/system/workbench-certificate.{service,timer}
  systemctl daemon-reload
fi
