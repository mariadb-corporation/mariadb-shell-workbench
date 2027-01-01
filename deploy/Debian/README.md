# MariaDB Shell Workbench on a Debian server (multi-user)

One MariaDB Shell Workbench per Linux user, started on demand, behind a Keycloak login with an
authenticator app code for every login. For a server on Debian 13 or Ubuntu 24.04, arm64 or x86_64,
with a public DNS name or without one ([Certificates](#certificates)); 4 GB of RAM hold about two working users (an IDE needs about 1.3 GB).
The Raspberry Pi OS setup (`../Raspberry-Pi-OS/`, one user) uses the base, Keycloak and REST
scripts of this folder.

```
browser -> nginx :443  <host>, webview.<host>        (see Certificates)
             /sso/     -> Keycloak https://127.0.0.1:843    (podman, data in the local MariaDB
                            through its Unix socket; nginx checks its certificate)
             /grafana/ -> Grafana http://127.0.0.1:845, if there is one, for who may use the Workbench
             /oauth2/  -> oauth2-proxy /run/oauth2-proxy/oauth2-proxy.sock   (podman)
             /         -> auth_request: workbench-spawner (/run/mariadb-shell-workbench/spawner.sock)
                            asks oauth2-proxy who is logged in, creates the Linux account at the
                            first login, starts mariadb-shell-workbench@<user>, names the user
                       -> /run/mariadb-shell-workbench/ide.d/<user>.sock   (Theia as <user>)
```

## Files

| File | Installed as | What |
| --- | --- | --- |
| `setup-base.sh` | - | Swap, nginx, certbot, podman, MariaDB server, ripgrep, build tools, Node 24, MariaDB Shell (`/opt/mariadb-shell/<version>`) |
| `install-restd.sh` | - | MariaDB REST daemon from a release tarball (`/opt/mariadb-restd/<version>`), downloaded from the releases of `github.com/mariadb-corporation/rest-daemon` |
| `setup-restd-proxy.sh` | `/etc/nginx/sites-available/restd-proxy`, `/etc/mariadb-restd/proxy.conf` | The users' REST daemons behind nginx under a host of their own (see "REST daemons") |
| `setup-certificate.sh` | `/etc/nginx/snippets/workbench-tls.conf`, `/etc/mariadb-shell-workbench/tls/`, `own-ca/` | The certificate for both names (see "Certificates"); run by `setup-keycloak.sh` and `setup-workbench.sh` |
| `setup-keycloak.sh` | - | Keycloak database and its password, Keycloak, login theme (`keycloak-theme/`, on MariaDB Shell's `mariadb-mcp`), first nginx vhost |
| `keycloak.container` | `/etc/containers/systemd/` | Keycloak 26 under `/sso`, HTTPS only on the loopback, local cache (no cluster ports), 512 MB heap |
| `mariadb-socket.sh`, `mariadb.socket.conf` | `/etc/systemd/system/mariadb.socket.d/workbench.conf` | MariaDB with systemd socket activation, loopback only (run by `install-keycloak.sh`) |
| `install-keycloak.sh` | `/etc/containers/systemd/keycloak.container`, `/etc/mariadb-shell-workbench/keycloak-ca/`, `keycloak-tls/`, `/etc/nginx/snippets/workbench-keycloak.conf` | Keycloak's quadlet, its database account, its certificate from a CA of the server's own, a restart when either changed (run by `setup-keycloak.sh` and `setup-workbench.sh`) |
| `setup-keycloak-realm.sh` | - | Realm `workbench`: theme, password + authenticator app flow, client, group, users |
| `set-users.sh` | - | Makes users, takes their access away or gives it back, and sets the managers (see "Users") |
| `keycloak-login.sh` | - | Sourced by the two above: `kcadm`, logged in |
| `is-manager.py` | - | Says whether a user is a manager now (see "Users") |
| `build-workbench.sh` | - | The build itself, run by `setup-workbench.sh` and `build-package.sh` |
| `build-package.sh` | - | On any machine with Docker: builds the server package (see below) |
| `install-package.sh` | - | In the package: installs it |
| `configure-workbench.sh` | `/usr/local/sbin/configure-workbench` | After that: host name, certificate, Keycloak and its users, in one command |
| `setup-workbench.sh` | - | Build in `/opt/mariadb-shell-workbench`, units, spawner, oauth2-proxy, full nginx vhost |
| `deploy-workbench.sh` | - | From the development machine: copy the tree and the MariaDB extensions, run `setup-workbench.sh` |
| `mariadb-shell-workbench@.service` | `/etc/systemd/system/` | One IDE per user: socket, sandbox, memory and CPU limits, `dev@mariadb` install |
| `workbench-spawner.py`, `.service` | `/usr/local/lib/mariadb-shell-workbench/`, `/etc/systemd/system/` | Login check, accounts, IDEs on demand, idle IDEs (no tab connected) stopped after 90 minutes |
| `oauth2-proxy.container` | `/etc/containers/systemd/` | Login against the realm, group `workbench-users` only |
| `nginx-workbench.conf` | `/etc/nginx/sites-available/workbench` | The vhost for both names |
| `keycloak-theme/mariadb-shell-workbench/` | `/etc/mariadb-shell-workbench/keycloak-themes/` | The login page's texts, on MariaDB Shell's `mariadb-mcp` theme |

Secrets live in `/etc/mariadb-shell-workbench/` (root, mode 600): Keycloak's database and bootstrap
admin passwords, the client secret, the initial passwords of the users `set-users.sh` created.
They never appear on a command line: other users on the server can read process lists.

## From the server package

Each release has the Workbench built for a server on Debian 13, for x64 and arm64, with everything that
does not come from Debian: Node.js, MariaDB Shell, and the images of Keycloak and oauth2-proxy. The
server needs Debian's package source, or a mirror of it, and nothing else from the internet, nor a
compiler. As root there:

```sh
tar -xzf mariadb-shell-workbench-server-<version>-linux-<arch>.tar.gz
mariadb-shell-workbench-server-<version>-linux-<arch>/app/deploy/Debian/install-package.sh
configure-workbench workbench.lan alice bob
```

The certificate is one of the server's own CA unless `CERTIFICATE` says otherwise ([Certificates](#certificates)).
The users' first passwords are in `/etc/mariadb-shell-workbench/initial-passwords`. A newer package is
installed the same way: it stops the running IDEs, and `configure-workbench` with the same host name completes it.

To build one, with both MariaDB extensions unpacked in `plugins/`, `deploy/Debian/build-package.sh` needs
Docker only (`DOCKER_HOST=ssh://<user>@<host>` for another machine's).

## Setup from the source tree

DNS: `<host>` and `webview.<host>` point to the server, and ports 80 and 443 reach it (Let's
Encrypt). Copy this folder to the server (`scp -r deploy/Debian root@<host>:workbench-setup`) and
run, as root there (or with sudo):

```sh
./setup-base.sh
./install-restd.sh mariadb-restd-<version>-linux-<arch>.tar.gz SHA256SUMS   # see the script's header
./setup-keycloak.sh <host>
./setup-keycloak-realm.sh <host> <user>...    # Keycloak users; Linux accounts follow at first login
./setup-restd-proxy.sh <rest-host>             # a sibling of <host>, with its own DNS name
```

`setup-keycloak.sh` takes the `mariadb-mcp` theme from the installed MariaDB Shell;
`MARIADB_MCP_THEME=<folder>` points it at a newer one (mariadb-shell-plugins'
`mcp_plugin/keycloak-theme/mariadb-mcp`). The REST daemon steps are optional.

From the development machine, with both MariaDB extensions unpacked in `plugins/`:

```sh
deploy/Debian/deploy-workbench.sh <host>              # --no-build when only scripts changed
SSH_TARGET=admin@<host> deploy/Debian/deploy-workbench.sh <host>   # a sudo user instead of root
```

**Shown inside a cloud console** (a userscript): the console's origin must be
allowed to frame the IDE and the login page. Set `FRAME_ANCESTORS` (space-separated origins) for
`setup-keycloak-realm.sh` and `deploy-workbench.sh` (or `setup-workbench.sh`) once; both keep it in
`/etc/mariadb-shell-workbench/frame-ancestors`:

```sh
FRAME_ANCESTORS="https://console.example.com" ./setup-keycloak-realm.sh <host>
FRAME_ANCESTORS="https://console.example.com" deploy/Debian/deploy-workbench.sh <host> --no-build
```

## Users

```sh
./set-users.sh alice bob                       # new users, each with a first password
./set-users.sh --disable "bob"                 # out at once
./set-users.sh bob                             # back in, with the password and app bob had
./set-users.sh --managers "alice"              # exactly these are managers
```

- **Disabled** means: refused at the next request (`/etc/mariadb-shell-workbench/disabled-users`,
  which the spawner reads each time; Keycloak alone would take up to an hour, until oauth2-proxy asks
  it again), disabled in Keycloak with the sessions ended, the Linux account expired, and every
  process of the user killed, sandboxes and REST daemons included. Files stay. Running the setup
  again does not let them back in. On Raspberry Pi OS, which has no spawner, only Keycloak's part
  applies: a login still open there ends within the hour.
- **Managers** are the Keycloak group `workbench-managers`. The Workbench itself gives them nothing;
  it is for services of the server, which ask `is-manager.py <user>` as root (exit code 0 yes, 1 no,
  2 not known): it asks Keycloak each time, so who is taken out is out at once.

## Certificates

`CERTIFICATE`, set once for `setup-keycloak.sh`, chooses the certificate for `<host>` and
`webview.<host>`; `/etc/mariadb-shell-workbench/certificate` keeps the choice.

| `CERTIFICATE` | For | Renewal |
| --- | --- | --- |
| `letsencrypt` (default) | A public DNS name, with port 80 reachable | By certbot |
| `own` | A server without a public name: a CA of its own, made there | By `workbench-certificate.timer`, 60 days before it ends |
| `files` | A certificate of your organization's CA, or any other: `TLS_CERT` (with its chain), `TLS_KEY`, and `TLS_CA` unless a public CA issued it | Yours: `TLS_CERT=... TLS_KEY=... ./setup-certificate.sh <host>` |

```sh
CERTIFICATE=own ./setup-keycloak.sh workbench.lan
```

With `own` and `files`, both names have to lead to the server on each user's machine: through your
network's DNS, or a line in its `/etc/hosts` (`<address> <host> webview.<host>`). An IP address
instead of a name does not work, as extension views need the second name.

With `own`, every browser has to trust the CA once. Copy it over SSH, not from a web page, and
import it (Firefox: Settings > Certificates > Authorities; macOS: Keychain Access; Windows:
Trusted Root Certification Authorities):

```sh
scp root@<server>:/etc/mariadb-shell-workbench/own-ca/ca.crt workbench-ca.crt
```

The CA is limited to `<host>` and the names below it, and signs for no IP address, so trusting it lets nobody impersonate other
sites. Its key stays on the server. `setup-restd-proxy.sh` still needs Let's Encrypt.

## REST daemons

The users' MariaDB REST daemons (set up from the IDE with MariaDB Shell's REST tools) are served
by nginx with a Let's Encrypt certificate of their own host, `<rest-host>`:
`https://<rest-host>:<port>/...` for public ports 8443-8462. A daemon listens on `127.0.0.1`
without TLS on its port + 10000; the tools do that by themselves when
`/etc/mariadb-restd/proxy.conf` names the host (MariaDB Shell's TLS proxy mode). Each port also
has a default server that rejects the TLS handshake, so no other name is answered there.

**`<rest-host>` must be outside the Workbench's cookie domain:** a sibling such as
`webapps.example.com` beside `workbench.example.com`, never `<host>` itself or a name below it
(oauth2-proxy's login cookie is set for `.<host>`). Nothing ties a daemon port to a Linux user:
any user can listen on a port whose daemon is stopped, and nginx then serves that under
`<rest-host>`'s name and certificate. Under the Workbench's name, browsers would send it the
login cookie, and a replayed cookie opens the victim's IDE. Sub-paths under `<host>` would be
worse (the IDE's own origin) and break MRS's root-relative links. The same squatting can still
impersonate another user's REST service under `<rest-host>`; it reaches no Workbench session.

## Isolation

- Each IDE runs as its user, with private `/tmp`, the other homes hidden, `NoNewPrivileges`, and
  `MemoryMax`/`CPUQuota`. Homes are mode 0700.
- Theia listens on a Unix socket (`THEIA_SOCKET`, patch in `patches/@theia+core+*.patch`). With
  TCP ports on the loopback, any user with a terminal could open another user's IDE and skip the
  login. Theia binds it in `/run/mariadb-shell-workbench/<user>/` (`<user>:www-data 2750`), and
  the unit's `ExecStartPost` (`workbench-spawner.py publish <user>`, as root) moves it to
  `/run/mariadb-shell-workbench/ide.d/<user>.sock`. `ide.d` is `root:www-data 0750`: only root
  changes it, and only the user's IDE and nginx reach a socket in it. `publish` checks the moved
  file (a socket of the user's), or removes it and fails the start. Theia keeps listening on the
  moved socket; nginx and the spawner connect only to `ide.d`.
- Keycloak listens with HTTPS only, on `127.0.0.1:843` and its management port 844 (below 1024,
  so no other account binds them first; see `keycloak.container`), with a certificate for
  `keycloak.workbench.internal` from a CA that `install-keycloak.sh` creates in
  `/etc/mariadb-shell-workbench/keycloak-ca/` (root only). nginx verifies that certificate
  (`proxy_ssl_verify`, that CA alone), and so do `kcadm` and the setup scripts' health check. The
  key (`keycloak-tls/`) is `root:root 0440`: Keycloak's container user (1000, group 0) reads it,
  no account on the host does. The certificate is renewed 30 days before it expires, at the next
  run of `setup-workbench.sh`.
- MariaDB listens on `127.0.0.1:3306` and its socket only, through systemd socket activation
  (`mariadb-socket.sh`): systemd holds both, also while MariaDB restarts, so no other account binds
  them first; `bind-address` in `/etc/mysql` no longer applies.
- `/grafana/` is for a Grafana without a login of its own on port 845, such as MariaDB Shell's `dba`
  plugin sets up on a management node; without one, nginx says so. The page has the IDE's origin, so
  its port is below 1024: no user can listen there. nginx passes neither the login cookie nor an
  `Authorization` header on to it.
- The spawner socket is `root:www-data 0660`: only nginx can ask it to create accounts or start IDEs.
- nginx and the spawner reach oauth2-proxy through `/run/oauth2-proxy/oauth2-proxy.sock`, not a
  TCP port: the directory is `65532:www-data 2750` (created by the unit), so only root and
  oauth2-proxy's user create files in it, and the socket (`0660`, group `www-data`) takes
  connections from nginx and root only.
- A Keycloak user maps to a Linux account only under a valid name, and an existing account must be
  in group `workbench`, so `root` or `www-data` never map to a system account.
- SSH with keys only (`/etc/ssh/sshd_config.d/00-workbench.conf` from `setup-base.sh`; the
  first value sshd reads wins, so it overrides cloud-init's drop-in). Only where the account
  running `setup-base.sh` already logs in with a key; `SSH_KEYS_ONLY=no` leaves sshd alone.
- Accounts get user and group IDs from 10000 on: Keycloak's container runs as UID 1000 on the
  host, and an account with that ID could signal it. Node.js is unpacked with `--no-same-owner`
  (its tarball's files belong to 1001:1001, which would have made the account with that ID own
  `/usr/local/bin/node`).
- Sandboxes and REST daemons outlive the IDE: the spawner (every minute) and the IDE's `ExecStop`
  move them from the IDE's cgroup into scopes in `workbench-daemons-<user>.slice` (limits like an
  IDE's). A reboot still ends them, and nothing starts them again.

## Keycloak notes

- No email address anywhere: there is no mail server to verify one, and oauth2-proxy fails the
  login with a 500 on an unverified email in the token. The user profile asks for neither email
  nor names, the client's tokens carry no `email` scope, and oauth2-proxy uses the user name.
- Every login needs password and authenticator app code (flow `browser-otp`); Keycloak's default
  asks for a code only if the user has set one up.
- The bootstrap `admin` is temporary: replace it with a permanent admin with an authenticator app.
- A Keycloak restart clears `kcadm`'s login inside the container: log in again before `kcadm` calls.
