// 图标生成脚本：swift scripts/make-icon.swift <输出目录>
// 设计：蓝色渐变圆角底 + 白色 doc.on.clipboard 符号（与状态栏小图标同款）
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let size: CGFloat = 1024

let canvas = NSImage(size: NSSize(width: size, height: size))
canvas.lockFocus()

// 背景圆角矩形 + 对角渐变
let bg = NSBezierPath(roundedRect: NSRect(x: 64*size, y: 64*size, width: 896*size, height: 896*size), xRadius: 208*size, yRadius: 208*size)
let grad = NSGradient(starting: NSColor(red: 0.27, green: 0.55, blue: 1.0, alpha: 1),
                      ending: NSColor(red: 0.12, green: 0.27, blue: 0.85, alpha: 1))!
grad.draw(in: bg, angle: -70)
NSColor(white: 1, alpha: 0.14).setFill()
bg.fill()

// doc.on.clipboard 模板符号：先渲染成位图再整体染白（sourceAtop 只作用于符号自身）
let base = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipBar")!
let sym = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 560, weight: .medium))!
let tinted = NSImage(size: sym.size, flipped: false) { _ in
    sym.draw(in: NSRect(origin: .zero, size: sym.size))
    NSColor.white.set()
    NSRect(origin: .zero, size: sym.size).fill(using: .sourceAtop)
    return true
}
let target: CGFloat = 620 * size / 1024
let scale = target / max(sym.size.width, sym.size.height)
let w = sym.size.width * scale
let h = sym.size.height * scale
tinted.draw(in: NSRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h))

canvas.unlockFocus()

guard let tiff = canvas.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("render failed")
}
let out = URL(fileURLWithPath: outDir).appendingPathComponent("icon_1024.png")
try! png.write(to: out)
print("written: \(out.path)")
