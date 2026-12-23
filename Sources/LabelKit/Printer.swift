import Foundation

/// High-level printer operations: status, material, and the print job flow
/// (CHECK_DEVICE → wait idle → START_PRINT → wait printing → per block wait
/// for buffer room, send, BUF_FULL → wait until printing clears).
///
/// Blocking; call from a background queue.
public final class LabelPrinter {
    public let transport: PrinterTransport
    public var log: (String) -> Void = { _ in }

    static let statusPoll: TimeInterval = 0.100
    static let readyWait: TimeInterval = 6
    static let printingWait: TimeInterval = 6
    static let completionWait: TimeInterval = 30
    static let bufferPoll: TimeInterval = 0.020
    static let bufferWait: TimeInterval = 15
    static let linkHeadroom = 0.85
    static let roundTripsPerBlock = 3.0

    public init(transport: PrinterTransport) { self.transport = transport }

    // MARK: Queries

    public func checkDevice() throws -> Bool {
        guard let r = try transport.send(.checkDevice, 0) else { return false }
        return transport.validate(r, .checkDevice)
    }

    public func status() throws -> PrinterStatus? {
        try transport.send(.inquiryStatus, 0).flatMap { transport.parseStatus($0) }
    }

    public func material() throws -> MaterialInfo? {
        try transport.send(.returnMaterial, 0).flatMap { transport.parseMaterial($0) }
    }

    public func deviceName() throws -> String? {
        try transport.send(.readDeviceName, 0).flatMap { transport.parseDeviceName($0) }
    }

    /// Feed one blank label.
    public func feed() throws {
        let r = try transport.send(.paperSkip, 0)
        log("PAPER_SKIP → \(Self.hex(r))")
        guard let r, transport.validate(r, .paperSkip) else {
            throw LabelError.invalidResponse("no acknowledgement to feed")
        }
    }

    // MARK: Printing

    /// Print one label. `progress` gets 0…1 as blocks go out.
    public func print(_ buffers: [[UInt8]], progress: (Double) -> Void = { _ in }) throws {
        let page = try transport.flow.packing.compress(buffers)
        try print(page, progress: progress)
    }

    /// Last status logged during a job; only changes are logged.
    private var lastLoggedStatus: String?

    static func hex(_ b: [UInt8]?) -> String {
        guard let b else { return "no reply" }
        return b.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    func poll<T>(_ what: String, budget: TimeInterval, every: TimeInterval,
                 _ done: (PrinterStatus) -> T?) throws -> T {
        let start = Date()
        while true {
            if let s = try status() {
                if s.summary != lastLoggedStatus {
                    lastLoggedStatus = s.summary
                    log(String(format: "  +%.2fs %@", Date().timeIntervalSince(start), s.summary))
                }
                if s.hasError { throw LabelError.printerError(s.errors.joined(separator: ", ")) }
                if let v = done(s) { return v }
            }
            if Date().timeIntervalSince(start) >= budget { throw LabelError.timeout(what) }
            Thread.sleep(forTimeInterval: every)
        }
    }

    func waitUntil(_ what: String, budget: TimeInterval, every: TimeInterval,
                   _ condition: (PrinterStatus) -> Bool) throws {
        _ = try poll(what, budget: budget, every: every) { condition($0) ? true : nil }
    }

    public func print(_ page: CompressedPage, progress: (Double) -> Void = { _ in }) throws {
        let flow = transport.flow
        lastLoggedStatus = nil
        guard try checkDevice() else { throw LabelError.invalidResponse("printer didn't answer CHECK_DEVICE") }
        log("waiting for idle")
        try waitUntil("the printer to be idle", budget: Self.readyWait, every: Self.statusPoll) {
            !$0.deviceBusy && !$0.printing
        }
        let startReply = try transport.send(.startPrint, flow.startPrintParam)
        log("START_PRINT → \(Self.hex(startReply))")
        try waitUntil("printing to start", budget: Self.printingWait, every: Self.statusPoll) {
            $0.printing
        }

        var speed = page.speed
        for (i, block) in page.blocks.enumerated() {
            do {
                try waitUntil("printer buffer space", budget: Self.bufferWait, every: Self.bufferPoll) {
                    !$0.bufferFull
                }
            } catch {
                _ = try? transport.send(.stopPrint, 0)
                throw error
            }

            let started = Date()
            let bulkReply = try transport.sendBulkHeader(length: block.data.count)
            log("NEXT_ZIPPEDBULK → \(Self.hex(bulkReply))")
            guard bulkReply != nil else {
                throw LabelError.invalidResponse("no reply to NEXT_ZIPPEDBULK")
            }
            let roundTrip = Date().timeIntervalSince(started)
            try transport.sendBulkData(block.data)
            let perByte = (Date().timeIntervalSince(started) - roundTrip) / Double(max(block.data.count, 1))

            // Over Bluetooth a dense block can arrive slower than the head
            // prints the previous one, leaving stripes. Measure the link on
            // the first block and cap the speed so the head never starves.
            if i == 0 && page.blocks.count > 1 {
                let overhead = flow.preBufFullDelay + flow.postBufFullDelay + roundTrip * Self.roundTripsPerBlock
                var cap = speed
                for k in 0..<(page.blocks.count - 1) {
                    let printedMM = Double(page.blocks[k].printedColumns) / 8.0
                    let arriving = perByte * Double(page.blocks[k + 1].data.count) + overhead
                    cap = min(cap, PrintSpeed.fastest(atMost: printedMM / arriving * Self.linkHeadroom))
                }
                if cap < speed {
                    log("speed \(speed) → \(cap) (link-limited)")
                    speed = cap
                }
            }

            Thread.sleep(forTimeInterval: flow.preBufFullDelay)
            log("block \(i + 1)/\(page.blocks.count): \(block.data.count) B, speed \(speed)")
            let fullReply = try transport.send(.bufFull, UInt16(block.data.count), speed)
            log("BUF_FULL → \(Self.hex(fullReply))")
            guard fullReply != nil else {
                throw LabelError.invalidResponse("no reply to BUF_FULL")
            }
            Thread.sleep(forTimeInterval: flow.postBufFullDelay)
            progress(Double(i + 1) / Double(page.blocks.count))
        }

        let stillBuffered = try poll("the print to finish", budget: Self.completionWait, every: Self.statusPoll) {
            (!$0.printing && !$0.deviceBusy) ? $0.bufferFull : nil
        }
        if stillBuffered {
            throw LabelError.invalidResponse("printer stopped with data still buffered; the label didn't finish")
        }
        log("printer reports the job finished")
    }
}
