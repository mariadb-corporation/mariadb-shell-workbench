# Gotchas / things not to repeat

[Back to the index](../PROJECT_CONTEXT.md)

- **`npx patch-package <pkg>` writes the patch from what is in `node_modules` now:** a `node_modules`
  patched with an older version of the patch (one edited by hand since) silently drops the newer
  changes. Compare the regenerated patch with the committed one, or add a hunk by hand and check it
  with `git apply --check` against a clean copy of the package (`npm pack <pkg>@<version>`).
- **A key pressed in a webview also runs Theia's keybindings:** `webview.ts` forwards its keydown (an
  Electron workaround), so a command that acts on `document` acts on the main window, which holds the
  webview iframes. Select All selected them and Chromium tinted every webview blue (fixed in the core
  patch); a command like that must check `document.activeElement instanceof HTMLIFrameElement`.
- **Driving the desktop app in a test:** start the packaged binary
  (`electron/dist/mac-arm64/MariaDB Shell Workbench.app/Contents/MacOS/...`, with
  `ELECTRON_RUN_AS_NODE` unset) with `--remote-debugging-port=<port>` and use the DevTools protocol
  from Node (`fetch` the `/json` target list, global `WebSocket`): `Input.dispatchMouseEvent` and
  `Input.dispatchKeyEvent` reach webviews, and `Page.captureScreenshot` shows them, unlike the
  Playwright Firefox. Key events sent this way skip the macOS app menu. The app shares `~/.theia` and
  `~/.mariadb-shell-agent` with a local browser IDE; `THEIA_CONFIG_DIR` and
  `MARIADB_SHELL_AGENT_HOME` pointing to empty folders give it a fresh profile, but not a fresh
  layout: the saved layout is in the Local Storage of Electron's user data folder
  (`~/Library/Application Support/MariaDB Shell Workbench` on macOS), so views stay collapsed or
  hidden as they were saved. Playwright's `chromium.connectOverCDP` works too, but its locator
  clicks fail on side bar tabs (the hidden zero-size tab copies Theia measures with carry the
  titles; the visible activity bar tabs have none): click with `page.mouse` at coordinates.
  `--log-level=debug` makes the backend log the PATH it took from the login shell ("Applied the
  PATH of the login shell"); `ps eww <pid>` of the plugin host shows the PATH extensions get.
- **Theia webviews and partitioned cookies cannot be tested in the Playwright Firefox build:** its
  service workers did not serve `theia-resource` requests (webviews blank) and it does not show
  partitioned cookies. Verify webviews and the iframe login in a real Firefox.
- **Views stuck on "Looking for MariaDB connections..."** with no `mariadb-shell` process on the
  server: a layout Theia saved while its backend connection was failing is restored on every load;
  F1 → Reset Workbench Layout (the same reset fixes activity bar icons swapped after plugin changes:
  Theia numbers view-container icon classes by load order and keeps the old numbers in the saved
  layout). Diagnose by reading `mariadb.connectionsView` from Theia's ContextKeyService and the
  `plugin-view-data` widget via `window.theia.container` before suspecting the extension.
- **socket.io 403s** (oauth2-proxy log): missing `THEIA_HOSTS`, or a tab holding a stale
  `theia-connection-token` from before a Theia restart — reload the tab.
- **oauth2-proxy exits while Keycloak is still starting** (at boot, or after a restart of both):
  its OIDC discovery through nginx's `/sso` fails. `RestartSec=5` in both setups' quadlet keeps it
  below systemd's start limit (5 starts in 10 s), so it retries until Keycloak answers; without
  it, the retries 100 ms apart hit the limit within a second and it stays `failed` (`systemctl
  reset-failed oauth2-proxy`, then start it). Its log shows a few "Failed to initialise" at boot.
- **oauth2-proxy 403 at `/oauth2/callback`, "CSRF cookie ... was not found"**: the Keycloak login
  page sat open longer than the CSRF cookie lives (15 minutes, `--cookie-csrf-expire`) before the
  user logged in. Open the IDE's URL again for a fresh login, not the old Keycloak page.
- **An SSH tunnel to the IDE's `localhost:3000` does not work** because of `THEIA_HOSTS` (endless
  spinner); test through the public host or add the host to `THEIA_HOSTS` temporarily.
- **oauth2-proxy collapses `//` in paths with a 301** (Go path cleaning). Harmless for webviews, whose
  `theia-resource/...` requests are answered by Theia's service worker, never by the backend; a 404 for
  them at the backend means the service worker did not handle the request.
- **Deploy pitfalls:** stop the Theia service before a full deploy (`npm ci` replaces `node_modules`);
  `rsync --delete` of `plugins/` once wiped the Open VSX plugins (now excluded). The old process may
  log SIGSEGV or exit 1 while stopping, the new one starts normally. A deploy replaces the server's
  `plugins/mariadb.*` with the local ones, so both MariaDB extensions must be unpacked locally first
  (on a fresh checkout a deploy would wipe them). Scripts-only changes need no build (`--no-build`).
  `deploy/Debian/deploy-workbench.sh` needs GNU rsync on the development machine (`--chown`):
  macOS ships openrsync, which rejects that option (`brew install rsync`).
- **A local Theia must be opened as `http://localhost:3000`:** on `127.0.0.1` the webview host becomes
  `<uuid>.webview.127.0.0.1`, the browser blocks the frames (`about:blank#blocked`) and webview views
  such as MariaDB Shell Agent stay empty with no error in the backend.
- **Testing webview-to-daemon traffic locally proves little:** a local browser reaches the daemon's
  loopback directly. Run Theia on `localhost` (webviews at `<uuid>.webview.localhost`), drive it with
  Playwright's Chrome channel (renders Theia webviews, unlike its Firefox build) and assert that the
  browser makes no direct request to the daemon port.
- **Over SSH, never `pkill -f <pattern>` with a pattern that also appears in the ssh command line** — it
  kills the remote shell itself. Use `[x]yz` patterns or PIDs.
- **Default side panel widths and positions apply only without a saved layout:** a browser that has
  one needs F1 → Reset Workbench Layout once.
- **MariaDB Shell Agent's provider setup** reopens with `/auth` in its chat ("Connect a Provider").
- **Theia side panel ranks:** a rank of 0 is ignored (`if (options.rank)`), and plugin view containers
  are registered as `workbench.view.extension.<id>`, not by the manifest id. A browser with a saved
  layout keeps the old positions until F1 → Reset Workbench Layout.
- **A local `theia build` writes `esbuild.mjs` and `gen-esbuild.*.mjs`** (gitignored).
- **Renaming the Keycloak client id breaks the login at once** until oauth2-proxy's `--client-id`
  (its quadlet, then `daemon-reload` and restart) and the Audience mapper follow; the secret stays.
- **Keycloak realm headers:** the CSP value goes in the Content-Security-Policy field, X-Frame-Options
  stays empty; swapped fields leave the default `frame-ancestors 'self'` and a blank iframe.
- **Keycloak serves theme files for 30 days** (`Cache-Control: max-age=2592000`) under a URL that
  changes only with the Keycloak version: after a theme change a browser keeps the old look until a
  hard reload (Cmd+Shift+R).
- **`kcadm` inside the Keycloak container forgets its login when Keycloak restarts:** run
  `config credentials` again before the next call.
- **nginx does not inherit `add_header` into a location that has its own:** a header meant for every
  response has to be repeated there (`location /` with `Set-Cookie` in `nginx-workbench.conf`).
- **MariaDB Shell's releases are all prereleases,** so GitHub's `releases/latest/download/` answers 404:
  pin the tag. Without a `mariadb-shell` on the `PATH`, the MariaDB Shell extension installs its own
  `MINIMUM_SHELL_VERSION` (`vscode-extension/src/shell/constants.ts`) into every user's home.
- **Theia exits with status 1 when systemd stops it,** so every stop or restart of an IDE unit logs
  "Failed with result 'exit-code'". It is not a crash: an explicit stop never triggers `Restart=`.
- **Starting a daemon in an SSH command without redirecting its output keeps the session open** (a
  restd `start.sh` uses a plain `&`); redirect or detach it.
- **Comparing IDE memory:** take anon + swap of the unit's cgroup (`memory.stat`,
  `MemorySwapCurrent`), never RSS or `MemoryCurrent` alone. An IDE capped by `MemoryHigh` shows a
  peak just above the cap, not its need, and under server-wide memory pressure the kernel swaps
  the idle IDE's pages, which makes it look smaller in RAM.
- **Desktop build (`electron/`):** the Electron target needs `@theia/ffmpeg`'s native addon; with its
  install script not allowed, `theia build` fails with "Cannot find module '../build/Debug/ffmpeg.node'"
  (allow it in `allowScripts`, then `npm rebuild @theia/ffmpeg`). electron-builder 26 rejects
  `mac.identity: "-"` (ad-hoc) when the keychain has no valid identity; `null` skips signing. Electron
  42 has no install script and downloads its binary on first use. After an icon change macOS may
  show the old icon from its cache (`killall Dock`).
- **Desktop builds on CI runners:** electron-builder with `--publish never` still reads the publish
  config and crashes on its `null` channel unless `build.publish` is `null`. Its own node-gyp fork
  (`@electron/node-gyp` 10.2.0-electron.1), which runs dependency install scripts such as
  `drivelist`'s, does not know Visual Studio 2026 (the only one on `windows-11-arm`) and fails in
  `llvm-lib` with Node 24's ClangCL on `windows-2022`: overridden with node-gyp 12. On Windows,
  Git Bash's GNU tar reads neither `.zip` nor `C:\` paths; the fetch script calls
  `%SystemRoot%\System32\tar.exe` (bsdtar). Ubuntu 22.04 runners keep the Linux packages on glibc
  2.35, near the bundled shell's 2.34.
- **`THIRD-PARTY-NOTICES.txt` is regenerated from the local `plugins/`** (`npm run notices`, and every
  `build:standalone`): locally built extensions put their versions and bundled packages into it.
  Commit it only regenerated with the pinned extensions (a scratch worktree with
  `scripts/fetch-extensions.mjs` and symlinks to both `node_modules`), and revert it after a local
  standalone build. The script warns about nothing: compare its "Packages without a license file of
  their own" section with the committed one after a dependency change.
- **macOS signing is not electron-builder's (26.0.12):** with `--prepackaged` it packs an app into
  `.dmg`/`.zip` without signing it (it signs a non-App Store app only while packing); when it finds
  no identity it warns and goes on unsigned unless `forceCodeSigning`; `mac.identity` must not carry
  the `Developer ID Application:` prefix; and its signer (`@electron/osx-sign`) signs every file
  `isbinaryfile` flags, which here means thousands of the bundled shell's `.pyc` files, each into
  extended attributes with a timestamp request. Hence `scripts/sign-macos-app.sh` on the built
  `.dmg`. Rewriting the `.dmg` leaves the old app's blocks in the image's free space: the signed
  arm64 `.dmg` is about 60 MB larger.
- **Windows signing is not electron-builder's either (26.0.12):** its `win.azureSignOptions`
  authenticates only with a client secret, a certificate or a username (EnvironmentCredential),
  not with GitHub OIDC, and signing while packing would put the signing identity in the job that
  runs npm. Hence the split: `--dir`, sign, `--prepackaged`, sign the installer. The NSIS step
  writes into the prepackaged app: it copies `resources/elevate.exe` in (unsigned) unless
  `nsis.packElevateHelper` is `false`, and it makes the uninstaller itself (`__uninstaller-*.exe`,
  embedded in the installer), which is therefore unsigned. node-pty ships its darwin and linux
  `pty.node` builds in the Windows app too: not PE files, so the signing skips any file without an
  MZ header.
- **Release tags can only be created by admins** (ruleset "Create Release" on `refs/tags/v*`:
  creation, update, deletion): Publish Release's token gets `Cannot create ref due to creations
  being restricted`, so the annotated tag is pushed from an admin account first. Never `git push
  --tags` (local `archive/*` tags must stay private).
- **The MCP SDK's stdio transport passes only a few default variables to the server it starts:**
  `MARIADB_SHELL_*` set in a login shell (`MARIADB_SHELL_PLUGINS_PATH` for development plugins) did
  not reach `mariadb-shell` until the MariaDB Shell extension passed them on itself; "There is no
  object registered under name 'mcp'" means a shell without its plugins.
- **GUI apps started from a Claude Code session** need the command sandbox off, or they exit
  silently. Even with it off, the desktop app (local build and release alike) can quit at once with
  Electron's `codesign_util.cc ... task_name_for_pid: (os/kern) failure (5)` and no window, while
  the same app opens normally from Finder: a launch check of the desktop app is done by hand.
- **License texts for `licenses/npm/`:** take them from the release tag or the shipped package's
  README; a repository's default branch can carry a newer license (Font Awesome 6/7 vs. 4.7).
