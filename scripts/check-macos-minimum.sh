#!/usr/bin/env bash
# Copyright (c) 2026, MariaDB plc.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; version 2 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1335 USA

#
# Check that a macOS app runs on the oldest macOS it claims to support.
#
#   scripts/check-macos-minimum.sh <App.app>
#
# The minimum is mac.minimumSystemVersion in electron/package.json, which
# electron-builder writes into the app's Info.plist as LSMinimumSystemVersion:
# below it, macOS refuses to open the app. Every macOS binary inside must ask
# for that version or an older one: macOS will not start a program stamped with
# a newer minimum, and a library stamped newer was built against a newer
# system. The bundled MariaDB Shell and REST daemon set it in practice (their
# packages support the two latest macOS releases), so a tool built for a newer
# macOS shows up here rather than as an app whose tools fail on a user's Mac.
# Binaries for other platforms (iOS prebuilds some npm packages ship) are
# skipped: the app never loads them.
#
# Exits 1 and lists the offending binaries, grouped by the version they ask for.

set -euo pipefail

APP="${1:?usage: $0 <App.app>}"
[ -d "$APP/Contents" ] || { echo "not an app bundle: $APP" >&2; exit 2; }
# Absolute: otool reads each binary through a symlink in a temporary directory
# (see below), where a relative target would not resolve.
APP="$(cd "$APP" && pwd -P)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MIN="$(node -p "require('$SCRIPT_DIR/../electron/package.json').build.mac.minimumSystemVersion || ''")"
[ -n "$MIN" ] || { echo "no build.mac.minimumSystemVersion in electron/package.json" >&2; exit 2; }

failures=0
PLIST_MIN="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ "$PLIST_MIN" != "$MIN" ]; then
  echo "FAIL Info.plist LSMinimumSystemVersion is '$PLIST_MIN', not $MIN" >&2
  failures=$((failures + 1))
fi

BAD="$(mktemp)"
LINKDIR="$(mktemp -d)"
trap 'rm -rf "$BAD" "$LINKDIR"' EXIT
checked=0
while IFS= read -r -d '' f; do
  # Mach-O magic: thin 64-bit, thin 32-bit, universal
  case "$(head -c4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')" in
    cffaedfe|cefaedfe|cafebabe) ;;
    *) continue ;;
  esac
  # LC_BUILD_VERSION: "platform 1" is macOS; LC_VERSION_MIN_MACOSX is the older
  # form of a macOS stamp. Anything else (iOS, the simulators) is not loaded.
  # otool through a symlink with a plain name: the command line tools' otool
  # wrapper mangles paths with parentheses (Electron's "Helper (GPU).app") and
  # then cannot open the file.
  ln -sf "$f" "$LINKDIR/bin"
  if ! loads="$(otool -l "$LINKDIR/bin" 2>&1)"; then
    echo "FAIL otool cannot read ${f#"$APP"/Contents/}: $loads" >&2
    failures=$((failures + 1))
    continue
  fi
  minos="$(printf '%s\n' "$loads" | awk '
    $1 == "cmd" { cmd = $2 }
    cmd == "LC_BUILD_VERSION" && $1 == "platform" { mac = ($2 == "1" || $2 == "MACOS") }
    cmd == "LC_BUILD_VERSION" && $1 == "minos" && mac { print $2; exit }
    cmd == "LC_VERSION_MIN_MACOSX" && $1 == "version" { print $2; exit }' || true)"
  [ -n "$minos" ] || continue
  checked=$((checked + 1))
  if [ "$minos" != "$MIN" ] \
     && [ "$(printf '%s\n%s\n' "$minos" "$MIN" | sort -V | tail -1)" = "$minos" ]; then
    printf '%s\t%s\n' "$minos" "${f#"$APP"/Contents/}" >> "$BAD"
  fi
done < <(find "$APP" -type f -print0)

if [ "$checked" -eq 0 ]; then
  echo "FAIL found no macOS binaries in $APP" >&2
  exit 1
fi
if [ -s "$BAD" ]; then
  sort "$BAD" | awk -F'\t' '
    { n[$1]++; if (n[$1] <= 3) ex[$1] = ex[$1] (ex[$1] == "" ? "" : ", ") $2 }
    END {
      for (v in n) {
        more = (n[v] > 3) ? sprintf(", +%d more", n[v] - 3) : ""
        printf "FAIL %d binaries ask for macOS %s: %s%s\n", n[v], v, ex[v], more
      }
    }' >&2
  failures=$((failures + $(cut -f1 "$BAD" | sort -u | wc -l)))
fi
if [ "$failures" -ne 0 ]; then
  echo "check-macos-minimum: $APP does not run on macOS $MIN" >&2
  exit 1
fi
echo "==> check-macos-minimum: Info.plist and all $checked macOS binaries ask for macOS $MIN or older"
