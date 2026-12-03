#!/bin/zsh
# Builds overlay/FPSOverlay.swift into "Neptune FPS.app" (default: ~/Applications), signed ad hoc.
#   ./overlay/build.sh [destination folder]
set -euo pipefail
HERE="${0:A:h}"
DEST="${1:-$HOME/Applications}"
APP="$DEST/Neptune FPS.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/Neptune FPS" "$HERE/FPSOverlay.swift"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Neptune FPS</string>
  <key>CFBundleIdentifier</key><string>dev.joto3d.neptune-fps</string>
  <key>CFBundleExecutable</key><string>Neptune FPS</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign -s - --force "$APP" >/dev/null
echo "$APP"
