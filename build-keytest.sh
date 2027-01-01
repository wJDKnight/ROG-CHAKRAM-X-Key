#!/bin/bash
# 把独立的按键测试窗口编译为可双击打开的 macOS 应用。
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/bin/鼠标按键测试.app"
mkdir -p "$APP/Contents/MacOS"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleDisplayName</key><string>鼠标按键测试</string>
  <key>CFBundleExecutable</key><string>KeyTest</string>
  <key>CFBundleIdentifier</key><string>local.rogmap.keytest</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>鼠标按键测试</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/KeyTest" "$DIR/keytest.swift"
codesign --force --sign - --identifier local.rogmap.keytest "$APP"
echo "已生成：$APP"
