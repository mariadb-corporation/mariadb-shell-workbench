#!/bin/bash
# Builds an LXC template with the Workbench on a Proxmox VE host: in a container made for it, which is
# destroyed afterwards. Run on the development machine, with both MariaDB extensions unpacked in plugins/.
# The Proxmox host has the build container's architecture; the container needs the internet.
#
#   deploy/Proxmox/build-template.sh root@<Proxmox host>
#
# Settings, from the environment:
#   STORAGE           storage of the build container's disk (local-lvm)
#   TEMPLATE_STORAGE  directory storage with Debian's template, where the result goes too (local)
#   NETWORK           the build container's network (name=eth0,bridge=vmbr0,ip=dhcp)
#   CTID              its ID (the next free one)
#   KEEP=1            leaves the container there when the build fails, for a look
set -euo pipefail
cd "$(dirname "$0")/../.."
PVE=${1:?usage: $0 root@<Proxmox host>}
STORAGE=${STORAGE:-local-lvm}
TEMPLATE_STORAGE=${TEMPLATE_STORAGE:-local}
NETWORK=${NETWORK:-name=eth0,bridge=vmbr0,ip=dhcp}
VERSION=$(sed -n 's/^  "version": "\(.*\)",$/\1/p' package.json | head -1)
APP=/opt/mariadb-shell-workbench
ls -d plugins/mariadb.mariadb-shell plugins/mariadb.mariadb-shell-agent >/dev/null ||
  { echo "unpack both MariaDB extensions first (npm run plugin:mariadb, plugin:mariadb-shell-agent)" >&2; exit 1; }

# Runs a command on the Proxmox host, each argument as it is.
pve() { ssh -o BatchMode=yes "$PVE" "$(printf '%q ' "$@")"; }

DEBIAN=$(pve pveam list "$TEMPLATE_STORAGE" | awk '/debian-13-standard/ {print $1}' | sort -V | tail -1)
[ -n "$DEBIAN" ] || { echo "no debian-13-standard template in $TEMPLATE_STORAGE: pveam update; pveam download $TEMPLATE_STORAGE <template>" >&2; exit 1; }
CTID=${CTID:-$(pve pvesh get /cluster/nextid)}
DUMP=/var/tmp/workbench-template-$CTID

if pve pct config "$CTID" >/dev/null 2>&1; then echo "there is a container $CTID already" >&2; exit 1; fi

# Also after an interrupt, when what ran on the host goes on there and holds the container's lock for a
# while. Only a container with this script's description is its own.
finish() {
  status=$?
  trap '' INT TERM
  if [ "$status" != 0 ] && [ "${KEEP:-}" = 1 ]; then echo "container $CTID is left on $PVE" >&2; return; fi
  for _ in $(seq 60); do
    pve pct config "$CTID" 2>/dev/null | grep -q "^description: $ABOUT" || break
    pve pct stop "$CTID" >/dev/null 2>&1 || true
    pve pct destroy "$CTID" --purge 1 >/dev/null 2>&1 && break
    sleep 5
  done
  if pve pct config "$CTID" 2>/dev/null | grep -q "^description: $ABOUT"; then
    echo "could not remove the build container: on $PVE, pct stop $CTID; pct destroy $CTID; rm -r $DUMP" >&2
  else
    pve rm -rf "$DUMP" || true
  fi
}
ABOUT="Builds the MariaDB Shell Workbench template"
trap finish EXIT
# A Theia build needs about 4 GB of memory; nesting: systemd and podman.
pve pct create "$CTID" "$DEBIAN" --hostname workbench-template --unprivileged 1 --features nesting=1 \
  --cores 4 --memory 8192 --swap 0 --rootfs "$STORAGE:24" --net0 "$NETWORK" --description "$ABOUT"
pve pct start "$CTID"
pve pct exec "$CTID" -- bash -c 'for _ in $(seq 60); do getent hosts deb.debian.org >/dev/null && exit; sleep 1; done; echo "the container has no network" >&2; exit 1'

# As deploy-workbench.sh, which leaves out the same folders: the files git knows or would add - so nothing ignored, such as private/ - and the MariaDB extensions.
{ git ls-files -z --cached --others --exclude-standard -- . ':!electron' ':!tools' ':!.claude' ':!.github'; find plugins/mariadb.* \( -type f -o -type l \) -print0; } |
  COPYFILE_DISABLE=1 tar -cz --null -T - -f - |
  pve pct exec "$CTID" -- bash -c "mkdir -p $APP && tar -xz --no-same-owner -C $APP"
pve pct exec "$CTID" -- "$APP/deploy/Proxmox/prepare-template.sh"

pve pct shutdown "$CTID" --timeout 120
pve mkdir -p "$DUMP"
pve vzdump "$CTID" --mode stop --compress zstd --dumpdir "$DUMP" --quiet 1
NAME=$(pve bash -c "
  set -e
  arch=\$(dpkg --print-architecture)
  name=debian-13-mariadb-shell-workbench_${VERSION}_\$arch.tar.zst
  target=\$(pvesm path $TEMPLATE_STORAGE:vztmpl/\$name)
  mv $DUMP/*.tar.zst \"\$target.new\"
  mv \"\$target.new\" \"\$target\"
  echo \$name")
echo "$TEMPLATE_STORAGE:vztmpl/$NAME"
