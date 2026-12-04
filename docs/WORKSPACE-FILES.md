# Workspace in the iOS Files app

How DSH exposes the Linux workspace (`/root/workspace`) in **Files → On My iPhone → DeepSeek Harness → workspace**.
Written so another SwiptermKit-based app (e.g. the AGY port) can copy it.

## Design

SwiptermKit has two ways to store guest data: the ext4 root image (`root.ext4`, 64 GiB sparse) and
**virtio-fs** (`LinuxRuntime.mount(_ hostDirectory:, at:, readOnly:)`, 4 slots, needs the guest capability
`SWIPTERMD_CAP_VIRTIOFS`, otherwise throws `LinuxError.ENODEV`). The host side is a plain directory opened
with POSIX calls by the app process, so a directory in `Documents/` is directly visible to Files.

* Host: `Documents/workspace` (created at boot).
* Guest: mounted read-write at `/root/workspace` before the server starts.
* `Info.plist`: `UIFileSharingEnabled = true`, `LSSupportsOpeningDocumentsInPlace = true`.
* `WorkspaceFiles.swift` holds everything (mount, migration, open-in-Files, import picker).

### Migration (keep existing data)
1. First boot after upgrade: if `/root/workspace` in the ext4 image is non-empty, `mv` it to
   `/root/.workspace-ext4-src`, mount virtio-fs, then `cp -ruP --preserve=mode,timestamps` into the share.
2. On success the old tree is renamed to `/root/.workspace-ext4-backup` (never deleted automatically) and
   `UserDefaults workspaceFilesMigratedV1` is set. On failure it is retried next launch (`cp -u` is idempotent).
3. If virtio-fs is unavailable, the old directory is moved back and the app keeps working as before.

### Ownership / permissions
virtio-fs reports the *host* uid/gid (`mobile` = 501) to the guest; `chown` from the guest is silently ignored.
Guest `root` still has full access. Git would refuse such repos ("dubious ownership"), so boot runs
`git config --system --add safe.directory '*'` inside the guest (idempotent). Executable bits survive
(`chmod` works on the host). Files created in Files app have mode 644 — `chmod +x` in the terminal when needed.

### Tradeoffs vs alternatives
| Option | Pros | Cons |
|---|---|---|
| **virtio-fs → Documents (chosen)** | Real files, in-place edit, no extra process, no sync, no extension, works on sideload/TrollStore/JB | Slower than ext4 for metadata-heavy work (node_modules); APFS on iOS is case-insensitive; hardlinks across the mount fail (EXDEV); no inotify events for changes made from Files; dotfiles hidden in Files |
| File Provider extension + guest bridge | Native "DeepSeek Harness" location, can serve ext4 content | Extension is a separate sandboxed process that cannot reach a running VM; needs App Group, entitlements and a signed extension (not allowed in unsigned IPA/TrollStore flow), much more code |
| Two-way sync daemon | Keeps ext4 speed | Conflict handling, double storage, delay, lost writes on crash |

## What to port (AGY checklist)
* Same SwiptermKit version (≥ 0.2.2026120303; needs `LinuxRuntime.mount`).
* Copy `WorkspaceFiles.swift`; call `WorkspaceFiles.attach(to:log:progress:)` after `waitReady` and **before** the server process starts.
* `Info.plist` keys above; make sure nothing else is written into `Documents/`.
* UI: "Open in Files" (`shareddocuments://<path>`), "Import files…" (`UIDocumentPickerViewController`, `asCopy: false`, files and folders), status text in Settings, and a "Preparing files…" phase.
* Change `guestPath` if the guest workspace is not `/root/workspace`; adjust the Settings reset text if resetting the image should keep the share (it does here).
* Strings (vi): "Mở trong Tệp", "Nhập tệp…", "Đang chuẩn bị tệp…".

## Test on device
See the report / README: open Files → On My iPhone → DeepSeek Harness → workspace; create a file in the app terminal and see it appear; edit it in Files and `cat` it in the terminal; copy a folder in; confirm old projects survived the upgrade; check `ls -ld /root/workspace`, `git status` inside a repo.
