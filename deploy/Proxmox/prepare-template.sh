#!/bin/bash
# Makes a fresh Debian 13 container a Workbench template: everything installed, nothing configured.
# Run as root in DAB's container by run-dab.sh, with the server package in /opt/package.
# No service runs there, nor systemd. What is secret or particular to one server - certificates, passwords,
# Keycloak's realm - comes from configure-workbench.sh, in each container made from the template.
set -euo pipefail
PACKAGE=/opt/package
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
# `dab exec` has no /usr/local/bin, where Node.js and MariaDB Shell are.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# An unprivileged container may not create the session keyring podman makes for each of its containers.
install -d /etc/containers/containers.conf.d
printf '[containers]\nkeyring = false\n' > /etc/containers/containers.conf.d/50-lxc.conf

SSH_KEYS_ONLY=always "$PACKAGE/install.sh"
# The base has no locale but C, which SSH clients rarely ask for.
apt-get install -qqy --no-install-recommends locales
sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen >/dev/null

# What must differ between the containers made from it, or is of no use there.
cd /
rm -rf "$PACKAGE" /root/.cache /root/.ssh /root/.bash_history /var/lib/apt/lists/* /tmp/* /var/tmp/*
rm -f /etc/ssh/ssh_host_* /var/lib/systemd/random-seed /var/lib/dbus/machine-id
: > /etc/machine-id
apt-get clean
: > /etc/resolv.conf
find /var/log -type f -exec truncate -s 0 {} +
