import SwiftUI
import AppKit
import Carbon.HIToolbox
import ApplicationServices

// MARK: - 拖拽载荷（"cat:<id>" / "item:<id>"）
struct DragID: Transferable, Equatable {
    let value: String
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.value)
    }
}

// MARK: - 剪切板写入
@discardableResult
func copyText(_ s: String) -> Bool {
    let p = NSPasteboard.general
    p.clearContents()
    p.setString(s, forType: .string)
    return true
}

@discardableResult
func copyImage(_ dataURL: String) -> Bool {
    guard let data = Data(base64Encoded: dataURL), let img = NSImage(data: data) else { return false }
    let p = NSPasteboard.general
    p.clearContents()
    if let tiff = img.tiffRepresentation {
        p.setData(tiff, forType: .tiff)
        return true
    }
    return false
}

// MARK: - 小工具
func fmtDate(_ ts: Double) -> String {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f.string(from: Date(timeIntervalSince1970: ts / 1000))
}

func trimHead(_ t: String) -> String {
    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    let line = s.split(separator: "\n").first.map(String.init) ?? s
    return line.isEmpty ? "(空)" : String(line.prefix(300))
}

struct PreviewWrapper: Identifiable {
    let id = UUID()
    let image: NSImage
}

// MARK: - 行内拖放重排包装（上半 = 插到前面，下半 = 插到后面）
struct DropReorderable<Content: View>: View {
    let accepts: (String) -> Bool
    let onDrop: (String, Bool) -> Void
    @Binding var target: String? // 当前悬停目标 id
    @Binding var before: Bool
    let rowId: String
    @ViewBuilder let content: () -> Content

    @State private var height: CGFloat = 0

    var body: some View {
        content()
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { height = g.size.height }
                        .onChange(of: g.size.height) { height = $0 }
                }
            )
            .dropDestination(for: String.self) { payload, loc in
                guard let s = payload.first, accepts(s) else { return false }
                onDrop(String(s.dropFirst(5)), loc.y < height / 2)
                return true
            } isTargeted: { t in
                target = t ? rowId : (target == rowId ? nil : target)
                if t { before = false }
            }
            .overlay(alignment: .top) {
                if target == rowId && before {
                    Rectangle().fill(Color.accentColor).frame(height: 2).transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if target == rowId && !before {
                    Rectangle().fill(Color.accentColor).frame(height: 2).transition(.opacity)
                }
            }
    }
}

// MARK: - 快捷键辅助（Carbon 修饰键 ↔ NSEvent 转换 + 键名显示）
func carbonMods(_ flags: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if flags.contains(.command) { m |= UInt32(cmdKey) }
    if flags.contains(.shift) { m |= UInt32(shiftKey) }
    if flags.contains(.option) { m |= UInt32(optionKey) }
    if flags.contains(.control) { m |= UInt32(controlKey) }
    return m
}

func nsFlags(carbon m: UInt32) -> NSEvent.ModifierFlags {
    var f: NSEvent.ModifierFlags = []
    if m & UInt32(cmdKey) != 0 { f.insert(.command) }
    if m & UInt32(shiftKey) != 0 { f.insert(.shift) }
    if m & UInt32(optionKey) != 0 { f.insert(.option) }
    if m & UInt32(controlKey) != 0 { f.insert(.control) }
    return f
}

private let keyNames: [UInt32: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "B",
    11: "Q", 12: "W", 13: "E", 14: "R", 15: "Y", 16: "T", 32: "U", 34: "I", 31: "O", 35: "P",
    37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
    18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
    33: "[", 39: "'", 41: ";", 43: ",", 44: "/", 47: "]", 49: "Space", 50: "⇥", 53: "Esc", 36: "⏎",
]

func keyName(_ code: UInt32) -> String { keyNames[code] ?? "Key(\(code))" }

func hotKeyDisplay(_ code: UInt32, _ mods: UInt32) -> String {
    var s = ""
    if mods & UInt32(controlKey) != 0 { s += "⌃" }
    if mods & UInt32(optionKey) != 0 { s += "⌥" }
    if mods & UInt32(shiftKey) != 0 { s += "⇧" }
    if mods & UInt32(cmdKey) != 0 { s += "⌘" }
    return s + keyName(code)
}

// MARK: - 辅助功能权限与模拟粘贴（⌘V）
func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
    if !prompt { return AXIsProcessTrusted() }
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(opts)
}

@discardableResult
func sendCommandV() -> Bool {
    guard let source = CGEventSource(stateID: .hidSystemState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
        return false
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    return true
}
