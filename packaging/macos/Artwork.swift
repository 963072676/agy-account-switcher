import AppKit

// Render the same two arrows as the Windows icon, with macOS icon margins.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let version = CommandLine.arguments[2]
let iconset = root.appendingPathComponent("Switcher.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func render(_ url: URL, width: Int, height: Int, scale: Int, draw: (CGContext) -> Void) throws {
    let ctx = CGContext(data: nil, width: width * scale, height: height * scale,
                        bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    let image = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    image.size = NSSize(width: width, height: height)
    try image.representation(using: .png, properties: [:])!.write(to: url)
}

for scale in [1, 2] {
    let suffix = scale == 2 ? "@2x.png" : ".png"
    for size in [16, 32, 128, 256, 512] {
        let file = iconset.appendingPathComponent("icon_\(size)x\(size)" + suffix)
        try render(file, width: size, height: size, scale: scale) { ctx in
            ctx.scaleBy(x: CGFloat(size) / 64, y: CGFloat(size) / 64)
            let rect = CGRect(x: 5, y: 5, width: 54, height: 54)
            let tile = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3,
                          color: CGColor(gray: 0.1, alpha: 0.32))
            ctx.addPath(tile)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(tile)
            ctx.clip()
            let colors = [CGColor(red: 0.1, green: 0.48, blue: 0.97, alpha: 1),
                          CGColor(red: 0.07, green: 0.20, blue: 0.67, alpha: 1)]
            let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 14, y: 59), end: CGPoint(x: 48, y: 5),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.setLineWidth(5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for color in [CGColor(gray: 1, alpha: 1), CGColor(red: 0.50, green: 1, blue: 0.90, alpha: 1)] {
                ctx.setStrokeColor(color)
                ctx.move(to: CGPoint(x: 17, y: 39))
                ctx.addLine(to: CGPoint(x: 47, y: 39))
                ctx.strokePath()
                ctx.addLines(between: [CGPoint(x: 39, y: 47), CGPoint(x: 47, y: 39), CGPoint(x: 39, y: 31)])
                ctx.strokePath()
                ctx.translateBy(x: 64, y: 64)
                ctx.rotate(by: .pi)
            }
        }
    }
    try render(root.appendingPathComponent("Install" + suffix), width: 620, height: 350, scale: scale) { ctx in
        let sky = CGGradient(colorsSpace: rgb, colors: [
            CGColor(red: 0.89, green: 0.94, blue: 1, alpha: 1),
            CGColor(red: 0.98, green: 0.99, blue: 1, alpha: 1),
            CGColor(red: 0.88, green: 0.98, blue: 0.96, alpha: 1)
        ] as CFArray, locations: nil)!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 350), end: CGPoint(x: 620, y: 0), options: [])
        func label(_ text: String, y: CGFloat, size: CGFloat, title: Bool = false) {
            let color = NSColor(srgbRed: 0.09, green: 0.19, blue: 0.35, alpha: title ? 1 : 0.78)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: title ? .semibold : .regular),
                .foregroundColor: color
            ]
            let w = (text as NSString).size(withAttributes: attrs).width
            (text as NSString).draw(at: CGPoint(x: (620 - w) / 2, y: y), withAttributes: attrs)
        }
        label("AGY 账号切换", y: 287, size: 25, title: true)
        label("将左侧应用拖到右侧的「应用程序」文件夹", y: 258, size: 14)
        ctx.setStrokeColor(CGColor(red: 0.15, green: 0.41, blue: 0.84, alpha: 1))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(4)
        ctx.addLines(between: [CGPoint(x: 278, y: 176), CGPoint(x: 342, y: 176)])
        ctx.strokePath()
        ctx.addLines(between: [CGPoint(x: 329, y: 189), CGPoint(x: 342, y: 176), CGPoint(x: 329, y: 163)])
        ctx.strokePath()
        label("macOS   ·   \(version)   ·   Apple silicon + Intel", y: 25, size: 12)
    }
}
