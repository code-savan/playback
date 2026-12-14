#!/bin/zsh
# Builds Playback.app into build/ (development build, links Homebrew mpv/FFmpeg).
# Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
swift build -c "$CONFIG" 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | grep -v "^$" | tail -5
BIN=$(swift build -c "$CONFIG" --show-bin-path)

APP=build/Playback.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/PlugIns"
cp "$BIN/Playback" "$APP/Contents/MacOS/Playback"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Subtitle library keys live in Support/Secrets.plist (git-ignored) and go into the app's Info.plist.
if [[ -f Support/Secrets.plist ]]; then
  for k in PBOpenSubtitlesKey PBSubDLKey; do
    v=$(/usr/libexec/PlistBuddy -c "Print :$k" Support/Secrets.plist 2>/dev/null || true)
    [[ -n "$v" ]] && /usr/libexec/PlistBuddy -c "Add :$k string $v" "$APP/Contents/Info.plist" >/dev/null
  done
fi
[[ -f Support/AppIcon.icns ]] && cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Quick Look extensions (built as separate executables, see scripts/build-quicklook.sh)
# macOS only runs them in a properly signed app; ad-hoc they crash on every Finder thumbnail, so they need PB_QUICKLOOK=1.
if [[ -n "${PB_QUICKLOOK:-}" && -x scripts/build-quicklook.sh ]]; then
  scripts/build-quicklook.sh "$CONFIG" "$APP"
fi

codesign --force --sign - "$APP"
echo "Built $APP"
