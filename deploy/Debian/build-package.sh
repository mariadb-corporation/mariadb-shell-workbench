#!/bin/bash
# Builds the server package: the Workbench, built, and all it takes to install it but Debian's own
# packages, so that the server needs no access to the internet and no compiler. Needs Docker (Linux
# containers), and both MariaDB extensions unpacked in plugins/. The package is for Debian 13 on the
# architecture Docker runs on. install-package.sh installs it; the Proxmox template is made from it too.
#
#   deploy/Debian/build-package.sh [<folder for the package>]     (dist/)
#
# DOCKER_HOST=ssh://<user>@<host> builds on another machine.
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

BUILDER=$(docker run -d -v /build "$IMAGE" sleep infinity)
trap 'docker rm -fv "$BUILDER" >/dev/null' EXIT

# As deploy-workbench.sh, which leaves out the same folders: the files git knows or would add - so nothing
# ignored, such as private/ - and the MariaDB extensions.
{ git ls-files -z --cached --others --exclude-standard -- . ':!electron' ':!tools' ':!.claude' ':!.github'; find plugins/mariadb.* \( -type f -o -type l \) -print0; } |
  COPYFILE_DISABLE=1 tar -cz --no-xattrs --null -T - -f - |
  docker exec -i "$BUILDER" sh -c 'cat > /build/tree.tar.gz'
docker exec -i "$BUILDER" bash -s "$VERSION" <<'BUILD'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
APP=/opt/mariadb-shell-workbench   # where it runs later, too
mkdir "$APP"
tar -xzf /build/tree.tar.gz -C "$APP" --no-same-owner
apt-get update -qq
apt-get install -qqy --no-install-recommends ca-certificates curl skopeo >/dev/null
ARCH=$(dpkg --print-architecture)
NAME=mariadb-shell-workbench-server-$1-linux-${ARCH/amd64/x64}
PACKAGE=/build/$NAME
mkdir -p "$PACKAGE/app" "$PACKAGE/downloads" "$PACKAGE/images"

# What setup-base.sh downloads, as published; it checks the files when it installs them.
DOWNLOAD_TO=$PACKAGE/downloads "$APP/deploy/Debian/setup-base.sh"
for quadlet in keycloak oauth2-proxy; do
  image=$(sed -n 's/^Image=//p' "$APP/deploy/Debian/$quadlet.container")
  skopeo copy -q --insecure-policy "docker://$image" "docker-archive:$PACKAGE/images/$quadlet.tar:$image"
done

apt-get install -qqy --no-install-recommends \
  git unzip xz-utils build-essential python3 pkg-config libx11-dev libxkbfile-dev libsecret-1-dev >/dev/null
tar -xJf "$PACKAGE"/downloads/node-*.tar.xz -C /usr/local --strip-components=1 --no-same-owner
"$APP/deploy/Debian/build-workbench.sh"
# The backend is one bundle: node_modules only served the build.
cd "$APP"
cp -r lib plugins deploy licenses package.json LICENSE THIRD-PARTY-NOTICES.txt "$PACKAGE/app/"
find "$PACKAGE/app/lib" \( -name '*.map' -o -name '*.map.gz' \) -delete
ln -s app/deploy/Debian/install-package.sh "$PACKAGE/install.sh"
tar -czf "/build/$NAME.tar.gz" -C /build --owner=0 --group=0 "$NAME"
BUILD
NAME=$(docker exec "$BUILDER" sh -c 'cd /build && ls mariadb-shell-workbench-server-*.tar.gz')
docker cp "$BUILDER:/build/$NAME" "$OUT/$NAME.new"
mv "$OUT/$NAME.new" "$OUT/$NAME"
echo "$OUT/$NAME"
