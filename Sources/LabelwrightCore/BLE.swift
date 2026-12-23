import CoreBluetooth
import Foundation
import LabelKit

/// A Supvan printer seen over Bluetooth LE.
public struct DiscoveredPrinter: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public var rssi: Int
}

/// The three GATT layouts Supvan printers use (upstream `ble.rs`,
/// `chars_for_service`). A T50M Pro uses the `E0FF` one: notify `FFE1`,
/// write `FFE9`, verified on hardware.
enum SupvanGATT {
    static let layouts: [CBUUID: (notify: CBUUID, write: CBUUID)] = [
        CBUUID(string: "0000E0FF-3C17-D293-8E48-14FE2E4DA212"): (CBUUID(string: "FFE1"), CBUUID(string: "FFE9")),
        CBUUID(string: "FEE7"): (CBUUID(string: "FEC1"), CBUUID(string: "FEC1")),
        CBUUID(string: "FF00"): (CBUUID(string: "FF01"), CBUUID(string: "FF02")),
    ]
}

/// Owns the CoreBluetooth central. CoreBluetooth calls arrive on a private
/// serial queue; the app's callbacks are delivered on the main queue.
/// `connect` blocks, so call it from a background queue.
public final class BLECentral: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    public enum State: Equatable { case unknown, poweredOff, unauthorized, unsupported, ready }

    /// Main-queue callbacks.
    public var onState: (@MainActor (State) -> Void)?
    public var onDiscover: (@MainActor (DiscoveredPrinter) -> Void)?
    public var onDisconnect: (@MainActor (UUID) -> Void)?

    let queue = DispatchQueue(label: "labelwright.ble")
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var pipes: [UUID: BLEPipe] = [:]
    private var wantScan = false

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    // MARK: Scanning

    /// Look for printers. The T50M Pro doesn't advertise its service UUID,
    /// so everything is scanned and filtered by the printer's name pattern.
    /// Repeat sightings are reported too, so the app can tell a printer that
    /// is here now from one that stopped advertising (switched off, or
    /// connected to another phone).
    public func startScan() {
        queue.async {
            self.wantScan = true
            if self.central.state == .poweredOn, !self.central.isScanning { self.beginScan() }
        }
    }

    private func beginScan() {
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    public func stopScan() {
        queue.async {
            self.wantScan = false
            if self.central.isScanning { self.central.stopScan() }
        }
    }

    // MARK: Connecting

    /// Open a link to a printer seen by a scan (or known to the system).
    /// Blocking; returns once notifications are on and frames can flow.
    public func connect(_ id: UUID, timeout: TimeInterval = 10) throws -> BLEPipe {
        let pipe: BLEPipe = try queue.sync {
            let p: CBPeripheral
            if let known = peripherals[id] {
                p = known
            } else if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
                peripherals[id] = known
                p = known
            } else {
                throw LabelError.transport("Printer not found. Is it switched on?")
            }
            let pipe = BLEPipe(peripheral: p, central: self)
            pipes[id] = pipe
            p.delegate = pipe
            central.connect(p, options: nil)
            return pipe
        }
        do {
            try pipe.waitUntilOpen(timeout: timeout)
        } catch {
            pipe.close()
            throw error
        }
        return pipe
    }

    func cancel(_ p: CBPeripheral) {
        queue.async { self.central.cancelPeripheralConnection(p) }
    }

    /// Give up on a connection that is still being opened.
    public func cancelConnect(_ id: UUID) {
        queue.async {
            self.pipes[id]?.didFail(LabelError.transport("Cancelled."))
            if let p = self.peripherals[id] { self.central.cancelPeripheralConnection(p) }
        }
    }

    // MARK: CBCentralManagerDelegate (on `queue`)

    public func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let s: State
        switch c.state {
        case .poweredOn: s = .ready
        case .poweredOff, .resetting: s = .poweredOff
        case .unauthorized: s = .unauthorized
        case .unsupported: s = .unsupported
        default: s = .unknown
        }
        if s == .ready, wantScan, !c.isScanning { beginScan() }
        DispatchQueue.main.async { self.onState?(s) }
    }

    public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                               advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard !name.isEmpty, PrinterModels.looksLikePrinter(bluetoothName: name) else { return }
        peripherals[p.identifier] = p
        let found = DiscoveredPrinter(id: p.identifier, name: name, rssi: rssi.intValue)
        DispatchQueue.main.async { self.onDiscover?(found) }
    }

    public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        pipes[p.identifier]?.didConnect()
    }

    public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        pipes[p.identifier]?.didFail(LabelError.transport(
            "Couldn't connect to the printer (\(error?.localizedDescription ?? "unknown error"))."))
        pipes[p.identifier] = nil
    }

    public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        pipes[p.identifier]?.didDisconnect()
        pipes[p.identifier] = nil
        let id = p.identifier
        DispatchQueue.main.async { self.onDisconnect?(id) }
    }
}

/// A byte pipe over the printer's GATT write/notify characteristics. It
/// carries exactly the same frames as Classic Bluetooth, so `SPPTransport`
/// drives it unchanged (with `acksDataFrames: false`).
public final class BLEPipe: NSObject, BytePipe, CBPeripheralDelegate, @unchecked Sendable {
    public let inbox = Inbox()
    let peripheral: CBPeripheral
    private weak var central: BLECentral?
    private var queue: DispatchQueue { central?.queue ?? .main }

    // Touched only on the CoreBluetooth queue.
    private var writeChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var isOpen = false
    private var openSignalled = false
    private var openError: Error?

    private let opened = DispatchSemaphore(value: 0)
    private let wrote = DispatchSemaphore(value: 0)
    private var writeError: Error?

    init(peripheral: CBPeripheral, central: BLECentral) {
        self.peripheral = peripheral
        self.central = central
    }

    func waitUntilOpen(timeout: TimeInterval) throws {
        guard opened.wait(timeout: .now() + timeout) == .success else {
            throw LabelError.transport("The printer didn't answer. Is it switched on and nearby?")
        }
        if let e = queue.sync(execute: { openError }) { throw e }
    }

    /// Write bytes as GATT write requests, waiting for each to be accepted.
    public func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let (chunk, type): (Data, CBCharacteristicWriteType) = try queue.sync {
                guard isOpen, let c = writeChar else { throw LabelError.transport("The printer disconnected.") }
                let limit = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
                let n = min(limit, bytes.count - offset)
                let chunk = Data(bytes[offset..<(offset + n)])
                writeError = nil
                peripheral.writeValue(chunk, for: c, type: writeType)
                return (chunk, writeType)
            }
            if type == .withResponse {
                guard wrote.wait(timeout: .now() + 3) == .success else {
                    throw LabelError.transport("The printer stopped responding.")
                }
                if let e = queue.sync(execute: { writeError }) { throw e }
            } else {
                Thread.sleep(forTimeInterval: 0.005)
            }
            offset += chunk.count
        }
    }

    public func close() {
        if let central { central.cancel(peripheral) }
        inbox.close()
    }

    // MARK: Connection steps (on the CoreBluetooth queue)

    private func finishOpen(_ error: Error?) {
        guard !openSignalled else { return }
        openSignalled = true
        openError = error
        isOpen = error == nil
        opened.signal()
    }

    func didConnect() {
        peripheral.discoverServices(Array(SupvanGATT.layouts.keys))
    }

    func didFail(_ error: Error) { finishOpen(error) }

    func didDisconnect() {
        isOpen = false
        finishOpen(LabelError.transport("The printer disconnected."))
        writeError = LabelError.transport("The printer disconnected.")
        wrote.signal()
        inbox.close()
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { SupvanGATT.layouts[$0.uuid] != nil }),
              let layout = SupvanGATT.layouts[s.uuid] else {
            finishOpen(LabelError.transport("This device doesn't look like a Supvan printer."))
            return
        }
        p.discoverCharacteristics([layout.notify, layout.write], for: s)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let layout = SupvanGATT.layouts[s.uuid],
              let n = s.characteristics?.first(where: { $0.uuid == layout.notify }),
              let w = s.characteristics?.first(where: { $0.uuid == layout.write }) else {
            finishOpen(LabelError.transport("The printer's Bluetooth service is incomplete."))
            return
        }
        writeChar = w
        // The vendor app uses write requests; fall back if the printer only
        // takes write-without-response.
        writeType = w.properties.contains(.write) ? .withResponse : .withoutResponse
        p.setNotifyValue(true, for: n)
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error {
            finishOpen(LabelError.transport("Couldn't listen to the printer (\(error.localizedDescription))."))
        } else if c.isNotifying {
            finishOpen(nil)
        }
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, let v = c.value, !v.isEmpty else { return }
        inbox.push(Array(v))
    }

    public func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        writeError = error.map { LabelError.transport("Bluetooth write failed (\($0.localizedDescription)).") }
        wrote.signal()
    }
}
