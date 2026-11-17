#!/bin/zsh
# Builds Shrike.app next to this script and (re)starts it.
# --bg: start in the background without taking focus (for automated test builds).
set -e
cd "${0:A:h}"
swift build -c release
APP=Shrike.app
mkdir -p $APP/Contents/MacOS
cat > $APP/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.hsxcix.Shrike</string>
  <key>CFBundleName</key><string>Shrike</string>
  <key>CFBundleExecutable</key><string>Shrike</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cp .build/release/Shrike $APP/Contents/MacOS/Shrike
codesign --force --sign - $APP
pkill -x Shrike 2>/dev/null || true
sleep 0.5
if [[ "$1" == "--bg" ]]; then open -g $APP; else open $APP; fi
echo "Built and started $PWD/$APP"
