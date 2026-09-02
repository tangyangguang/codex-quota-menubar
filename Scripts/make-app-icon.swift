import AppKit

// 生成简约的终端风格 Dock 图标：深色渐变圆角方块 + 白色 “>” 与绿色 “_”。
// 输出 1024x1024 主图，再由 sips/iconutil 制作 .icns。

let size = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "app-icon-master.png"

let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

let canvas = NSRect(x: 0, y: 0, width: size, height: size)
let squircle = NSBezierPath(roundedRect: canvas, xRadius: 230, yRadius: 230)
squircle.addClip()

let gradient = NSGradient(colors: [
    NSColor(srgbRed: 0.20, green: 0.23, blue: 0.39, alpha: 1.0),
    NSColor(srgbRed: 0.075, green: 0.085, blue: 0.155, alpha: 1.0)
])!
gradient.draw(in: canvas, angle: 90)

// 顶部轻微高光
let highlight = NSColor.white.withAlphaComponent(0.06)
highlight.setFill()
NSBezierPath(roundedRect: NSRect(x: 0, y: 700, width: size, height: 324), xRadius: 230, yRadius: 230).fill()

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center
let font = NSFont(name: "Menlo-Bold", size: 430) ?? NSFont.systemFont(ofSize: 430, weight: .bold)
let textRect = NSRect(x: 0, y: 236, width: size, height: 560)

let white: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor.white,
    .paragraphStyle: paragraph
]
NSString(string: ">_").draw(in: textRect, withAttributes: white)

let green: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor(srgbRed: 0.22, green: 0.86, blue: 0.55, alpha: 1.0),
    .paragraphStyle: paragraph
]
// 用绿色下划线覆盖白色下划线，形成 “>” 白、“_” 绿的终端提示符效果。
// Menlo 等宽：字宽 0.6em = 258pt；">_" 居中后“_”起点在 512，独立“_”居中起点在 383，偏移 129。
NSString(string: "_").draw(in: textRect.offsetBy(dx: 129, dy: 0), withAttributes: green)

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fputs("编码 PNG 失败\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
