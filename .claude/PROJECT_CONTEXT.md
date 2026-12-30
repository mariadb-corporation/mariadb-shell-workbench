# Project context: mariadb-shell-workbench

## Project

The MariaDB Shell Workbench (formerly "MariaDB Cloud Workbench" and "Cloud IDE"; repo, folder and
systemd unit `mariadb-shell-workbench`): a browser IDE built on Eclipse Theia that hosts two MariaDB
VS Code extensions: the MariaDB Shell extension (its `.vsix` comes from the separate
`vscode-extension` repository), which runs on the MariaDB Shell, and the MariaDB Shell Agent AI agent
(universal `.vsix` from the separate `mariadb-shell-agent` repository, a rebranded Qwen Code fork,
formerly MariaDB Code / `mariadb-code`; checked out next to this one as `../mariadb-shell-agent`).
It runs from a server of one's own behind nginx, oauth2-proxy and Keycloak: one IDE for one user on
a Raspberry Pi (`deploy/Raspberry-Pi-OS/`), or one IDE per Linux user on a Debian or Ubuntu server
(`deploy/Debian/`, also as a Proxmox LXC template, `deploy/Proxmox/`). It can be shown inside cloud vendor
consoles by userscripts, and also builds as a desktop app (Electron, `electron/`,
`npm run build:standalone`) with both extensions bundled.

**Installation-specific context** (particular hosts, their live configuration, the console
userscripts) is in `private/PROJECT_CONTEXT.md`, which is not in this repository. Read it too when
it exists; a fact that names a particular host, address, account or machine goes there, never here.

## Context files

| File | What is in it |
| --- | --- |
| [`context/architecture.md`](context/architecture.md) | Key decisions: request path, building on the server, the MariaDB Shell, the desktop app's bundled tools, release builds, webviews, login and Keycloak theme, side bars, iframe constraints, Theia patches, theme, MariaDB Shell Agent |
| [`context/multi-user-server.md`](context/multi-user-server.md) | The multi-user server of `deploy/Debian/` (spawner, idle stop, daemons outliving the IDE, accounts, units, Keycloak, installs, framing) and REST daemons behind nginx on a REST host of their own |
| [`context/files.md`](context/files.md) | The files that matter, path by path |
| [`context/gotchas.md`](context/gotchas.md) | Gotchas and things not to repeat |

Read this index first, then only the files the task touches. Current state and next steps stay here.

## Current state

- Single-user (Pi) and multi-user (Debian) deployments work end to end in a real Firefox, also
  framed inside cloud vendor consoles: Keycloak login in the iframe → Theia → MariaDB extension
  (Connections view lists, New Connection webview form renders). On the multi-user server: login with
  authenticator app, the Linux account created at the first login, an IDE per user; tested isolation
  (another user cannot reach an IDE socket, the spawner socket or a home). The multi-user server also
  runs in an unprivileged Debian 13 LXC container on Proxmox VE with a certificate from a CA of its
  own: logins with authenticator app code, IDEs of two users, restarts and the idle stop's
  WebSocket check tested there without a browser.
- MariaDB Shell Agent: secondary side bar entry, onboarding and provider picker work; in a local Theia
  the workspace loads and chat works through the daemon bridge with no direct browser request to the
  daemon.
- REST daemons behind nginx on a REST host of their own work end to end in Firefox; the REST tools'
  TLS proxy mode is in MariaDB Shell from 26.11.
- The Proxmox template (`deploy/Proxmox/`) works end to end without a browser: a container made from it is
  configured by one command, two users sign in with an authenticator app code, each sees only
  their own files, and everything is back after a reboot.
- `deploy/Raspberry-Pi-OS/` has never been run end to end on a fresh image.
- Desktop app: built in CI for macOS arm64/x64, Linux x64/arm64 and Windows x64/arm64 and published
  as GitHub pre-releases (`gh release list`). A local macOS arm64 build starts with the bundled
  shell and daemon first on the backend's PATH. On macOS, `install.sh` installs a release into
  `/Applications` and the unsigned app opens from there without a Gatekeeper prompt. Release
  builds sign and notarize the macOS app (`sign=true`, `scripts/sign-macos-app.sh`); the script
  has only run ad hoc on a Mac so far, not yet with the Developer ID in CI. They also sign the
  Windows app and installers (Azure Artifact Signing, `.github/actions/sign-windows-files`), which
  has not run in CI yet either: it needs shell and daemon releases whose Windows packages are signed
  (the first after 26.12.1), as the job refuses unsigned bundled files. On macOS arm64
  the MariaDB views and MariaDB Shell Agent work in it, and the agent installs its dev plugin. The
  Linux and Windows packages have never been installed.
- Open: switching the OS between light and dark while the IDE is open takes effect on the next reload.
- Open: Overview and MariaDB Shell Agent once stayed empty in a real Firefox: the backend answered 404
  for their `theia-resource/...` requests, so Firefox's service worker for `webview.<host>` did not
  intercept them (it had fetched `service-worker.js`). Cause not found; next time get the webview
  iframe's console errors and check `about:serviceworkers`.

## Next steps

1. Optional: a small Theia frontend contribution that follows `prefers-color-scheme` changes live.
2. On each Theia upgrade, drop what Theia fixed: the plugin-ext patch's welcome-widget lookup, and
   the core patch's Select All guard and `iframe { user-select: none }` once Select All leaves a
   focused webview alone (still needed in 1.78.1). Keep the core patch's PATH hunk in
   `shell-environment.js` while the desktop app bundles tools. Since 1.77 Theia ships ES
   modules: patch-package refuses any fuzz, so regenerate the patches from the new `lib/` code.
   Also on each upgrade: bump `electron` to the version `@theia/electron` asks for, read the
   changelog's breaking changes (1.78 moved the login shell PATH from the Electron main process to
   the backend), fetch Theia's license files from the new tag (`licenses/README.md`) and regenerate
   the notices with the pinned extensions (see `context/gotchas.md`).
3. MariaDB Shell Agent: bridge the Web Shell's WebSockets if the terminal or live-browser features are
   needed (`mariadb-shell-agent` work).
4. The Proxmox template: publish it with the releases (CI has no Proxmox host to build it on), and use
   it for the management node of mariadb-shell-plugins' topology manager, which also puts the
   project file and an SSH key of its own on that node.
5. Sandboxes and REST daemons as systemd services of their own on the multi-user server (one per
   user and deployment, `Restart=on-failure`, started at boot), so web apps served from them
   survive reboots and crashes; today the spawner only moves them out of the IDE's cgroup. Needs
   MariaDB Shell (mariadb-shell-plugins' sandbox and REST tools) to start, stop and query them
   through systemd (for example a root helper, or user services with `loginctl enable-linger`)
   instead of its detached start scripts.
6. Multi-user server hardening before strangers use it: replace Keycloak's temporary bootstrap
   `admin` with a permanent admin with an authenticator app; optionally shorten the 30-day cache of
   Keycloak's theme files in nginx so theme changes reach browsers. Capacity: about 1.3 GiB per
   working user, so a 4 GB server holds about two (closed tabs keep their IDE for the 90-minute
   idle time); size the server for the expected users.
7. Desktop app: install and start the Linux and Windows packages and try the MariaDB views and
   MariaDB Shell Agent there; an installer
   for Linux and Windows next to `install.sh`; the first signed release run (approve its signing,
   then open the downloaded `.dmg`'s app on a Mac with no prompt); sign for Windows (releases stay
   pre-releases either way); consider asar with the native modules and `plugins/` unpacked.
8. Run `deploy/Raspberry-Pi-OS/` once on a fresh Raspberry Pi OS image.
9. Optional, multi-user server: systemd socket activation in place of the spawner's `publish`
   step. A template `.socket` unit (`ListenStream=` in `ide.d`, `SocketUser=root`,
   `SocketGroup=www-data`) creates the IDE's socket where nginx connects, and the core patch
   listens on the passed fd (`LISTEN_FDS`) instead of `THEIA_SOCKET`. Then a connect succeeds
   before Theia accepts, so the spawner's readiness check needs another test (an HTTP probe), and
   the idle stop matches the `ide.d` path in `ss`.
