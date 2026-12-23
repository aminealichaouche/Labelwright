import Foundation
import LabelKit
import LabelwrightCore
import UIKit

/// Finds printers, holds the connection, prints. It never connects on its
/// own: only when the user taps a printer. Searching happens only while the
/// printer screen is open, and a dropped connection is reported, not retried,
/// so the app never grabs the printer away from another phone.
@MainActor
final class PrinterModel: ObservableObject {
    enum Phase: Equatable {
        case starting, bluetoothOff, unauthorized, unsupported
        case notConnected
        case connecting(String)
        case connected(String)
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    @Published private(set) var phase: Phase = .starting
    @Published private(set) var found: [DiscoveredPrinter] = []
    @Published private(set) var scanning = false
    @Published private(set) var connectedID: UUID?
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var material: MaterialInfo?
    @Published private(set) var busy = false
    @Published private(set) var printing = false
    @Published private(set) var progress: Double?
    @Published var notice: Notice?
    @Published private(set) var log: [String] = []

    var isConnected: Bool { if case .connected = phase { return true } else { return false } }
    var family: PrinterFamily {
        guard case .connected(let name) = phase else { return PrinterModels.t50 }
        return PrinterModels.family(forBluetoothName: name)
    }

    private let central = BLECentral()
    private let queue = DispatchQueue(label: "labelwright.printer", qos: .userInitiated)
    private var printer: LabelPrinter?
    private var connectingID: UUID?
    /// Bumped by every connect or cancel, so a superseded attempt's result
    /// is ignored (and its link closed) instead of overwriting a newer one.
    private var attempt = 0

    /// When each printer was last heard. A printer that stops advertising
    /// (switched off, or connected to another phone) drops off the list
    /// instead of lingering there and failing when tapped.
    private var lastSeen: [UUID: Date] = [:]
    private var pruneTask: Task<Void, Never>?
    static let goneAfter: TimeInterval = 6

    /// The printer used last time, shown as "Last used". Never connected to
    /// automatically. Stored on this device only.
    private(set) var lastUsedID: UUID? {
        get { UserDefaults.standard.string(forKey: "printerID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "printerID") }
    }

    init() {
        central.onState = { [weak self] s in self?.bluetoothChanged(s) }
        central.onDiscover = { [weak self] p in self?.discovered(p) }
        central.onDisconnect = { [weak self] id in self?.disconnected(id) }
    }

    // MARK: Discovery

    private func bluetoothChanged(_ s: BLECentral.State) {
        switch s {
        case .ready:
            if !isConnected, !isConnecting { phase = .notConnected }
        case .poweredOff: dropConnection(); phase = .bluetoothOff
        case .unauthorized: dropConnection(); phase = .unauthorized
        case .unsupported: phase = .unsupported
        case .unknown: break
        }
    }

    private var isConnecting: Bool { if case .connecting = phase { return true } else { return false } }

    /// Look for nearby printers (only finds them; never connects).
    func startSearching() {
        guard !scanning else { return }
        scanning = true
        found.removeAll { $0.id != connectedID }   // drop printers seen last time that may be gone
        central.startScan()
        append("searching for printers")
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.pruneGone()
            }
        }
    }

    func stopSearching() {
        guard scanning else { return }
        scanning = false
        pruneTask?.cancel()
        pruneTask = nil
        central.stopScan()
    }

    private func discovered(_ p: DiscoveredPrinter) {
        lastSeen[p.id] = Date()
        if !found.contains(where: { $0.id == p.id }) {
            found.append(p)
            append("found \(p.name)")
        }
    }

    private func pruneGone() {
        let cutoff = Date().addingTimeInterval(-Self.goneAfter)
        found.removeAll { p in
            p.id != connectedID && p.id != connectingID && (lastSeen[p.id] ?? .distantPast) < cutoff
        }
    }

    // MARK: Connection

    /// Connect to the printer the user tapped.
    func connect(_ p: DiscoveredPrinter) {
        if connectedID == p.id, isConnected { return }
        guard !busy, !isConnecting else { return }
        dropConnection()
        phase = .connecting(p.name)
        connectingID = p.id
        attempt += 1
        let mine = attempt
        append("connecting to \(p.name)")
        let central = self.central
        queue.async { [weak self] in
            var opened: BLEPipe?
            do {
                let pipe = try central.connect(p.id)
                opened = pipe
                let transport = SPPTransport(pipe: pipe, acksDataFrames: false)
                let printer = LabelPrinter(transport: transport)
                printer.log = { line in DispatchQueue.main.async { self?.append(line) } }
                var ok = try printer.checkDevice()
                if !ok { Thread.sleep(forTimeInterval: 0.5); ok = try printer.checkDevice() }
                guard ok else {
                    throw LabelError.invalidResponse("the device didn't answer like a Supvan printer")
                }
                let s = try printer.status()
                let m = try printer.material()
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.attempt == mine else { pipe.close(); return }
                    self.connectingID = nil
                    self.printer = printer
                    self.connectedID = p.id
                    self.lastUsedID = p.id
                    self.status = s
                    self.material = m
                    self.phase = .connected(p.name)
                    self.append("connected" + (s.map { ", status \($0.summary)" } ?? ""))
                }
            } catch {
                // Never leave a half-open link holding the printer.
                opened?.close()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.append("connect failed: \(error.localizedDescription)")
                    guard self.attempt == mine else { return }
                    self.connectingID = nil
                    self.phase = .notConnected
                    self.notice = Notice(text: "Couldn't connect. If another phone is using the printer, disconnect it there first. Otherwise switch the printer off and on, then try again.", isError: true)
                }
            }
        }
    }

    private func dropConnection() {
        if let p = printer { queue.async { p.transport.close() } }
        printer = nil
        connectedID = nil
        status = nil
        material = nil
    }

    /// The link dropped (printer off, out of range). Say so; don't retry.
    private func disconnected(_ id: UUID) {
        guard id == connectedID else { return }
        append("printer disconnected")
        dropConnection()
        if phase != .bluetoothOff, phase != .unauthorized { phase = .notConnected }
        notice = Notice(text: "Printer disconnected", isError: true)
    }

    /// Stop a connection attempt that's taking too long.
    func cancelConnecting() {
        guard let id = connectingID else { return }
        attempt += 1
        append("connection cancelled")
        central.cancelConnect(id)
        connectingID = nil
        phase = .notConnected
    }

    /// Let go of the printer so another device can use it.
    func disconnect() {
        guard isConnected, !busy else { return }
        append("disconnecting")
        dropConnection()
        phase = .notConnected
    }

    // MARK: Jobs

    private func run(_ what: String, quiet: Bool = false, _ work: @escaping (LabelPrinter) throws -> Void,
                     done: (@MainActor (Bool) -> Void)? = nil) {
        guard let p = printer, !busy else { return }
        busy = true
        append(what)
        queue.async { [weak self] in
            var failure: Error?
            do { try work(p) } catch { failure = error }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.progress = nil
                if let failure {
                    self.append("error: \(failure.localizedDescription)")
                    if !quiet { self.notice = Notice(text: Self.friendly(failure), isError: true) }
                }
                done?(failure == nil)
            }
        }
    }

    func refreshStatus() {
        var s: PrinterStatus?
        var m: MaterialInfo?
        run("reading status", quiet: true, { p in
            s = try p.status()
            m = try p.material()
        }, done: { [weak self] _ in
            guard let self else { return }
            if let s { self.status = s; self.append("status \(s.summary)") }
            if let m { self.material = m }
        })
    }

    func feed() {
        run("feeding one label", { try $0.feed() })
    }

    func print(_ design: LabelDesign, onSuccess: @escaping () -> Void) {
        let copies = max(1, min(99, design.copies))
        let buffers = LabelRenderer.buffers(design, family: family)
        printing = true
        progress = 0
        run("printing \(design.size) × \(copies)", { [weak self] p in
            for c in 0..<copies {
                try p.print(buffers) { frac in
                    let overall = (Double(c) + frac) / Double(copies)
                    DispatchQueue.main.async { self?.progress = overall }
                }
            }
        }, done: { [weak self] ok in
            guard let self else { return }
            self.printing = false
            let haptics = UINotificationFeedbackGenerator()
            if ok {
                haptics.notificationOccurred(.success)
                self.notice = Notice(text: copies == 1 ? "Printed" : "Printed \(copies) labels", isError: false)
                onSuccess()
            } else {
                haptics.notificationOccurred(.error)
            }
            self.refreshStatus()
        })
    }

    // MARK: Helpers

    private func append(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        log.append("\(stamp)  \(line)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    /// Printer errors in plain words, with what to do about them.
    static func friendly(_ error: Error) -> String {
        guard let e = error as? LabelError else { return error.localizedDescription }
        switch e {
        case .printerError(let s): return s.prefix(1).uppercased() + s.dropFirst() + "."
        case .timeout: return "The printer didn't respond in time. Check it's switched on and try again."
        case .notConnected: return "No printer connected."
        default: return e.localizedDescription
        }
    }
}
