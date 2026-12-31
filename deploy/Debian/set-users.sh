#!/bin/bash
# Who may use the Workbench, and who manages (run as root after setup-keycloak-realm.sh). Idempotent.
#
#   ./set-users.sh [--new-only] [--disable "<user> ..."] [--managers "<user> ..."] [<user>...]
#
# <user>...:  these may sign in. New ones are made, in Keycloak's group workbench-users, with a temporary
#             password (/etc/mariadb-shell-workbench/initial-passwords) and an authenticator app to set up
#             at the first login; one disabled before gets back in with the password and app it had.
# --disable:  these may not sign in any more, at once: listed in disabled-users, which the spawner reads at
#             each request; their Linux account expired and every process of theirs killed, sandboxes and
#             REST daemons included; disabled in Keycloak, their sessions ended. Files and Keycloak user stay.
# --managers: exactly these users are in Keycloak's group workbench-managers ("" for nobody).
# --new-only: of the <user>s, only makes those there are not; one disabled stays so.
# Secrets reach kcadm through stdin, never the command line.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
CONF=/etc/mariadb-shell-workbench
DISABLED=$CONF/disabled-users
PASSWORDS=$CONF/initial-passwords
disable=() managers=() set_managers='' new_only='' failed=''
while [ $# -gt 0 ]; do
  case $1 in
    --disable) read -r -d '' -a names <<< "$2" || true; disable+=("${names[@]}"); shift 2 ;;
    --managers) read -r -d '' -a names <<< "$2" || true; managers+=("${names[@]}"); set_managers=1; shift 2 ;;
    --new-only) new_only=1; shift ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
for user in "${disable[@]}" "${managers[@]}" "$@"; do
  # NAME in workbench-spawner.py
  [[ $user =~ ^[a-z][a-z0-9_-]{0,31}$ ]] || { echo "not a user name: $user" >&2; exit 2; }
done

. ./keycloak-login.sh

keep() { # <file>, its new content on stdin
  install -m 600 /dev/null "$1.new"
  cat > "$1.new"
  mv "$1.new" "$1"
}
touch "$DISABLED" "$PASSWORDS"
chmod 600 "$DISABLED" "$PASSWORDS"
# First of all: from here on the spawner refuses them, and their IDE does not start.
[ ${#disable[@]} = 0 ] || printf '%s\n' "${disable[@]}" | sort -u - "$DISABLED" | keep "$DISABLED"

# An account the spawner made, not one of the system's.
has_account() { id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx workbench; }
# In one call for all there are, so that none escapes by forking; as the user, who may signal no other's.
kill_all() {
  local gid; gid=$(id -g "$1")
  for _ in $(seq 1 50); do
    pgrep -u "$1" >/dev/null || return 0
    setpriv --reuid="$1" --regid="$gid" --clear-groups /bin/kill -KILL -- -1 || true
    sleep 0.1
  done
  echo "processes of $1 are still running" >&2
  return 1
}
# What fails for one user keeps no other step from being done, and is told at the end.
try() { "$@" || { echo "failed: $*" >&2; failed=1; }; }
for user in "${disable[@]}"; do
  if has_account "$user"; then
    try usermod --expiredate 1 "$user"   # no login over SSH, no cron job
    try kill_all "$user"
  fi
done
# Raspberry Pi OS has one IDE for all, and no such units.
if [ -f "/etc/systemd/system/mariadb-shell-workbench@.service" ]; then
  for user in "${disable[@]}"; do
    # The IDE's stop moves what is left of the user's daemons to the slice, which goes next.
    try systemctl stop "mariadb-shell-workbench@$user.service"
    try systemctl stop "workbench-daemons-$(systemd-escape "$user").slice"
    ! has_account "$user" || try kill_all "$user"
  done
fi

kc_login
# Each kcadm call starts a JVM: every user's ID at once.
declare -A ids=()
users=$(kc get users -r "$REALM" -q max=-1 --fields id,username | jq -r '.[] | .id + " " + .username')
while read -r id user; do
  [ -z "$id" ] || ids[$user]=$id
done <<< "$users"
for user in "${managers[@]}"; do
  [[ -n ${ids[$user]:-} || " $* " == *" $user "* ]] || { echo "no user $user in Keycloak" >&2; exit 1; }
done

for user in "${disable[@]}"; do
  id=${ids[$user]:-}
  [ -n "$id" ] || { echo "no user $user in Keycloak: nothing to disable there"; continue; }
  try kc update "users/$id" -r "$REALM" -s enabled=false
  try kc create "users/$id/logout" -r "$REALM" -f - <<< '{}'
  echo "user $user disabled"
done

for user in "$@"; do
  if [ -z "${ids[$user]:-}" ]; then
    password=$(openssl rand -base64 18)
    # The password first: one of a user who was not made is of no use, a user without one is locked out.
    { grep -v "^$user " "$PASSWORDS" || true; echo "$user $password"; } | keep "$PASSWORDS"
    ids[$user]=$(kc create users -r "$REALM" -i -f - <<EOF
{
  "username": "$user",
  "enabled": true,
  "groups": ["workbench-users"],
  "requiredActions": ["UPDATE_PASSWORD", "CONFIGURE_TOTP"],
  "credentials": [{ "type": "password", "value": "$password", "temporary": true }]
}
EOF
    )
    echo "user $user created"
  fi
  if grep -qx "$user" "$DISABLED"; then
    [ -z "$new_only" ] || { echo "user $user is disabled, and stays so"; continue; }
    kc update "users/${ids[$user]}" -r "$REALM" -s enabled=true
    ! has_account "$user" || usermod --expiredate '' "$user"
    { grep -vx "$user" "$DISABLED" || true; } | keep "$DISABLED"
    echo "user $user enabled"
  fi
done

if [ -n "$set_managers" ]; then
  group=$(group_id workbench-managers)
  [ -n "$group" ] || group=$(kc create groups -r "$REALM" -i -s name=workbench-managers)
  members=$(kc get "groups/$group/members" -r "$REALM" -q max=-1 | jq -r '.[].username')
  for user in $members; do
    [[ " ${managers[*]} " == *" $user "* ]] || kc delete "users/${ids[$user]}/groups/$group" -r "$REALM"
  done
  for user in "${managers[@]}"; do
    grep -qx "$user" <<< "$members" || kc update "users/${ids[$user]}/groups/$group" -r "$REALM" -n
  done
fi
[ -z "$failed" ] || exit 1
