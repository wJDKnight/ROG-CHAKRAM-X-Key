// 一个只监听自身窗口的按键测试器，不需要辅助功能权限。
import AppKit

private let keyNames: [UInt16: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
    8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
    16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
    23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
    30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
    37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
    44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
    50: "`", 51: "Delete", 53: "Escape", 65: "小键盘 .", 67: "小键盘 *",
    69: "小键盘 +", 71: "小键盘 Clear", 75: "小键盘 /", 76: "小键盘 Enter",
    78: "小键盘 -", 81: "小键盘 =", 82: "小键盘 0", 83: "小键盘 1",
    84: "小键盘 2", 85: "小键盘 3", 86: "小键盘 4", 87: "小键盘 5",
    88: "小键盘 6", 89: "小键盘 7", 91: "小键盘 8", 92: "小键盘 9",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
    98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
    79: "F18", 80: "F19", 90: "F20", 114: "Help", 115: "Home",
    116: "Page Up", 117: "Forward Delete", 119: "End", 121: "Page Down",
    123: "←", 124: "→", 125: "↓", 126: "↑", 110: "Menu",
]

private func modifiers(_ flags: NSEvent.ModifierFlags) -> [String] {
    var result: [String] = []
    if flags.contains(.control) { result.append("Control") }
    if flags.contains(.option) { result.append("Option") }
    if flags.contains(.shift) { result.append("Shift") }
    if flags.contains(.command) { result.append("Command") }
    return result
}

final class KeyTestApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var label: NSTextField!
    private var monitor: Any?
    private var events: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 410),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "鼠标按键测试"
        window.delegate = self
        label = NSTextField(wrappingLabelWithString: "")
        label.frame = NSRect(x: 24, y: 24, width: 612, height: 362)
        label.font = NSFont.systemFont(ofSize: 15)
        window.contentView?.addSubview(label)
        updateLabel()

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .otherMouseDown]
        ) { [weak self] event in
            guard let self, NSApp.keyWindow === self.window else { return event }
            switch event.type {
            case .keyDown:
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                // 保留常见的关闭窗口和退出快捷键。
                if flags == [.command] && event.keyCode == 13 { self.window.close(); return nil }
                if flags == [.command] && event.keyCode == 12 { NSApp.terminate(nil); return nil }
                if !event.isARepeat {
                    let name = keyNames[event.keyCode] ?? "keycode\(event.keyCode)"
                    self.record((modifiers(flags) + [name]).joined(separator: " + "))
                }
                return nil
            case .flagsChanged:
                let held = modifiers(event.modifierFlags)
                self.record(held.isEmpty ? "修饰键已松开" : "修饰键：" + held.joined(separator: " + "))
                return event
            case .otherMouseDown:
                self.record("鼠标 button\(event.buttonNumber + 1)")
                return nil
            default:
                return event
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func record(_ event: String) {
        events.append(event)
        if events.count > 10 { events.removeFirst(events.count - 10) }
        updateLabel()
    }

    private func updateLabel() {
        let recent = events.isEmpty ? "等待按键…" : events.reversed().map { "• " + $0 }.joined(separator: "\n")
        label.stringValue = "请先点击此窗口，再按鼠标或键盘上的按键。\n" +
            "窗口显示收到的事件，无法区分鼠标与键盘，也无法显示没有发出信号的按键。\n" +
            "在此窗口内收到的键盘快捷键只用于测试。关闭窗口即可退出。\n\n" +
            "最近收到：\n" + recent
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let application = NSApplication.shared
let delegate = KeyTestApp()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
