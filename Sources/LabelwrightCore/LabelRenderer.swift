import CoreGraphics
import CoreImage
import CoreText
import Foundation
import LabelKit

/// Turns a `LabelDesign` into printer dots. Purely local and identical on
/// macOS and iOS: CoreText for text (installed fonts only), CoreImage for QR
/// codes, CoreGraphics for everything else.
public enum LabelRenderer {
    public static let dotsPerMM = 8

    /// The label as the reader sees it (content orientation), 1 bit per dot.
    public static func render(_ d: LabelDesign) -> Bitmap {
        let across = d.size.widthMM * dotsPerMM   // printhead direction
        let along = d.size.heightMM * dotsPerMM   // feed direction
        let (w, h) = d.alongFeed ? (along, across) : (across, along)
        guard w > 0, h > 0 else { return Bitmap(width: max(w, 1), height: max(h, 1)) }
        let margin = CGFloat(d.marginMM) * CGFloat(dotsPerMM)
        let content = CGRect(x: margin, y: margin, width: CGFloat(w) - 2 * margin, height: CGFloat(h) - 2 * margin)

        // Layer 1: image (its own thresholding/dithering).
        var bmp = Bitmap(width: w, height: h)
        if let img = d.image?.cgImage {
            let gray = drawGray(w, h) { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(img, in: aspectFit(CGSize(width: img.width, height: img.height), in: content))
            }
            bmp = d.imageMode == .dither
                ? Bitmap.dither(gray: gray, width: w, height: h)
                : Bitmap.threshold(gray: gray, width: w, height: h,
                                   level: UInt8(max(1, min(254, d.imageThreshold * 255))))
        }

        // Layer 2: text, QR, border — crisp, thresholded at 50%.
        let vector = drawGray(w, h) { ctx in
            var textRect = content
            if d.qrPlacement != .none, !d.qrText.isEmpty, let qr = qrImage(d.qrText) {
                let side = d.qrPlacement == .only ? min(content.width, content.height)
                                                  : min(content.height, content.width * 0.5)
                let modules = CGFloat(qr.width)
                let scale = max(1, floor(side / modules))   // whole dots per module: scannable
                let s = modules * scale
                let x: CGFloat
                switch d.qrPlacement {
                case .right:
                    x = content.maxX - s
                    textRect = CGRect(x: content.minX, y: content.minY, width: content.width - s - margin, height: content.height)
                case .left:
                    x = content.minX
                    textRect = CGRect(x: content.minX + s + margin, y: content.minY, width: content.width - s - margin, height: content.height)
                default:
                    x = content.midX - s / 2
                    textRect = .zero
                }
                ctx.interpolationQuality = .none
                ctx.draw(qr, in: CGRect(x: floor(x), y: floor(content.midY - s / 2), width: s, height: s))
            }
            if textRect.width > 4, textRect.height > 4 {
                var mainRect = textRect
                if d.dateLine {
                    // The date takes a band along the bottom; the main text
                    // fits the space above it (left blank until typed, so
                    // the template reads "text here, date below").
                    var date = d
                    date.text = dateText()
                    date.autoFit = true
                    let h = max(14, floor(textRect.height * 0.26))
                    let gap = max(4, floor(margin / 2))
                    let band = CGRect(x: textRect.minX, y: textRect.minY, width: textRect.width, height: h)
                    mainRect = CGRect(x: textRect.minX, y: textRect.minY + h + gap,
                                      width: textRect.width, height: textRect.height - h - gap)
                    drawText(date, in: band, ctx: ctx)
                }
                if !d.text.isEmpty, mainRect.height > 4 {
                    drawText(d, in: mainRect, ctx: ctx)
                }
            }
            if d.border {
                ctx.setStrokeColor(gray: 0, alpha: 1)
                ctx.setLineWidth(2)
                ctx.stroke(CGRect(x: 1, y: 1, width: CGFloat(w) - 2, height: CGFloat(h) - 2))
            }
        }
        let textLayer = Bitmap.threshold(gray: vector, width: w, height: h)
        for i in bmp.data.indices { bmp.data[i] |= textLayer.data[i] }

        if d.invert {
            for i in bmp.data.indices { bmp.data[i] = ~bmp.data[i] }
            // clear padding bits past the width so they don't print
            let pad = bmp.bytesPerRow * 8 - w
            if pad > 0 {
                let mask = UInt8(truncatingIfNeeded: 0xFF << pad)
                for y in 0..<h { bmp.data[y * bmp.bytesPerRow + bmp.bytesPerRow - 1] &= mask }
            }
        }
        return bmp
    }

    /// Today's date, overridable in tests.
    public static var today: () -> Date = { Date() }

    /// The date line as XX/XX/XXXX, day and month in the order the device's
    /// region uses (24/11/2026 in most of the world, 11/24/2026 in the US).
    public static func dateText(locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("ddMMyyyy")
        return f.string(from: today())
    }

    /// The bitmap in printer orientation: width across the head, row 0 first out.
    ///
    /// Head dot 0 is on the opposite side from image pixel 0, so every line is
    /// mirrored. Upstream supvan-cups does the same in its dither stage
    /// (`dither.rs`, "Output is mirrored horizontally for the printhead");
    /// without it a T50M Pro prints mirror-image text.
    public static func printerBitmap(_ d: LabelDesign) -> Bitmap {
        var b = render(d)
        if d.alongFeed { b = b.rotated(quarterTurns: 1) }
        if d.flip180 { b = b.rotated(quarterTurns: 2) }
        return b.mirrored()
    }

    /// Print buffers for one copy.
    public static func buffers(_ d: LabelDesign, family: PrinterFamily) -> [[UInt8]] {
        let canvas = Raster.canvas(for: printerBitmap(d), headDots: family.headDots)
        return PrintBuffer.split(canvas: canvas, density: .uniform(UInt8(max(0, min(15, d.density)))))
    }

    // MARK: Drawing helpers

    /// Draw into an 8-bit grayscale context (white background) and return
    /// its pixels, row 0 = top.
    static func drawGray(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> [UInt8] {
        var px = [UInt8](repeating: 255, count: w * h)
        px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setShouldSmoothFonts(false)
            ctx.textMatrix = .identity
            body(ctx)
        }
        return px
    }

    /// The family's regular face (or the system default if it isn't
    /// installed), made bold when asked and the family has a bold face.
    static func font(_ d: LabelDesign, size: CGFloat) -> CTFont {
        let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: d.fontFamily] as CFDictionary)
        let base = CTFontCreateWithFontDescriptor(desc, size, nil)
        guard d.bold else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
    }

    static func attributed(_ d: LabelDesign, size: CGFloat) -> NSAttributedString {
        let alignment: CTTextAlignment = d.align == .leading ? .left : d.align == .center ? .center : .right
        let wrap: CTLineBreakMode = .byWordWrapping
        // The setting pointers must stay valid until the style is created.
        let para = withUnsafePointer(to: alignment) { a in
            withUnsafePointer(to: wrap) { w in
                let settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: a),
                    CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: w),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        return NSAttributedString(string: d.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(d, size: size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
        ])
    }

    static func textSize(_ s: NSAttributedString, width: CGFloat) -> CGSize {
        let fs = CTFramesetterCreateWithAttributedString(s)
        return CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil,
                                                            CGSize(width: width, height: .greatestFiniteMagnitude), nil)
    }

    /// Width of the widest single word at `size`. Text may wrap between
    /// words, but a word must never be split across lines.
    static func widestWord(_ d: LabelDesign, size: CGFloat) -> CGFloat {
        // Non-breaking spaces join words (the date line), so they don't split.
        let words = d.text.split(whereSeparator: { $0.isWhitespace && $0 != "\u{00A0}" })
        var widest: CGFloat = 0
        for word in words {
            var one = d
            one.text = String(word)
            let line = CTLineCreateWithAttributedString(attributed(one, size: size))
            widest = max(widest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        return widest
    }

    /// Largest point size whose wrapped text fits `rect`, with every word
    /// kept whole (binary search).
    static func fittingSize(_ d: LabelDesign, in rect: CGRect) -> CGFloat {
        var lo: CGFloat = 4, hi: CGFloat = max(8, rect.height * 1.5)
        for _ in 0..<18 {
            let mid = (lo + hi) / 2
            let sz = textSize(attributed(d, size: mid), width: rect.width)
            let fits = sz.width <= rect.width + 0.5 && sz.height <= rect.height + 0.5
                && widestWord(d, size: mid) <= rect.width
            if fits { lo = mid } else { hi = mid }
        }
        return lo
    }

    static func drawText(_ d: LabelDesign, in rect: CGRect, ctx: CGContext) {
        let pt = d.autoFit ? fittingSize(d, in: rect) : CGFloat(d.fontSize)
        let s = attributed(d, size: pt)
        let measured = textSize(s, width: rect.width)
        // vertically centre the text block
        let h = min(measured.height, rect.height)
        let frameRect = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: ceil(h) + 1)
        let fs = CTFramesetterCreateWithAttributedString(s)
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: frameRect, transform: nil), nil)
        ctx.saveGState()
        ctx.clip(to: rect)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let s = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    /// QR code with one pixel per module (scaled by whole dots when drawn).
    static func qrImage(_ text: String) -> CGImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return nil }
        return ciContext.createCGImage(out, from: out.extent)
    }

    /// Preview image: black dots on white, one pixel per dot (scale it up
    /// without smoothing).
    public static func previewImage(_ b: Bitmap) -> CGImage {
        var px = [UInt8](repeating: 255, count: b.width * b.height)
        for y in 0..<b.height { for x in 0..<b.width where b.pixel(x, y) { px[y * b.width + x] = 0 } }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        return CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: b.width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}
