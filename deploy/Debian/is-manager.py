#!/usr/bin/python3
"""Whether a user may manage the deployment now (run as root): in Keycloak's group
workbench-managers and enabled there, and not in disabled-users (set-users.sh).

  is-manager.py <user>      exits 0 for yes, 1 for no, 2 where that could not be told

Asks Keycloak itself: the groups oauth2-proxy knows are up to an hour old. Over its REST API, as
kcadm starts a JVM per call and this is asked at each request.
"""
import json
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

CONF = "/etc/mariadb-shell-workbench"
KEYCLOAK = "https://127.0.0.1:843/sso"     # KC_HTTPS_PORT in keycloak.container
REALM = "workbench"
GROUP = "workbench-managers"
NAME = re.compile(r"[a-z][a-z0-9_-]{0,31}")     # NAME in workbench-spawner.py
TIMEOUT = 10


def read(name):
    with open(f"{CONF}/{name}", encoding="utf-8") as f:
        return f.read()


def is_manager(user):
    try:
        if user in read("disabled-users").split():
            return False
    except FileNotFoundError:
        pass
    # No proxy of the environment's: this carries the admin's password.
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=f"{CONF}/keycloak-ca/ca.crt")))

    def ask(path, token=None, **form):
        request = urllib.request.Request(KEYCLOAK + path, urllib.parse.urlencode(form).encode() if form else None,
                                         {"Authorization": f"Bearer {token}"} if token else {})
        with opener.open(request, timeout=TIMEOUT) as answer:
            body = answer.read()
        return json.loads(body) if body else None

    login = "/realms/master/protocol/openid-connect"
    session = ask(f"{login}/token", grant_type="password", client_id="admin-cli", username="admin",
                  password=read("keycloak-admin-password").strip())
    try:
        token, users = session["access_token"], f"/admin/realms/{REALM}/users"
        found = ask(f"{users}?{urllib.parse.urlencode({'username': user, 'exact': 'true'})}", token)
        account = next((one for one in found if one["username"] == user), None)
        if account is None or account.get("enabled") is not True:
            return False
        groups = ask(f"{users}/{account['id']}/groups?max=1000", token)
        return any(group["path"] == f"/{GROUP}" for group in groups)
    finally:
        try:
            ask(f"{login}/logout", client_id="admin-cli", refresh_token=session["refresh_token"])
        except (OSError, KeyError):
            pass     # it runs out by itself


if __name__ == "__main__":
    if len(sys.argv) != 2 or not NAME.fullmatch(sys.argv[1]):
        print("usage: is-manager.py <user>", file=sys.stderr)
        sys.exit(2)
    try:
        sys.exit(0 if is_manager(sys.argv[1]) else 1)
    except Exception as e:  # any failure is no answer, never a "no" or a "yes"
        print(f"Keycloak could not be asked: {e}", file=sys.stderr)
        sys.exit(2)
