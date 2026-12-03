#!/bin/zsh
# Builds Neptune Control.app (default: into ~/Applications), signed ad hoc, with install.sh and prefix_reg.py inside.
#   ./app/build.sh [destination folder]
#   NEPTUNE_CONTROL_EXTRAS=<file.swift> ./app/build.sh    compiles that file in place of LocalExtras.swift
set -euo pipefail
HERE="${0:A:h}"
REPO="${HERE:h}"
DEST="${1:-$HOME/Applications}"
APP="$DEST/Neptune Control.app"
EXTRAS="${NEPTUNE_CONTROL_EXTRAS:-$HERE/LocalExtras.swift}"
VERSION=$(git -C "$REPO" describe --tags --always 2>/dev/null || echo dev)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/installer/ngx"
swiftc -O -target arm64-apple-macos13.0 -o "$APP/Contents/MacOS/Neptune Control" "$HERE/NeptuneControl.swift" "$EXTRAS"
cp "$REPO/install.sh" "$APP/Contents/Resources/installer/install.sh"
cp "$REPO/ngx/prefix_reg.py" "$APP/Contents/Resources/installer/ngx/prefix_reg.py"
chmod +x "$APP/Contents/Resources/installer/install.sh"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Neptune Control</string>
  <key>CFBundleIdentifier</key><string>dev.joto3d.neptune-control</string>
  <key>CFBundleExecutable</key><string>Neptune Control</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign -s - --force "$APP" >/dev/null
echo "$APP"
