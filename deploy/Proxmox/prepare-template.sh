#!/bin/bash
# Makes a fresh Debian 13 container a Workbench template: everything installed and built, nothing
# configured. Run as root in the container by build-template.sh, with the tree in
# /opt/mariadb-shell-workbench. What is secret or particular to one server - certificates, passwords,
# Keycloak's realm - comes from configure-workbench.sh, in each container made from the template.
set -euo pipefail
APP=/opt/mariadb-shell-workbench
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
# `pct exec` has no /usr/local/bin, where Node.js and MariaDB Shell are.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# An unprivileged container may not create the session keyring podman makes for each of its containers.
install -d /etc/containers/containers.conf.d
printf '[containers]\nkeyring = false\n' > /etc/containers/containers.conf.d/50-lxc.conf

SSH_KEYS_ONLY=always "$APP/deploy/Debian/setup-base.sh"
# Debian's container template has no locale but C, which SSH clients rarely ask for.
apt-get install -qqy --no-install-recommends locales
sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen >/dev/null
"$APP/deploy/Debian/build-workbench.sh"
for quadlet in keycloak oauth2-proxy; do
  podman pull -q "$(sed -n 's/^Image=//p' "$APP/deploy/Debian/$quadlet.container")"
done
ln -sf "$APP/deploy/Proxmox/configure-workbench.sh" /usr/local/sbin/configure-workbench

# What must differ between the containers made from it, or is of no use there.
systemctl stop nginx mariadb.service
rm -rf /root/.npm /root/.cache /root/.ssh /root/.bash_history /var/lib/apt/lists/* /tmp/* /var/tmp/*
rm -f /etc/ssh/ssh_host_* /var/lib/systemd/random-seed /var/lib/dbus/machine-id
: > /etc/machine-id
apt-get clean
journalctl --rotate -q && journalctl --vacuum-time=1s -q
find /var/log -type f -exec truncate -s 0 {} +
