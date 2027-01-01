#!/bin/bash
# Builds the LXC template with the Workbench, with Proxmox's Debian Appliance Builder (DAB) in a Docker
# container. Needs Docker (Linux containers) with about 8 GB of memory, no Proxmox host, and both MariaDB
# extensions unpacked in plugins/. The template is for the architecture Docker runs on: DAB emulates none.
#
#   deploy/Proxmox/build-template.sh [<folder for the template>]     (dist/)
#
# DOCKER_HOST=ssh://<user>@<host> builds on another machine. Settings, from the environment:
#   COMPRESSOR   DAB's: zstd-max (smallest), or zstd for a faster build
#   KEEP=1       leaves the build container there when the build fails, for a look
set -euo pipefail
OUT=${1:-dist}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
cd "$(dirname "$0")/../.."
# debian:trixie
IMAGE=debian@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c
VERSION=$(sed -n 's/^  "version": "\(.*\)",$/\1/p' package.json | head -1)
ls -d plugins/mariadb.mariadb-shell plugins/mariadb.mariadb-shell-agent >/dev/null ||
  { echo "unpack both MariaDB extensions first (npm run plugin:mariadb, plugin:mariadb-shell-agent)" >&2; exit 1; }
# The shell beside the Workbench is the one the desktop app bundles.
SHELL_TAG=$(sed -n "s/.*process.env.MARIADB_SHELL_TAG || '\(.*\)'.*/\1/p" scripts/fetch-bundled-tools.mjs)
grep -qxF "MARIADB_SHELL_TAG=\${MARIADB_SHELL_TAG:-$SHELL_TAG}" deploy/Debian/setup-base.sh ||
  { echo "deploy/Debian/setup-base.sh installs another MariaDB Shell than the app bundles ($SHELL_TAG)" >&2; exit 1; }

# Privileged: DAB starts an LXC container in it. Volumes, as the container's own file system is an
# overlay, on which podman in the template could not put another.
BUILDER=$(docker run -d --privileged --cgroupns private -v /build -v /var/tmp "$IMAGE" sleep infinity)
finish() {
  status=$?
  trap '' INT TERM
  if [ "$status" != 0 ] && [ "${KEEP:-}" = 1 ]; then echo "container $BUILDER is left" >&2; return; fi
  docker rm -fv "$BUILDER" >/dev/null
}
trap finish EXIT

# As deploy-workbench.sh, which leaves out the same folders: the files git knows or would add - so nothing
# ignored, such as private/ - and the MariaDB extensions.
{ git ls-files -z --cached --others --exclude-standard -- . ':!electron' ':!tools' ':!.claude' ':!.github'; find plugins/mariadb.* \( -type f -o -type l \) -print0; } |
  COPYFILE_DISABLE=1 tar -cz --no-xattrs --null -T - -f - |
  docker exec -i "$BUILDER" sh -c 'cat > /build/tree.tar.gz'
docker cp -q deploy/Proxmox/run-dab.sh "$BUILDER:/build/run-dab.sh"
docker exec "$BUILDER" bash /build/run-dab.sh "$VERSION" "${COMPRESSOR:-zstd-max}"
NAME=$(docker exec "$BUILDER" sh -c 'cd /build && ls debian-13-*.tar.zst')
docker cp "$BUILDER:/build/$NAME" "$OUT/$NAME.new"
mv "$OUT/$NAME.new" "$OUT/$NAME"
echo "$OUT/$NAME"
