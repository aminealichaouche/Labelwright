import Foundation

/// The two independent burn-energy trims (0–15) a print buffer carries.
/// Black rides in PAGE_REG_BITS, red in header byte 12. Vendor default 4/4.
public struct Density: Equatable, Sendable {
    public var black: UInt8
    public var red: UInt8
    public init(black: UInt8, red: UInt8) { self.black = black; self.red = red }
    public static func uniform(_ v: UInt8) -> Density { Density(black: v, red: v) }
    public static let `default` = Density.uniform(4)
    public static let max: UInt8 = 15
}

public enum PrintBuffer {
    /// Each buffer is exactly this many bytes before compression.
    public static let size = 4096
    public static let headerSize = 14
    /// Max image bytes per buffer (vendor constant).
    public static let maxData = 4074
    static let marginMaxDots: UInt16 = 900
    static let checksumStride = 256

    /// Build one 4096-byte print buffer.
    ///
    ///     [0..1]   checksum LE
    ///     [2..3]   PAGE_REG_BITS: b0 = PageSt 0x02 | PageEnd 0x04 | PrtEnd 0x08
    ///              b1 = FirstCut(0-1) | black density << 2 | Mat(=1) << 6
    ///     [4..5]   column count LE
    ///     [6]      bytes per line
    ///     [8..9]   margin top LE (clamped 1…900)
    ///     [10..11] margin bottom LE (clamped 1…900)
    ///     [12]     red density
    ///     [14..]   column-major image data
    ///
    /// Checksum: sum of header bytes 2..13 plus the byte at every
    /// 256-byte stride boundary (255, 511, …) below the end of image data.
    static func build(image: ArraySlice<UInt8>, bytesPerLine: UInt8, columns: UInt16,
                      pageStart: Bool, pageEnd: Bool,
                      marginTop: UInt16, marginBottom: UInt16,
                      density: Density) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: size)
        var b0: UInt8 = 0
        if pageStart { b0 |= 0x02 }
        if pageEnd { b0 |= 0x04 | 0x08 }  // PageEnd + PrtEnd: one page per job
        let b1: UInt8 = ((Swift.min(density.black, Density.max) & 0x0F) << 2) | (1 << 6)
        buf[2] = b0
        buf[3] = b1
        buf.putLE16(columns, at: 4)
        buf[6] = bytesPerLine
        buf.putLE16(Swift.min(Swift.max(marginTop, 1), marginMaxDots), at: 8)
        buf.putLE16(Swift.min(Swift.max(marginBottom, 1), marginMaxDots), at: 10)
        buf[12] = Swift.min(density.red, Density.max)

        let n = Swift.min(image.count, size - headerSize)
        if n > 0 {
            buf.replaceSubrange(headerSize..<(headerSize + n), with: image.prefix(n))
        }

        let dataEnd = Swift.min(Int(columns) * Int(bytesPerLine) + headerSize, size)
        var sum: UInt32 = 0
        for i in 2..<headerSize { sum += UInt32(buf[i]) }
        var i = checksumStride - 1
        while i < dataEnd {
            sum += UInt32(buf[i])
            i += checksumStride
        }
        buf.putLE16(UInt16(truncatingIfNeeded: sum), at: 0)
        return buf
    }

    /// Feed columns a built buffer prints.
    static func printedColumns(_ buf: [UInt8]) -> Int { Int(buf.le16(at: 4)) }

    /// Tile a column-major canvas into print buffers along the feed axis.
    /// `marginTop` / `marginBottom` columns are skipped at each end (the
    /// app renders full-bleed and passes 0).
    public static func split(canvas: Canvas, marginTop: UInt16 = 0, marginBottom: UInt16 = 0,
                             density: Density = .default) -> [[UInt8]] {
        let bpl = Int(canvas.bytesPerLine)
        precondition(bpl > 0, "canvas has zero width")
        let maxCols = maxData / bpl
        let total = Int(canvas.columns)
        let printable = Swift.max(0, total - Int(marginTop) - Int(marginBottom))

        var chunks: [(start: Int, count: Int)] = []
        var col = 0
        while col < printable {
            let n = Swift.min(maxCols, printable - col)
            chunks.append((col, n))
            col += n
        }
        return chunks.enumerated().map { idx, chunk in
            let start = (Int(marginTop) + chunk.start) * bpl
            let end = Swift.min(start + chunk.count * bpl, canvas.data.count)
            let slice = start < end ? canvas.data[start..<end] : []
            return build(image: slice, bytesPerLine: canvas.bytesPerLine, columns: UInt16(chunk.count),
                         pageStart: idx == 0, pageEnd: idx == chunks.count - 1,
                         marginTop: marginTop, marginBottom: marginBottom, density: density)
        }
    }
}
