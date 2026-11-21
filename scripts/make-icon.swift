// 图标生成脚本：swift scripts/make-icon.swift <输出目录>
// 设计（参考 ShellPad 风格）：深色 squircle 底板 + 绿色描边剪贴板 + 白/灰内容条
// —— 绿色 = 主视觉（顶部夹子），白条 = 最新一条剪贴内容，灰条 = 历史，扁平高对比
// 实现走 Core Graphics（AppKit 的 NSGradient.draw(in: path) 在部分系统上静默失效）
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let size = 1024

// ---- 配色（RGB 0-1）----
let bgTop: [CGFloat] = [0.18, 0.18, 0.20]      // 底板上部
let bgBottom: [CGFloat] = [0.09, 0.09, 0.11]   // 底板下部
let greenBright: [CGFloat] = [0.30, 0.92, 0.50]
let greenDeep: [CGFloat] = [0.13, 0.75, 0.33]
let barWhite: [CGFloat] = [0.96, 0.96, 0.97]
let barGray: [CGFloat] = [0.34, 0.34, 0.37]

func cgColor(_ rgb: [CGFloat], alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: rgb + [alpha])!
}

func vGradient(_ top: [CGFloat], _ bottom: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
               colors: [cgColor(bottom), cgColor(top)] as CFArray,
               locations: [0, 1])!
}

// 竖向渐变只依赖 y：在任意裁剪区域内按其 bounds 重绘即可与底板无缝拼接
func fillVGradient(_ cg: CGContext, top: [CGFloat], bottom: [CGFloat], over rect: CGRect) {
    cg.drawLinearGradient(vGradient(top, bottom),
                          start: CGPoint(x: rect.midX, y: rect.minY),
                          end: CGPoint(x: rect.midX, y: rect.maxY),
                          options: [])
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func clip(_ cg: CGContext, _ path: CGPath) {
    cg.addPath(path)
    cg.clip()
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                           isPlanar: false, colorSpaceName: NSColorSpaceName.calibratedRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
// 坐标系：左下角原点，y 向上；画布即 1024pt，设计坐标直接使用，勿再乘倍率

// ---- 底板：macOS 标准网格 824×824 / 圆角 185 ----
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = rounded(tileRect, 185)
cg.saveGState()
clip(cg, tilePath)
fillVGradient(cg, top: bgTop, bottom: bgBottom, over: tileRect)
// 极淡的边缘描线，深色桌面上保持轮廓
cg.setStrokeColor(cgColor([1, 1, 1], alpha: 0.06))
cg.setLineWidth(3)
cg.addPath(tilePath)
cg.strokePath()
cg.restoreGState()

// ---- 剪贴板外框：绿色渐变填充，再镂空内部形成描边 ----
let boardRect = CGRect(x: 320, y: 268, width: 384, height: 488)
cg.saveGState()
clip(cg, rounded(boardRect, 60))
fillVGradient(cg, top: greenBright, bottom: greenDeep, over: boardRect)
cg.restoreGState()
let innerRect = boardRect.insetBy(dx: 48, dy: 48)
cg.saveGState()
clip(cg, rounded(innerRect, 34))
fillVGradient(cg, top: bgTop, bottom: bgBottom, over: innerRect)
cg.restoreGState()

// ---- 顶部夹子：先铺一圈底板色形成分离间隙，再填绿色 ----
let tabRect = CGRect(x: 432, y: 696, width: 160, height: 72)
cg.saveGState()
clip(cg, rounded(tabRect.insetBy(dx: -11, dy: -11), 32))
fillVGradient(cg, top: bgTop, bottom: bgBottom, over: tabRect.insetBy(dx: -11, dy: -11))
cg.restoreGState()
cg.saveGState()
clip(cg, rounded(tabRect, 24))
fillVGradient(cg, top: greenBright, bottom: greenDeep, over: tabRect)
cg.restoreGState()

// ---- 内容条：白 = 最新一条，灰 = 历史 ----
let bars: [(CGRect, [CGFloat])] = [
    (CGRect(x: 396, y: 592, width: 232, height: 56), barWhite),
    (CGRect(x: 396, y: 480, width: 160, height: 56), barGray),
    (CGRect(x: 396, y: 368, width: 104, height: 56), barGray),
]
for (rect, color) in bars {
    cg.saveGState()
    clip(cg, rounded(rect, 28))
    cg.setFillColor(cgColor(color))
    cg.fill(rect)
    cg.restoreGState()
}

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("encode failed")
}
let out = URL(fileURLWithPath: outDir).appendingPathComponent("icon_1024.png")
try! png.write(to: out)
print("written: \(out.path)")
