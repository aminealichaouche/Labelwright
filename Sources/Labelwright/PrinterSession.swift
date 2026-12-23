import Foundation
import IOKit.hid
import LabelKit
import LabelwrightCore

/// A printer the user can pick.
struct PrinterRef: Identifiable, Hashable {
    enum Kind: Hashable { case bluetooth(address: String), usb }
    let id: String
    let name: String
    let kind: Kind
    let likelyPrinter: Bool
    let family: PrinterFamily
}

/// Connection, status and print jobs. All printer I/O happens on one serial
/// background queue; published state is updated on the main thread.
@MainActor
final class PrinterSession: ObservableObject {
    @Published var available: [PrinterRef] = []
    @Published var selectedID: String?
    @Published private(set) var connected: PrinterRef?
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var material: MaterialInfo?
    @Published private(set) var busy = false
    @Published private(set) var progress: Double?
    @Published var message = ""
    @Published private(set) var log: [String] = []

    private let queue = DispatchQueue(label: "labelwright.printer", qos: .userInitiated)
    private var printer: LabelPrinter?
    private var usbDevices: [String: IOHIDDevice] = [:]

    var family: PrinterFamily { connected?.family ?? PrinterModels.t50 }

    func refreshDevices() {
        var list: [PrinterRef] = []
        usbDevices.removeAll()
        for u in USBDirectory.connectedPrinters() {
            usbDevices[u.id] = u.device
            list.append(PrinterRef(id: u.id, name: u.name, kind: .usb, likelyPrinter: true, family: u.family))
        }
        for b in BluetoothDirectory.pairedDevices() {
            list.append(PrinterRef(id: "bt-\(b.address)", name: b.name, kind: .bluetooth(address: b.address),
                                   likelyPrinter: b.likelyPrinter,
                                   family: PrinterModels.family(forBluetoothName: b.name)))
        }
        available = list
        if selectedID == nil || !list.contains(where: { $0.id == selectedID }) {
            selectedID = list.first(where: \.likelyPrinter)?.id
        }
    }

    private func append(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        log.append("\(stamp)  \(line)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    /// Run `work` on the printer queue; report errors in the UI.
    /// `quiet` work doesn't touch the message line unless it fails, so a
    /// follow-up status read can't wipe the result of the job before it.
    private func run(_ what: String, quiet: Bool = false, _ work: @escaping (LabelPrinter?) throws -> Void,
                     done: (@MainActor (_ ok: Bool) -> Void)? = nil) {
        guard !busy else {
            append("ignored \(what.lowercased()): printer is busy")
            return
        }
        busy = true
        if !quiet { message = what + "…" }
        append(what.lowercased())
        let p = printer
        queue.async { [weak self] in
            var failure: Error?
            do { try work(p) } catch { failure = error }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.progress = nil
                if let failure {
                    self.message = failure.localizedDescription
                    self.append("error: \(failure.localizedDescription)")
                } else if !quiet {
                    self.message = ""
                }
                done?(failure == nil)
            }
        }
    }

    func connect() {
        guard let ref = available.first(where: { $0.id == selectedID }) else { return }
        disconnect()
        let usb = usbDevices[ref.id]
        append("connecting to \(ref.name)")
        busy = true
        message = "Connecting to \(ref.name)…"
        queue.async { [weak self] in
            var opened: PrinterTransport?
            do {
                let transport: PrinterTransport
                switch ref.kind {
                case .bluetooth(let address):
                    transport = SPPTransport(pipe: try BluetoothPipe.connect(address: address))
                case .usb:
                    guard let usb else { throw LabelError.transport("USB device went away") }
                    transport = USBTransport(pipe: try USBPipe(device: usb))
                }
                opened = transport
                let p = LabelPrinter(transport: transport)
                p.log = { line in DispatchQueue.main.async { self?.append(line) } }
                // The first reply on a freshly opened Bluetooth link is
                // sometimes lost; give the handshake one more try.
                var answered = try p.checkDevice()
                if !answered {
                    Thread.sleep(forTimeInterval: 0.5)
                    answered = try p.checkDevice()
                }
                guard answered else {
                    throw LabelError.invalidResponse("the device didn't answer like a Supvan printer")
                }
                let s = try p.status()
                let m = try p.material()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.printer = p
                    self.connected = ref
                    self.status = s
                    self.material = m
                    self.busy = false
                    self.message = ""
                    self.append("connected" + (m.map { ", label \($0.widthMM)×\($0.heightMM) mm" } ?? ""))
                    if let s { self.append("status \(s.summary)") }
                }
            } catch {
                opened?.close()  // don't leave a half-open link if the handshake failed
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.busy = false
                    self.message = error.localizedDescription
                    self.append("connect failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func disconnect() {
        guard let p = printer else { return }
        printer = nil
        connected = nil
        status = nil
        material = nil
        queue.async { p.transport.close() }
        append("disconnected")
    }

    func refreshStatus(quiet: Bool = false) {
        var s: PrinterStatus?
        var m: MaterialInfo?
        run("Reading printer status", quiet: quiet, { p in
            guard let p else { throw LabelError.notConnected }
            s = try p.status()
            m = try p.material()
        }, done: { [weak self] _ in
            if let s { self?.status = s; self?.append("status \(s.summary)") }
            if let m { self?.material = m }
        })
    }

    func feed() {
        run("Feeding", { p in
            guard let p else { throw LabelError.notConnected }
            try p.feed()
        })
    }

    func print(_ design: LabelDesign) {
        let fam = family
        let copies = max(1, min(99, design.copies))
        let buffers = LabelRenderer.buffers(design, family: fam)
        append("printing \(design.size) × \(copies), \(buffers.count) buffers, density \(design.density)")
        run("Printing", { [weak self] p in
            guard let p else { throw LabelError.notConnected }
            for c in 0..<copies {
                try p.print(buffers) { frac in
                    let overall = (Double(c) + frac) / Double(copies)
                    DispatchQueue.main.async { self?.progress = overall }
                }
            }
        }, done: { [weak self] ok in
            if ok { self?.message = copies == 1 ? "Sent to printer." : "Sent \(copies) labels to printer." }
            self?.refreshStatus(quiet: true)
        })
    }
}
