# Sourced by the scripts that change Keycloak's realm (run as root): one of them runs at a time, those
# it calls included. After kc_login, which needs Keycloak ready, kc runs kcadm as the bootstrap admin.
if [ -z "${WORKBENCH_REALM_LOCKED:-}" ]; then
  exec 9> /etc/mariadb-shell-workbench/realm.lock
  flock 9
  export WORKBENCH_REALM_LOCKED=1
fi
REALM=workbench
kc() { podman exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }
# kcadm trusts only install-keycloak.sh's CA (its truststore holds no secret, so its password is
# none). "config truststore" keeps it for every later kcadm call; "config credentials
# --truststore" does not.
kc_login() {
  podman exec keycloak bash -c 'set -e; T=~/.keycloak/truststore.p12; mkdir -p ~/.keycloak; rm -f $T
  keytool -importcert -noprompt -alias workbench-keycloak-ca -file /opt/keycloak/conf/tls/ca.crt -keystore $T -storetype PKCS12 -storepass truststore >/dev/null 2>&1
  /opt/keycloak/bin/kcadm.sh config truststore --trustpass truststore $T
  KC_CLI_PASSWORD=$KC_BOOTSTRAP_ADMIN_PASSWORD /opt/keycloak/bin/kcadm.sh config credentials --server https://127.0.0.1:$KC_HTTPS_PORT/sso --realm master --user admin' >/dev/null
}
# The ID of a group of that very name; nothing where there is none.
group_id() { kc get groups -r "$REALM" -q search="$1" | jq -r --arg name "$1" '.[] | select(.name == $name) | .id'; }
