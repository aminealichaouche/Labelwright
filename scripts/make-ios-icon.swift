// Draws the 1024×1024 app icon: a white label with text lines and a QR
// mark on a blue gradient. Opaque, no alpha (App Store requirement).
import CoreGraphics
import Foundation
import ImageIO

let n = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let grad = CGGradient(colorsSpace: cs, colors: [
    CGColor(red: 0.25, green: 0.52, blue: 1.0, alpha: 1),
    CGColor(red: 0.11, green: 0.29, blue: 0.82, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(n)), end: CGPoint(x: 0, y: 0), options: [])

// label with soft shadow
let label = CGRect(x: 172, y: 292, width: 680, height: 440)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(CGPath(roundedRect: label, cornerWidth: 56, cornerHeight: 56, transform: nil))
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

let ink = CGColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1)
ctx.setFillColor(ink)
// text lines
for (i, w) in [300.0, 236.0, 270.0].enumerated() {
    let y = 622 - Double(i) * 96
    ctx.addPath(CGPath(roundedRect: CGRect(x: 236, y: y, width: w, height: 46), cornerWidth: 23, cornerHeight: 23, transform: nil))
    ctx.fillPath()
}
// QR-style finder mark: solid square, white ring, solid centre.
let q = CGRect(x: 600, y: 390, width: 190, height: 190)
let cell = q.width / 7
ctx.fill(q)
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
ctx.fill(q.insetBy(dx: cell, dy: cell))
ctx.setFillColor(ink)
ctx.fill(q.insetBy(dx: cell * 2, dy: cell * 2))

let img = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote", url.path)
