// アプリアイコン（1024px の PNG）を描く。
//   swift scripts/make-icon.swift <出力先.png>
// キーキャップの上にマウス、右上に「信号が通った」ことを表す緑のランプ。

import AppKit

let outputPath = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
let size = 1024

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fatalError("ビットマップを作成できません")
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
let cg = context.cgContext

// 土台（macOS のアイコン用グリッド: 824px の角丸四角）
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.32).cgColor)
color(0x1B1F29).setFill()
bodyPath.fill()
cg.restoreGState()
NSGradient(starting: color(0x3D4658), ending: color(0x171A22))?.draw(in: bodyPath, angle: -90)

// キーキャップ（下端に厚み）
let key = NSRect(x: 262, y: 292, width: 500, height: 500)
let edge = NSBezierPath(roundedRect: key.offsetBy(dx: 0, dy: -30), xRadius: 104, yRadius: 104)
color(0x0A0C11, 0.75).setFill()
edge.fill()
let face = NSBezierPath(roundedRect: key, xRadius: 104, yRadius: 104)
NSGradient(starting: color(0xFFFFFF), ending: color(0xDDE2EB))?.draw(in: face, angle: -90)

// マウス
if let symbol = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: nil) {
    let configuration = NSImage.SymbolConfiguration(pointSize: 300, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color(0x262C3A)]))
    if let glyph = symbol.withSymbolConfiguration(configuration) {
        let glyphSize = glyph.size
        let scale = min(300 / glyphSize.height, 300 / glyphSize.width)
        let drawSize = NSSize(width: glyphSize.width * scale, height: glyphSize.height * scale)
        let origin = NSPoint(x: key.midX - drawSize.width / 2, y: key.midY - drawSize.height / 2)
        glyph.draw(in: NSRect(origin: origin, size: drawSize))
    }
}

// ランプ
let lamp = NSRect(x: key.maxX - 78, y: key.maxY - 78, width: 132, height: 132)
color(0x171A22).setFill()
NSBezierPath(ovalIn: lamp.insetBy(dx: -18, dy: -18)).fill()
NSGradient(starting: color(0x5FE584), ending: color(0x28B452))?.draw(in: NSBezierPath(ovalIn: lamp), angle: -90)

NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("PNG に変換できません")
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("wrote \(outputPath)")
