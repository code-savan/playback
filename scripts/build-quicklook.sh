#!/bin/zsh
# Packages the Quick Look extensions into Playback.app/Contents/PlugIns.
# Usage: scripts/build-quicklook.sh <debug|release> <path/to/Playback.app>
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=$1; APP=$2
BIN=$(swift build -c "$CONFIG" --show-bin-path)
for kind in Thumb Preview; do
  NAME=PlaybackQL$kind
  APPEX="$APP/Contents/PlugIns/$NAME.appex"
  mkdir -p "$APPEX/Contents/MacOS"
  cp "$BIN/$NAME" "$APPEX/Contents/MacOS/$NAME"
  cp "Support/QuickLook/$kind-Info.plist" "$APPEX/Contents/Info.plist"
  codesign --force --sign - --entitlements Support/QuickLook/Extension.entitlements "$APPEX"
done
