import CryptoKit
import XCTest
@testable import LabelKit

/// Byte-for-byte checks against vectors produced by scripts/reference.py, an
/// independent Python model that is itself checked against the upstream
/// supvan-cups test expectations.
final class VectorTests: XCTestCase {
    struct Vectors: Decodable {
        struct Cmd: Decodable { let cmd: UInt8; let p1: UInt16; let p2: UInt16?; let hex: String }
        struct DataFrames: Decodable { let length: Int; let frames: [String] }
        struct Bufs: Decodable {
            let width_mm: Int; let height_mm: Int; let density: UInt8
            let count: Int; let sha256: [String]; let headers: [String]
        }
        struct CanvasV: Decodable { let width_mm: Int; let height_mm: Int; let sha256: String; let cols: Int; let bpl: Int }
        let commands: [Cmd]
        let usb_commands: [Cmd]
        let data_frames: [DataFrames]
        let buffers: [Bufs]
        let canvas: [CanvasV]
    }

    lazy var vectors: Vectors = {
        let url = Bundle.module.url(forResource: "vectors", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }()

    func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    func sha(_ b: [UInt8]) -> String { SHA256.hash(data: Data(b)).map { String(format: "%02x", $0) }.joined() }

    /// Same pattern as reference.py `test_bitmap`.
    static func testBitmap(_ w: Int, _ h: Int) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w where (x * 7 + y * 13) % 11 == 0 || x < 2 || y < 2 || x == w - 1 {
                b.set(x, y)
            }
        }
        return b
    }

    func testCommandFrames() {
        for c in vectors.commands {
            XCTAssertEqual(hex(Frames.command(c.cmd, c.p1, c.p2 ?? 0)), c.hex, "cmd \(c.cmd)")
        }
    }

    func testUSBCommandFrames() {
        for c in vectors.usb_commands {
            let f = c.p2.map { Frames.usbCommand(c.cmd, c.p1, $0) } ?? Frames.usbCommand(c.cmd, c.p1)
            XCTAssertEqual(hex(f), c.hex, "usb cmd \(c.cmd)")
        }
    }

    func testDataFrames() throws {
        for d in vectors.data_frames {
            let payload = (0..<d.length).map { UInt8(($0 * 31 + 7) & 0xFF) }
            XCTAssertEqual(try Frames.dataFrames(payload).map(hex), d.frames)
        }
    }

    func testCanvasAndBuffers() {
        for (cv, bv) in zip(vectors.canvas, vectors.buffers) {
            let bmp = Self.testBitmap(cv.width_mm * 8, cv.height_mm * 8)
            let canvas = Raster.canvas(for: bmp, headDots: 384)
            XCTAssertEqual(Int(canvas.columns), cv.cols)
            XCTAssertEqual(Int(canvas.bytesPerLine), cv.bpl)
            XCTAssertEqual(sha(canvas.data), cv.sha256, "canvas \(cv.width_mm)x\(cv.height_mm)")

            let bufs = PrintBuffer.split(canvas: canvas, density: .uniform(bv.density))
            XCTAssertEqual(bufs.count, bv.count)
            XCTAssertEqual(bufs.map { hex(Array($0.prefix(14))) }, bv.headers)
            XCTAssertEqual(bufs.map(sha), bv.sha256)
        }
    }
}

final class LZMATests: XCTestCase {
    func testRoundTripAndHeader() throws {
        let canvas = Raster.canvas(for: VectorTests.testBitmap(320, 240), headDots: 384)
        let bufs = PrintBuffer.split(canvas: canvas)
        let joined = Array(bufs.joined())
        let z = try LZMA.compress(joined)
        XCTAssertEqual(z[0], 0x5D)                               // lc=3 lp=0 pb=2
        XCTAssertEqual(Array(z[1..<5]), [0x00, 0x20, 0x00, 0x00]) // dict 8192
        XCTAssertEqual(Array(z[5..<13]), withUnsafeBytes(of: UInt64(joined.count).littleEndian, Array.init))
        XCTAssertEqual(try LZMA.decompress(z, expectedSize: joined.count), joined)
    }

    func testPackingFitsReceiveBuffer() throws {
        let canvas = Raster.canvas(for: VectorTests.testBitmap(384, 640), headDots: 384)
        let bufs = PrintBuffer.split(canvas: canvas)
        for packing in [Packing.grouped, .perBuffer] {
            let page = try packing.compress(bufs)
            XCTAssertTrue(page.blocks.allSatisfy { $0.data.count <= 4096 })
            XCTAssertEqual(page.blocks.reduce(0) { $0 + $1.sourceBuffers }, bufs.count)
            XCTAssertEqual(page.blocks.reduce(0) { $0 + $1.printedColumns }, 640)
        }
    }
}

final class ParsingTests: XCTestCase {
    func btStatus(_ b14: UInt8, _ b15: UInt8, _ b16: UInt8, _ b17: UInt8, count: UInt16) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 20)
        r[0] = 0x7E; r[1] = 0x5A; r[7] = Command.inquiryStatus.rawValue
        r[14] = b14; r[15] = b15; r[16] = b16; r[17] = b17
        r[18] = UInt8(count & 0xFF); r[19] = UInt8(count >> 8)
        return r
    }

    func testStatusReady() {
        let s = BTResponse.status(btStatus(0, 0, 0x40, 0, count: 0))!
        XCTAssertTrue(s.printing)
        XCTAssertFalse(s.bufferFull || s.deviceBusy || s.hasError)
    }

    func testStatusErrors() {
        let s = BTResponse.status(btStatus(0x02, 0, 0x08, 0x01, count: 5))!
        XCTAssertTrue(s.labelReadError && s.coverOpen && s.labelNotInstalled && s.hasError)
        XCTAssertEqual(s.printCount, 5)
    }

    func testMirrorPutsLeftmostPixelOnLastHeadDot() {
        var b = Bitmap(width: 8, height: 1)
        b.set(0, 0)
        let canvas = Raster.columnMajor(b.mirrored())
        XCTAssertEqual(canvas.data, [0x80])  // dot 7, not dot 0
    }

    /// T50M Pro: MSTA 0x10 means the roll is misseated; it must block.
    func testMisseatedRollBlocksPrinting() {
        let s = BTResponse.status(btStatus(0x10, 0, 0, 0, count: 0))!
        XCTAssertTrue(s.hasError)
        XCTAssertTrue(s.errors.first!.contains("reseat"))
    }

    func testStatusRejectsBadFrames() {
        XCTAssertNil(BTResponse.status([UInt8](repeating: 0, count: 10)))
        var r = btStatus(0, 0, 0, 0, count: 0); r[0] = 0
        XCTAssertNil(BTResponse.status(r))
    }

    func testUSBStatus() {
        let s = USBResponse.status([0x11, 0x02, 0x00, 0x08, 0x01, 0x05, 0x00, 0x00])!
        XCTAssertTrue(s.labelReadError && s.coverOpen && s.labelNotInstalled)
        XCTAssertEqual(s.printCount, 5)
    }

    func testUSBMaterial() {
        var r = [UInt8](repeating: 0, count: 64)
        r[19] = 40; r[20] = 30; r[21] = 3
        r[22...25] = [100, 0, 0, 0]
        let serial = Array("T0117A2410211517".utf8)
        r.replaceSubrange(40..<(40 + serial.count), with: serial)
        let m = USBResponse.material(r)!
        XCTAssertEqual([m.widthMM, m.heightMM, m.gapMM], [40, 30, 3])
        XCTAssertEqual(m.remaining, 100)
        XCTAssertEqual(m.deviceSerial, "T0117A2410211517")
    }

    func testFrameLength() {
        XCTAssertEqual(Frames.frameLength([0x7E, 0x5A, 0x10, 0x00]), 20)
        XCTAssertNil(Frames.frameLength([0x7E, 0x5A]))
        XCTAssertNil(Frames.frameLength([0x00, 0x5A, 0x10, 0x00]))
    }

    func testSpeedTables() {
        let cases: [(Int, UInt16)] = [(4000, 10), (3001, 10), (3000, 15), (2800, 20), (2500, 25),
                                      (2000, 40), (1500, 45), (1000, 55), (500, 60), (0, 60)]
        for (n, s) in cases { XCTAssertEqual(PrintSpeed.forDensity(bytesPerBuffer: n), s, "\(n)") }
        let caps: [(Double, UInt16)] = [(100, 60), (59.9, 55), (24.4, 20), (10, 10), (9, 5), (1, 5)]
        for (v, s) in caps { XCTAssertEqual(PrintSpeed.fastest(atMost: v), s, "\(v)") }
    }

    func testBluetoothNames() {
        XCTAssertTrue(PrinterModels.looksLikePrinter(bluetoothName: "T0117A2410211517"))
        XCTAssertTrue(PrinterModels.looksLikePrinter(bluetoothName: "E10-1234"))
        XCTAssertFalse(PrinterModels.looksLikePrinter(bluetoothName: "AirPods Pro"))
    }
}

/// Transport behaviour with a fake link.
final class TransportTests: XCTestCase {
    final class FakePipe: BytePipe {
        let inbox = Inbox()
        var writes: [[UInt8]] = []
        var reply: (([UInt8]) -> [UInt8]?)?
        func write(_ bytes: [UInt8]) throws {
            writes.append(bytes)
            if let r = reply?(bytes) { inbox.push(r) }
        }
        func close() {}
    }

    func testCommandReadsWholeFrame() throws {
        let pipe = FakePipe()
        pipe.reply = { frame in
            var r = [UInt8](repeating: 0, count: 20)
            r[0] = 0x7E; r[1] = 0x5A; r[2] = 16; r[7] = frame[7]; r[16] = 0x40
            return r
        }
        let t = SPPTransport(pipe: pipe)
        let s = try LabelPrinter(transport: t).status()
        XCTAssertEqual(s?.printing, true)
        XCTAssertEqual(pipe.writes.first, Frames.command(0x11, 0))
    }

    func testBulkDataIsChunkedAndPaced() throws {
        let pipe = FakePipe()
        var chunks = 0
        pipe.reply = { _ in  // ack after each complete 512-byte frame
            chunks += 1
            return chunks % 4 == 0 ? [0x7E, 0x5A, 0x04, 0x00, 0x10, 0x03, 0x55, 0x5C] : nil
        }
        let t = SPPTransport(pipe: pipe)
        try t.sendBulkData([UInt8](repeating: 0x55, count: 1001)) // 3 frames
        XCTAssertEqual(pipe.writes.count, 12)                     // 3 × 4 chunks of 128
        XCTAssertTrue(pipe.writes.allSatisfy { $0.count == 128 })
        XCTAssertEqual(Array(pipe.writes.prefix(4).joined()), try Frames.dataFrames([UInt8](repeating: 0x55, count: 1001))[0])
    }
}
