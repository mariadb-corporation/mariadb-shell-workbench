#!/bin/bash
# MariaDB with systemd socket activation on /run/mysqld/mysqld.sock and 127.0.0.1:3306 only
# (mariadb.socket.conf): systemd holds both from early in boot on, also while MariaDB restarts. With
# it, MariaDB ignores bind-address and port in /etc/mysql. Run as root by install-keycloak.sh.
# Idempotent: changes nothing when the drop-in is in place and mariadb.socket listens.
set -euo pipefail
cd "$(dirname "$0")"
D=/etc/systemd/system/mariadb.socket.d/workbench.conf

cmp -s mariadb.socket.conf "$D" && systemctl is-active -q mariadb.socket && exit 0

install -D -m 644 mariadb.socket.conf "$D"
systemctl daemon-reload
# MariaDB lets go of its own sockets before systemd binds them. Stopping it stops Keycloak too
# (Requires=): start it again if it ran.
keycloak=$(systemctl is-active keycloak 2>/dev/null || true)
systemctl stop mariadb.socket mariadb.service
systemctl enable --now mariadb.socket
systemctl start mariadb.service
[ "$keycloak" != active ] || systemctl start keycloak
echo "MariaDB: socket activation"
