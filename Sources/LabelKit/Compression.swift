import Foundation
import CLzma

public enum LZMA {
    /// LZMA1 "alone" stream with exact size and no end marker — the only form
    /// the firmware accepts (see CLzma/include/clzma.h).
    public static func compress(_ data: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: clzma_bound(data.count))
        let n = data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                clzma_compress(src.baseAddress, src.count, dst.baseAddress, dst.count)
            }
        }
        guard n > 0 else { throw LabelError.compression("encoder returned no data") }
        return Array(out.prefix(n))
    }

    public static func decompress(_ data: [UInt8], expectedSize: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: expectedSize)
        let n = data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                clzma_decompress(src.baseAddress, src.count, dst.baseAddress, dst.count)
            }
        }
        guard n == expectedSize else { throw LabelError.compression("decoder returned \(n) bytes") }
        return out
    }
}

/// BUF_FULL's second parameter. Roughly feed rate in mm/s.
public enum PrintSpeed {
    /// Android `multiCompression` table: compressed bytes per buffer above
    /// threshold → speed. Denser data burns slower.
    static let steps: [(above: Int, speed: UInt16)] = [
        (3000, 10), (2800, 15), (2500, 20), (2000, 25), (1500, 40), (1000, 45), (500, 55),
    ]
    public static let max: UInt16 = 60
    public static let splitPage: UInt16 = 20
    public static let photo: UInt16 = 5

    public static func forDensity(bytesPerBuffer: Int) -> UInt16 {
        steps.first { bytesPerBuffer > $0.above }?.speed ?? max
    }

    /// Fastest vendor speed not exceeding `mmPerSecond`, floor at photo speed.
    public static func fastest(atMost mmPerSecond: Double) -> UInt16 {
        let ladder = [max] + steps.reversed().map(\.speed)
        return ladder.first { Double($0) <= mmPerSecond } ?? photo
    }
}

public struct CompressedBlock: Sendable {
    public var data: [UInt8]
    public var sourceBuffers: Int
    /// Feed columns this block prints (label length it covers, in dots).
    public var printedColumns: Int
}

public struct CompressedPage: Sendable {
    public var blocks: [CompressedBlock]
    public var speed: UInt16
}

/// How print buffers are grouped into LZMA blocks. Each vendor tool does it
/// differently, and each matches the transport it drives.
public enum Packing: Sendable {
    /// Android, Bluetooth: ≤4 buffers per block, shrinking until it fits 4096 B.
    case grouped
    /// Desktop editor, USB: whole page if small, else one buffer per block.
    case perBuffer

    static let maxBlock = PrintBuffer.size
    static let maxGroup = 4
    static let perBufferThreshold = 4000

    public func compress(_ buffers: [[UInt8]]) throws -> CompressedPage {
        guard !buffers.isEmpty else { throw LabelError.invalidParameter("nothing to print") }
        switch self {
        case .grouped: return try Packing.grouped(buffers)
        case .perBuffer: return try Packing.perBuffer(buffers)
        }
    }

    private static func block(_ data: [UInt8], _ bufs: ArraySlice<[UInt8]>) -> CompressedBlock {
        CompressedBlock(data: data, sourceBuffers: bufs.count,
                        printedColumns: bufs.reduce(0) { $0 + PrintBuffer.printedColumns($1) })
    }

    private static func oversized(_ n: Int) -> LabelError {
        .compression("a slice of the label compresses to \(n) bytes, past the printer's \(maxBlock)-byte buffer. "
            + "Very dense images (heavy dithering) can't be sent; try thresholding instead.")
    }

    private static func grouped(_ buffers: [[UInt8]]) throws -> CompressedPage {
        var blocks: [CompressedBlock] = []
        var speed = PrintSpeed.max
        var i = 0
        while i < buffers.count {
            var take = Swift.min(maxGroup, buffers.count - i)
            var z = try LZMA.compress(Array(buffers[i..<(i + take)].joined()))
            while z.count > maxBlock {
                if take == 1 { throw oversized(z.count) }
                take -= 1
                z = try LZMA.compress(Array(buffers[i..<(i + take)].joined()))
            }
            speed = Swift.min(speed, PrintSpeed.forDensity(bytesPerBuffer: z.count / take))
            blocks.append(block(z, buffers[i..<(i + take)]))
            i += take
        }
        return CompressedPage(blocks: blocks, speed: speed)
    }

    private static func perBuffer(_ buffers: [[UInt8]]) throws -> CompressedPage {
        let singles = try buffers.map { try LZMA.compress($0) }
        if singles.reduce(0, { $0 + $1.count }) <= perBufferThreshold {
            let whole = try LZMA.compress(Array(buffers.joined()))
            if whole.count <= maxBlock {
                return CompressedPage(blocks: [block(whole, buffers[...])], speed: PrintSpeed.max)
            }
        }
        var blocks: [CompressedBlock] = []
        for (i, z) in singles.enumerated() {
            if z.count > maxBlock { throw oversized(z.count) }
            blocks.append(block(z, buffers[i...i]))
        }
        return CompressedPage(blocks: blocks, speed: singles.count > 1 ? PrintSpeed.splitPage : PrintSpeed.max)
    }
}
