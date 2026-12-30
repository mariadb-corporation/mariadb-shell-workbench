#!/bin/bash
# Configures the Workbench in a container made from the template (build-template.sh). Run as root there.
# Idempotent. To add users, ../Debian/setup-keycloak-realm.sh alone does it, without a restart.
#
#   [CERTIFICATE=own|files|letsencrypt] configure-workbench <host> <user>...
#
# The certificate is one of a CA of this server's own unless CERTIFICATE says otherwise
# (../Debian/setup-certificate.sh).
set -euo pipefail
HOST=${1:?usage: $0 <host> <user>...}
shift
CONF=/etc/mariadb-shell-workbench
# `pct exec` has no /usr/local/bin, where MariaDB Shell is.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Relative paths are relative to where this was started.
for name in TLS_CERT TLS_KEY TLS_CA; do
  [ -z "${!name:-}" ] || export "$name=$(realpath "${!name}")"
done
cd "$(dirname "$(readlink -f "$0")")/../Debian"
[ -n "${CERTIFICATE:-}" ] || [ -f "$CONF/certificate" ] || export CERTIFICATE=own

./setup-keycloak.sh "$HOST"
./setup-keycloak-realm.sh "$HOST" "$@"
./setup-workbench.sh "$HOST" --no-build
echo "The Workbench is at https://$HOST. Initial passwords: $CONF/initial-passwords"
