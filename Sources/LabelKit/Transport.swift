import Foundation

/// Which vendor tool's job flow a transport mirrors. Supvan ships one tool per
/// transport and they disagree on details; each is copied for its own link.
public enum Flow: Sendable {
    /// Android app over Bluetooth SPP.
    case android
    /// Desktop editor over USB HID.
    case electron

    var packing: Packing { self == .android ? .grouped : .perBuffer }
    var startPrintParam: UInt16 { self == .android ? 0 : 1 }
    var preBufFullDelay: TimeInterval { self == .android ? 0.020 : 0.150 }
    var postBufFullDelay: TimeInterval { self == .android ? 0 : 0.100 }
}

/// A connection to a printer. All calls are blocking and must come from one
/// thread at a time (`LabelPrinter` runs them on its own queue).
public protocol PrinterTransport: AnyObject {
    var flow: Flow { get }
    func send(_ cmd: Command, _ param: UInt16) throws -> [UInt8]?
    func send(_ cmd: Command, _ param1: UInt16, _ param2: UInt16) throws -> [UInt8]?
    func sendBulkHeader(length: Int) throws -> [UInt8]?
    func sendBulkData(_ data: [UInt8]) throws
    func parseStatus(_ r: [UInt8]) -> PrinterStatus?
    func parseMaterial(_ r: [UInt8]) -> MaterialInfo?
    func validate(_ r: [UInt8], _ cmd: Command) -> Bool
    func parseDeviceName(_ r: [UInt8]) -> String?
    func close()
}

// MARK: - Inbox

/// Thread-safe byte queue. Platform callbacks (IOBluetooth, IOHID) push
/// incoming data; the printer thread waits on it.
public final class Inbox: @unchecked Sendable {
    private let cond = NSCondition()
    private var chunks: [[UInt8]] = []
    private var closed = false

    public init() {}

    public func push(_ bytes: [UInt8]) {
        cond.lock(); chunks.append(bytes); cond.broadcast(); cond.unlock()
    }

    public func close() {
        cond.lock(); closed = true; cond.broadcast(); cond.unlock()
    }

    public var isClosed: Bool { cond.lock(); defer { cond.unlock() }; return closed }

    /// Next chunk, or nil after `timeout`.
    public func pop(timeout: TimeInterval) -> [UInt8]? {
        let deadline = Date(timeIntervalSinceNow: timeout)
        cond.lock(); defer { cond.unlock() }
        while chunks.isEmpty && !closed {
            if !cond.wait(until: deadline) { break }
        }
        return chunks.isEmpty ? nil : chunks.removeFirst()
    }

    /// Discard anything already received, so a late reply is never read as
    /// the answer to the next command.
    public func drain() {
        cond.lock(); chunks.removeAll(); cond.unlock()
    }
}

// MARK: - Bluetooth SPP

/// A raw byte link (Bluetooth RFCOMM). Knows nothing about the protocol.
public protocol BytePipe: AnyObject {
    var inbox: Inbox { get }
    func write(_ bytes: [UInt8]) throws
    func close()
}

/// The Bluetooth protocol over any byte pipe: `7E 5A` command frames,
/// 512-byte data frames written as 128-byte chunks 10 ms apart, replies
/// polled until the length in their header says they're complete.
public final class SPPTransport: PrinterTransport {
    let pipe: BytePipe
    public let flow = Flow.android
    /// Classic RFCOMM acks every data frame but the last; Bluetooth LE acks
    /// none (upstream `SppPipe::acks_data_frames`, matching the vendor app).
    let acksDataFrames: Bool
    static let chunk = 128
    static let chunkDelay: TimeInterval = 0.010
    static let replyTimeout: TimeInterval = 2.0
    static let unframedGrace: TimeInterval = 0.050

    public init(pipe: BytePipe, acksDataFrames: Bool = true) {
        self.pipe = pipe
        self.acksDataFrames = acksDataFrames
    }

    func readReply() -> [UInt8]? {
        let deadline = Date(timeIntervalSinceNow: Self.replyTimeout)
        var resp: [UInt8] = []
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard let bytes = pipe.inbox.pop(timeout: max(0.001, remaining)) else { break }
            resp += bytes
            if let len = Frames.frameLength(resp) {
                if resp.count >= len { break }
            } else if resp.count >= 4 {
                // Not a 7E 5A frame: take stragglers briefly, then stop.
                if let more = pipe.inbox.pop(timeout: Self.unframedGrace) { resp += more }
                break
            }
        }
        return resp.isEmpty ? nil : resp
    }

    private func command(_ frame: [UInt8]) throws -> [UInt8]? {
        pipe.inbox.drain()
        try pipe.write(frame)
        Thread.sleep(forTimeInterval: Self.chunkDelay)
        return readReply()
    }

    public func send(_ cmd: Command, _ param: UInt16) throws -> [UInt8]? {
        try command(Frames.command(cmd.rawValue, param))
    }

    public func send(_ cmd: Command, _ p1: UInt16, _ p2: UInt16) throws -> [UInt8]? {
        try command(Frames.command(cmd.rawValue, p1, p2))
    }

    public func sendBulkHeader(length: Int) throws -> [UInt8]? {
        let packets = (length + Frames.dataPayloadSize - 1) / Frames.dataPayloadSize
        return try send(.nextZippedBulk, UInt16(Frames.dataFrameLen), UInt16(packets))
    }

    /// Each data frame is acked except the last: the firmware sends that ack
    /// only after digesting the whole block (~0.4 s), and waiting for it
    /// halves throughput. Leftovers are drained before the next command.
    public func sendBulkData(_ data: [UInt8]) throws {
        let frames = try Frames.dataFrames(data)
        for (i, frame) in frames.enumerated() {
            var o = 0
            while o < frame.count {
                Thread.sleep(forTimeInterval: Self.chunkDelay)
                pipe.inbox.drain()
                try pipe.write(Array(frame[o..<min(o + Self.chunk, frame.count)]))
                o += Self.chunk
            }
            if acksDataFrames && i < frames.count - 1 { _ = readReply() }
        }
    }

    public func parseStatus(_ r: [UInt8]) -> PrinterStatus? { BTResponse.status(r) }
    public func parseMaterial(_ r: [UInt8]) -> MaterialInfo? { BTResponse.material(r) }
    public func validate(_ r: [UInt8], _ cmd: Command) -> Bool { BTResponse.validate(r, cmd) }
    public func parseDeviceName(_ r: [UInt8]) -> String? { BTResponse.deviceName(r) }
    public func close() { pipe.close() }
}

// MARK: - USB HID

/// A HID report link. Reports are 64 bytes; writes are zero-padded.
public protocol ReportPipe: AnyObject {
    var inbox: Inbox { get }
    func writeReport(_ bytes: [UInt8]) throws
    func close()
}

public final class USBTransport: PrinterTransport {
    let pipe: ReportPipe
    public let flow = Flow.electron
    static let timeout: TimeInterval = 2.0

    public init(pipe: ReportPipe) { self.pipe = pipe }

    private func exchange(_ frame: [UInt8]) throws -> [UInt8]? {
        pipe.inbox.drain()
        try pipe.writeReport(frame)
        return pipe.inbox.pop(timeout: Self.timeout)
    }

    public func send(_ cmd: Command, _ param: UInt16) throws -> [UInt8]? {
        try exchange(Frames.usbCommand(cmd.rawValue, param))
    }

    public func send(_ cmd: Command, _ p1: UInt16, _ p2: UInt16) throws -> [UInt8]? {
        try exchange(Frames.usbCommand(cmd.rawValue, p1, p2))
    }

    /// USB carries the compressed length itself, not a packet count.
    public func sendBulkHeader(length: Int) throws -> [UInt8]? {
        try send(.nextZippedBulk, UInt16(length))
    }

    /// Raw bytes in 64-byte reports, no header; one reply after the last.
    public func sendBulkData(_ data: [UInt8]) throws {
        pipe.inbox.drain()
        var o = 0
        while o < data.count {
            try pipe.writeReport(Array(data[o..<min(o + Wire.hidReportSize, data.count)]))
            o += Wire.hidReportSize
        }
        _ = pipe.inbox.pop(timeout: Self.timeout)
    }

    public func parseStatus(_ r: [UInt8]) -> PrinterStatus? { USBResponse.status(r) }
    public func parseMaterial(_ r: [UInt8]) -> MaterialInfo? { USBResponse.material(r) }
    /// USB replies don't echo the command; any reply counts as an ack.
    public func validate(_ r: [UInt8], _ cmd: Command) -> Bool { !r.isEmpty }
    public func parseDeviceName(_ r: [UInt8]) -> String? { nil }
    public func close() { pipe.close() }
}
