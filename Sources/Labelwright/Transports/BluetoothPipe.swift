import Foundation
import IOBluetooth
import LabelKit

/// Bluetooth Classic RFCOMM (Serial Port Profile) link to a paired printer.
///
/// IOBluetooth delivers callbacks on the main run loop, so every IOBluetooth
/// call is made on the main thread; the printer thread only waits on `inbox`.
final class BluetoothPipe: NSObject, BytePipe, IOBluetoothRFCOMMChannelDelegate {
    let inbox = Inbox()
    private let device: IOBluetoothDevice
    private var channel: IOBluetoothRFCOMMChannel?
    private let opened = DispatchSemaphore(value: 0)
    private var openResult: IOReturn = IOStatus.error

    static let sppUUID: UInt16 = 0x1101

    private init(device: IOBluetoothDevice) {
        self.device = device
    }

    /// Connect to a paired device by address. Call from a background thread.
    static func connect(address: String, timeout: TimeInterval = 12) throws -> BluetoothPipe {
        let pipe: BluetoothPipe = try onMain {
            guard let dev = IOBluetoothDevice(addressString: address) else {
                throw LabelError.transport("no Bluetooth device at \(address)")
            }
            return BluetoothPipe(device: dev)
        }
        try pipe.open(timeout: timeout)
        return pipe
    }

    private func open(timeout: TimeInterval) throws {
        let status: IOReturn = BluetoothPipe.onMain {
            // RFCOMM channel from the SDP record cached at pairing; the T50
            // family uses channel 1 if the record isn't there.
            var channelID: BluetoothRFCOMMChannelID = 1
            if let record = device.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: BluetoothPipe.sppUUID)) {
                var id: BluetoothRFCOMMChannelID = 0
                if record.getRFCOMMChannelID(&id) == IOStatus.success, id != 0 { channelID = id }
            }
            var ch: IOBluetoothRFCOMMChannel?
            let r = device.openRFCOMMChannelAsync(&ch, withChannelID: channelID, delegate: self)
            channel = ch
            return r
        }
        guard status == IOStatus.success else {
            throw LabelError.transport("couldn't start Bluetooth connection (\(IOStatus.describe(status))). Is the printer on and paired?")
        }
        guard opened.wait(timeout: .now() + timeout) == .success else {
            close()
            throw LabelError.transport("Bluetooth connection timed out. Turn the printer on and try again.")
        }
        guard openResult == IOStatus.success else {
            close()
            throw LabelError.transport("Bluetooth connection refused (\(IOStatus.describe(openResult)))")
        }
    }

    func write(_ bytes: [UInt8]) throws {
        let result: IOReturn = BluetoothPipe.onMain {
            guard let ch = channel, ch.isOpen() else { return IOStatus.notOpen }
            let mtu = max(Int(ch.getMTU()), 16)
            var buf = bytes
            var offset = 0
            var r = IOStatus.success
            while offset < buf.count && r == IOStatus.success {
                let n = min(mtu, buf.count - offset)
                r = buf.withUnsafeMutableBytes { raw in
                    ch.writeSync(raw.baseAddress! + offset, length: UInt16(n))
                }
                offset += n
            }
            return r
        }
        if result != IOStatus.success {
            throw LabelError.transport("Bluetooth write failed (\(IOStatus.describe(result)))")
        }
    }

    func close() {
        BluetoothPipe.onMain {
            _ = channel?.close()
            channel = nil
            _ = device.closeConnection()
        }
        inbox.close()
    }

    // MARK: IOBluetoothRFCOMMChannelDelegate (main thread)

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        openResult = error
        opened.signal()
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let p = dataPointer, dataLength > 0 else { return }
        inbox.push(Array(UnsafeRawBufferPointer(start: p, count: dataLength)))
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        inbox.close()
    }

    // MARK: Helpers

    private static func onMain<T>(_ work: () throws -> T) rethrows -> T {
        if Thread.isMainThread { return try work() }
        return try DispatchQueue.main.sync(execute: work)
    }
}

/// IOReturn values (the C macros don't all import into Swift).
enum IOStatus {
    static let success: IOReturn = 0
    static let error = IOReturn(bitPattern: 0xE000_02BC)
    static let notOpen = IOReturn(bitPattern: 0xE000_02CD)
    static func describe(_ r: IOReturn) -> String { String(format: "0x%08x", UInt32(bitPattern: r)) }
}

/// Paired Bluetooth devices. Pair the printer once in System Settings →
/// Bluetooth; this app never scans or pairs on its own.
enum BluetoothDirectory {
    struct Entry: Hashable {
        let address: String
        let name: String
        let likelyPrinter: Bool
    }

    static func pairedDevices() -> [Entry] {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return devices.compactMap { d in
            guard let addr = d.addressString else { return nil }
            let name = d.name ?? addr
            return Entry(address: addr, name: name,
                         likelyPrinter: PrinterModels.looksLikePrinter(bluetoothName: name))
        }
        .sorted { ($0.likelyPrinter ? 0 : 1, $0.name) < ($1.likelyPrinter ? 0 : 1, $1.name) }
    }
}
