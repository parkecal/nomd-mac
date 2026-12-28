#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$ROOT_DIR/src"
WEB_DIR="$ROOT_DIR/web"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/nomd.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

INSTALL=0
UNIVERSAL=0
SYNC=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --universal) UNIVERSAL=1 ;;
    --sync) SYNC=1 ;;
    -h|--help)
      echo "Usage: $0 [--sync] [--install] [--universal]"
      echo "  --sync       Copy latest index.html and nomd.png from ../nomd before building"
      echo "  --install    Copy nomd.app to /Applications and register with LaunchServices"
      echo "  --universal  Build a universal (arm64 + x86_64) binary"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [ "$SYNC" -eq 1 ]; then
  SIBLING_NOMD="$ROOT_DIR/../nomd"
  if [ ! -f "$SIBLING_NOMD/index.html" ] || [ ! -f "$SIBLING_NOMD/nomd.png" ]; then
    echo "Error: Could not find index.html and nomd.png in $SIBLING_NOMD" >&2
    exit 1
  fi
  echo "Syncing web assets from ../nomd..."
  cp "$SIBLING_NOMD/index.html" "$WEB_DIR/index.html"
  cp "$SIBLING_NOMD/nomd.png" "$WEB_DIR/nomd.png"
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "1/4 Generating macOS AppIcon.icns from web/nomd.png..."
TMP_DIR="$(mktemp -d /tmp/nomd-build.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
MODULE_CACHE="/tmp/nomd-swift-module-cache"
mkdir -p "$MODULE_CACHE"

swiftc -O -module-cache-path "$MODULE_CACHE" "$SRC_DIR/make_icon.swift" -framework AppKit -framework CoreGraphics -o "$TMP_DIR/make_icon"
"$TMP_DIR/make_icon" "$WEB_DIR/nomd.png" "$RESOURCES_DIR/AppIcon.icns"

echo "2/4 Compiling native macOS binary..."
if [ "$UNIVERSAL" -eq 1 ]; then
  swiftc -O -module-cache-path "$MODULE_CACHE" -target arm64-apple-macos13.0 "$SRC_DIR/nomdApp.swift" \
    -framework AppKit -framework WebKit -framework UniformTypeIdentifiers \
    -o "$TMP_DIR/nomd-arm64"
  swiftc -O -module-cache-path "$MODULE_CACHE" -target x86_64-apple-macos13.0 "$SRC_DIR/nomdApp.swift" \
    -framework AppKit -framework WebKit -framework UniformTypeIdentifiers \
    -o "$TMP_DIR/nomd-x86_64"
  lipo -create "$TMP_DIR/nomd-arm64" "$TMP_DIR/nomd-x86_64" -output "$MACOS_DIR/nomd"
else
  ARCH="$(uname -m)"
  swiftc -O -module-cache-path "$MODULE_CACHE" -target "${ARCH}-apple-macos13.0" "$SRC_DIR/nomdApp.swift" \
    -framework AppKit -framework WebKit -framework UniformTypeIdentifiers \
    -o "$MACOS_DIR/nomd"
fi

echo "3/4 Assembling nomd.app bundle..."
cp "$SRC_DIR/Info.plist" "$CONTENTS/Info.plist"
cp "$WEB_DIR/index.html" "$RESOURCES_DIR/index.html"
cp "$SRC_DIR/desktop-bridge.js" "$RESOURCES_DIR/desktop-bridge.js"
printf 'APPL????' > "$CONTENTS/PkgInfo"

echo "4/4 Ad-hoc code signing..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null

APP_SIZE="$(du -sh "$APP_BUNDLE" | awk '{print $1}')"
echo "Built $APP_BUNDLE ($APP_SIZE)"

if [ "$INSTALL" -eq 1 ]; then
  echo "Installing to /Applications/nomd.app..."
  rm -rf "/Applications/nomd.app"
  cp -R "$APP_BUNDLE" "/Applications/nomd.app"
  LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -f "/Applications/nomd.app"
  fi
  echo "Installed /Applications/nomd.app and registered .md file handler."
fi
