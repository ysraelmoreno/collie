# Network interceptor — Android device setup (spike)

Manual scripts behind "Resultado do spike" in `docs/pages/network-interceptor-viabilidade/`. Backend decided:
**mitmdump as a collied subprocess + JSON addon**. `netsetup.sh` is the reference for `DeviceSetup` in Swift.
Emulators only (`emulator-*`), rootable image (`google_apis` / AOSP). Nothing here is part of the Collie build.

| File | What |
|---|---|
| `mitm.sh` | mitmdump on `127.0.0.1:${PORT:-8899}`, confdir `.mitm/` (CA + key generated there, git-ignored), `http2=false` |
| `flows.py` | addon: one JSON line per flow (`method,url,status,http,alpn,sni`), plus `tls_failed` lines |
| `netsetup.sh attach\|detach\|status <serial> [port] [ca.pem]` | host side: adb root, CA, proxy, reverse; idempotent |
| `netsetup-device.sh inject <hash>\|eject\|status` | device side, run as root from `/data/local/tmp/collie-ca/` |
| `probe/Probe.java` | long-lived `HttpsURLConnection` loop for `app_process` (built with javac + d8) |
| `proxy/` | own SwiftPM package: `spike-hash` (`subject_hash_old`), `spike-nio-size` (NIO size record) |

```sh
./mitm.sh &                         # generates .mitm/mitmproxy-ca-cert.pem on first run
./netsetup.sh attach emulator-5560  # safe to repeat: repairs what is missing
./netsetup.sh status emulator-5560
./netsetup.sh detach emulator-5560  # safe to repeat, and works straight after a reboot
```

## attach — steps, commands, expected output

Order matters: `adb root` restarts adbd, which drops every `adb reverse`, so root comes first and the reverse last.

| # | Step | Command | Expected | Failure → |
|---|---|---|---|---|
| 1 | Guard | serial starts with `emulator-`; `adb -s S get-state` | `device` | refuse |
| 2 | Root | `adb -s S root`, `wait-for-device`, `shell id -u` | `restarting adbd as root` or `adbd is already running as root`; then `0` | `adbd cannot run as root in production builds` (Play Store image) → "image not rootable" |
| 3 | SDK | `shell getprop ro.build.version.sdk` | e.g. `37` (≥34: APEX path) | — |
| 4 | Hash | `openssl x509 -in ca.pem -noout -subject_hash_old` (Swift: MD5 of subject DER, see `proxy/Sources/spike-hash`) | `c8750f0d` for the mitm CA | — |
| 5 | Stage | `shell mkdir -p /data/local/tmp/collie-ca`; push `netsetup-device.sh`; cert-only PEM → `.../<hash>.0` | — | — |
| 6a | System store | device: copy live CAs (APEX on 14+, else `/system/etc/security/cacerts`) + ours; `mount -t tmpfs -o mode=755 collie-ca /system/etc/security/cacerts`; copy back; `chown root:root`, `chmod 644`, `chcon u:object_r:system_file:s0` | `system: mounted 146 CAs` (145 stock + ours) · re-run: `system: present` | `error: tmpfs mount failed` |
| 6b | APEX (14+) | for every process named `*zygote*` and its children: `nsenter --mount=/proc/<pid>/ns/mnt -- mount --bind /system/etc/security/cacerts /apex/com.android.conscrypt/cacerts`, skipped where `/proc/self/mounts` already has `collie-ca /apex/...` | `apex: 56 bound, 0 already, 0 gone` · re-run: `apex: 0 bound, 58 already, 0 gone` | ≤13: `apex: none (Android ≤13)` |
| 6c | User store (Chrome) | if `/data/misc/user/0/cacerts-added/<hash>.0` is missing: copy, `chown system:system`, `chmod 644`, `chcon u:object_r:misc_user_data_file:s0`; marker `user-added` | `user: added` · re-run: `user: present` · installed by the user before: `user: preexisting (left alone)` | — |
| 7 | Proxy | `shell settings get global http_proxy` → saved to `.../prev-proxy` unless it is already ours; `settings put global http_proxy 127.0.0.1:P` | `proxy: 127.0.0.1:8899 (was null)` | — |
| 8 | Reverse | `adb -s S reverse tcp:P tcp:P`; check `reverse --list` | `reverse: tcp:8899` | `adb reverse did not stick` |
| 9 | Host | `nc -z 127.0.0.1 P` | `host: mitmdump listening on 127.0.0.1:8899` | warning only |

Measured on API 37 (host GPU, 4 cores): attach ~4 s.

## detach — steps

| # | Step | Expected |
|---|---|---|
| 1 | `adb root` (after a reboot adbd is not root) | `root: ...` |
| 2 | Proxy: only if the current value is ours, put back `prev-proxy` (`null`/missing → `:0`; `settings delete` only applies after a reboot) | `proxy: restored :0` · not ours: `proxy: left <value>` |
| 3 | `adb reverse --remove tcp:P` | `reverse: removed` · `reverse: absent` |
| 4 | Device `eject` (only if staged or a `collie-ca` mount exists): unbind APEX in every namespace that has our layer, `umount` the system tmpfs, remove the user-store file only when `user-added` says we added it, `rm -rf` staging | `apex: 38 unbound` `system: unmounted` `user: removed` `ejected` · nothing there: `ca: absent` |

## status / failure modes (seen on API 37)

| Event | What survives | `status` shows | Fix |
|---|---|---|---|
| `adb reconnect`, `adb root`/`unroot` | everything but the reverse | `ORPHAN: http_proxy points at 127.0.0.1:8899 but there is no reverse` | `attach` again (repairs only the reverse) |
| reboot | `http_proxy` (device has **no network**), user-store CA, staging dir; tmpfs, APEX binds and root are gone | `root: no` + `ORPHAN` + `ca: staged` | `attach` (full redo) or `detach` (cleans user store too) |
| new app after attach | inherits zygote's bind | `apex: N/N namespaces` grows | — |

For DeviceSetup: run `status` logic in the device poll; ORPHAN with a live attach → re-run step 8; ORPHAN without one
(daemon restarted) → detach.

## iOS simulator — manual check on a real Mac (n2)

`SimulatorNetworkSetup` (Swift) does the steps below; its tests only use fakes and **never run `networksetup`**. Run
these by hand once on your Mac to confirm the real tools answer as the code expects. `SVC` is the active service
(the first one without `*` that has an IP; usually `Wi-Fi`), `P` the mitmdump port, `U` the simulator's UDID.

| # | Step | Command | Expected |
|---|---|---|---|
| 1 | Booted sims | `xcrun simctl list devices booted -j` | exactly one device with `"state" : "Booted"` (two or more: only `--all-sims`) |
| 2 | Active service | `networksetup -listallnetworkservices`, then `networksetup -getinfo "$SVC"` | `Wi-Fi` listed without `*`; `IP address: 192.168.…` |
| 3 | Save previous | `networksetup -getwebproxy "$SVC"`; `networksetup -getsecurewebproxy "$SVC"` | `Enabled: No` / `Server:` / `Port: 0` (or another app's values); Collie keeps only enabled, server, port in `~/Library/Application Support/Collie/network/sim-stage.json` (mode 0600) |
| 4 | Proxy on | `networksetup -setwebproxy "$SVC" 127.0.0.1 $P`; `networksetup -setsecurewebproxy "$SVC" 127.0.0.1 $P` | no output; may ask for an admin password on a managed Mac (`** Error` → attach fails and undoes) |
| 5 | Check | `networksetup -getwebproxy "$SVC"` | `Enabled: Yes` / `Server: 127.0.0.1` / `Port: $P` |
| 6 | CA in the sim | `xcrun simctl keychain $U add-root-cert .mitm/mitmproxy-ca-cert.pem` | no output; Safari in the simulator opens an HTTPS site and the flow shows in mitmdump |

Undo (what `network.detach` does; do it by hand if anything is left):

```sh
networksetup -setwebproxystate "$SVC" off          # or -setwebproxy "$SVC" <old host> <old port> if one was on
networksetup -setsecurewebproxystate "$SVC" off
xcrun simctl keychain $U reset                     # only with --purge: forgets every cert added to that simulator
rm -f ~/Library/Application\ Support/Collie/network/sim-stage.json
```

Expected after undo: `networksetup -getwebproxy "$SVC"` shows the values of step 3. Known limit: a server that was empty
before stays `127.0.0.1` with `Enabled: No` (networksetup cannot set an empty server); it is harmless while off.
Only traffic that honours the system proxy is seen (`network.status` says `"coverage":"system-proxy"`); every other Mac
app that honours it goes through the proxy too while a simulator session is on.

## Whole Mac (`host`) — manual check on a real Mac (n5), before the merge

`HostNetworkSetup` reuses the simulator's proxy steps (rows 2–5 above) on its own stage,
`~/Library/Application Support/Collie/network/host-stage.json` (0600). Its tests use fakes and **never run
`networksetup`, `security` or `mitmdump`**. Only the owner turns it on, from outside any Collie terminal:
`collie admin network attach-host --only 'api.example.com,*.example.dev'` (or the app). `CA` is
`~/Library/Application Support/Collie/network/mitm/mitmproxy-ca-cert.pem`.

| # | Step | Command | Expected |
|---|---|---|---|
| 1 | Allowlist required | `collie admin network attach-host` | refused: `--only` is required; nothing changes |
| 2 | Agent refused | from a Collie terminal: `collie network attach --target host`, `collie network list --target host` | `unauthorized` |
| 3 | CA prompt | attach-host with `--only` | macOS asks for your password to change trust settings (login keychain, SSL only). Deny it: `unavailable` with the manual step, and `networksetup -getwebproxy "$SVC"` is unchanged |
| 4 | CA trusted | attach again, allow the prompt; `security verify-cert -c "$CA" -p ssl -L` | `...certificate verification successful.` Keychain Access → login → the mitmproxy cert, Trust: SSL "Always Trust"; System keychain untouched |
| 5 | Allowed host | `curl -sI https://api.example.com` (curl honours no system proxy: use Safari) | the flow appears in the panel; the banner counts it |
| 6 | Other host | open `https://example.org` in Safari | the page loads (TCP tunnel, Collie's CA not used: the certificate is the site's own); no flow listed |
| 7 | Watchdog | `pkill -f 'mitmdump.*allow_hosts'` | within a poll (5 s) `networksetup -getwebproxy "$SVC"` shows the previous values, then 127.0.0.1 again once mitmdump is back |
| 8 | Turn off | banner Desligar (or `collie admin network detach-host --remove-ca`) | step-3 values back; with `--remove-ca`, `security verify-cert` fails again |

Undo by hand if anything is left: the simulator's undo block above (with `host-stage.json`), plus
`security remove-trusted-cert "$CA"`. Known limit: mitmproxy's `allow_hosts` decides per connection; a plain-HTTP request
to another host may still reach the addon, and the daemon drops it (no flow kept).
