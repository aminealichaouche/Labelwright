import Foundation
import IOKit
import IOKit.hid
import LabelKit

/// USB HID link (vendor ID 0x1820). 64-byte reports, no report IDs.
final class USBPipe: ReportPipe {
    let inbox = Inbox()
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    private var isOpen = false

    init(device: IOHIDDevice) throws {
        self.device = device
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == IOStatus.success else {
            throw LabelError.transport("couldn't open the USB printer (\(IOStatus.describe(r)))")
        }
        isOpen = true
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 256, { ctx, _, _, _, _, report, length in
            guard let ctx else { return }
            let pipe = Unmanaged<USBPipe>.fromOpaque(ctx).takeUnretainedValue()
            pipe.inbox.push(Array(UnsafeBufferPointer(start: report, count: length)))
        }, ctx)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    func writeReport(_ bytes: [UInt8]) throws {
        var report = [UInt8](repeating: 0, count: Wire.hidReportSize)
        report.replaceSubrange(0..<min(bytes.count, report.count), with: bytes.prefix(report.count))
        let r = report.withUnsafeBufferPointer { p in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, p.baseAddress!, p.count)
        }
        guard r == IOStatus.success else {
            throw LabelError.transport("USB write failed (\(IOStatus.describe(r)))")
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        inbox.close()
    }

    deinit {
        close()
        buffer.deallocate()
    }
}

/// Supvan printers currently plugged in over USB.
enum USBDirectory {
    struct Entry {
        let id: String
        let name: String
        let family: PrinterFamily
        let device: IOHIDDevice
    }

    static func connectedPrinters() -> [Entry] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match = [kIOHIDVendorIDKey: PrinterModels.usbVendorID] as CFDictionary
        IOHIDManagerSetDeviceMatching(manager, match)
        guard let set = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }

        var seen = Set<String>()
        return set.compactMap { dev -> Entry? in
            let pid = IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int ?? 0
            let maxOut = IOHIDDeviceGetProperty(dev, kIOHIDMaxOutputReportSizeKey as CFString) as? Int ?? 0
            guard maxOut >= Wire.hidReportSize else { return nil }  // skip non-printer interfaces
            let serial = IOHIDDeviceGetProperty(dev, kIOHIDSerialNumberKey as CFString) as? String ?? ""
            let location = IOHIDDeviceGetProperty(dev, kIOHIDLocationIDKey as CFString) as? Int ?? 0
            let id = "usb-\(String(pid, radix: 16))-\(serial)-\(location)"
            guard seen.insert(id).inserted else { return nil }
            let (model, family) = PrinterModels.usbProducts[pid]
                ?? ((IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String) ?? "Supvan printer",
                    PrinterModels.t50)
            return Entry(id: id, name: "\(model) (USB)", family: family, device: dev)
        }
        .sorted { $0.name < $1.name }
    }
}
