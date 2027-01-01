#!/bin/bash
# Base system for the MariaDB Shell Workbench on Debian 13 / Ubuntu 24.04, and on Raspberry Pi OS
# (Debian 13 on arm64; deploy/Raspberry-Pi-OS). Run as root or with sudo. Idempotent: safe to run again.
#
#   scp deploy/Debian/setup-base.sh root@<host>: && ssh root@<host> ./setup-base.sh
#
# Settings, from the environment:
#   DOWNLOADS=<folder>     takes what does not come from Debian from there, for a Workbench built elsewhere:
#                          what only building it needs is left out
#   DOWNLOAD_TO=<folder>   only fills such a folder, and installs nothing
set -euo pipefail

NODE_VERSION=${NODE_VERSION:-v24.22.1}
MARIADB_SHELL_TAG=${MARIADB_SHELL_TAG:-v26.12.2}
SWAP_SIZE=${SWAP_SIZE:-4G}
export DEBIAN_FRONTEND=noninteractive

# Node.js for all users, from nodejs.org (the distributions ship older versions), and MariaDB Shell. Without
# the shell on the PATH the MariaDB Shell extension installs its own minimum version into every user's home.
# Its releases are prereleases, so there is no "latest" download URL: the tag is pinned.
case $(uname -m) in
  aarch64) ARCH=arm64 MSH_ARCH=arm-64bit ;;
  x86_64) ARCH=x64 MSH_ARCH=x86-64bit ;;
  *) echo "unsupported arch" >&2; exit 1 ;;
esac
NODE_NAME=node-$NODE_VERSION-linux-$ARCH
MSH_VERSION=${MARIADB_SHELL_TAG#v}
MSH_NAME=mariadb-shell-$MSH_VERSION-linux-glibc2.34-$MSH_ARCH
# Puts a release's file and its checksums into a folder, unless that is DOWNLOADS, and checks the file.
fetch() {
  local url=$1 file=$2 sums=$3 folder=$4 name
  if [ "$folder" != "${DOWNLOADS:-}" ]; then
    for name in "$file" "$sums"; do curl -fsSL -o "$folder/$name" "$url/$name"; done
  fi
  (cd "$folder" && grep " $file\$" "$sums" | sha256sum -c --quiet)
}
fetch_node() { fetch "https://nodejs.org/dist/$NODE_VERSION" "$NODE_NAME.tar.xz" SHASUMS256.txt "$1"; }
fetch_shell() {
  fetch "https://github.com/mariadb-corporation/mariadb-shell/releases/download/$MARIADB_SHELL_TAG" \
    "$MSH_NAME.tar.gz" SHA256SUMS "$1"
}
if [ -n "${DOWNLOAD_TO:-}" ]; then
  fetch_node "$DOWNLOAD_TO"
  fetch_shell "$DOWNLOAD_TO"
  exit
fi

# A Theia production build needs about 4 GB of heap, and each user's IDE about 1.3 GB: small servers need swap. A
# container (such as a Proxmox LXC container) cannot turn swap on: its host gives it swap.
if systemd-detect-virt --quiet --container; then
  echo "In a container: no swap file (give the container swap or 6 GB of RAM or more)"
elif ! swapon --show | grep -q /swapfile; then
  fallocate -l "$SWAP_SIZE" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# SSH with keys only: Workbench accounts have no password, and the server is scanned all day.
# 00- sorts first, and sshd keeps the first value it reads (cloud-init's drop-in may say yes).
# Only where the account running this logs in with a key already (a Raspberry Pi set up with a
# password would lock its user out otherwise); SSH_KEYS_ONLY=no leaves sshd alone, always does it
# without a key (a template, whose containers get theirs later).
ADMIN_HOME=$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)
if [ "${SSH_KEYS_ONLY:-yes}" != no ] && [ ! -f /etc/ssh/sshd_config.d/00-workbench.conf ] &&
  { [ "${SSH_KEYS_ONLY:-}" = always ] || [ -s "$ADMIN_HOME/.ssh/authorized_keys" ]; }; then
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
    > /etc/ssh/sshd_config.d/00-workbench.conf
  # Not a reload: sshd loses the port when systemd's ssh.socket holds it (Proxmox's Debian container
  # template). Open sessions survive the restart. try-: there, ssh.service may also not be running.
  # No systemd runs where a template is built.
  if [ -d /run/systemd/system ]; then sshd -t && systemctl try-restart ssh; fi
fi

# A fresh cloud server installs updates of its own at first: wait for that, 10 minutes at most. apt's own
# waiting is not for the lock of the package lists.
APT="apt-get -o DPkg::Lock::Timeout=600"
for try in $(seq 120); do
  if SAID=$(LC_ALL=C $APT update -qq 2>&1); then break; fi
  case $SAID in *"Could not get lock"*) [ "$try" = 120 ] || { sleep 5; continue; } ;; esac
  echo "$SAID" >&2
  exit 1
done
# nginx/certbot: TLS and routing; podman: Keycloak and oauth2-proxy; mariadb-server: a local
# server to connect to; ripgrep: search in Theia and MariaDB Shell Agent; libsecret: Theia's keytar;
# the -dev packages and build-essential: building Theia's native modules (native-keymap, keytar, node-pty).
BUILD_PACKAGES="build-essential pkg-config libx11-dev libxkbfile-dev libsecret-1-dev"
[ -z "${DOWNLOADS:-}" ] || BUILD_PACKAGES=
$APT install -qqy --no-install-recommends \
  ca-certificates curl git unzip rsync jq xz-utils \
  nginx certbot python3-certbot-nginx \
  podman \
  mariadb-server \
  ripgrep python3 libsecret-1-0 \
  $BUILD_PACKAGES

# With a server named for all clients, MariaDB Shell logs in to it before it runs anything, also as the
# MCP server the MariaDB extension starts: no user but root has an account there, so it would end at
# once. The line only repeats the default, which the clients keep using.
if [ -f /etc/mysql/mariadb.cnf ]; then
  sed -i 's|^socket *= */run/mysqld/mysqld.sock|# &|' /etc/mysql/mariadb.cnf
fi

if [ "$(node --version 2>/dev/null)" != "$NODE_VERSION" ]; then
  FROM=${DOWNLOADS:-$(mktemp -d)}
  fetch_node "$FROM"
  # --no-same-owner: the tarball's files belong to 1001:1001 (nodejs.org's build user), which
  # root's tar would keep, giving node to whichever account gets that ID.
  tar -xJf "$FROM/$NODE_NAME.tar.xz" -C /usr/local --strip-components=1 --no-same-owner \
    --exclude CHANGELOG.md --exclude README.md --exclude LICENSE
  [ -n "${DOWNLOADS:-}" ] || rm -rf "$FROM"
fi

if [ "$(mariadb-shell --version 2>/dev/null | awk '{print $3}')" != "$MSH_VERSION" ]; then
  FROM=${DOWNLOADS:-$(mktemp -d)}
  fetch_shell "$FROM"
  install -d /opt/mariadb-shell
  rm -rf "/opt/mariadb-shell/$MSH_VERSION" "/opt/mariadb-shell/$MSH_NAME"
  tar -xzf "$FROM/$MSH_NAME.tar.gz" -C /opt/mariadb-shell
  mv "/opt/mariadb-shell/$MSH_NAME" "/opt/mariadb-shell/$MSH_VERSION"
  for bin in mariadb-shell msh mariadb-lsp; do
    ln -sfn "/opt/mariadb-shell/$MSH_VERSION/bin/$bin" "/usr/local/bin/$bin"
  done
  [ -n "${DOWNLOADS:-}" ] || rm -rf "$FROM"
fi

echo "node $(node --version), npm $(npm --version), $(nginx -v 2>&1), $(podman --version), $(mariadb --version | cut -d, -f1)"
mariadb-shell --version
swapon --show
