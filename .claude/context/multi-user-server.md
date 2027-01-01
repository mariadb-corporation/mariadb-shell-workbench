# Multi-user server and REST daemons

[Back to the index](../PROJECT_CONTEXT.md)

Part of the architecture: the multi-user server of `deploy/Debian/` and the REST daemons behind nginx.

- **Multi-user server (`deploy/Debian/`, details in its `README.md`):** IDEs started on demand, Linux
  accounts created at the first login, Keycloak inside the server, every login with password and
  authenticator app code.
  - nginx `auth_request` → `workbench-spawner` (Python, root, on `/run/mariadb-shell-workbench/spawner.sock`,
    `root:www-data 0660`) asks oauth2-proxy who is logged in (over its socket, below), creates the account (home 0700,
    `~/workspace`, group `workbench`; an existing account must be in that group, so `root` never
    maps), starts `mariadb-shell-workbench@<user>.service` and answers `X-Workbench-User`; nginx proxies to
    `/run/mariadb-shell-workbench/ide.d/<user>.sock`. TCP ports on the loopback would let any user
    with a terminal open another's IDE. Theia binds its socket (`THEIA_SOCKET`) in
    `/run/mariadb-shell-workbench/<user>/` (`<user>:www-data 2750`); nothing connects there. The
    unit's `ExecStartPost=+... workbench-spawner.py publish <user>` waits for the socket (the unit
    is `Type=simple`), `rename()`s it into `ide.d` (`root:www-data 0750`, created by an `ExecStartPre` `install -d`,
    changed only by root; the `.` keeps any user name from owning it, as the per-user
    `install -d` would), then checks the new path with `lstat`: a socket of the user's uid, else
    removed and the start fails. Keep the check after the move, on the root-owned path. The
    socket keeps Theia's owner and mode (`<user>:www-data`, `UMask=0007` in the setgid directory). The spawner answers only once the IDE
    accepts a connection on its socket: Theia leaves the socket file behind when it stops, and
    trusting the file sends a login after an idle stop to nginx's 503 page ("could not be
    started"). The unit's `ExecStopPost` removes `ide.d/<user>.sock`; the connection check stays the test.
  - oauth2-proxy listens on no TCP port: nginx (`location /oauth2/`) and the spawner
    (`OAUTH2_PROXY`, `UnixHTTPConnection`) reach it at `/run/oauth2-proxy/oauth2-proxy.sock`. The
    directory is `65532:www-data 2750`, made by the quadlet's `ExecStartPre` `install -d` (which
    also removes a socket a crash left, or the listen fails): only root and the image's user
    create files in it (65532 is outside the accounts' `ID_RANGE`). The socket's mode comes from
    oauth2-proxy's `--http-address=unix://<path>,mode=0660` (chmod after the bind, so the
    container's umask does not matter), its group `www-data` from the setgid directory: nginx and
    root connect, nobody else. oauth2-proxy trusts X-Forwarded-* from every peer on a Unix
    socket (`isUnixSocketRemoteAddr`), so `--trusted-proxy-ip` has no effect there and is gone;
    its log takes the client from X-Real-IP, which nginx sets on the auth subrequest and the
    spawner forwards. `setup-workbench.sh` restarts the spawner and reloads nginx before it
    restarts oauth2-proxy, so the old TCP-port oauth2-proxy of an upgrade holds its port until
    nothing connects there any more. A spawner that cannot reach the socket answers 503.
  - Idle stop (`WORKBENCH_IDLE_MINUTES=90` in `workbench-spawner.service`): no heartbeat or
    activity measure; every 60 s the spawner asks `ss` whether anything is connected to an IDE's
    `theia.sock` (`ss` shows the address a socket was bound with, which the move to `ide.d`
    keeps: `bound_path()` in the spawner). An open tab holds Theia's socket.io WebSocket (pings every 25 s, nginx allows a
    day without traffic), so an IDE with a tab open is never stopped, however long an operation
    runs. The clock starts when the last tab disconnects (closed, or a sleeping laptop: dropped
    after about 45 s); 90 minutes cover a lunch break, and on wake socket.io reconnects to the
    same backend. A stop ends everything left in the IDE's cgroup (terminals, the MCP server and
    its operations). Independent of the 15 h login: an open WebSocket is checked only when it
    opens. Longer means a closed tab's IDE holds its memory (up to 1.5 GB) longer.
  - Sandboxes and REST daemons outlive the IDE (they may serve web apps on the REST host).
    MariaDB Shell's start scripts detach them (sandbox: a bash restart loop with `mariadbd`
    under it; `mariadb-restd` alone), but they stay in the IDE's cgroup, and systemd's stop
    (`KillMode=control-group`) ends the whole cgroup. `adopt_daemons()` in the spawner, run every
    minute and from the IDE unit's `ExecStop` (which systemd also runs when the IDE exits on its
    own), moves every `mariadbd`/`mariadb-restd` in the cgroup, with its orphaned shell parent,
    into a transient scope `workbench-daemon-<user>-<pid>.scope` (`busctl` StartTransientUnit with
    `PIDs`: `systemd-run --scope` can only start new processes) in
    `workbench-daemons-<user>.slice` (user name `systemd-escape`d, a `-` would nest slices),
    limits like an IDE's set with `systemctl set-property --runtime`. They keep the IDE's mount
    namespace (its private `/tmp` is deleted at the stop; the sandbox's tmpdir and socket are in
    its own folder). A reboot ends them and nothing restarts them (next steps).
  - Account IDs from 10000 (`useradd -K UID_MIN=...` in the spawner): Keycloak's container runs
    as host UID 1000, and an account with that ID could signal (kill) it. Node.js is unpacked
    with `--no-same-owner`: its tarball's files are 1001:1001, which root's tar keeps. SSH takes
    keys only (`sshd_config.d/00-workbench.conf` from `setup-base.sh`).
  - The template unit: `User=%i`, `NoNewPrivileges`, `PrivateTmp`, `ProtectHome=tmpfs` +
    `BindPaths=/home/%i`, `MemoryHigh=1536M`/`MemoryMax=2G`, `CPUQuota=150%`.
    With MariaDB Shell Agent loaded an IDE needs about
    1.2–1.4 GiB (MariaDB Shell Agent's four CLI processes alone 700–850 MiB); at 1G it swapped. The
    daemon scopes keep 1G/1536M (`DAEMON_LIMITS` in the spawner).
  - Keycloak 26 in podman under `/sso` (data in the local MariaDB, `KC_CACHE=local`: otherwise JGroups
    listens on all interfaces), realm `workbench`, login theme `mariadb-shell-workbench`. Its own browser flow
    `browser-otp` makes the code required (Keycloak's default asks only users who set one up).
    Keycloak listens with HTTPS only (`KC_HTTP_ENABLED=false`), on `127.0.0.1:843` and the
    management port 844 (which inherits the TLS settings); it has no Unix socket option. Ports
    below 1024, so no other account can bind them first and keep Keycloak from starting: the
    quadlet's `AddCapability=NET_BIND_SERVICE` grants the image's non-root user only that
    capability (ambient).
    Keycloak reaches MariaDB through its Unix socket, not TCP: the quadlet mounts `/run/mysqld`
    read-only (the directory, not the socket file; tmpfiles.d creates the directory, owned by
    mysql, so it stays across MariaDB restarts) and the JDBC URL has
    `localSocket=/run/mysqld/mysqld.sock`. The account is `'keycloak'@'localhost'`;
    `install-keycloak.sh` creates it (every deploy runs that script, not `setup-keycloak.sh`) and
    drops the former `'keycloak'@'127.0.0.1'`. `setup-keycloak.sh` keeps the database and the
    password file. A MariaDB restart, even an automatic one after a crash, restarts Keycloak too
    (`Requires=`).
    `install-keycloak.sh` (Debian's, also run by the Pi's `setup-workbench.sh`) owns it: a CA in
    `/etc/mariadb-shell-workbench/keycloak-ca/` (root 0700, replaced when it would expire before
    a new certificate), a certificate for `keycloak.workbench.internal` and `IP:127.0.0.1` in
    `keycloak-tls/` (renewed 30 days before expiry, or when the key is missing or not the
    certificate's), the quadlet, a restart only when one of them changed or Keycloak isn't
    running, and the wait for readiness. The key is `root:root 0440`: the image's user is 1000 with group 0, so group 0
    reads it through the bind mount and no host account owns it (on a Pi, 1000 is a person).
    nginx reaches Keycloak through `/etc/nginx/snippets/workbench-keycloak.conf`, which the
    script writes and all three vhosts (both setups, `setup-keycloak.sh`'s first one) `include`:
    `proxy_ssl_verify` with that CA alone and `proxy_ssl_name` the certificate's name. kcadm
    (`setup-keycloak-realm.sh`) gets a PKCS12 truststore built with the image's `keytool` and set
    with `kcadm config truststore` (`config credentials --truststore` would apply to that one call
    only, so the next call fails on the certificate); it and the health check connect to
    `https://127.0.0.1:...` (the IP is in the certificate): the management port answers 400 to
    a `Host` header with the certificate's name. On an upgrade, the script points an old vhost's
    `proxy_pass` to Keycloak's former plain port at the snippet (sed) once Keycloak is ready, so
    running `setup-keycloak.sh` alone works too; `setup-workbench.sh` then writes the new vhost.
    No email anywhere: no mail server verifies one and oauth2-proxy fails the callback (500) on an
    unverified email, so the client has no `email` default scope, oauth2-proxy requests
    `openid profile` with `--oidc-email-claim=preferred_username`, and the user profile requires no
    email or names. Secrets reach `kcadm` through stdin or the environment, never a command line.
  - MariaDB keeps TCP `127.0.0.1:3306` (the instance holds other data too), with systemd socket
    activation: `mariadb-socket.sh` (run by `install-keycloak.sh`) installs
    `mariadb.socket.conf` as a `mariadb.socket` drop-in (the socket and `127.0.0.1:3306` only) and
    switches over once. systemd holds both from `sockets.target` on (before cron) and while MariaDB
    is stopped or restarts, so no other account binds them first; MariaDB then ignores
    `bind-address` and `port` in `/etc/mysql`.
  - MariaDB Shell and `mariadb-restd` for all users in `/opt/<name>/<version>`, linked in
    `/usr/local/bin` (MariaDB Shell's release pinned in `setup-base.sh`; `install-restd.sh` takes a
    release tarball of `mariadb-corporation/rest-daemon` and its `SHA256SUMS`).
  - In an unprivileged LXC container (Proxmox VE's Debian 13 template): the `nesting` feature is
    required (without it systemd runs degraded: its `/tmp`, `/run/lock` and mqueue mounts fail).
    `keyctl` is not: podman runs Keycloak and oauth2-proxy with `keyring = false` in a
    `/etc/containers/containers.conf.d/` file. `setup-base.sh` makes no swap file in a container
    (the host gives it swap; 8 GB of RAM do without) and restarts sshd with `try-restart`: the
    template's sshd is socket-activated, so `ssh.service` may not run, and a reload makes a running one
    lose the port and fail.
    The template lacks `rsync` (for `deploy-workbench.sh`) and every locale but `C`.
  - The site's certificate (`setup-certificate.sh`; the kind is kept in
    `/etc/mariadb-shell-workbench/certificate`): `letsencrypt`, `own` or `files`. The vhosts include
    `snippets/workbench-tls.conf` and know no kind. With `own` and `files`, `tls/ca.crt` is the CA
    oauth2-proxy trusts, which reaches Keycloak at `https://<host>/sso` (lines added to its
    quadlet, as its image knows the public CAs only and podman 4's quadlet reads no drop-ins), and both names lead to
    127.0.0.1 in `/etc/hosts` where they do not resolve. The own CA is limited to `<host>` by name
    constraints, which must exclude IP addresses too (a kind of name not listed is unlimited), so another host name gets a new CA, which browsers have to trust again.
  - Server package (`build-package.sh`, `install-package.sh`): what `setup-base.sh` downloads as its publishers
    have it, with their checksums, the two images as archives, and the built tree without `node_modules`: `lib/backend`
    is one bundle with its native modules beside it. Only Debian's packages come from elsewhere at the install.
    `setup-base.sh` serves both ways (`DOWNLOAD_TO`, `DOWNLOADS`). Built on Debian 13: the native
    modules need its glibc, so not for Ubuntu 24.04.
  - The dba plugin of mariadb-shell-plugins calls these by name, on servers of other releases than its own, so they
    stay where they are and keep their arguments: the package's `install.sh`, and in `deploy/Debian/`
    `configure-workbench.sh`, `set-users.sh`, `install-keycloak.sh` (to wait for it) and `is-manager.py`.
  - Proxmox template (`deploy/Proxmox/`): the server package installed, made with Proxmox's DAB, which needs LXC but no Proxmox. DAB runs as a
    user, so its container is unprivileged, and that user needs a group of its own on the work folder. DAB
    bootstraps without a network and brings `lo` up, which fails with a shared one: `run-dab.sh` restarts
    the container with Docker's network for apt, and with `/sys` and `/dev/shm`, which podman
    needs. No systemd runs in it. DAB's `tar` drops extended attributes without `TAR_OPTIONS`.
    `dab exec` and `pct exec` have no `/usr/local/bin` in their PATH. The empty `/etc/machine-id` makes a container's
    first boot apply systemd's presets, which enables installed services again: disabling one in
    the template has no effect. Proxmox makes the SSH host keys when it creates a container.
  - Framed by a console: `frame-ancestors` for both host names (the webview host also allows the
    IDE's origin), `SameSite=None` for oauth2-proxy's cookie and `theia-connection-token`, the
    realm's CSP without X-Frame-Options.
- **REST daemons on a shared server: TLS terminated by nginx, under a host of their own**
  (`setup-restd-proxy.sh <rest-host>`). Chosen over a certificate path all users read (the site's
  key would let any user impersonate the site). A daemon listens on `127.0.0.1` without TLS on its
  public port + 10000; nginx serves public ports 8443–8462 with the REST host's certificate and
  rejects the TLS handshake for any other name there. MRS's response links are root-relative, so
  nothing is rewritten, and sub-paths under one host would break them. The REST host must be outside
  the Workbench's cookie domain (a security review found that any user can listen on a stopped
  daemon's port; under the Workbench's name or below it, browsers would send that content the login
  cookie). The tool side is the TLS proxy mode of mariadb-shell-plugins' REST tools
  (`restd.proxy()`), set for every user in `/etc/mariadb-restd/proxy.conf`
  (`MARIADB_RESTD_PROXY_*`): environment variables do not reach the MCP server, because the VS Code
  extension starts it through the MCP SDK's stdio client, which passes on only `HOME`, `LOGNAME`,
  `PATH`, `SHELL`, `TERM` and `USER`. The extension never knows the REST host: it opens the `url`
  MariaDB Shell reports per deployment (`restd.get_restd_status`, `restd.configure_restd`), in
  the REST Daemons view, the sandbox REST setup and the MRS views (`restdFor()` matches a row's
  server and metadata schema to a deployment). Only where no deployment matches does it fall back
  to its setting `mariadb.mrs.restDaemonUrl`, which on a shared server knows no REST host (could be
  preset in `package.json`, for one fixed port only).
