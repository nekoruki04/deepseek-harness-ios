#!/usr/bin/env bash
# Build the Linux root filesystem the iOS app downloads on first launch:
#   Debian trixie arm64 (linuxcontainers.org "default" image, systemd) + Node.js 24 + DeepSeek Harness (npm).
# Must run as root on an arm64 Linux host (CI: ubuntu-24.04-arm). Output: $OUT/dsh-rootfs-arm64.tar.gz
set -euo pipefail

DSH_VERSION=${DSH_VERSION:-0.2.2-rc.5}
NODE_LINE=${NODE_LINE:-latest-v24.x}
DEBIAN_RELEASE=${DEBIAN_RELEASE:-trixie}
OUT=${OUT:-$PWD/out}
HERE=$(cd "$(dirname "$0")" && pwd)

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "needs an arm64 host" >&2; exit 1; }

WORK=$(mktemp -d)
ROOT=$WORK/root
mkdir -p "$ROOT" "$OUT"

cleanup() {
  set +e
  pkill -9 -f "$ROOT" 2>/dev/null
  for m in dev/pts dev sys proc; do
    mountpoint -q "$ROOT/$m" && umount -lf "$ROOT/$m"
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

BASE=https://images.linuxcontainers.org/images/debian/$DEBIAN_RELEASE/arm64/default
SERIAL=$(curl -fsSL "$BASE/" | grep -o 'href="[0-9]\{8\}_[^"/]*/"' | sed 's/href="//;s/\/"$//' | sort | tail -1)
[ -n "$SERIAL" ] || { echo "cannot resolve image serial" >&2; exit 1; }
echo "==> base image $BASE/$SERIAL"
curl -fL --retry 3 "$BASE/$SERIAL/rootfs.tar.xz" -o "$WORK/base.tar.xz"
tar -xJf "$WORK/base.tar.xz" -C "$ROOT" --numeric-owner

mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
rm -f "$ROOT/etc/resolv.conf"
cat /etc/resolv.conf > "$ROOT/etc/resolv.conf"
grep -q '^nameserver' "$ROOT/etc/resolv.conf" || echo 'nameserver 1.1.1.1' > "$ROOT/etc/resolv.conf"
if grep -q '127.0.0.53' "$ROOT/etc/resolv.conf"; then
  printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOT/etc/resolv.conf"
fi

NODE_TARBALL=$(curl -fsSL "https://nodejs.org/dist/$NODE_LINE/" | grep -o 'node-v[0-9.]*-linux-arm64.tar.xz' | head -1)
echo "==> $NODE_TARBALL"
curl -fL --retry 3 "https://nodejs.org/dist/$NODE_LINE/$NODE_TARBALL" -o "$WORK/node.tar.xz"
tar -xJf "$WORK/node.tar.xz" -C "$ROOT/usr/local" --strip-components=1 --no-same-owner \
  --exclude='*/CHANGELOG.md' --exclude='*/README.md' --exclude='*/LICENSE' --exclude='*/include'

install -m 0755 "$HERE/dsh-ios-start" "$ROOT/usr/local/bin/dsh-ios-start"

chroot "$ROOT" /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  DEBIAN_FRONTEND=noninteractive DSH_VERSION="$DSH_VERSION" LANG=C.UTF-8 /bin/bash -eux <<'CHROOT'
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates curl wget git openssh-client less nano vim-tiny procps psmisc iproute2 iputils-ping \
  xz-utils zstd unzip bzip2 file bubblewrap python3 ripgrep jq tzdata sudo bash-completion
node --version
npm --version
npm install -g --no-audit --no-fund --foreground-scripts "@deepseek-ai/dsh@${DSH_VERSION}"
# node-pty ships prebuilt binaries; restore the helper's exec bit in case install scripts were skipped.
find /usr/local/lib/node_modules -path '*node-pty/prebuilds/linux-arm64/*' -name spawn-helper -exec chmod 0755 {} +
find /usr/local/lib/node_modules -path '*node-pty/build/Release/spawn-helper' -exec chmod 0755 {} + 2>/dev/null || true
command -v dsh
mkdir -p /root/workspace /var/cache/dsh-compile /var/lib/dsh-ios
# Files shared via virtio-fs appear as uid 501; otherwise git refuses the workspace.
git config --system --add safe.directory '*' || true
echo dsh > /etc/hostname
apt-get clean
rm -rf /var/lib/apt/lists/* /root/.npm /tmp/* /var/tmp/*
CHROOT

echo "==> smoke test: dsh web inside the rootfs (also pre-warms NODE_COMPILE_CACHE)"
chroot "$ROOT" /usr/bin/env -i HOME=/tmp/smoke PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  LANG=C.UTF-8 NODE_ENV=production NODE_COMPILE_CACHE=/var/cache/dsh-compile \
  DSH_IOS_PORT=3080 timeout 180 /usr/local/bin/dsh-ios-start > "$WORK/smoke.log" 2>&1 &
SMOKE=$!
URL=
for _ in $(seq 1 150); do
  URL=$(grep -o 'dsh web: http[^[:space:]]*' "$WORK/smoke.log" | head -1 | sed 's/^dsh web: //') || true
  [ -n "$URL" ] && break
  sleep 1
done
sed -E 's/token=[A-Za-z0-9_-]+/token=REDACTED/g' "$WORK/smoke.log"
[ -n "$URL" ] || { echo "dsh web did not print its URL" >&2; exit 1; }
CODE=$(curl -s -o /dev/null -w '%{http_code}' "$URL")
echo "GET (tokenized) -> $CODE"
case "$CODE" in 2??|3??) ;; *) echo "unexpected status" >&2; exit 1 ;; esac
kill "$SMOKE" 2>/dev/null || true
pkill -f "$ROOT" 2>/dev/null || true
pkill -f 'dsh web' 2>/dev/null || true
sleep 2
rm -rf "$ROOT/tmp/smoke"
# Keep the compile cache produced by the smoke test; it lives on the ext4 image.
if [ -d "$ROOT/var/cache/dsh-compile" ]; then
  echo "==> compile cache:"
  chroot "$ROOT" du -sh /var/cache/dsh-compile || true
else
  echo "==> warning: compile cache was not created" >&2
fi

NODE_VERSION=$(chroot "$ROOT" /usr/local/bin/node --version)
cat > "$ROOT/etc/dsh-ios-release" <<REL
DSH_VERSION=$DSH_VERSION
NODE_VERSION=$NODE_VERSION
BASE_IMAGE=debian/$DEBIAN_RELEASE/arm64/default/$SERIAL
BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
REL
cat "$ROOT/etc/dsh-ios-release"

for m in dev/pts dev sys proc; do umount -lf "$ROOT/$m"; done
rm -f "$ROOT/etc/resolv.conf"   # swiptermd links it to /run/host/resolv.conf at boot

echo "==> packing"
tar --numeric-owner --xattrs -C "$ROOT" -cf - . | gzip -6 > "$OUT/dsh-rootfs-arm64.tar.gz"
cp "$ROOT/etc/dsh-ios-release" "$OUT/dsh-rootfs-arm64.release"
(cd "$OUT" && sha256sum dsh-rootfs-arm64.tar.gz > dsh-rootfs-arm64.tar.gz.sha256)
du -sh "$ROOT" "$OUT"/*
