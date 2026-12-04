#!/usr/bin/env bash
# Build jailbreak .deb packages from the TrollStore-signed app (groundwork, untested on device).
#   rootless (Dopamine 2/3, palera1n rootless): arch iphoneos-arm64,  files under /var/jb/Applications
#   roothide (roothide Bootstrap / Dopamine-roothide): arch iphoneos-arm64e, jbroot-relative /Applications
# nodejs is only Recommends: the optional Native mode needs Node >= 24.22.3, which Procursus does not ship
# (rootless Procursus has no nodejs package at all), so a hard Depends would make the .deb uninstallable.
# Layout follows Swipterm's internal/cmd/ci/package.go (GPLv3).
# Usage: packaging/make-deb.sh <DSH-jailbreak-app.tar.gz> <version> <outdir>   (needs dpkg-deb)
set -euo pipefail

APP_TGZ=$1
VERSION=$2
OUT=$(mkdir -p "$3" && cd "$3" && pwd)
PKG=io.github.nekoruki04.dsh

build() {
  local arch=$1 prefix=$2 stage
  stage=$(mktemp -d)
  mkdir -p "$stage$prefix/Applications" "$stage/DEBIAN"
  tar -xzf "$APP_TGZ" -C "$stage$prefix/Applications"
  local size
  size=$(du -sk "$stage$prefix" | cut -f1)
  cat > "$stage/DEBIAN/control" <<CONTROL
Package: $PKG
Name: DeepSeek Harness
Version: $VERSION
Architecture: $arch
Maintainer: nekoruki04
Author: nekoruki04
Section: Development
Depends: firmware (>= 15.0)
Recommends: nodejs
Suggests: npm
Installed-Size: $size
Homepage: https://github.com/nekoruki04/deepseek-harness-ios
Description: Unofficial iOS port of DeepSeek Harness. Runs in an on-device Linux VM (SwiptermKit); jailbroken devices can also run it natively with Node.js.
CONTROL
  local app="$prefix/Applications/DSH.app" uicache="$prefix/usr/bin/uicache"
  cat > "$stage/DEBIAN/postinst" <<POSTINST
#!/bin/sh
if [ "\${1:-}" = configure ]; then
    if command -v uicache >/dev/null 2>&1; then uicache -p $app
    elif [ -x $uicache ]; then $uicache -p $app; fi
fi
exit 0
POSTINST
  cat > "$stage/DEBIAN/prerm" <<PRERM
#!/bin/sh
if [ "\${1:-}" = remove ] || [ "\${1:-}" = deconfigure ]; then
    if command -v uicache >/dev/null 2>&1; then uicache -u $app
    elif [ -x $uicache ]; then $uicache -u $app; fi
fi
exit 0
PRERM
  chmod 0755 "$stage/DEBIAN/postinst" "$stage/DEBIAN/prerm"
  dpkg-deb -Zgzip --root-owner-group -b "$stage" "$OUT/${PKG}_${VERSION}_${arch}.deb"
  rm -rf "$stage"
}

build iphoneos-arm64 /var/jb
build iphoneos-arm64e ""
ls -lh "$OUT"
