#!/bin/bash
# Installs the Workbench from the server package this script is in (build-package.sh), or brings an
# installed one to its version. Run as root on Debian 13; needs Debian's package source, and nothing else
# from the network. Idempotent. Nothing is configured: configure-workbench does that.
#
#   tar -xzf mariadb-shell-workbench-server-<version>-linux-<arch>.tar.gz
#   mariadb-shell-workbench-server-<version>-linux-<arch>/install.sh     (a link to this)
set -euo pipefail
umask 022   # every user runs what this installs
# `pct exec` has no /usr/local/bin, where Node.js and MariaDB Shell get.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
cd "$(dirname "$(readlink -f "$0")")/../../.."
APP=/opt/mariadb-shell-workbench
[ -d downloads ] && [ -d images ] || { echo "$PWD is not the server package" >&2; exit 1; }

DOWNLOADS=$PWD/downloads app/deploy/Debian/setup-base.sh
for image in images/*.tar; do podman load -q -i "$image"; done

# The tree last and in one step: its package.json tells the version that is installed.
rm -rf "$APP.new" "$APP.old"
cp -r --no-preserve=ownership app "$APP.new"
if [ -d /run/systemd/system ]; then
  # The spawner too, or an open browser tab starts its IDE again from the old tree.
  if systemctl --quiet is-active workbench-spawner.service; then
    trap 'systemctl start workbench-spawner.service' EXIT
    systemctl stop workbench-spawner.service
  fi
  systemctl stop 'mariadb-shell-workbench@*' || true
fi
[ ! -e "$APP" ] || mv "$APP" "$APP.old"
mv "$APP.new" "$APP"
rm -rf "$APP.old"
ln -sf "$APP/deploy/Debian/configure-workbench.sh" /usr/local/sbin/configure-workbench
echo "Installed. Now, also after an update: configure-workbench <host> <user>..."
