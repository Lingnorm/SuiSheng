import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Generate the complete macOS icon family from one resolution-independent drawing.
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: nil)!
}

func icon(side: Int) -> CGImage {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(side) / 1024
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: scale, y: -scale)
    let base = CGMutablePath()
    base.move(to: .init(x: 512, y: 100))
    for index in 0..<4 {
        let rotation = CGAffineTransform(translationX: 512, y: 512).rotated(by: CGFloat(index) * .pi / 2)
        base.addLine(to: .init(x: 95, y: -412), transform: rotation)
        base.addCurve(to: .init(x: 365, y: -336), control1: .init(x: 242, y: -412),
                      control2: .init(x: 320, y: -412), transform: rotation)
        base.addCurve(to: .init(x: 412, y: -95), control1: .init(x: 412, y: -279),
                      control2: .init(x: 412, y: -225), transform: rotation)
    }
    base.closeSubpath()
    context.saveGState()
    context.setShadow(offset: .init(width: 0, height: -10 * scale), blur: 20 * scale, color: color(0x071515, 0.27))
    context.addPath(base)
    context.setFillColor(color(0x142732))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(base)
    context.clip()
    context.drawLinearGradient(gradient([color(0x215551), color(0x112F32), color(0x0C161F)]),
                               start: .init(x: 258, y: 100), end: .init(x: 734, y: 924),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.drawRadialGradient(gradient([color(0x7DE7BC, 0.21), color(0x3C8F79, 0)]),
                               startCenter: .init(x: 212, y: 16), startRadius: 0,
                               endCenter: .init(x: 212, y: 16), endRadius: 620, options: [])
    context.addPath(base)
    context.setStrokeColor(color(0xD3FFF5, 0.24))
    context.setLineWidth(9)
    context.strokePath()
    context.restoreGState()
    let bubble = CGMutablePath()
    bubble.move(to: .init(x: 472, y: 270))
    bubble.addLine(to: .init(x: 552, y: 270))
    bubble.addCurve(to: .init(x: 787, y: 487), control1: .init(x: 710, y: 270), control2: .init(x: 787, y: 353))
    bubble.addCurve(to: .init(x: 552, y: 704), control1: .init(x: 787, y: 621), control2: .init(x: 710, y: 704))
    bubble.addLine(to: .init(x: 504, y: 704))
    bubble.addCurve(to: .init(x: 363, y: 778), control1: .init(x: 463, y: 743), control2: .init(x: 414, y: 769))
    bubble.addCurve(to: .init(x: 345, y: 751), control1: .init(x: 344, y: 782), control2: .init(x: 333, y: 768))
    bubble.addCurve(to: .init(x: 373, y: 691), control1: .init(x: 363, y: 723), control2: .init(x: 367, y: 710))
    bubble.addCurve(to: .init(x: 237, y: 487), control1: .init(x: 289, y: 665), control2: .init(x: 237, y: 602))
    bubble.addCurve(to: .init(x: 472, y: 270), control1: .init(x: 237, y: 353), control2: .init(x: 314, y: 270))
    bubble.closeSubpath()
    context.saveGState()
    context.setShadow(offset: .init(width: 0, height: -14 * scale), blur: 30 * scale, color: color(0x031D20, 0.55))
    context.addPath(bubble)
    context.setFillColor(color(0x7CF8C4))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(bubble)
    context.clip()
    context.drawLinearGradient(gradient([color(0xD4FFE9), color(0x80F5CB), color(0x37D8AE)]),
                               start: .init(x: 345, y: 251), end: .init(x: 617, y: 737),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.addPath(bubble)
    context.setLineWidth(8)
    context.setStrokeColor(color(0xFFFFFF, 0.5))
    context.strokePath()
    context.restoreGState()
    let bars: [CGFloat] = [78, 160, 260, 124, 84]
    for (i, height) in bars.enumerated() {
        let width: CGFloat = side <= 32 ? 56 : 49
        let rect = CGRect(x: 512 + CGFloat(i - 2) * 81 - width/2,
                          y: 487 - height/2, width: width, height: height)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
        context.setFillColor(color(0x103237))
        context.fillPath()
    }
    return context.makeImage()!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(file) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, icon(side: points * scale), nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}
