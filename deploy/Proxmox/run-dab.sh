#!/bin/bash
# Makes the template with DAB. Run by build-template.sh in its Debian 13 container, as root, with the server
# package in /build/package.tar.gz; leaves debian-13-mariadb-shell-workbench_<version>_<arch>.tar.zst in /build.
set -euo pipefail
VERSION=$1
COMPRESSOR=$2
DAB=dab_3.9.2_all.deb
DAB_SHA256=d57a48c164d9c84e95826d51de0db3cda9c20c0f9f738da0796e5b76a731ea0b
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

apt-get update -qq
apt-get install -qqy --no-install-recommends ca-certificates curl >/dev/null
curl -fsSL -o "/tmp/$DAB" "http://download.proxmox.com/debian/pve/dists/trixie/pve-no-subscription/binary-amd64/$DAB"
echo "$DAB_SHA256  /tmp/$DAB" | sha256sum -c --quiet
# lxc-templates: the settings DAB's containers include.
apt-get install -qqy --no-install-recommends "/tmp/$DAB" lxc-templates uidmap xz-utils zstd >/dev/null

# Not as root: DAB then builds in an unprivileged container, as those made from the template are.
useradd builder
cd /build
cat > dab.conf <<CONF
Suite: trixie
Source: http://deb.debian.org/debian SUITE main contrib
Source: http://deb.debian.org/debian SUITE-updates main contrib
Source: http://security.debian.org/debian-security SUITE-security main contrib
Architecture: $(dpkg --print-architecture)
Name: debian-13-mariadb-shell-workbench
Version: $VERSION
Section: system
Maintainer: MariaDB <https://github.com/mariadb-corporation/mariadb-shell-workbench/issues>
Infopage: https://github.com/mariadb-corporation/mariadb-shell-workbench
Description: MariaDB Shell Workbench
 The multi-user Workbench on Debian 13, installed and not configured: run configure-workbench.
CONF
chown builder: /build
builder() { runuser -u builder -- env HOME=/build "$@"; }
# DAB logs what it runs to a file only.
dab() { builder dab "$@" || { tail -n 60 logfile >&2; return 1; }; }

dab init
# Docker's AppArmor profile admits no other.
echo "lxc.apparmor.profile = unconfined" >> config

# The same base as Proxmox's debian-13-standard (dab-pve-appliances).
dab bootstrap
echo "disable systemd-networkd-wait-online.service" > preset
dab cp preset /etc/systemd/system-preset/00-pve-template.preset
dab install ifupdown2 isc-dhcp-client

# DAB's container has no network, as DAB itself fetches the packages: apt needs this one's. A
# container without a network of its own may not mount /sys, so it gets this one's. podman needs both mounts.
cat >> config <<'LXC'
lxc.net.0.type = none
lxc.mount.auto =
lxc.mount.auto = proc:rw
lxc.mount.entry = /sys sys none rbind,create=dir 0 0
lxc.mount.entry = tmpfs dev/shm tmpfs rw,nosuid,nodev,create=dir 0 0
LXC
lxc() { builder "lxc-$1" -n "$(cat .veid)" -P "$(dirname "$(dab basedir)")" "${@:2}"; }
lxc stop --rcfile /build/config --kill
lxc start -f /build/config
dab cp /etc/resolv.conf /etc/resolv.conf
dab exec mkdir /opt/package
dab exec tar -xz --no-same-owner --strip-components=1 -C /opt/package < package.tar.gz
dab exec /opt/package/app/deploy/Proxmox/prepare-template.sh
# podman's image layers and some of Debian's programs need their extended attributes.
export TAR_OPTIONS="--xattrs --xattrs-include=user.* --xattrs-include=security.capability"
dab finalize --compressor "$COMPRESSOR"
