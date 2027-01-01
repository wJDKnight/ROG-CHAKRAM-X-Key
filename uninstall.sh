#!/bin/bash
# 停止 rogmap 并取消开机自启。
set -euo pipefail

LABEL="local.rogmap"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Caches/rogmap"

echo "已卸载。“辅助功能”列表里的 rogmap 条目可以在系统设置里手动删掉。"
