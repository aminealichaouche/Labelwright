import CoreGraphics
import Foundation
import ImageIO
import LabelKit

/// Everything that describes one label. Shared by the Mac and iPhone apps,
/// and saved locally (never anywhere else) as JSON for recents.
public struct LabelDesign: Equatable, Codable {
    public enum Align: String, CaseIterable, Identifiable, Codable {
        case leading = "Left", center = "Center", trailing = "Right"
        public var id: String { rawValue }
    }
    public enum QRPlacement: String, CaseIterable, Identifiable, Codable {
        case none = "None", left = "Left of text", right = "Right of text", only = "QR only"
        public var id: String { rawValue }
    }
    public enum ImageMode: String, CaseIterable, Identifiable, Codable {
        case threshold = "Sharp (logos)", dither = "Dithered (photos)"
        public var id: String { rawValue }
    }

    public var size = LabelSize(40, 30)
    public var text = "Labelwright"
    public var fontFamily = "Helvetica Neue"
    public var bold = true
    public var autoFit = true
    public var fontSize: Double = 24
    public var align: Align = .center
    /// Print today's date (the day of printing) on a line at the bottom.
    public var dateLine = false
    /// Run the content along the label's length (feed direction) instead of across it.
    public var alongFeed = false
    public var marginMM: Double = 1.5
    public var border = false
    public var invert = false
    public var qrText = ""
    public var qrPlacement: QRPlacement = .none
    public var image: LabelImage?
    public var imageMode: ImageMode = .threshold
    public var imageThreshold: Double = 0.5
    /// Flip 180° if labels come out upside down on your unit.
    public var flip180 = false
    public var density = 4
    public var copies = 1

    public init() {}

    enum CodingKeys: String, CodingKey {
        case size, text, fontFamily, bold, autoFit, fontSize, align, dateLine, alongFeed, marginMM, border, invert
        case qrText, qrPlacement, image, imageMode, imageThreshold, flip180, density, copies
    }

    /// Missing or unreadable fields fall back to defaults, so designs saved
    /// by an older version still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LabelDesign()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        size = v(.size, d.size)
        text = v(.text, d.text)
        fontFamily = v(.fontFamily, d.fontFamily)
        bold = v(.bold, d.bold)
        autoFit = v(.autoFit, d.autoFit)
        fontSize = v(.fontSize, d.fontSize)
        align = v(.align, d.align)
        dateLine = v(.dateLine, d.dateLine)
        alongFeed = v(.alongFeed, d.alongFeed)
        marginMM = v(.marginMM, d.marginMM)
        border = v(.border, d.border)
        invert = v(.invert, d.invert)
        qrText = v(.qrText, d.qrText)
        qrPlacement = v(.qrPlacement, d.qrPlacement)
        image = (try? c.decodeIfPresent(LabelImage.self, forKey: .image)) ?? nil
        imageMode = v(.imageMode, d.imageMode)
        imageThreshold = v(.imageThreshold, d.imageThreshold)
        flip180 = v(.flip180, d.flip180)
        density = v(.density, d.density)
        copies = v(.copies, d.copies)
    }

    /// The same label ignoring copies, for de-duplicating recents.
    public func sameLabel(as other: LabelDesign) -> Bool {
        var a = self, b = other
        a.copies = 1; b.copies = 1
        return a == b
    }
}

/// A picture placed on a label: decoded once, downscaled, kept as grayscale
/// PNG bytes so designs stay small and fast to render.
public final class LabelImage: Codable, Equatable, @unchecked Sendable {
    public let pngData: Data
    public let cgImage: CGImage

    /// Decode any image file's bytes (respecting photo orientation) and
    /// shrink it so its longest side is at most `maxPixels`.
    public init?(data: Data, maxPixels: Int = 1200) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary),
              let gray = Self.grayscale(thumb),
              let png = Self.png(gray) else { return nil }
        pngData = png
        cgImage = gray
    }

    private init(png: Data, image: CGImage) {
        pngData = png
        cgImage = image
    }

    public convenience init(from decoder: Decoder) throws {
        let png = try decoder.singleValueContainer().decode(Data.self)
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unreadable image"))
        }
        self.init(png: png, image: img)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(pngData)
    }

    public static func == (a: LabelImage, b: LabelImage) -> Bool { a === b || a.pngData == b.pngData }

    /// Flatten onto white (transparent logos would otherwise print black).
    static func grayscale(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func png(_ img: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
