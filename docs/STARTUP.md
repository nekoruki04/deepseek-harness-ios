# Cold start

Compared with AGY (`agy-ios`). Both use the same SwiptermKit VM, image download, ext4 build,
`waitReady` (event, not a poll loop), and virtio-fs workspace mount.

The large gap is **what starts after Linux is up**:

| | AGY | DSH |
|---|---|---|
| Server | `agy` — a native binary | `dsh web` — a large Node.js ESM app |
| Sideload (no VM JIT) | Interpreted machine code, still a single binary | V8 runs on the interpreter; first load parses the whole tree |
| TrollStore / JB (JIT) | Fast | Much faster than sideload, still more work than `agy` |

`--jitless` is **not** used: V8's own JIT still helps when the VM has no host JIT (TurboFan ARM64
is cheaper to interpret than Ignition-on-an-interpreter).

## What we changed
- `NODE_COMPILE_CACHE=/var/cache/dsh-compile` on the ext4 disk (not the Files share). The first
  start fills it; later starts reuse it. New rootfs images pre-warm the cache in `rootfs/build.sh`.
- `dsh-ios-start` execs `node <entry> web …` directly (no npm/npx).
- After the first workspace/git setup, later boots only `createDirectory` + virtio-fs mount (no
  guest shell).
- Splash shows the phase name, elapsed time, and finished phase timings. Settings → Startup has
  the same list, plus Copy.
- `waitReady` was already event-driven; there was no readiness poll to tighten.

## Expected gains (not measured on Tom's phone)
- **Image already installed, later launch, sideload:** Node start often dominates. Compile cache
  can cut that phase a lot (sometimes several times faster) after the first post-update start.
  Workspace setup should drop from a guest-shell second or two to a cheap RPC.
- **First start on a new pre-warmed image:** Node is still slow without JIT, but skips most parse
  work if the cache shipped in `rootfs-latest` is used (Settings → re-download the image).
- **Will not match AGY on sideload:** AGY does not start Node. TrollStore/JIT is the big lever.

Re-download the Linux image after a new `rootfs-latest` to get the pre-warmed cache.
