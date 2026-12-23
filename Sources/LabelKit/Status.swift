import Foundation

/// Printer status registers (MSTA / FSTA). Same bit layout on both
/// transports; Bluetooth carries them at frame byte 14, USB at byte 1.
public struct PrinterStatus: Equatable, Sendable {
    public var bufferFull = false
    public var labelReadError = false
    public var labelEnd = false
    public var labelModeError = false
    public var ribbonReadError = false
    public var ribbonEnd = false
    public var lowBattery = false
    public var deviceBusy = false
    public var headTooHot = false
    public var coverOpen = false
    public var usbInserted = false
    public var printing = false
    public var labelNotInstalled = false
    public var printCount: UInt16 = 0
    /// Raw MSTA low/high, FSTA low/high, for bits nobody has named yet.
    public var registers: [UInt8] = [0, 0, 0, 0]

    public init() {}

    /// Decode the 6-byte status block at the start of `regs`.
    public init?(registers regs: ArraySlice<UInt8>) {
        guard regs.count >= 6 else { return nil }
        let r = Array(regs.prefix(6))
        let (b0, b1, b2, b3) = (r[0], r[1], r[2], r[3])
        bufferFull = b0 & 0x01 != 0
        labelReadError = b0 & 0x02 != 0
        labelEnd = b0 & 0x04 != 0
        labelModeError = b0 & 0x08 != 0
        ribbonReadError = b0 & 0x10 != 0
        ribbonEnd = b0 & 0x20 != 0
        lowBattery = b0 & 0x40 != 0
        deviceBusy = b1 & 0x04 != 0
        headTooHot = b1 & 0x08 != 0
        coverOpen = b2 & 0x08 != 0
        usbInserted = b2 & 0x10 != 0
        printing = b2 & 0x40 != 0
        labelNotInstalled = b3 & 0x01 != 0
        printCount = UInt16(r[4]) | (UInt16(r[5]) << 8)
        registers = [b0, b1, b2, b3]
    }

    /// Error flags that stop a print, in display order.
    ///
    /// The T50 family prints direct-thermal with no ribbon, but a T50M Pro
    /// raises the "ribbon read error" bit (MSTA 0x10) when the label roll
    /// isn't seated properly: its RFID still reads, yet the firmware accepts
    /// a job and silently prints nothing. Reseating the roll clears it.
    public var errors: [String] {
        var e: [String] = []
        if labelReadError { e.append("label not recognised (RFID read error)") }
        if labelEnd { e.append("label roll empty") }
        if labelModeError { e.append("label type mismatch") }
        if ribbonReadError { e.append("label roll not loaded correctly: open the lid and reseat it") }
        if ribbonEnd { e.append("ribbon empty") }
        if coverOpen { e.append("cover open") }
        if headTooHot { e.append("printhead too hot") }
        if labelNotInstalled { e.append("no label roll installed") }
        return e
    }

    public var hasError: Bool { !errors.isEmpty }

    public var summary: String {
        var flags: [String] = []
        if printing { flags.append("printing") }
        if deviceBusy { flags.append("busy") }
        if bufferFull { flags.append("buf_full") }
        if lowBattery { flags.append("low_batt") }
        if usbInserted { flags.append("usb") }
        flags += errors
        let regs = registers.map { String(format: "%02x", $0) }.joined(separator: " ")
        return "[\(flags.isEmpty ? "-" : flags.joined(separator: ","))] count=\(printCount) regs=\(regs)"
    }
}

/// The loaded label roll, as reported by RETURN_MAT.
public struct MaterialInfo: Equatable, Sendable {
    public var uuid: String
    public var code: String
    public var serialCounter: UInt16
    public var labelType: UInt8
    public var widthMM: UInt8
    public var heightMM: UInt8
    public var gapMM: UInt8
    public var remaining: UInt32?
    public var deviceSerial: String?

    /// Decode the transport-independent material payload:
    ///
    ///     [0..6] RFID UID  [7..14] code  [15..16] SN LE  [17] type
    ///     [18] width mm  [19] height mm  [20] gap mm  [21..24] remaining LE
    init?(payload p: [UInt8], deviceSerial: String?) {
        guard p.count >= 21 else { return nil }
        uuid = hexUpper(p[0..<7])
        code = hexUpper(p[7..<15])
        serialCounter = p.le16(at: 15)
        labelType = p[17]
        widthMM = p[18]
        heightMM = p[19]
        gapMM = p[20]
        remaining = p.count >= 25 ? p.le32(at: 21) : nil
        self.deviceSerial = deviceSerial
    }
}

func hexUpper(_ bytes: ArraySlice<UInt8>) -> String {
    bytes.map { String(format: "%02X", $0) }.joined()
}

/// Text before the first NUL, or nil if empty.
func nulTerminatedString(_ bytes: ArraySlice<UInt8>) -> String? {
    let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
    guard end > bytes.startIndex else { return nil }
    return String(decoding: bytes[bytes.startIndex..<end], as: UTF8.self)
}

/// Response parsing for the Bluetooth (`7E 5A`) framing.
public enum BTResponse {
    static let statusOffset = 14
    static let headerLen = 22
    static let deviceNamePrefix = 18

    static func header(_ d: [UInt8], minLength: Int, cmd: Command) -> Bool {
        d.count >= Swift.max(minLength, Wire.commandOffset + 1)
            && d[0] == Wire.magic1 && d[1] == Wire.magic2
            && d[Wire.commandOffset] == cmd.rawValue
    }

    public static func validate(_ d: [UInt8], _ cmd: Command) -> Bool {
        header(d, minLength: Wire.commandOffset + 1, cmd: cmd)
    }

    public static func status(_ d: [UInt8]) -> PrinterStatus? {
        guard header(d, minLength: statusOffset + 6, cmd: .inquiryStatus) else { return nil }
        return PrinterStatus(registers: d[statusOffset...])
    }

    public static func material(_ d: [UInt8]) -> MaterialInfo? {
        guard header(d, minLength: headerLen, cmd: .returnMaterial) else { return nil }
        return MaterialInfo(payload: Array(d[headerLen...]), deviceSerial: nil)
    }

    public static func deviceName(_ d: [UInt8]) -> String? {
        guard header(d, minLength: headerLen + 1, cmd: .readDeviceName) else { return nil }
        let payloadLen = Int(d.le16(at: 2))
        let dataLen = payloadLen - deviceNamePrefix
        guard dataLen > 0, dataLen <= d.count - headerLen else { return nil }
        return nulTerminatedString(d[headerLen..<(headerLen + dataLen)])
    }
}

/// Response parsing for USB HID. Replies don't echo the command byte; status
/// is a fixed 8-byte report, material a 64-byte one.
public enum USBResponse {
    static let deviceSerialOffset = 40

    public static func status(_ d: [UInt8]) -> PrinterStatus? {
        guard d.count >= 7 else { return nil }
        return PrinterStatus(registers: d[1...])
    }

    public static func material(_ d: [UInt8]) -> MaterialInfo? {
        guard d.count > 1 else { return nil }
        let serial = d.count > deviceSerialOffset ? nulTerminatedString(d[deviceSerialOffset...]) : nil
        return MaterialInfo(payload: Array(d[1...]), deviceSerial: serial)
    }
}
