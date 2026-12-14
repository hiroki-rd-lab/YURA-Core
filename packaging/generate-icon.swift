import AppKit

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: alpha
    )
}

private func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!
}

private func renderIcon(size: Int) -> Data {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let plate = CGPath(
        roundedRect: CGRect(x: 92, y: 102, width: 840, height: 840),
        cornerWidth: 202, cornerHeight: 202, transform: nil
    )

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18), blur: 29 * scale, color: color(0x000000, alpha: 0.45))
    context.addPath(plate)
    context.setFillColor(color(0x171519))
    context.fillPath()
    context.restoreGState()

    context.addPath(plate)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0x33262A), color(0x141317)]),
        start: CGPoint(x: 250, y: 942), end: CGPoint(x: 760, y: 102),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    context.drawRadialGradient(
        gradient([color(0xDF6D31, alpha: 0.53), color(0xB14B2D, alpha: 0.19), color(0x9B321E, alpha: 0)]),
        startCenter: CGPoint(x: 512, y: 535), startRadius: 36,
        endCenter: CGPoint(x: 512, y: 509), endRadius: 367,
        options: [.drawsBeforeStartLocation]
    )
    context.addPath(plate)
    context.setStrokeColor(color(0xFFE6D0, alpha: 0.19))
    context.setLineWidth(6)
    context.strokePath()

    let tendrils: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (377, 344, 403, 310, 297, 303, 23),
        (462, 451, 482, 432, 407, 240, 25),
        (546, 511, 606, 571, 416, 272, 25),
        (630, 656, 681, 718, 374, 328, 23),
    ]
    context.setLineCap(.round)
    for (startX, controlX1, controlX2, endX, controlY2, endY, width) in tendrils {
        let strand = CGMutablePath()
        strand.move(to: CGPoint(x: startX, y: 494))
        strand.addCurve(
            to: CGPoint(x: endX, y: endY),
            control1: CGPoint(x: controlX1, y: 408),
            control2: CGPoint(x: controlX2, y: controlY2)
        )
        context.saveGState()
        context.setShadow(offset: .zero, blur: 22 * scale, color: color(0xF08041, alpha: 0.70))
        context.addPath(strand)
        context.setStrokeColor(color(0xDE7953, alpha: 0.92))
        context.setLineWidth(width)
        context.strokePath()
        context.restoreGState()
        context.addPath(strand)
        context.setStrokeColor(color(0xFFCF9B, alpha: 0.56))
        context.setLineWidth(width * 0.42)
        context.strokePath()
    }

    let bell = CGMutablePath()
    bell.move(to: CGPoint(x: 287, y: 507))
    bell.addCurve(to: CGPoint(x: 502, y: 751), control1: CGPoint(x: 279, y: 624), control2: CGPoint(x: 386, y: 751))
    bell.addCurve(to: CGPoint(x: 735, y: 509), control1: CGPoint(x: 623, y: 751), control2: CGPoint(x: 731, y: 631))
    bell.addCurve(to: CGPoint(x: 287, y: 507), control1: CGPoint(x: 741, y: 404), control2: CGPoint(x: 303, y: 407))
    bell.closeSubpath()

    context.saveGState()
    context.setShadow(offset: .zero, blur: 48 * scale, color: color(0xFF8C45, alpha: 0.83))
    context.addPath(bell)
    context.setFillColor(color(0xA34E3E))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(bell)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xFFF0CE), color(0xFFC28D), color(0xE88355), color(0x8D3F43)]),
        start: CGPoint(x: 460, y: 764), end: CGPoint(x: 554, y: 433),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    context.drawRadialGradient(
        gradient([color(0xFFF7DB, alpha: 0.95), color(0xFFE2A6, alpha: 0.24), color(0xFFD2A1, alpha: 0)]),
        startCenter: CGPoint(x: 451, y: 661), startRadius: 2,
        endCenter: CGPoint(x: 461, y: 643), endRadius: 188,
        options: [.drawsBeforeStartLocation]
    )
    context.restoreGState()

    context.addPath(bell)
    context.setStrokeColor(color(0xFFF0D8, alpha: 0.62))
    context.setLineWidth(8)
    context.strokePath()

    let rib = CGMutablePath()
    rib.move(to: CGPoint(x: 322, y: 501))
    rib.addQuadCurve(to: CGPoint(x: 700, y: 500), control: CGPoint(x: 504, y: 434))
    context.addPath(rib)
    context.setStrokeColor(color(0xFFE2A6, alpha: 0.64))
    context.setLineWidth(10)
    context.strokePath()

    let image = context.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
var rendered: [Int: Data] = [:]
for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = size * density
        let image = rendered[pixels] ?? renderIcon(size: pixels)
        rendered[pixels] = image
        let suffix = density == 2 ? "@2x" : ""
        try image.write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
