import SwiftUI
import AppKit
import Carbon.HIToolbox
import ApplicationServices
import ImageIO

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
    return p.setString(s, forType: .string)
}

/// 兼容纯 base64 与 uTools 导出的 `data:image/...;base64,...` 格式
func decodeBase64ImageData(_ raw: String) -> Data? {
    let payload: String
    if raw.hasPrefix("data:"), let comma = raw.firstIndex(of: ",") {
        payload = String(raw[raw.index(after: comma)...])
    } else {
        payload = raw
    }
    return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
}

private let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

private func isPNGData(_ data: Data) -> Bool {
    data.count >= pngSignature.count && data.starts(with: pngSignature)
}

@discardableResult
func copyImage(data: Data) -> Bool {
    autoreleasepool {
        let p = NSPasteboard.general
        p.clearContents()
        let item = NSPasteboardItem()
        if isPNGData(data) {
            return item.setData(data, forType: .png) && p.writeObjects([item])
        }
        guard let img = NSImage(data: data), let tiff = img.tiffRepresentation else { return false }
        return item.setData(tiff, forType: .tiff) && p.writeObjects([item])
    }
}

@discardableResult
func copyImage(_ dataURL: String) -> Bool {
    guard let data = decodeBase64ImageData(dataURL) else { return false }
    return copyImage(data: data)
}

@discardableResult
func copyImage(fileURL: URL) -> Bool {
    autoreleasepool {
        guard let data = try? Data(contentsOf: fileURL) else { return false }
        return copyImage(data: data)
    }
}

// MARK: - ImageIO 轻量元信息读取与缩略图下采样
func imagePixelSize(from data: Data) -> CGSize? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else {
        return nil
    }
    return CGSize(width: w, height: h)
}

private func decodeThumbnail(from source: CGImageSource, maxPixelSize: CGFloat) -> (image: NSImage, cost: Int)? {
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    let cost = max(cg.bytesPerRow * cg.height, cg.width * cg.height * 4)
    return (img, cost)
}

private func decodeFullImage(from source: CGImageSource) -> NSImage? {
    let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let cg = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

// MARK: - 图片缩略图缓存（真实像素 cost 限额 + 避免主线程重复解码原图）
enum ImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 40
        c.totalCostLimit = 12 * 1024 * 1024 // 12 MB 解码后像素内存
        return c
    }()

    static func thumbnail(forKey id: String, raw: String, maxPixelSize: CGFloat = 256) -> NSImage? {
        guard !raw.isEmpty else { return nil }
        let key = "\(id)-\(Int(maxPixelSize))-\(raw.count)-\(raw.prefix(24))-\(raw.suffix(24))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        return autoreleasepool {
            guard let data = decodeBase64ImageData(raw),
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let decoded = decodeThumbnail(from: src, maxPixelSize: maxPixelSize) else {
                return nil
            }
            cache.setObject(decoded.image, forKey: key, cost: decoded.cost)
            return decoded.image
        }
    }

    static func thumbnail(forKey id: String, fileURL: URL, maxPixelSize: CGFloat = 256) -> NSImage? {
        let key = "file-\(id)-\(Int(maxPixelSize))-\(fileURL.lastPathComponent)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        return autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let decoded = decodeThumbnail(from: src, maxPixelSize: maxPixelSize) else {
                return nil
            }
            cache.setObject(decoded.image, forKey: key, cost: decoded.cost)
            return decoded.image
        }
    }

    static func fullImage(raw: String) -> NSImage? {
        guard !raw.isEmpty else { return nil }
        return autoreleasepool {
            guard let data = decodeBase64ImageData(raw),
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            return decodeFullImage(from: src)
        }
    }

    static func fullImage(fileURL: URL) -> NSImage? {
        autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return nil }
            return decodeFullImage(from: src)
        }
    }

    static func clear() {
        cache.removeAllObjects()
    }
}

// MARK: - 小工具
private let shortDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f
}()

func fmtDate(_ ts: Double) -> String {
    shortDateFormatter.string(from: Date(timeIntervalSince1970: ts / 1000))
}

func trimHead(_ t: String) -> String {
    let bounded = String(t.prefix(1024))
    let s = bounded.trimmingCharacters(in: .whitespacesAndNewlines)
    let line = s.split(separator: "\n").first.map(String.init) ?? s
    return line.isEmpty ? "(空)" : String(line.prefix(300))
}

func historyPreviewText(_ t: String, limit: Int = 400) -> String {
    guard t.count > limit else { return t }
    return String(t.prefix(limit))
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
    UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_F): "F",
    UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_Z): "Z", UInt32(kVK_ANSI_X): "X",
    UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_Q): "Q",
    UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_Y): "Y",
    UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_O): "O",
    UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_L): "L", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K",
    UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_M): "M",
    UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4",
    UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
    UInt32(kVK_ANSI_9): "9", UInt32(kVK_ANSI_0): "0",
    UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[",
    UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
    UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
    UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
    UInt32(kVK_Return): "⏎", UInt32(kVK_Tab): "⇥", UInt32(kVK_Space): "Space",
    UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "Esc",
    UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_DownArrow): "↓", UInt32(kVK_UpArrow): "↑",
    UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
    UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
    UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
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
