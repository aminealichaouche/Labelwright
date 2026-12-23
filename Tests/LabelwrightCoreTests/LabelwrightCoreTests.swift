import CoreText
import LabelKit
@testable import LabelwrightCore
import XCTest

final class RendererTests: XCTestCase {
    func testRenderSizeFollowsLabelAndDirection() {
        var d = LabelDesign()
        d.size = LabelSize(40, 30)
        var b = LabelRenderer.render(d)
        XCTAssertEqual([b.width, b.height], [320, 240])
        d.alongFeed = true
        b = LabelRenderer.render(d)
        XCTAssertEqual([b.width, b.height], [240, 320])
    }

    func testTextActuallyInks() {
        var d = LabelDesign()
        d.text = "Hello"
        XCTAssertTrue(LabelRenderer.render(d).data.contains { $0 != 0 })
        d.text = ""
        XCTAssertFalse(LabelRenderer.render(d).data.contains { $0 != 0 })
    }

    /// Auto-fit must shrink a long word rather than break it ("Chorb / a").
    func testAutoFitNeverSplitsAWord() {
        func lines(_ text: String) -> Int {
            var d = LabelDesign()
            d.text = text
            let rect = CGRect(x: 12, y: 12, width: 296, height: 216)   // 40×30 mm content area
            let pt = LabelRenderer.fittingSize(d, in: rect)
            let fs = CTFramesetterCreateWithAttributedString(LabelRenderer.attributed(d, size: pt))
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0),
                                                 CGPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: 10_000), transform: nil), nil)
            return CFArrayGetCount(CTFrameGetLines(frame))
        }
        XCTAssertEqual(lines("Chorba"), 1)
        XCTAssertEqual(lines("Labelwright"), 1)
        XCTAssertEqual(lines("Supercalifragilistic"), 1)
        XCTAssertLessThanOrEqual(lines("Hot sauce"), 2)   // may wrap between words
    }

    func testDateLineSitsAtTheBottomUnderTheText() {
        LabelRenderer.today = { Date(timeIntervalSince1970: 1_795_000_000) }
        defer { LabelRenderer.today = { Date() } }
        // 1_795_000_000 = 18 Nov 2026 (UTC midday-ish in every zone that matters)
        let uk = LabelRenderer.dateText(locale: Locale(identifier: "en_GB"))
        let us = LabelRenderer.dateText(locale: Locale(identifier: "en_US"))
        XCTAssertNotNil(uk.range(of: #"^\d{2}/\d{2}/\d{4}$"#, options: .regularExpression), uk)
        XCTAssertNotNil(us.range(of: #"^\d{2}/\d{2}/\d{4}$"#, options: .regularExpression), us)
        XCTAssertTrue(uk.hasPrefix("18/11/"), uk)   // day first
        XCTAssertTrue(us.hasPrefix("11/18/"), us)   // month first

        var d = LabelDesign()
        d.text = "Soup"
        d.dateLine = true

        let b = LabelRenderer.render(d)
        func inkRows(_ rows: Range<Int>) -> Bool {
            rows.contains { y in (0..<b.width).contains { b.pixel($0, y) } }
        }
        let h = b.height
        XCTAssertTrue(inkRows((h * 3 / 4)..<h))        // date in the bottom quarter
        XCTAssertTrue(inkRows(0..<(h / 2)))            // main text above
        // The empty template: date at the bottom, space above left blank.
        d.text = ""
        let t = LabelRenderer.render(d)
        let tRows = { (r: Range<Int>) in r.contains { y in (0..<t.width).contains { t.pixel($0, y) } } }
        XCTAssertTrue(tRows((t.height * 3 / 4)..<t.height))
        XCTAssertFalse(tRows(0..<(t.height / 2)))
    }

    func testAlignmentMovesText() {
        func leftmostInk(_ align: LabelDesign.Align) -> Int {
            var d = LabelDesign()
            d.text = "Hi"
            d.autoFit = false
            d.fontSize = 30
            d.align = align
            let b = LabelRenderer.render(d)
            return (0..<b.width).first { x in (0..<b.height).contains { b.pixel(x, $0) } } ?? -1
        }
        let l = leftmostInk(.leading), c = leftmostInk(.center), r = leftmostInk(.trailing)
        XCTAssertTrue(l >= 0 && l < c && c < r, "left \(l), centre \(c), right \(r)")
    }

    func testPrinterBitmapIsMirrored() {
        var d = LabelDesign()
        d.text = ""
        d.border = false
        d.qrText = "x"
        d.qrPlacement = .left          // ink only on the reader's left
        let preview = LabelRenderer.render(d)
        let printed = LabelRenderer.printerBitmap(d)
        XCTAssertEqual(printed, preview.mirrored())
    }

    func testBuffersCoverWholeLabel() {
        let bufs = LabelRenderer.buffers(LabelDesign(), family: PrinterModels.t50)
        XCTAssertEqual(bufs.reduce(0) { $0 + Int($1[4]) | Int($1[5]) << 8 }, 240)
    }
}

final class DesignStorageTests: XCTestCase {
    func testJSONRoundTrip() throws {
        var d = LabelDesign()
        d.text = "Spices"
        d.fontFamily = "Georgia"
        d.qrPlacement = .right
        d.qrText = "hello"
        d.density = 7
        let back = try JSONDecoder().decode(LabelDesign.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
    }

    func testOldOrPartialJSONFallsBackToDefaults() throws {
        let d = try JSONDecoder().decode(LabelDesign.self, from: Data(#"{"text":"Jam","density":"oops"}"#.utf8))
        XCTAssertEqual(d.text, "Jam")
        XCTAssertEqual(d.density, LabelDesign().density)
    }

    func testImageSurvivesRoundTrip() throws {
        // 2×2 PNG made on the fly.
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let png = LabelImage.png(ctx.makeImage()!)!
        var d = LabelDesign()
        d.image = LabelImage(data: png)
        XCTAssertNotNil(d.image)
        let back = try JSONDecoder().decode(LabelDesign.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.image, d.image)
    }
}

/// Bluetooth LE doesn't ack data frames; the transport must not wait for them.
final class BLEFlowTests: XCTestCase {
    final class SilentPipe: BytePipe {
        let inbox = Inbox()
        var writes: [[UInt8]] = []
        func write(_ bytes: [UInt8]) throws { writes.append(bytes) }
        func close() {}
    }

    func testNoAckWaitOverBLE() throws {
        let pipe = SilentPipe()
        let t = SPPTransport(pipe: pipe, acksDataFrames: false)
        let start = Date()
        try t.sendBulkData([UInt8](repeating: 0x55, count: 1001))  // 3 frames
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)    // would be ~4 s waiting for acks
        XCTAssertEqual(pipe.writes.count, 12)
    }
}
