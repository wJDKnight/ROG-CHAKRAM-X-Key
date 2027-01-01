// rogmap — 把鼠标上的按键转换成 macOS 快捷键（含 ⌘）的后台小程序。
//
// 用法：
//   rogmap run   [--config 路径]   后台运行（由 LaunchAgent 启动）
//   rogmap check [--config 路径]   检查配置文件并列出映射
//   rogmap sniff [秒数]            让后台进程打印鼠标按键实际发出的信号
//
// 原理：用 CGEventTap 截获事件。配置里的触发键（鼠标侧键 buttonN，或鼠标板载
// 配置发出的键盘键）被吞掉，换成一个新的快捷键事件。默认只处理来自指定鼠标的
// 事件，所以键盘上的同名按键不受影响。

import Foundation
import CoreGraphics
import ApplicationServices
import IOKit

// MARK: - 常量与工具

/// 本程序自己发出的事件带这个标记，回到 tap 时直接放行。
let kTag: Int64 = 0x524F_474D
let modMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

let cacheDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Caches/rogmap")
let pidFile = cacheDir.appendingPathComponent("daemon.pid")
let sniffFile = cacheDir.appendingPathComponent("sniff.log")

let stamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

func log(_ s: String) {
    FileHandle.standardError.write(Data("\(stamp.string(from: Date())) \(s)\n".utf8))
}

// MARK: - 键名表

/// (键名, macOS 虚拟键码)。同一键码排在前面的名字是打印时用的正式名。
let keyTable: [(String, CGKeyCode)] = [
    ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7),
    ("c", 8), ("v", 9), ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15),
    ("y", 16), ("t", 17), ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22),
    ("5", 23), ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28), ("0", 29),
    ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34), ("p", 35),
    ("return", 36), ("enter", 36), ("l", 37), ("j", 38), ("'", 39), ("k", 40),
    (";", 41), ("\\", 42), (",", 43), ("/", 44), ("n", 45), ("m", 46), (".", 47),
    ("tab", 48), ("space", 49), ("`", 50), ("delete", 51), ("backspace", 51),
    ("escape", 53), ("esc", 53),
    ("kpdot", 65), ("kpmul", 67), ("kpplus", 69), ("kpclear", 71), ("numlock", 71),
    ("kpdiv", 75), ("kpenter", 76), ("kpminus", 78), ("kpequal", 81),
    ("kp0", 82), ("kp1", 83), ("kp2", 84), ("kp3", 85), ("kp4", 86), ("kp5", 87),
    ("kp6", 88), ("kp7", 89), ("kp8", 91), ("kp9", 92),
    ("f1", 122), ("f2", 120), ("f3", 99), ("f4", 118), ("f5", 96), ("f6", 97),
    ("f7", 98), ("f8", 100), ("f9", 101), ("f10", 109), ("f11", 103), ("f12", 111),
    ("f13", 105), ("f14", 107), ("f15", 113), ("f16", 106), ("f17", 64),
    ("f18", 79), ("f19", 80), ("f20", 90),
    // PC 键盘上的这几个键在 macOS 里就是 F13/F14/F15/Help
    ("printscreen", 105), ("scrolllock", 107), ("pause", 113),
    ("help", 114), ("insert", 114), ("home", 115), ("pageup", 116),
    ("forwarddelete", 117), ("del", 117), ("end", 119), ("pagedown", 121),
    ("left", 123), ("right", 124), ("down", 125), ("up", 126), ("menu", 110),
]
let keyCodes = Dictionary(keyTable, uniquingKeysWith: { a, _ in a })
let keyNames = Dictionary(keyTable.map { ($0.1, $0.0) }, uniquingKeysWith: { a, _ in a })

let modNames: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand, "⌘": .maskCommand,
    "win": .maskCommand, "super": .maskCommand,
    "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
    "alt": .maskAlternate, "opt": .maskAlternate, "option": .maskAlternate, "⌥": .maskAlternate,
    "shift": .maskShift, "⇧": .maskShift,
]

func modString(_ f: CGEventFlags) -> String {
    var p: [String] = []
    if f.contains(.maskControl) { p.append("ctrl") }
    if f.contains(.maskAlternate) { p.append("alt") }
    if f.contains(.maskShift) { p.append("shift") }
    if f.contains(.maskCommand) { p.append("cmd") }
    return p.joined(separator: "+")
}

func keyName(_ code: CGKeyCode) -> String { keyNames[code] ?? "keycode\(code)" }

/// 真实键盘事件里功能键/方向键/小键盘会带的附加标志，合成事件时照着补上。
let fnKeys: Set<CGKeyCode> = [
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106,
    64, 79, 80, 90, 114, 115, 116, 117, 119, 121, 123, 124, 125, 126,
]
let padKeys: Set<CGKeyCode> = [
    65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92,
    123, 124, 125, 126,
]
let modKeyCodes: [(CGEventFlags, CGKeyCode)] = [
    (.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59),
]

// MARK: - 配置

struct ConfigError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

/// 一个组合：可选的主键（键盘键或鼠标键）加修饰键。
struct Combo {
    var key: CGKeyCode?
    var button: Int?  // CGEvent 的按键号，从 0 起算：button4 → 3
    var mods: CGEventFlags = []
}

func parseCombo(_ s: String, allowButton: Bool) throws -> Combo {
    var combo = Combo()
    for raw in s.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if let m = modNames[t] {
            combo.mods.insert(m)
            continue
        }
        guard combo.key == nil, combo.button == nil else {
            throw ConfigError("“\(s)” 里有不止一个主键")
        }
        if t.hasPrefix("button"), let n = Int(t.dropFirst(6)) {
            guard allowButton else { throw ConfigError("“\(s)”：to 里不能用鼠标键") }
            guard (3...32).contains(n) else {
                throw ConfigError("“\(s)”：只支持 button3 到 button32（1、2 是左右键）")
            }
            combo.button = n - 1
        } else if let k = keyCodes[t] {
            combo.key = k
        } else {
            throw ConfigError("“\(s)” 里有不认识的键名 “\(t)”")
        }
    }
    return combo
}

struct Mapping {
    var from: Combo
    var to: Combo
    var repeats: Bool
    var text: String
}

struct Config {
    var vendorID = 0x0B05
    var productIDs: Set<Int> = []
    var deviceFilter = true
    var allowUnknownMouseButtons = false
    var keyMaps: [CGKeyCode: [Mapping]] = [:]
    var buttonMaps: [Int: Mapping] = [:]
    var all: [Mapping] = []
}

struct RawConfig: Decodable {
    struct Device: Decodable {
        var vendorID: Int?
        var productIDs: [Int]?
    }
    struct Map: Decodable {
        var from: String
        var to: String
        var `repeat`: Bool?
    }
    var device: Device?
    var deviceFilter: Bool?
    var allowUnknownMouseButtons: Bool?
    var mappings: [Map]?
}

func loadConfig(_ path: String) throws -> Config {
    let raw = try JSONDecoder().decode(
        RawConfig.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    var c = Config()
    if let v = raw.device?.vendorID { c.vendorID = v }
    c.productIDs = Set(raw.device?.productIDs ?? [])
    c.deviceFilter = raw.deviceFilter ?? true
    c.allowUnknownMouseButtons = raw.allowUnknownMouseButtons ?? false
    for m in raw.mappings ?? [] {
        let from = try parseCombo(m.from, allowButton: true)
        let to = try parseCombo(m.to, allowButton: false)
        guard to.key != nil || !to.mods.isEmpty else {
            throw ConfigError("“\(m.from)” 的 to 是空的")
        }
        let mapping = Mapping(
            from: from, to: to, repeats: m.repeat ?? false, text: "\(m.from) → \(m.to)")
        if let b = from.button {
            guard from.mods.isEmpty else {
                throw ConfigError("“\(m.from)”：buttonN 触发不支持再带修饰键")
            }
            guard c.buttonMaps[b] == nil else { throw ConfigError("“\(m.from)” 重复定义") }
            c.buttonMaps[b] = mapping
        } else if let k = from.key {
            guard !(c.keyMaps[k] ?? []).contains(where: { $0.from.mods == from.mods }) else {
                throw ConfigError("“\(m.from)” 重复定义")
            }
            c.keyMaps[k, default: []].append(mapping)
        } else {
            throw ConfigError("“\(m.from)”：from 需要一个按键或 buttonN")
        }
        c.all.append(mapping)
    }
    return c
}

// MARK: - 识别事件来自哪个设备

struct DeviceInfo {
    var vendorID: Int
    var productID: Int
    var name: String
}

// CGEvent 里没有公开的“来源设备”字段，这里用两个系统私有函数取出发送者的
// 注册表 ID。用 dlsym 查找：哪天系统去掉了它们，程序照常运行，只是不再按设备过滤。
typealias CopyHIDEventFn = @convention(c) (UnsafeRawPointer) -> UnsafeMutableRawPointer?
typealias SenderIDFn = @convention(c) (UnsafeRawPointer) -> UInt64
let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
let copyHIDEvent = dlsym(rtldDefault, "CGEventCopyIOHIDEvent")
    .map { unsafeBitCast($0, to: CopyHIDEventFn.self) }
let getSenderID = dlsym(rtldDefault, "IOHIDEventGetSenderID")
    .map { unsafeBitCast($0, to: SenderIDFn.self) }
let canIdentifySender = copyHIDEvent != nil && getSenderID != nil

var senderCache: [UInt64: DeviceInfo] = [:]

func lookupDevice(_ id: UInt64) -> DeviceInfo? {
    guard let match = IORegistryEntryIDMatching(id) else { return nil }
    let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    func prop(_ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
    }
    guard let vid = (prop("VendorID") as? NSNumber)?.intValue else { return nil }
    return DeviceInfo(
        vendorID: vid,
        productID: (prop("ProductID") as? NSNumber)?.intValue ?? 0,
        name: (prop("Product") as? String) ?? "未命名设备")
}

func sender(of event: CGEvent) -> DeviceInfo? {
    guard let copyHIDEvent, let getSenderID else { return nil }
    guard let hid = copyHIDEvent(UnsafeRawPointer(Unmanaged.passUnretained(event).toOpaque()))
    else { return nil }
    let id = getSenderID(UnsafeRawPointer(hid))
    Unmanaged<AnyObject>.fromOpaque(hid).release()
    guard id != 0 else { return nil }
    if let cached = senderCache[id] { return cached }
    guard let info = lookupDevice(id) else { return nil }
    senderCache[id] = info
    return info
}

// MARK: - 运行状态

/// 一次进行中的按下：记下发出去的是什么，松开时原样收回。
struct Active {
    var key: CGKeyCode?
    var flags: CGEventFlags
    var holdMods: CGEventFlags
    var repeats: Bool
}

var cfg = Config()
var tapPort: CFMachPort?
var activeKeys: [CGKeyCode: Active] = [:]
var activeButtons: [Int: Active] = [:]
/// 正被“按住当修饰键用”的修饰键，会叠加到所有经过的事件上。
var heldMods: CGEventFlags = []
var sniffUntil: Date?
var sniffHandle: FileHandle?

func isTarget(_ d: DeviceInfo) -> Bool {
    d.vendorID == cfg.vendorID && (cfg.productIDs.isEmpty || cfg.productIDs.contains(d.productID))
}

/// 这个事件是否该被转换：开了设备过滤时，只认来自指定鼠标的事件。
func allowed(_ event: CGEvent) -> Bool {
    guard cfg.deviceFilter, canIdentifySender else { return true }
    guard let d = sender(of: event) else { return false }
    return isTarget(d)
}

/// 部分 macOS 鼠标按键事件没有来源设备；只在显式配置时允许匹配这类鼠标键。
/// 键盘事件仍使用严格的设备过滤，来源明确的其他鼠标也不会被匹配。
func allowedMouseButton(_ event: CGEvent) -> Bool {
    guard cfg.deviceFilter, canIdentifySender else { return true }
    guard let d = sender(of: event) else { return cfg.allowUnknownMouseButtons }
    return isTarget(d)
}

// MARK: - 发出事件

let eventSource = CGEventSource(stateID: .privateState)

func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, autorepeat: Bool = false) {
    guard let e = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
    else { return }
    var f = flags.union(.maskNonCoalesced)
    if fnKeys.contains(code) { f.insert(.maskSecondaryFn) }
    if padKeys.contains(code) { f.insert(.maskNumericPad) }
    e.flags = f
    if autorepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    e.setIntegerValueField(.eventSourceUserData, value: kTag)
    e.post(tap: .cghidEventTap)
}

func postModifiers(_ mods: CGEventFlags, down: Bool, flags: CGEventFlags) {
    for (flag, code) in modKeyCodes where mods.contains(flag) {
        guard let e = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
        else { continue }
        e.type = .flagsChanged
        e.flags = flags.union(.maskNonCoalesced)
        e.setIntegerValueField(.eventSourceUserData, value: kTag)
        e.post(tap: .cghidEventTap)
    }
}

func recomputeHeld() {
    heldMods = []
    for a in activeKeys.values { heldMods.formUnion(a.holdMods) }
    for a in activeButtons.values { heldMods.formUnion(a.holdMods) }
}

/// `extra` 是触发时键盘上另外按着的修饰键，原样带到输出里（如 Shift+侧键）。
func press(_ m: Mapping, extra: CGEventFlags) -> Active {
    let flags = m.to.mods.union(extra).union(heldMods)
    if let k = m.to.key {
        postKey(k, down: true, flags: flags)
        return Active(key: k, flags: flags, holdMods: [], repeats: m.repeats)
    }
    heldMods.formUnion(m.to.mods)
    postModifiers(m.to.mods, down: true, flags: flags)
    return Active(key: nil, flags: flags, holdMods: m.to.mods, repeats: false)
}

/// 调用前要先把这次按下从 activeKeys / activeButtons 里移除。
func release(_ a: Active, current: CGEventFlags) {
    if let k = a.key {
        postKey(k, down: false, flags: a.flags)
        return
    }
    recomputeHeld()
    postModifiers(
        a.holdMods, down: false,
        flags: current.intersection(modMask).subtracting(a.holdMods).union(heldMods))
}

func releaseAll() {
    let pending = Array(activeKeys.values) + Array(activeButtons.values)
    activeKeys.removeAll()
    activeButtons.removeAll()
    for a in pending { release(a, current: []) }
    heldMods = []
}

// MARK: - 监听模式（sniff）

var sniffing: Bool {
    guard let until = sniffUntil else { return false }
    if Date() < until { return true }
    stopSniff()
    return false
}

func startSniff() {
    if !FileManager.default.fileExists(atPath: sniffFile.path) {
        FileManager.default.createFile(atPath: sniffFile.path, contents: nil)
    }
    sniffHandle = FileHandle(forWritingAtPath: sniffFile.path)
    sniffHandle?.seekToEndOfFile()
    sniffUntil = Date().addingTimeInterval(180)  // 忘了关也会自动停
    sniff(canIdentifySender ? "（设备识别可用）" : "（设备识别不可用：所有键盘按键都会显示在这里）")
}

func stopSniff() {
    sniffUntil = nil
    try? sniffHandle?.close()
    sniffHandle = nil
}

func sniff(_ line: String) {
    sniffHandle?.write(Data((line + "\n").utf8))
}

func describe(_ d: DeviceInfo?) -> String {
    guard let d else { return "来源未知" }
    return String(format: "%@ (%04x:%04x)", d.name, d.vendorID, d.productID)
}

/// 只打印指定鼠标（或来源无法识别）的按键；其他键盘敲了什么不记录。
func sniffKey(_ what: String, _ event: CGEvent) {
    let d = sender(of: event)
    if let d, !isTarget(d) {
        sniff("（\(d.name) 上的按键，已忽略）")
    } else {
        sniff("\(what)  ← \(describe(d))")
    }
}

// MARK: - 事件处理

func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        releaseAll()
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
        return pass
    }
    if event.getIntegerValueField(.eventSourceUserData) == kTag { return pass }

    let mods = event.flags.intersection(modMask)
    switch type {
    case .otherMouseDown:
        let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if sniffing { sniff("button\(btn + 1)  ← \(describe(sender(of: event)))") }
        if let m = cfg.buttonMaps[btn], allowedMouseButton(event) {
            if let old = activeButtons.removeValue(forKey: btn) { release(old, current: mods) }
            activeButtons[btn] = press(m, extra: mods)
            return nil
        }
    case .otherMouseUp:
        let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if let a = activeButtons.removeValue(forKey: btn) {
            release(a, current: mods)
            return nil
        }
    case .otherMouseDragged:
        // 这个键的按下已经被吞掉了，拖动事件改回普通移动，免得应用收到没头没尾的拖动。
        let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if activeButtons[btn] != nil { event.type = .mouseMoved }
    case .keyDown:
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if isRepeat, let a = activeKeys[code] {
            if a.repeats, let k = a.key { postKey(k, down: true, flags: a.flags, autorepeat: true) }
            return nil
        }
        if !isRepeat, sniffing {
            let m = modString(mods)
            sniffKey("key \(m.isEmpty ? "" : m + "+")\(keyName(code))", event)
        }
        // 同一个键有多条映射时，取修饰键要求最多的那条。
        let best = cfg.keyMaps[code]?
            .filter { mods.isSuperset(of: $0.from.mods) }
            .max { $0.from.mods.rawValue.nonzeroBitCount < $1.from.mods.rawValue.nonzeroBitCount }
        if let m = best, allowed(event) {
            if let old = activeKeys.removeValue(forKey: code) { release(old, current: mods) }
            activeKeys[code] = press(m, extra: mods.subtracting(m.from.mods))
            return nil
        }
    case .keyUp:
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if let a = activeKeys.removeValue(forKey: code) {
            release(a, current: mods)
            return nil
        }
    case .flagsChanged:
        if sniffing, let d = sender(of: event), isTarget(d) {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            sniff("修饰键变化 keycode\(code) 当前=[\(modString(mods))]  ← \(describe(d))")
        }
    default:
        break
    }
    if !heldMods.isEmpty { event.flags = event.flags.union(heldMods) }
    return pass
}

// MARK: - 后台进程

var keepAlive: [Any] = []  // 定时器和信号源要有人持有

func reload(_ path: String, initial: Bool) {
    do {
        let c = try loadConfig(path)
        releaseAll()
        cfg = c
        log("已加载配置：\(c.all.count) 条映射，设备过滤\(c.deviceFilter ? "开" : "关")")
        if c.deviceFilter && c.allowUnknownMouseButtons && !c.buttonMaps.isEmpty {
            log("来源未知的鼠标按键也会匹配已配置的鼠标键")
        }
        for m in c.all { log("  \(m.text)") }
    } catch {
        log("配置有误，\(initial ? "暂时没有映射" : "继续用旧配置")：\(error)")
    }
}

func modificationDate(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
}

func runDaemon(configPath: String) -> Never {
    // 先忽略这些信号：处理器装好之前收到 sniff 的信号不能把进程杀掉。
    for s in [SIGUSR1, SIGUSR2] { signal(s, SIG_IGN) }
    try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: pidFile)
    log("rogmap 启动，配置文件：\(configPath)")

    if !AXIsProcessTrusted() {
        // 弹出系统授权框，并把自己加进“辅助功能”列表（开关默认是关的）。
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        log("还没有“辅助功能”权限：系统设置 → 隐私与安全性 → 辅助功能 → 打开 rogmap")
        while !AXIsProcessTrusted() { sleep(2) }
        log("已获得权限，重启生效")
        exit(0)  // LaunchAgent 的 KeepAlive 会把它重新拉起来
    }

    reload(configPath, initial: true)
    var lastModified = modificationDate(configPath)

    let types: [CGEventType] = [
        .keyDown, .keyUp, .flagsChanged, .scrollWheel,
        .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    let callback: CGEventTapCallBack = { _, type, event, _ in handle(type, event) }
    for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
        tapPort = CGEvent.tapCreate(
            tap: location, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: nil)
        if tapPort != nil { break }
    }
    guard let tapPort else {
        log("创建事件监听失败（权限可能失效了，去“辅助功能”里把 rogmap 关掉再打开）")
        sleep(5)
        exit(1)
    }
    CFRunLoopAddSource(
        CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tapPort, 0), .commonModes)
    CGEvent.tapEnable(tap: tapPort, enable: true)

    // 配置文件改了就自动重新加载。
    keepAlive.append(
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let now = modificationDate(configPath)
            if now != lastModified {
                lastModified = now
                reload(configPath, initial: false)
            }
        })

    let handlers: [(Int32, () -> Void)] = [
        (SIGUSR1, startSniff), (SIGUSR2, stopSniff),
        (SIGTERM, { releaseAll(); exit(0) }),
    ]
    for (sig, action) in handlers {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler(handler: action)
        source.resume()
        keepAlive.append(source)
    }

    try? "\(getpid())\n".write(to: pidFile, atomically: true, encoding: .utf8)
    log("开始工作（设备识别\(canIdentifySender ? "可用" : "不可用")）")
    CFRunLoopRun()
    exit(0)
}

// MARK: - 命令行

func runCheck(configPath: String) -> Never {
    do {
        let c = try loadConfig(configPath)
        let pids = c.productIDs.sorted().map { String(format: "%04x", $0) }.joined(separator: ", ")
        print("配置没问题：\(configPath)")
        print(String(format: "设备：厂商 %04x，型号 %@", c.vendorID, pids.isEmpty ? "不限" : pids))
        print("设备过滤设置：\(c.deviceFilter ? "开" : "关")（设备识别\(canIdentifySender ? "可用" : "不可用")）")
        if c.deviceFilter && c.allowUnknownMouseButtons {
            print("来源未知的鼠标按键也会匹配已配置的鼠标键。")
        }
        print(c.all.isEmpty ? "还没有映射。" : "映射：")
        for m in c.all { print("  \(m.text)\(m.repeats ? "（按住连发）" : "")") }
        exit(0)
    } catch {
        print("配置有误：\(error)")
        exit(1)
    }
}

func runSniff(seconds: Double) -> Never {
    guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
        let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
        kill(pid, 0) == 0
    else {
        print("rogmap 后台进程还没就绪：没在运行，或者还没拿到“辅助功能”权限。")
        exit(1)
    }
    try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: sniffFile.path, contents: nil)
    kill(pid, SIGUSR1)
    print("监听 \(Int(seconds)) 秒：依次按一下鼠标上要自定义的按键…")
    setvbuf(stdout, nil, _IONBF, 0)
    let reader = FileHandle(forReadingAtPath: sniffFile.path)
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if let data = reader?.availableData, !data.isEmpty {
            FileHandle.standardOutput.write(data)
        } else {
            usleep(100_000)
        }
    }
    kill(pid, SIGUSR2)
    try? FileManager.default.removeItem(at: sniffFile)
    print("监听结束。")
    exit(0)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let defaultConfig = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    .resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("config.json").path
let configPath: String = {
    if let i = arguments.firstIndex(of: "--config"), i + 1 < arguments.count {
        return arguments[i + 1]
    }
    return defaultConfig
}()

switch arguments.first {
case "run": runDaemon(configPath: configPath)
case "check": runCheck(configPath: configPath)
case "sniff": runSniff(seconds: arguments.dropFirst().first.flatMap(Double.init) ?? 30)
default:
    print("用法：rogmap run|check [--config 路径]    rogmap sniff [秒数]")
    exit(arguments.isEmpty ? 0 : 2)
}
