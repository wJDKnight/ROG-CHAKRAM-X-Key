#!/bin/bash
# 编译 rogmap 并装成登录后自动运行的后台程序。
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
LABEL="local.rogmap"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

mkdir -p "$DIR/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

# 只在源码更新时才重新编译：重新编译会让系统里的“辅助功能”授权失效。
if [ ! -x "$DIR/bin/rogmap" ] || [ "$DIR/rogmap.swift" -nt "$DIR/bin/rogmap" ]; then
  echo "编译 rogmap…"
  swiftc -O -swift-version 5 -o "$DIR/bin/rogmap" "$DIR/rogmap.swift"
  codesign --force --sign - --identifier "$LABEL" "$DIR/bin/rogmap"
  REBUILT=1
fi

# rogboard（板载改键工具）不需要任何系统授权，源码更新了就直接重新编译。
if [ ! -x "$DIR/bin/rogboard" ] || [ "$DIR/rogboard.swift" -nt "$DIR/bin/rogboard" ]; then
  echo "编译 rogboard…"
  swiftc -O -swift-version 5 -o "$DIR/bin/rogboard" "$DIR/rogboard.swift"
fi

"$DIR/bin/rogmap" check --config "$DIR/config.json"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$DIR/bin/rogmap</string>
    <string>run</string>
    <string>--config</string>
    <string>$DIR/config.json</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/rogmap.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/rogmap.log</string>
</dict>
</plist>
EOF

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
while launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; do sleep 0.2; done
launchctl bootstrap "$DOMAIN" "$PLIST"

echo "已安装并启动。日志：$HOME/Library/Logs/rogmap.log"
if [ "${REBUILT:-0}" = 1 ]; then
  echo "程序是新编译的：到 系统设置 → 隐私与安全性 → 辅助功能 里打开 rogmap（之前开过就先关再开）。"
fi
