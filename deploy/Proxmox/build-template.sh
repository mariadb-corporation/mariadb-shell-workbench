#!/bin/bash
# Builds the LXC template with the Workbench, with Proxmox's Debian Appliance Builder (DAB) in a Docker
# container, from the server package (../Debian/build-package.sh). Needs Docker (Linux containers) and no
# Proxmox host. The template is for the architecture Docker runs on: DAB emulates none.
#
#   deploy/Proxmox/build-template.sh [<folder for the template>]     (dist/)
#
# DOCKER_HOST=ssh://<user>@<host> builds on another machine. Settings, from the environment:
#   PACKAGE      the server package, for that architecture; built first without it, into the same folder
#   COMPRESSOR   DAB's: zstd-max (smallest), or zstd for a faster build
#   KEEP=1       leaves the build container there when the build fails, for a look
set -euo pipefail
OUT=${1:-dist}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
[ -z "${PACKAGE:-}" ] || PACKAGE=$(realpath "$PACKAGE")
cd "$(dirname "$0")/../.."
# debian:trixie
IMAGE=debian@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c
if [ -z "${PACKAGE:-}" ]; then
  PACKAGE=$(deploy/Debian/build-package.sh "$OUT" | tee /dev/stderr | tail -1)
fi
VERSION=$(basename "$PACKAGE" | sed -E 's/^mariadb-shell-workbench-server-(.*)-linux-[a-z0-9]+\.tar\.gz$/\1/')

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

docker cp -q "$PACKAGE" "$BUILDER:/build/package.tar.gz"
docker cp -q deploy/Proxmox/run-dab.sh "$BUILDER:/build/run-dab.sh"
docker exec "$BUILDER" bash /build/run-dab.sh "$VERSION" "${COMPRESSOR:-zstd-max}"
NAME=$(docker exec "$BUILDER" sh -c 'cd /build && ls debian-13-*.tar.zst')
docker cp "$BUILDER:/build/$NAME" "$OUT/$NAME.new"
mv "$OUT/$NAME.new" "$OUT/$NAME"
echo "$OUT/$NAME"
