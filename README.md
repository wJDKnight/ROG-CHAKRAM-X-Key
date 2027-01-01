# rogmap

让 ROG Chakram X 的按键在 macOS 上触发任意快捷键（包括 ⌘）。它是一个登录后自动运行的后台小程序，改键只需要改 [config.json](config.json)，保存后 2 秒内自动生效，不用再回 Windows。

## 改键

在 `config.json` 的 `mappings` 里一行写一条：

```json
"mappings": [
  { "from": "button4", "to": "cmd+[" },
  { "from": "button5", "to": "cmd+]" },
  { "from": "f13",     "to": "cmd+shift+4" },
  { "from": "f14",     "to": "cmd" },
  { "from": "f15",     "to": "cmd+z", "repeat": true }
]
```

- **from**：鼠标发出的信号。
  - `button3`（中键）、`button4`、`button5`（两个侧键）……是鼠标直接发出的鼠标键，不需要在 Windows 里做任何设置。
  - 其他按键（摇杆四个方向等）要先在 Armoury Crate 里各设成一个键盘键并存进板载，这里就写那个键名，也可以带修饰键，如 `ctrl+alt+f1`。
  - 不确定某个按键发的是什么，用下面的 `sniff` 看。
- **to**：要触发的快捷键。只写修饰键（如 `cmd`）表示按住这个鼠标键时当 ⌘ 用，可以配合点击、滚轮。
- **repeat**：按住时是否连发，默认不连发。

修饰键：`cmd` `ctrl` `alt` `shift`。
键名：字母、数字、`f1`–`f20`、`left` `right` `up` `down`、`return` `tab` `space` `delete` `escape` `forwarddelete` `home` `end` `pageup` `pagedown`、标点 `- = [ ] ; ' , . / \` `` ` ``、小键盘 `kp0`–`kp9` `kpplus` `kpminus` `kpmul` `kpdiv` `kpdot` `kpenter`。PC 键盘的 `printscreen` `scrolllock` `pause` `insert` 在 macOS 里分别等于 `f13` `f14` `f15` `help`。

`deviceFilter` 为 `true` 时只转换这只鼠标发出的信号，键盘上的同名按键和别的鼠标不受影响。

## 命令

```bash
./bin/rogmap sniff 30   # 30 秒内按鼠标键，显示每个键发出的信号
./bin/rogmap check      # 检查 config.json 有没有写错
tail ~/Library/Logs/rogmap.log   # 看运行日志
./install.sh            # 编译并安装为登录自启
./uninstall.sh          # 停止并取消自启
```

## 权限

rogmap 需要“辅助功能”权限：系统设置 → 隐私与安全性 → 辅助功能 → 打开 rogmap。改了 `rogmap.swift` 重新编译之后，这个授权会失效，要把开关关掉再打开一次；只改 `config.json` 不受影响。
