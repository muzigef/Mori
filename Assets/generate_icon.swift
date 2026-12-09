import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = CommandLine.arguments[1]
let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(data: nil, width: size, height: size,
                              bitsPerComponent: 8, bytesPerRow: 0,
                              space: colorSpace, bitmapInfo: bitmapInfo) else {
    fatalError("Cannot create icon context")
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [red, green, blue, alpha])!
}

let tile = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896),
                  cornerWidth: 206, cornerHeight: 206, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -16), blur: 28,
                  color: color(0.02, 0.10, 0.13, 0.26))
context.addPath(tile)
context.setFillColor(color(0.06, 0.19, 0.24))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tile)
context.clip()
let gradient = CGGradient(colorsSpace: colorSpace,
                          colors: [color(0.10, 0.37, 0.43), color(0.04, 0.15, 0.22)] as CFArray,
                          locations: [0, 1])!
context.drawLinearGradient(gradient,
                           start: CGPoint(x: 160, y: 900), end: CGPoint(x: 840, y: 80),
                           options: [])
context.restoreGState()

context.addPath(tile)
context.setStrokeColor(color(0.74, 0.96, 0.95, 0.22))
context.setLineWidth(7)
context.strokePath()

let dots: [(CGFloat, CGFloat, CGColor)] = [
    (374, 638, color(0.66, 0.98, 0.87)),
    (650, 638, color(0.96, 1.00, 0.99)),
    (374, 362, color(0.96, 1.00, 0.99)),
    (650, 362, color(0.96, 1.00, 0.99)),
]
for (x, y, fill) in dots {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -11), blur: 15,
                      color: color(0.00, 0.07, 0.09, 0.25))
    context.setFillColor(fill)
    context.fillEllipse(in: CGRect(x: x - 91, y: y - 91, width: 182, height: 182))
    context.restoreGState()
}

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Cannot write icon")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Cannot save icon") }
