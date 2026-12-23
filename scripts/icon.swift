// Draws the app icon: a porcelain bowl, half dipped in celadon glaze. Usage: swift icon.swift out.png
import AppKit

let size = 1024
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
let context = NSGraphicsContext.current!.cgContext
func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func gradient(_ top: Int, _ bottom: Int, from: CGFloat, to: CGFloat) {
    let colors = CGGradient(colorsSpace: nil, colors: [color(top), color(bottom)] as CFArray, locations: nil)!
    context.drawLinearGradient(colors, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
}

context.saveGState()
context.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
context.clip()
gradient(0x3F63BE, 0x213C84, from: 924, to: 100)

let bowl = CGMutablePath()
bowl.move(to: CGPoint(x: 242, y: 640))
bowl.addCurve(to: CGPoint(x: 422, y: 322), control1: CGPoint(x: 246, y: 480), control2: CGPoint(x: 330, y: 366))
bowl.addLine(to: CGPoint(x: 432, y: 274))
bowl.addLine(to: CGPoint(x: 592, y: 274))
bowl.addLine(to: CGPoint(x: 602, y: 322))
bowl.addCurve(to: CGPoint(x: 782, y: 640), control1: CGPoint(x: 694, y: 366), control2: CGPoint(x: 778, y: 480))
bowl.closeSubpath()
context.saveGState()
context.addPath(bowl)
context.clip()
gradient(0xFFFFFF, 0xDCE4E6, from: 640, to: 274)

let glaze = CGMutablePath()
glaze.move(to: CGPoint(x: 200, y: 700))
glaze.addLine(to: CGPoint(x: 200, y: 520))
glaze.addCurve(to: CGPoint(x: 400, y: 500), control1: CGPoint(x: 270, y: 470), control2: CGPoint(x: 330, y: 540))
glaze.addCurve(to: CGPoint(x: 520, y: 476), control1: CGPoint(x: 440, y: 476), control2: CGPoint(x: 446, y: 388))
glaze.addCurve(to: CGPoint(x: 680, y: 510), control1: CGPoint(x: 570, y: 540), control2: CGPoint(x: 616, y: 540))
glaze.addCurve(to: CGPoint(x: 830, y: 540), control1: CGPoint(x: 736, y: 484), control2: CGPoint(x: 770, y: 500))
glaze.addLine(to: CGPoint(x: 830, y: 700))
glaze.closeSubpath()
context.addPath(glaze)
context.clip()
gradient(0x9CCBB6, 0x6FA68F, from: 640, to: 420)
context.restoreGState()

context.addEllipse(in: CGRect(x: 242, y: 580, width: 540, height: 120))
context.setFillColor(color(0xB9DDCD))
context.fillPath()
context.addEllipse(in: CGRect(x: 270, y: 594, width: 484, height: 92))
context.setFillColor(color(0x4F8571))
context.fillPath()
context.restoreGState()

try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
