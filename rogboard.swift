// rogboard — 直接读写 ROG Chakram X 的板载按键表，不需要 Windows 上的 Armoury Crate。
//
// 用法：
//   rogboard dump [-v]              读出当前板载配置档里每个按键的功能
//   rogboard set <按键> <功能> [-v]  改写一个按键并存进板载，如：rogboard set sidec f13
//
// 鼠标要用 USB 线或 2.4G 接收器连接：蓝牙下鼠标不提供配置通道。
//
// 协议取自 libratbag 的 asus 驱动（https://github.com/libratbag/libratbag，
// src/asus.c）：往厂商接口（usage page 0xFF01）写一个 64 字节的命令包，鼠标回一个
// 64 字节的应答。按键功能里，类型 0 是键盘键（值为 HID 键盘 usage），类型 1 是鼠标功能。

import Foundation
import IOKit
import IOKit.hid

// MARK: - 工具

struct Fail: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }
func hex(_ b: UInt8) -> String { String(format: "%02x", b) }

let arguments = Array(CommandLine.arguments.dropFirst())
let verbose = arguments.contains("-v")

// MARK: - 按键与功能表

/// 鼠标上的一个实体按键：`code` 是它在协议里的编号，`group`/`index` 是它在按键表里的位置。
struct Slot {
    var name: String
    var label: String
    var code: UInt8
    var group: Int
    var index: Int
}

/// ROG Chakram X 的按键布局（libratbag: data/devices/asus-rog-chakram-x.device）。
let slots: [Slot] = [
    Slot(name: "left", label: "左键", code: 0xF0, group: 0, index: 0),
    Slot(name: "right", label: "右键", code: 0xF1, group: 0, index: 1),
    Slot(name: "middle", label: "中键", code: 0xF2, group: 0, index: 2),
    Slot(name: "dpi", label: "DPI 键", code: 0xE6, group: 0, index: 5),
    Slot(name: "wheelup", label: "滚轮上", code: 0xE8, group: 0, index: 6),
    Slot(name: "wheeldown", label: "滚轮下", code: 0xE9, group: 0, index: 7),
    // 摇杆四个方向（0xD0–0xD3）在这两张表里读出来是空的，它们的设置存在别处，这里不管。
    Slot(name: "sidea", label: "侧键 A", code: 0xEA, group: 1, index: 2),
    Slot(name: "sideb", label: "侧键 B", code: 0xEB, group: 1, index: 3),
    Slot(name: "sidec", label: "侧键 C", code: 0xEC, group: 1, index: 4),
    Slot(name: "sided", label: "侧键 D", code: 0xED, group: 1, index: 5),
]

/// 一个按键上存的功能：`type` 0 = 键盘键，1 = 鼠标功能。
struct Binding: Equatable {
    var action: UInt8
    var type: UInt8
    var raw: String { "0x\(hex(action)):\(type)" }
}

/// 键名（和 rogmap 的 config.json 用同一套）→ HID 键盘 usage。
let hidKeys: [(String, UInt8)] = {
    var t: [(String, UInt8)] = []
    for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { t.append((String(c), UInt8(0x04 + i))) }
    for (i, c) in "1234567890".enumerated() { t.append((String(c), UInt8(0x1E + i))) }
    t += [
        ("return", 0x28), ("enter", 0x28), ("escape", 0x29), ("esc", 0x29),
        ("delete", 0x2A), ("backspace", 0x2A), ("tab", 0x2B), ("space", 0x2C),
        ("-", 0x2D), ("=", 0x2E), ("[", 0x2F), ("]", 0x30), ("\\", 0x31), (";", 0x33),
        ("'", 0x34), ("`", 0x35), (",", 0x36), (".", 0x37), ("/", 0x38),
    ]
    for i in 0..<12 { t.append(("f\(i + 1)", UInt8(0x3A + i))) }
    t += [
        ("printscreen", 0x46), ("scrolllock", 0x47), ("pause", 0x48),
        ("insert", 0x49), ("help", 0x49), ("home", 0x4A), ("pageup", 0x4B),
        ("forwarddelete", 0x4C), ("del", 0x4C), ("end", 0x4D), ("pagedown", 0x4E),
        ("right", 0x4F), ("left", 0x50), ("down", 0x51), ("up", 0x52),
        ("numlock", 0x53), ("kpdiv", 0x54), ("kpmul", 0x55), ("kpminus", 0x56),
        ("kpplus", 0x57), ("kpenter", 0x58),
    ]
    for i in 1...9 { t.append(("kp\(i)", UInt8(0x58 + i))) }
    t += [("kp0", 0x62), ("kpdot", 0x63), ("menu", 0x65)]
    for i in 0..<8 { t.append(("f\(i + 13)", UInt8(0x68 + i))) }
    return t
}()
let hidKeyCodes = Dictionary(hidKeys, uniquingKeysWith: { a, _ in a })
let hidKeyNames = Dictionary(hidKeys.map { ($0.1, $0.0) }, uniquingKeysWith: { a, _ in a })

/// 鼠标功能（类型 1）的编号。带名字的可以在 `set` 里直接写。
let mouseFunctions: [(UInt8, String, String?)] = [
    (0xF0, "鼠标左键", nil), (0xF1, "鼠标右键", nil), (0xF2, "鼠标中键", "button3"),
    (0xE4, "后退（button4）", "button4"), (0xE5, "前进（button5）", "button5"),
    (0xE1, "后退·右侧键位", nil), (0xE2, "前进·右侧键位", nil),
    (0xE6, "切换 DPI", "dpi"), (0xE7, "DPI 狙击键", nil),
    (0xE8, "滚轮上", nil), (0xE9, "滚轮下", nil),
    (0xFF, "禁用", "off"),
]

func describe(_ b: Binding) -> String {
    switch b.type {
    case 0:
        if let n = hidKeyNames[b.action] { return "键盘键 \(n)" }
        return "键盘键（HID usage 0x\(hex(b.action))）"
    case 1:
        if let f = mouseFunctions.first(where: { $0.0 == b.action }) { return f.1 }
        if let s = slots.first(where: { $0.code == b.action }) { return "\(s.label)的原生功能" }
        return "鼠标功能 0x\(hex(b.action))"
    default:
        return "类型 \(b.type) 的功能 0x\(hex(b.action))"
    }
}

func parseBinding(_ s: String) throws -> Binding {
    let t = s.lowercased()
    if let k = hidKeyCodes[t] { return Binding(action: k, type: 0) }
    if let f = mouseFunctions.first(where: { $0.2 == t }) { return Binding(action: f.0, type: 1) }
    // 原始值 0xNN:T，用来把 dump 里看到的任何功能原样写回去。
    let parts = t.split(separator: ":")
    if parts.count == 2, parts[0].hasPrefix("0x"),
        let a = UInt8(parts[0].dropFirst(2), radix: 16), let ty = UInt8(parts[1])
    {
        return Binding(action: a, type: ty)
    }
    throw Fail("不认识的功能 “\(s)”：可以写键名（f13、up、kp1…）、button4、button5、off，或原始值 0xNN:T")
}

// MARK: - 和鼠标通信

let connectionNames = [0x1A18: "USB 有线", 0x1A1A: "2.4G 接收器", 0x1A1C: "蓝牙"]

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
var inbox: [[UInt8]] = []

func intProperty(_ d: IOHIDDevice, _ key: String) -> Int {
    (IOHIDDeviceGetProperty(d, key as CFString) as? NSNumber)?.intValue ?? 0
}

/// 找到并打开鼠标的配置接口；返回设备和它的 productID。
func openMouse() throws -> (IOHIDDevice, Int) {
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x0B05] as CFDictionary)
    let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    let known = all.filter { connectionNames[intProperty($0, kIOHIDProductIDKey)] != nil }
    let config = known.first {
        intProperty($0, kIOHIDPrimaryUsagePageKey) == 0xFF01
            && intProperty($0, kIOHIDMaxOutputReportSizeKey) == 64
            && intProperty($0, kIOHIDMaxInputReportSizeKey) == 64
    }
    guard let device = config else {
        if known.isEmpty { throw Fail("没找到 ROG Chakram X：用 USB 线或 2.4G 接收器连上鼠标再试。") }
        throw Fail("鼠标现在是蓝牙连接，蓝牙下没有配置通道：换成 USB 线或 2.4G 接收器再试。")
    }
    let rc = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
    guard rc == kIOReturnSuccess else {
        throw Fail(String(format: "打不开鼠标的配置接口（0x%08x）", UInt32(bitPattern: rc)))
    }
    IOHIDDeviceRegisterInputReportCallback(
        device, reportBuffer, 64,
        { _, result, _, _, _, report, length in
            guard result == kIOReturnSuccess else { return }
            inbox.append(Array(UnsafeBufferPointer(start: report, count: length)))
        }, nil)
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    return (device, intProperty(device, kIOHIDProductIDKey))
}

/// 发一个命令包，等鼠标回同一个命令号的应答。
func query(_ device: IOHIDDevice, _ request: [UInt8]) throws -> [UInt8] {
    let packet = request + [UInt8](repeating: 0, count: 64 - request.count)
    if verbose { print("  → \(hex(Array(packet.prefix(16))))") }
    inbox.removeAll()
    let rc = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, packet, packet.count)
    guard rc == kIOReturnSuccess else {
        throw Fail(String(format: "发送命令失败（0x%08x）", UInt32(bitPattern: rc)))
    }
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.02, true)
        while !inbox.isEmpty {
            let r = inbox.removeFirst()
            if verbose { print("  ← \(hex(r))") }
            guard r.count >= 2 else { continue }
            if r[0] == 0xFF, r[1] == 0xAA {
                throw Fail("鼠标拒绝了命令 \(hex(Array(packet.prefix(2))))（可能正在休眠，动一下鼠标再试）")
            }
            if r[0] == packet[0], r[1] == packet[1] { return r }
        }
    }
    throw Fail("鼠标没有应答命令 \(hex(Array(packet.prefix(2))))")
}

/// 当前板载配置档的序号，从 0 起算。
func readProfile(_ device: IOHIDDevice) throws -> Int {
    let r = try query(device, [0x12, 0x00])
    guard r.count >= 11 else { throw Fail("配置档信息的应答太短") }
    return Int(r[10])
}

/// 读一组按键表：17 个（功能, 类型）对，从应答的第 4 个字节开始。
func readBindings(_ device: IOHIDDevice, group: Int) throws -> [Binding] {
    let r = try query(device, [0x12, 0x05, UInt8(group)])
    guard r.count >= 4 + 17 * 2 else { throw Fail("按键表的应答太短") }
    return (0..<17).map { Binding(action: r[4 + $0 * 2], type: r[5 + $0 * 2]) }
}

func readBinding(_ device: IOHIDDevice, _ slot: Slot) throws -> Binding {
    try readBindings(device, group: slot.group)[slot.index]
}

// MARK: - 命令

func runDump() throws {
    let (device, pid) = try openMouse()
    let profile = try readProfile(device)
    let groups = [try readBindings(device, group: 0), try readBindings(device, group: 1)]
    print("ROG Chakram X（\(connectionNames[pid] ?? "")），当前板载配置档 \(profile + 1)")
    print("")
    for s in slots {
        let b = groups[s.group][s.index]
        let name = s.name.padding(toLength: 11, withPad: " ", startingAt: 0)
        let label = s.label.padding(toLength: 7, withPad: " ", startingAt: 0)
        print("  \(name) \(label) \(describe(b))  [\(b.raw)]")
    }
    if verbose {
        for (g, list) in groups.enumerated() {
            print("\n第 \(g) 组原始数据：" + list.map { "\(hex($0.action)):\($0.type)" }.joined(separator: " "))
        }
    }
}

let historyFile = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    .resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("rogboard.log")

func appendHistory(_ line: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let data = Data("\(f.string(from: Date())) \(line)\n".utf8)
    if let h = FileHandle(forWritingAtPath: historyFile.path) {
        h.seekToEndOfFile()
        h.write(data)
        try? h.close()
    } else {
        try? data.write(to: historyFile)
    }
}

func runSet(_ slotName: String, _ function: String) throws {
    guard let slot = slots.first(where: { $0.name == slotName.lowercased() }) else {
        throw Fail("没有叫 “\(slotName)” 的按键。可用：" + slots.map(\.name).joined(separator: " "))
    }
    guard slot.name != "left" else { throw Fail("左键不让改：改错了鼠标就没法点了。") }
    let new = try parseBinding(function)

    let (device, _) = try openMouse()
    let profile = try readProfile(device)
    let old = try readBinding(device, slot)
    print("板载配置档 \(profile + 1)，\(slot.label)：\(describe(old)) [\(old.raw)] → \(describe(new)) [\(new.raw)]")
    if old == new {
        print("已经是这个功能了，不用改。")
        return
    }
    // 先记下原值再动手：写坏了可以用 rogboard set <按键> <原始值> 写回去。
    appendHistory("配置档\(profile + 1) \(slot.name)(0x\(hex(slot.code))) \(old.raw) → \(new.raw)")

    _ = try query(device, [0x51, 0x21, 0, 0, slot.code, 0x01, new.action, new.type])
    let now = try readBinding(device, slot)
    guard now == new else {
        throw Fail("鼠标没有接受这个功能：读回来是 \(describe(now)) [\(now.raw)]，没有保存。")
    }
    _ = try query(device, [0x50, 0x03])  // 存进板载
    print("已写入并保存。要改回去：rogboard set \(slot.name) \(old.raw)")
}

do {
    let words = arguments.filter { $0 != "-v" }
    switch words.first {
    case "dump" where words.count == 1:
        try runDump()
    case "set" where words.count == 3:
        try runSet(words[1], words[2])
    default:
        print("用法：rogboard dump [-v]    rogboard set <按键> <功能> [-v]")
        print("按键：" + slots.map(\.name).joined(separator: " "))
        print("功能：键名（f13、up、kp1…）、button4、button5、off，或 dump 里方括号中的原始值")
        exit(words.isEmpty ? 0 : 2)
    }
} catch {
    print("出错：\(error)")
    exit(1)
}
