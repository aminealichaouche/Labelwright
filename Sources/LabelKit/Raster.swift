import Foundation

/// A 1-bit image in the usual row-major, MSB-first layout
/// (bit 7 of byte 0 is the top-left pixel; 1 = black).
public struct Bitmap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var data: [UInt8]
    public var bytesPerRow: Int { (width + 7) / 8 }

    public init(width: Int, height: Int, data: [UInt8]? = nil) {
        self.width = width
        self.height = height
        self.data = data ?? [UInt8](repeating: 0, count: ((width + 7) / 8) * height)
    }

    public func pixel(_ x: Int, _ y: Int) -> Bool {
        data[y * bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) != 0
    }

    public mutating func set(_ x: Int, _ y: Int, _ on: Bool = true) {
        let i = y * bytesPerRow + x / 8
        let m: UInt8 = 0x80 >> UInt8(x % 8)
        if on { data[i] |= m } else { data[i] &= ~m }
    }

    /// Threshold an 8-bit grayscale image (0 = black, 255 = white).
    public static func threshold(gray: [UInt8], width: Int, height: Int, level: UInt8 = 128) -> Bitmap {
        var b = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width where gray[y * width + x] < level {
                b.set(x, y)
            }
        }
        return b
    }

    /// Floyd–Steinberg halftone of an 8-bit grayscale image, for photos.
    /// The printer is strictly 1 bpp; all tone is host-side dithering.
    public static func dither(gray: [UInt8], width: Int, height: Int) -> Bitmap {
        var b = Bitmap(width: width, height: height)
        var err = gray.map { Float($0) }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let old = err[i]
                let new: Float = old < 128 ? 0 : 255
                if new == 0 { b.set(x, y) }
                let e = old - new
                if x + 1 < width { err[i + 1] += e * 7 / 16 }
                if y + 1 < height {
                    if x > 0 { err[i + width - 1] += e * 3 / 16 }
                    err[i + width] += e * 5 / 16
                    if x + 1 < width { err[i + width + 1] += e * 1 / 16 }
                }
            }
        }
        return b
    }

    /// Rotate by a multiple of 90° clockwise.
    public func rotated(quarterTurns q: Int) -> Bitmap {
        let turns = ((q % 4) + 4) % 4
        if turns == 0 { return self }
        let (w, h) = turns % 2 == 0 ? (width, height) : (height, width)
        var out = Bitmap(width: w, height: h)
        for y in 0..<height {
            for x in 0..<width where pixel(x, y) {
                switch turns {
                case 1: out.set(height - 1 - y, x)
                case 2: out.set(width - 1 - x, height - 1 - y)
                default: out.set(y, width - 1 - x)
                }
            }
        }
        return out
    }

    public func mirrored() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width where pixel(x, y) { out.set(width - 1 - x, y) }
        }
        return out
    }
}

/// The printer's own layout: `columns` feed columns of `bytesPerLine` bytes,
/// column-major, LSB-first (bit d of a column = printhead dot d).
public struct Canvas: Equatable, Sendable {
    public var data: [UInt8]
    public var columns: UInt16
    public var bytesPerLine: UInt8
}

public enum Raster {
    /// Repack a row-major MSB-first bitmap into the printer's column-major
    /// LSB-first layout. Row y becomes feed column y and pixel x becomes
    /// printhead dot x; only the bit order within each byte flips, and the
    /// padding bits past `width` are cleared (they'd land on real dots).
    public static func columnMajor(_ bmp: Bitmap) -> Canvas {
        let bpl = bmp.bytesPerRow
        var out = [UInt8](repeating: 0, count: bpl * bmp.height)
        let tailMask: UInt8 = bmp.width % 8 == 0 ? 0xFF : UInt8((1 << (bmp.width % 8)) - 1)
        for y in 0..<bmp.height {
            for b in 0..<bpl {
                out[y * bpl + b] = reverseBits(bmp.data[y * bpl + b])
            }
            if bpl > 0 { out[y * bpl + bpl - 1] &= tailMask }
        }
        return Canvas(data: out, columns: UInt16(bmp.height), bytesPerLine: UInt8(bpl))
    }

    /// Centre an image `widthDots` wide on a `headDots`-wide printhead.
    /// Media runs centred under the head, so a narrower label goes in the
    /// middle; a wider image is cropped symmetrically.
    public static func centered(_ input: Canvas, widthDots: Int, headDots: Int) -> Canvas {
        let bpl = headDots / 8
        let usable = bpl * 8
        let offset = (usable - widthDots) / 2  // negative = crop
        let inBpl = Int(input.bytesPerLine)
        var out = [UInt8](repeating: 0, count: Int(input.columns) * bpl)
        for col in 0..<Int(input.columns) {
            for dot in 0..<usable {
                let src = dot - offset
                guard src >= 0, src < widthDots else { continue }
                let idx = col * inBpl + src / 8
                guard idx < input.data.count else { continue }
                if (input.data[idx] >> UInt8(src % 8)) & 1 != 0 {
                    out[col * bpl + dot / 8] |= 1 << UInt8(dot % 8)
                }
            }
        }
        return Canvas(data: out, columns: input.columns, bytesPerLine: UInt8(bpl))
    }

    /// Bitmap (label-sized, row 0 = leading edge) → head-wide printer canvas.
    public static func canvas(for bmp: Bitmap, headDots: Int) -> Canvas {
        centered(columnMajor(bmp), widthDots: bmp.width, headDots: headDots)
    }

    static func reverseBits(_ b: UInt8) -> UInt8 {
        var v = b, r: UInt8 = 0
        for _ in 0..<8 { r = (r << 1) | (v & 1); v >>= 1 }
        return r
    }
}
