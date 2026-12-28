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
# Sign, and optionally notarize, the desktop app in a macOS .dmg that electron-builder made.
#
#   scripts/sign-macos-app.sh <package.dmg> <out-dir>
#
# Signs the app in the disk image with the hardened runtime and a secure timestamp, notarizes it
# and staples its ticket, then writes to <out-dir> the disk image with the signed app in place of
# the unsigned one (itself signed, notarized and stapled) and a .zip of the signed app, named as
# the .dmg with .zip in place of .dmg: the two packages of a macOS build, as release.yml uploads
# them. Used by the sign-macos job of .github/workflows/release.yml.
#
# Environment (the same as MariaDB Shell's scripts/sign_macos_package.sh):
#   SIGN_IDENTITY     codesign identity, e.g. "Developer ID Application: ... (TEAMID)".
#                     "-" signs ad hoc: no timestamp, no Team ID, no notarization,
#                     for trying the script out on a machine without the certificate.
#   SIGN_KEYCHAIN     keychain holding the identity (default: the search list)
#   EXPECT_TEAM_ID    every signature must carry this Team ID, the bundled tools' included
#   ENTITLEMENTS      entitlements of the app's executables
#                     (default: packaging/macos/entitlements.plist)
#   NOTARY_KEY_FILE   App Store Connect API key (.p8)
#   NOTARY_KEY_ID     its key ID
#   NOTARY_ISSUER     its issuer ID
#                     Give all three to notarize, or none to skip notarization.
#
# Why each piece is the way it is:
#
# - Not electron-builder: with --prepackaged it packs an app it did not build into a .dmg and .zip
#   without signing it (26.0.12 signs a non-App Store app only while packing it). Signing here,
#   after the build, keeps the certificate and the notary key away from the build machines and
#   needs nothing from npm in the job that holds them.
# - The app is signed inside the disk image, which is converted to a writable image and back: the
#   layout electron-builder gave it (background, icon positions, the Applications link) stays.
# - Inside-out: first every Mach-O file but the bundles' main executables, then the nested bundles
#   (frameworks, helper apps) deepest first, then the app. A bundle's signature seals what is
#   inside it, so whatever is signed after it would break it.
# - Contents/Resources/app/bundle/ (the bundled MariaDB Shell and REST daemon) is not signed: it
#   comes signed and notarized from their releases, with entitlements of its own (the shell's
#   disable-library-validation, the daemon's allow-jit), and the app's signature seals it as it
#   is. It is checked instead: a release that was not signed would fail notarization, so it fails
#   here first, naming the file.
# - Only Mach-O files are signed. codesign also signs any other file it is given, into extended
#   attributes; electron-builder does that to every file it takes for binary. Object files cannot
#   carry a signature and are not checked by the notary service.
# - Executables get the entitlements; libraries and native modules need none.
# - The app is notarized first, so that its ticket is stapled before it goes into the disk image
#   and the .zip; the disk image is notarized on its own afterwards. With the tickets stapled,
#   Gatekeeper accepts both without asking Apple's servers.

set -euo pipefail

DMG="${1:-}"
OUT_DIR="${2:-}"
if [ -z "$DMG" ] || [ -z "$OUT_DIR" ]; then
  echo "usage: $0 <package.dmg> <out-dir>" >&2
  exit 2
fi
[ -f "$DMG" ] || { echo "not a file: $DMG" >&2; exit 2; }
case "$DMG" in *.dmg) ;; *) echo "not a .dmg: $DMG" >&2; exit 2 ;; esac
[ "$(uname -s)" = "Darwin" ] || { echo "$0 runs on macOS only" >&2; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIGN_IDENTITY="${SIGN_IDENTITY:?SIGN_IDENTITY is required (\"-\" signs ad hoc)}"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-}"
EXPECT_TEAM_ID="${EXPECT_TEAM_ID:-}"
ENTITLEMENTS="${ENTITLEMENTS:-$SCRIPT_DIR/../packaging/macos/entitlements.plist}"
NOTARY_KEY_FILE="${NOTARY_KEY_FILE:-}"
NOTARY_KEY_ID="${NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${NOTARY_ISSUER:-}"

[ -f "$ENTITLEMENTS" ] || { echo "entitlements file not found: $ENTITLEMENTS" >&2; exit 2; }

NOTARIZE=0
if [ -n "$NOTARY_KEY_FILE$NOTARY_KEY_ID$NOTARY_ISSUER" ]; then
  if [ -z "$NOTARY_KEY_FILE" ] || [ -z "$NOTARY_KEY_ID" ] || [ -z "$NOTARY_ISSUER" ]; then
    echo "NOTARY_KEY_FILE, NOTARY_KEY_ID and NOTARY_ISSUER go together: give all three or none" >&2
    exit 2
  fi
  [ -f "$NOTARY_KEY_FILE" ] || { echo "NOTARY_KEY_FILE not found: $NOTARY_KEY_FILE" >&2; exit 2; }
  NOTARIZE=1
fi
if [ "$SIGN_IDENTITY" = "-" ] && [ "$NOTARIZE" -eq 1 ]; then
  echo "an ad hoc signature cannot be notarized: give a Developer ID identity" >&2
  exit 2
fi

NAME="$(basename "$DMG")"
ZIP_NAME="${NAME%.dmg}.zip"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
[ "$(cd "$(dirname "$DMG")" && pwd)/$NAME" != "$OUT_DIR/$NAME" ] \
  || { echo "<out-dir> must differ from the package's directory" >&2; exit 2; }

WORK="$(mktemp -d)"
MNT="$WORK/mnt"
ATTACHED=0
detach() {
  hdiutil detach "$MNT" -quiet || hdiutil detach "$MNT" -force -quiet
  ATTACHED=0
}
cleanup() {
  [ "$ATTACHED" -eq 0 ] || detach || true
  rm -rf "$WORK"
}
trap cleanup EXIT

SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
# Apple's timestamp service refuses ad hoc signatures.
[ "$SIGN_IDENTITY" = "-" ] || SIGN_ARGS+=(--timestamp)
[ -z "$SIGN_KEYCHAIN" ] || SIGN_ARGS+=(--keychain "$SIGN_KEYCHAIN")

# codesign, showing its output only when it fails: it reports "replacing existing signature" for
# nearly every file (the linker signed them ad hoc).
sign() {
  if ! codesign "${SIGN_ARGS[@]}" "$@" 2>"$WORK/sign.err"; then
    echo "codesign failed on ${*: -1}:" >&2
    cat "$WORK/sign.err" >&2
    exit 1
  fi
}

# notarize <file> <label>: submits a .zip or .dmg and waits for the verdict.
notarize() {
  local auth=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  local sub_id status
  # notarytool exits 0 for a submission Apple rejected: the verdict is the status field, so read
  # that rather than the exit code.
  xcrun notarytool submit "$1" "${auth[@]}" --wait --timeout 1h \
    --output-format json > "$WORK/notary.json" || true
  cat "$WORK/notary.json"; echo
  sub_id="$(plutil -extract id raw -o - "$WORK/notary.json" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - "$WORK/notary.json" 2>/dev/null || true)"
  if [ "$status" != "Accepted" ]; then
    echo "notarization of $2 ended with status '${status:-unknown}'" >&2
    if [ -n "$sub_id" ]; then
      echo "--- notary log for submission $sub_id ---" >&2
      xcrun notarytool log "$sub_id" "${auth[@]}" >&2 || true
    fi
    exit 1
  fi
  echo "    accepted (submission $sub_id)"
}

# signed_by_team <file> <label>: the signature is valid, has the hardened runtime and, when
# EXPECT_TEAM_ID is given, that Team ID (otherwise any Team ID, so not ad hoc). Prints why not.
signed_by_team() {
  local f="$1" label="$2" info team
  if ! codesign --verify --strict "$f" 2>"$WORK/verify.err"; then
    echo "    FAIL $label: $(tr '\n' ' ' < "$WORK/verify.err")" >&2
    return 1
  fi
  info="$(codesign -dv "$f" 2>&1)"
  # flags=0x10000(runtime), or a combination such as 0x10002(adhoc,runtime).
  if ! printf '%s' "$info" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime'; then
    echo "    FAIL $label: hardened runtime not set" >&2
    return 1
  fi
  team="$(printf '%s' "$info" | sed -n 's/^TeamIdentifier=//p')"
  if [ -n "$EXPECT_TEAM_ID" ]; then
    [ "$team" = "$EXPECT_TEAM_ID" ] && return 0
    echo "    FAIL $label: TeamIdentifier=${team:-none}, expected $EXPECT_TEAM_ID" >&2
    return 1
  fi
  if [ -z "$team" ] || [ "$team" = "not set" ]; then
    echo "    FAIL $label: no Team ID (ad hoc or unsigned)" >&2
    return 1
  fi
}

# list_macho <dir> <signable> <objects> <executables> [<path pattern to leave out>]: the Mach-O
# files below <dir>, one per line, sorted: the signable ones, the object files among them, and
# the executables among the signable ones. One `file` pass over the tree rather than one per
# file; -F with a tab, since a path may hold ": ". Regular files only: a symlink is signed
# through its target. A universal binary is signed as one file: the lines `file` adds for each
# of its architectures ("<path> (for architecture arm64):") are left out.
list_macho() {
  local skip=()
  [ -z "${5:-}" ] || skip=(-not -path "$5")
  find "$1" -type f ${skip[@]+"${skip[@]}"} -print0 | xargs -0 file -N -F $'\t' \
    | awk -F '\t' '$1 !~ / \(for architecture [^)]*\):$/' > "$WORK/file.out"
  awk -F '\t' '$2 ~ /Mach-O/ && $2 !~ /Mach-O[^:]* object/ { print $1 }' "$WORK/file.out" | sort > "$2"
  awk -F '\t' '$2 ~ /Mach-O[^:]* object/ { print $1 }' "$WORK/file.out" | sort > "$3"
  awk -F '\t' '$2 ~ /Mach-O/ && $2 !~ /Mach-O[^:]* object/ && $2 ~ /executable/ { print $1 }' "$WORK/file.out" | sort > "$4"
}

# ---------------------------------------------------------------------------
echo "==> Opening $NAME"
FORMAT="$(hdiutil imageinfo "$DMG" | sed -n 's/^Format: //p')"
[ -n "$FORMAT" ] || { echo "cannot read the format of $NAME" >&2; exit 1; }
hdiutil convert "$DMG" -quiet -format UDRW -o "$WORK/rw.dmg"
mkdir "$MNT"
hdiutil attach "$WORK/rw.dmg" -quiet -nobrowse -noautoopen -noverify -mountpoint "$MNT"
ATTACHED=1
APPS=()
while IFS= read -r d; do APPS+=("$d"); done < <(find "$MNT" -mindepth 1 -maxdepth 1 -name '*.app' -type d)
if [ "${#APPS[@]}" -ne 1 ]; then
  echo "expected one .app at the top of $NAME, found ${#APPS[@]}" >&2
  exit 1
fi
APP="${APPS[0]}"
APP_NAME="$(basename "$APP")"
BUNDLED="$APP/Contents/Resources/app/bundle"
echo "    $APP_NAME, $FORMAT disk image"
# Extended attributes on a bundle make codesign refuse it ("resource fork, Finder information, or
# similar detritus not allowed"); the app needs none.
xattr -cr "$APP"

# ---------------------------------------------------------------------------
echo "==> Checking the bundled tools (not signed here)"
if [ -d "$BUNDLED" ]; then
  list_macho "$BUNDLED" "$WORK/bundled" "$WORK/bundled-objects" "$WORK/bundled-executables"
  BUNDLED_COUNT="$(grep -c . "$WORK/bundled" || true)"
  BAD=0
  while IFS= read -r f; do
    signed_by_team "$f" "${f#"$BUNDLED"/}" || BAD=$((BAD + 1))
  done < "$WORK/bundled"
  if [ "$BAD" -ne 0 ]; then
    echo "$BAD of $BUNDLED_COUNT Mach-O files in the bundled tools are not signed as required." >&2
    echo "The app bundles them as their releases ship them: pin a release of MariaDB Shell or the" >&2
    echo "REST daemon whose macOS packages are signed and notarized (scripts/fetch-bundled-tools.mjs)." >&2
    exit 1
  fi
  echo "    all $BUNDLED_COUNT signed${EXPECT_TEAM_ID:+ by Team ID $EXPECT_TEAM_ID}, hardened runtime"
else
  echo "    none in this app"
fi

# ---------------------------------------------------------------------------
# The nested bundles, deepest first, and the main executable of each bundle, the app's included.
find "$APP/Contents" -type d \( -name '*.framework' -o -name '*.app' \) -not -path "$BUNDLED/*" \
  | awk -F/ '{ print NF "\t" $0 }' | sort -rn -k1,1 | cut -f2- > "$WORK/bundles"
: > "$WORK/main-executables"
while IFS= read -r b; do
  case "$b" in
    *.framework) find "$b/Versions" -mindepth 2 -maxdepth 2 -type f -name "$(basename "$b" .framework)" ;;
    *.app)       echo "$b/Contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$b/Contents/Info.plist")" ;;
  esac
done < <(cat "$WORK/bundles"; echo "$APP") >> "$WORK/main-executables"

# Every Mach-O file but a bundle's main executable, which is signed with its bundle below: codesign
# takes it for the bundle, which requires everything nested in it to be signed first. The arm64
# linker signs every binary ad hoc, which hides that; x64 binaries come unsigned.
list_macho "$APP" "$WORK/macho" "$WORK/objects" "$WORK/executables" "$BUNDLED/*"
grep -vxF -f "$WORK/main-executables" "$WORK/macho" > "$WORK/signable" || true
COUNT="$(grep -c . "$WORK/signable" || true)"
[ "$COUNT" -gt 0 ] || { echo "no Mach-O files to sign in $APP_NAME" >&2; exit 1; }
echo "==> Signing $COUNT Mach-O files as: $SIGN_IDENTITY"
ENTITLED=0
while IFS= read -r f; do
  extra=()
  if grep -qxF "$f" "$WORK/executables"; then
    extra=(--entitlements "$ENTITLEMENTS")
    ENTITLED=$((ENTITLED + 1))
  fi
  sign --options runtime ${extra[@]+"${extra[@]}"} "$f"
done < "$WORK/signable"
while IFS= read -r f; do
  [ -n "$f" ] && echo "    skipped object file ${f#"$APP"/}"
done < "$WORK/objects"
echo "    signed $COUNT files, $ENTITLED executables with entitlements"

# Frameworks and helper apps, deepest first, then the app itself.
echo "==> Signing the bundles"
while IFS= read -r b; do
  case "$b" in
    *.app) sign --options runtime --entitlements "$ENTITLEMENTS" "$b" ;;
    *)     sign --options runtime "$b" ;;
  esac
  echo "    ${b#"$APP"/}"
done < "$WORK/bundles"
sign --options runtime --entitlements "$ENTITLEMENTS" "$APP"
echo "    $APP_NAME"

# ---------------------------------------------------------------------------
echo "==> Checking the signatures"
if ! codesign --verify --deep --strict --verbose=2 "$APP" 2>"$WORK/verify.err"; then
  cat "$WORK/verify.err" >&2
  echo "$APP_NAME does not verify" >&2
  exit 1
fi
if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "    $APP_NAME verifies (ad hoc: no Team ID to check)"
else
  BAD=0
  { cat "$WORK/signable" "$WORK/bundles"; echo "$APP"; } > "$WORK/all-signed"
  while IFS= read -r f; do
    signed_by_team "$f" "${f#"$MNT"/}" || BAD=$((BAD + 1))
  done < "$WORK/all-signed"
  [ "$BAD" -eq 0 ] || { echo "$BAD signatures failed the checks" >&2; exit 1; }
  echo "    $APP_NAME verifies; all $(grep -c . "$WORK/all-signed") signatures valid, hardened runtime${EXPECT_TEAM_ID:+, Team ID $EXPECT_TEAM_ID}"
fi

# ---------------------------------------------------------------------------
if [ "$NOTARIZE" -eq 1 ]; then
  echo "==> Notarizing $APP_NAME"
  # notarytool takes a zip, pkg or dmg; the zip only carries the app to Apple and is thrown away.
  ditto -c -k --keepParent "$APP" "$WORK/notarize-app.zip"
  notarize "$WORK/notarize-app.zip" "$APP_NAME"
  xcrun stapler staple -q "$APP"
  xcrun stapler validate -q "$APP" || { echo "the ticket stapled to $APP_NAME does not validate" >&2; exit 1; }
  spctl --assess --type execute -vv "$APP" > "$WORK/spctl.out" 2>&1 || true
  if ! grep -q ': accepted' "$WORK/spctl.out" || ! grep -qx 'source=Notarized Developer ID' "$WORK/spctl.out"; then
    cat "$WORK/spctl.out" >&2
    echo "Gatekeeper does not accept $APP_NAME as notarized" >&2
    exit 1
  fi
  echo "    stapled; Gatekeeper accepts it as notarized"
else
  echo "==> Not notarizing (no NOTARY_KEY_FILE/NOTARY_KEY_ID/NOTARY_ISSUER)"
fi

# ---------------------------------------------------------------------------
echo "==> Writing $OUT_DIR/$ZIP_NAME"
ditto -c -k --keepParent "$APP" "$OUT_DIR/$ZIP_NAME"

echo "==> Writing $OUT_DIR/$NAME"
detach
rm -f "$OUT_DIR/$NAME"
hdiutil convert "$WORK/rw.dmg" -quiet -format "$FORMAT" -o "$OUT_DIR/$NAME"
sign "$OUT_DIR/$NAME"
codesign --verify --strict "$OUT_DIR/$NAME" || { echo "$NAME does not verify" >&2; exit 1; }

if [ "$NOTARIZE" -eq 1 ]; then
  echo "==> Notarizing $NAME"
  notarize "$OUT_DIR/$NAME" "$NAME"
  xcrun stapler staple -q "$OUT_DIR/$NAME"
  xcrun stapler validate -q "$OUT_DIR/$NAME" || { echo "the ticket stapled to $NAME does not validate" >&2; exit 1; }
  spctl --assess --type open --context context:primary-signature -vv "$OUT_DIR/$NAME" > "$WORK/spctl.out" 2>&1 || true
  if ! grep -q ': accepted' "$WORK/spctl.out" || ! grep -qx 'source=Notarized Developer ID' "$WORK/spctl.out"; then
    cat "$WORK/spctl.out" >&2
    echo "Gatekeeper does not accept $NAME as notarized" >&2
    exit 1
  fi
  echo "    stapled; Gatekeeper accepts it as notarized"
fi
echo "==> Done: $OUT_DIR/$NAME, $OUT_DIR/$ZIP_NAME"
