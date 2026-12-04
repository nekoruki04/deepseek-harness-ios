# DSH for iOS (DeepSeek Harness trên iPhone/iPad)

Unofficial port of [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) to iOS.
Everything runs **on the device**, with no remote desktop. A real ARM64 Linux VM
([SwiptermKit](https://github.com/swipt-automation/SwiptermKit)) runs `dsh web`, and the app shows the
**same web UI the desktop app (Electron) renders**, plus a native root terminal.

> ✅ Tested and working on a real iPhone (non-jailbreak sideload). Nightly builds come from CI. iPad, rotation, and the jailbreak-only Native mode still need more on-device testing.


## Screenshots / Ảnh chụp màn hình

Tested on a real iPhone (non-jailbreak sideload). / Đã chạy thử trên iPhone thật (cài sideload, không jailbreak).

<table>
  <tr>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/01-home.png" width="200" alt="Home screen: Into the Unknown with the composer"><br>
      Màn hình chính «Into the Unknown» và ô soạn tin<br>
      <em>Home: “Into the Unknown” with the composer</em>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/02-sidebar.png" width="200" alt="Sidebar with New Session, Plugins, Workspaces"><br>
      Thanh bên: New Session, Plugins, Workspaces<br>
      <em>Sidebar: New Session, Plugins, Workspaces</em>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/03-start.png" width="200" alt="Start panel: Workspace files, Code review, New terminal"><br>
      Bảng Start: Workspace files, Code review, New terminal<br>
      <em>Start panel: Workspace files, Code review, New terminal</em>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/04-terminal.png" width="200" alt="bash terminal as root@dsh"><br>
      Terminal bash, root@dsh<br>
      <em>bash terminal as root@dsh</em>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/05-machine-specs.png" width="200" alt="Chat summarizing Linux VM machine specs"><br>
      Chat tóm tắt cấu hình máy (Linux 6.12.120-swipterm, aarch64, Node v24.23.0, đĩa 63 GB)<br>
      <em>Chat summarizing machine specs (Linux 6.12.120-swipterm, aarch64, Node v24.23.0, 63 GB disk)</em>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/06-python-debug.png" width="200" alt="Python debug-and-fix session, finding the bugs"><br>
      Phiên gỡ lỗi Python — tìm và sửa lỗi<br>
      <em>Python debug-and-fix session — finding the bugs</em>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/07-python-fixed.png" width="200" alt="Python debug-and-fix session, fixed and running"><br>
      Phiên gỡ lỗi Python — đã sửa và chạy thành công<br>
      <em>Python debug-and-fix session — fixed and running</em>
    </td>
    <td width="25%"></td>
  </tr>
</table>

## How it works / Cách hoạt động

```
iOS app (SwiftUI)
 ├─ WKWebView  →  http://127.0.0.1:3080/?token=…   (dsh web UI, unmodified)
 ├─ Terminal (xterm.js)  →  root shell in the VM
 └─ SwiptermKit VM: Linux 6.12 arm64 + Debian trixie + Node.js 24 + @deepseek-ai/dsh
        └─ /usr/local/bin/dsh-ios-start → dsh web --no-open --host 127.0.0.1 --port 3080
```

1. On first launch the app downloads the Linux image (`dsh-rootfs-arm64.tar.gz`, built by the
   `Linux image` workflow and published in the `rootfs-latest` release). It then builds an ext4 disk.
2. It boots the VM with SwiptermKit's built-in kernel, starts `dsh web` and reads the tokenized URL.
3. SwiptermKit mirrors guest `127.0.0.1:3080` to the device's loopback, and the WebView opens it.
4. Open the app menu with a **three-finger swipe down** or a **two-finger long-press** (Terminal, Linux/dsh log, Restart dsh, Settings). The ⋯ button is hidden by default; turn it on in Settings if you want it at the bottom-right, above the home indicator.

## iOS shell / Giao diện native

The web UI is pinned edge-to-edge (`viewport-fit=cover`, safe-area padding inside the page). Pinch, double-tap zoom, and whole-page rubber-band scrolling are disabled so it feels like a native app, including when the keyboard is open. Portrait, landscape, iPhone, and iPad are supported.

The native shell (menus, settings, setup, errors, first-launch hint) is English and Vietnamese: it follows the device language, or the override in Settings. Default Vietnamese when the phone is set to Vietnamese.

The official dsh web UI ships `en`, `zh`, `ja`, `es`, `fr`, `de`, `ru`, and `pt`. This app injects the official `__DSH_LOCALE__` bridge and registers a bundled Vietnamese language pack (`Tiếng Việt`) with dsh's locale registry, so `Tiếng Việt` is selectable in dsh Settings → General and is the default when the app or device language is Vietnamese. The pack currently covers a substantial part of the web UI (common chrome, Sign in / Account, Terminal, and the main chat composer); remaining strings fall back to English. The DeepSeek authorize website itself is not part of dsh and stays in its own language.

Sign in opens a child browser sheet (`window.open` / `about:blank` then the DeepSeek authorize URL) instead of replacing the main UI.

## Downloads / Tải về

The [Nightly release](../../releases/tag/nightly) has these files:

| File | For |
|---|---|
| `DSH.ipa` | Non-jailbreak: install with SideStore / AltStore / Sideloadly (free Apple ID, re-sign every 7 days) |
| `DSH.tipa` | TrollStore (entitlements: no-sandbox, platform-application, get-task-allow → JIT on iOS < 26) |
| `DSH-rootless-iphoneos-arm64.deb` | Jailbreak rootless (Dopamine 2/3), experimental |
| `DSH-roothide-iphoneos-arm64e.deb` | Jailbreak roothide, experimental |

The Linux image (~450 MB download, ~1.8 GB installed) lives in the [rootfs-latest release](../../releases/tag/rootfs-latest).

## Build

No Mac needed: everything builds on GitHub Actions.

- `.github/workflows/ios.yml`: `macos-26` runner, XcodeGen, unsigned `xcodebuild archive`, then ad-hoc
  signing into `.ipa` / `.tipa`, plus a Linux job that produces `.deb` files.
- `.github/workflows/rootfs.yml`: `ubuntu-24.04-arm` runner, `rootfs/build.sh` (Debian + Node + dsh,
  smoke-tests `dsh web`), published to `rootfs-latest`.

Local (macOS): `brew install xcodegen && xcodegen generate && open DSH.xcodeproj`.

## Limits / Giới hạn

- iOS without JIT (sideload): the VM runs in SwiptermKit's interpreter, so Node (`dsh web`) is much slower than AGY's native binary, and slower than TrollStore/jailbreak. The first start compiles Node into a disk cache (`NODE_COMPILE_CACHE`); later starts reuse it. Re-download the Linux image after a new `rootfs-latest` to get a pre-warmed cache.
- The app can keep the VM running in the background (Settings → Chạy nền / Run in background); iOS may still suspend it under memory pressure.
- RAM: VM + Node needs a lot of memory. A free Apple ID may strip `increased-memory-limit`.
- The official web UI is still a desktop layout; this port makes it fill the screen and disables page zoom/bounce, but some panels remain cramped on a small iPhone.

## License

GPLv3-or-later, see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md) (DeepSeek Harness MIT, SwiptermKit GPLv3, xterm.js MIT).
