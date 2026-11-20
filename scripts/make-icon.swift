// 图标生成脚本：swift scripts/make-icon.swift <输出目录>
// 设计：蓝色渐变圆角底 + 白色剪贴板 + 板夹 + 三根柱状图（Clip"Bar"）
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let size: CGFloat = 1024

func draw(_ s: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()

    // 背景圆角矩形 + 对角渐变
    let bg = NSBezierPath(roundedRect: NSRect(x: 64*s, y: 64*s, width: 896*s, height: 896*s), xRadius: 208*s, yRadius: 208*s)
    let grad = NSGradient(starting: NSColor(red: 0.27, green: 0.55, blue: 1.0, alpha: 1),
                          ending: NSColor(red: 0.12, green: 0.27, blue: 0.85, alpha: 1))!
    grad.draw(in: bg, angle: -70)
    NSColor(white: 1, alpha: 0.14).setFill()
    bg.fill()

    // 剪贴板板身（白，微投影）
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
    shadow.shadowBlurRadius = 24 * s / 1024
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s / 1024)
    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()
    let board = NSBezierPath(roundedRect: NSRect(x: 300*s, y: 190*s, width: 424*s, height: 640*s), xRadius: 44*s, yRadius: 44*s)
    NSColor.white.setFill()
    board.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    // 板夹
    let clip = NSBezierPath(roundedRect: NSRect(x: 424*s, y: 768*s, width: 176*s, height: 116*s), xRadius: 30*s, yRadius: 30*s)
    NSColor(red: 0.12, green: 0.27, blue: 0.85, alpha: 1).setFill()
    clip.fill()

    // 柱状图三根（对应收藏/历史/搜索三块功能），顶部圆角
    let bars: [(x: CGFloat, h: CGFloat, c: NSColor)] = [
        (356*s, 150*s, NSColor(red: 1.0, green: 0.62, blue: 0.10, alpha: 1)),
        (462*s, 250*s, NSColor(red: 0.10, green: 0.72, blue: 0.55, alpha: 1)),
        (568*s, 350*s, NSColor(red: 0.24, green: 0.50, blue: 1.0, alpha: 1)),
    ]
    for b in bars {
        let rect = NSRect(x: b.x, y: 262*s, width: 100*s, height: b.h)
        let bar = NSBezierPath(roundedRect: rect, xRadius: 22*s, yRadius: 22*s)
        b.c.setFill()
        bar.fill()
    }

    img.unlockFocus()
    return img
}

let img = draw(size)
guard let tiff = img.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("render failed")
}
let out = URL(fileURLWithPath: outDir).appendingPathComponent("icon_1024.png")
try! png.write(to: out)
print("written: \(out.path)")
