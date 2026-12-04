# Native (jailbreak) runtime mode

Settings → **Runtime mode** is shown only on a jailbreak (rootless `/var/jb`, roothide `.jbroot-*`, or rootful).
TrollStore-only and stock devices never see it; the Linux VM is the only runtime there.

| | Linux VM (default) | Native |
|---|---|---|
| Where dsh runs | SwiptermKit ARM64 VM | `posix_spawn` of the jailbreak's `node` |
| Sandbox | Full (Landlock/bubblewrap in guest) | **None**, commands run on the real device |
| Terminal button | yes | no (needs the VM) |
| Workspace | `Documents/workspace` ↔ `/root/workspace` | `Documents/workspace` (cwd) — same folder, visible in Files |
| dsh install | in rootfs image | npm into `<jbroot>/var/mobile/Library/DSH-native` on first start |

## How it picks Node
Order: path from Settings, `<jbroot>/usr/bin/node`, `/usr/local/bin/node`, `usr/lib/node-ios/node`, `/usr/local/bin/node`.
`node --version` must satisfy dsh's `engines.node`: `^24.22.3 || >=26.13.1`. Anything else is rejected with a message.

## Fallback
If Node is missing/too old, npm is missing, `npm install` fails or the process cannot be spawned, the app logs the reason,
shows it in Settings (orange note) and **starts the Linux VM instead** for that launch. The saved choice is kept.

## Known limits (not verified on a device)
* No Node ≥ 24 exists in the Procursus repos. Rootless Procursus has no `nodejs` package at all; the old rootful one is 14.x.
  The `.deb` therefore uses `Recommends: nodejs` (a hard `Depends` would make it uninstallable). Community builds
  (e.g. repos1tory/node-ios, Node 22) are too old for dsh today; the Settings path field lets you point at a newer build.
* `npm install --ignore-scripts` is used (no compiler on device). `node-pty` and dsh's native system addon only work if
  prebuilt for iOS; otherwise the web UI starts but terminal/sandbox tools fail.
* `process.platform` is `ios` on node-ios builds; dsh may not know that platform.

## Porting to AGY
Copy `JailbreakEnvironment.swift`, `PosixProcess.swift`, `NativeRuntime.swift`, the `RuntimeSettings` object, the Settings section,
and the `startNative()` / `nativeExited` / `restartRuntime()` parts of `AppModel`. Change `Config.dshVersion` and the npm package name.
