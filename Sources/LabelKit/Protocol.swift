// Wire protocol constants and command framing.
//
// Protocol notes come from the MIT-licensed supvan-cups project
// (github.com/heeen/supvan-cups, docs/PROTOCOL.md), which reverse-engineered
// the vendor Android app. This is an independent Swift implementation.

import Foundation

public enum Wire {
    // Bluetooth (SPP) framing
    public static let magic1: UInt8 = 0x7E
    public static let magic2: UInt8 = 0x5A
    static let protoID: UInt8 = 0x10
    static let protoVer: UInt8 = 0x01
    static let markerAA: UInt8 = 0xAA
    static let dataType: UInt8 = 0x02
    /// Byte 11 of every command frame; the vendor always sets 1.
    static let cmdFlags: UInt8 = 0x01
    static let frameHeaderLen = 4
    public static let commandFrameLen = 16
    /// Where frames in both directions carry the command byte.
    public static let commandOffset = 7

    // USB HID framing
    static let usbMagic1: UInt8 = 0xC0
    static let usbMagic2: UInt8 = 0x40
    public static let hidReportSize = 64
}

/// Command opcodes. Only the ones this app drives are listed; the reference
/// project documents ~60 more, most unimplemented in firmware. Opcodes in
/// 0xC0–0xEF are firmware-update territory and are deliberately absent.
public enum Command: UInt8 {
    case bufFull = 0x10
    case inquiryStatus = 0x11
    case checkDevice = 0x12
    case startPrint = 0x13
    case stopPrint = 0x14
    case readDeviceName = 0x16
    case readRevision = 0x17
    case paperSkip = 0x2E
    case returnMaterial = 0x30
    case nextZippedBulk = 0x5C
}

/// The protocol checksum: byte sum truncated to 16 bits.
@inlinable
public func checksum16<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
    bytes.reduce(UInt16(0)) { $0 &+ UInt16($1) }
}

extension Array where Element == UInt8 {
    mutating func putLE16(_ v: UInt16, at i: Int) {
        self[i] = UInt8(v & 0xFF)
        self[i + 1] = UInt8(v >> 8)
    }
    func le16(at i: Int) -> UInt16 {
        UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func le32(at i: Int) -> UInt32 {
        UInt32(self[i]) | (UInt32(self[i + 1]) << 8)
            | (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
}

public enum Frames {
    /// 16-byte Bluetooth command frame.
    ///
    ///     [0] 7E [1] 5A [2..3] len=12 LE [4] 10 [5] 01 [6] AA [7] CMD
    ///     [8..9] checksum LE of bytes 10..15
    ///     [10] 00 [11] 01 [12..13] param1 LE [14..15] param2 LE
    public static func command(_ cmd: UInt8, _ param1: UInt16, _ param2: UInt16 = 0) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: Wire.commandFrameLen)
        p[0] = Wire.magic1
        p[1] = Wire.magic2
        p.putLE16(UInt16(Wire.commandFrameLen - Wire.frameHeaderLen), at: 2)
        p[4] = Wire.protoID
        p[5] = Wire.protoVer
        p[6] = Wire.markerAA
        p[Wire.commandOffset] = cmd
        p[11] = Wire.cmdFlags
        p.putLE16(param1, at: 12)
        p.putLE16(param2, at: 14)
        p.putLE16(checksum16(p[10...]), at: 8)
        return p
    }

    /// Total length of a `7E 5A` frame from its header, or nil if `bytes`
    /// doesn't (yet) hold one.
    public static func frameLength(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4, bytes[0] == Wire.magic1, bytes[1] == Wire.magic2 else { return nil }
        return Int(bytes.le16(at: 2)) + Wire.frameHeaderLen
    }

    /// 8-byte USB HID command. Parameter is BIG-endian here (unlike BT).
    public static func usbCommand(_ cmd: UInt8, _ param: UInt16) -> [UInt8] {
        [Wire.usbMagic1, Wire.usbMagic2, UInt8(param >> 8), UInt8(param & 0xFF), cmd, 0x00, 0x08, 0x00]
    }

    /// 10-byte USB HID command with a second big-endian parameter.
    public static func usbCommand(_ cmd: UInt8, _ param1: UInt16, _ param2: UInt16) -> [UInt8] {
        usbCommand(cmd, param1) + [UInt8(param2 >> 8), UInt8(param2 & 0xFF)]
    }

    // MARK: Bluetooth data frames

    public static let dataPayloadSize = 500
    static let dataPacketLen = 6 + dataPayloadSize
    public static let dataFrameLen = 512

    /// Split compressed print data into 512-byte transfer frames:
    /// `7E 5A FC 01 10 02` + an `AA BB` packet
    /// (`[2..3]` checksum of bytes 4.., `[4]` index, `[5]` total, `[6..]` 500 B payload).
    public static func dataFrames(_ payload: [UInt8]) throws -> [[UInt8]] {
        let total = (payload.count + dataPayloadSize - 1) / dataPayloadSize
        guard total <= 255 else {
            throw LabelError.invalidParameter("\(payload.count) bytes need more than 255 data packets")
        }
        var frames: [[UInt8]] = []
        frames.reserveCapacity(total)
        for i in 0..<total {
            let start = i * dataPayloadSize
            let end = Swift.min(start + dataPayloadSize, payload.count)
            var pkt = [UInt8](repeating: 0, count: dataPacketLen)
            pkt[0] = 0xAA
            pkt[1] = 0xBB
            pkt[4] = UInt8(i)
            pkt[5] = UInt8(total)
            pkt.replaceSubrange(6..<(6 + end - start), with: payload[start..<end])
            pkt.putLE16(checksum16(pkt[4...]), at: 2)

            var frame = [UInt8](repeating: 0, count: dataFrameLen)
            frame[0] = Wire.magic1
            frame[1] = Wire.magic2
            frame.putLE16(UInt16(dataFrameLen - Wire.frameHeaderLen), at: 2)
            frame[4] = Wire.protoID
            frame[5] = Wire.dataType
            frame.replaceSubrange(6..<dataFrameLen, with: pkt)
            frames.append(frame)
        }
        return frames
    }
}

public enum LabelError: Error, LocalizedError, Equatable {
    case invalidParameter(String)
    case invalidResponse(String)
    case printerError(String)
    case timeout(String)
    case compression(String)
    case transport(String)
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .invalidParameter(let s): return "Invalid parameter: \(s)"
        case .invalidResponse(let s): return "Unexpected printer response: \(s)"
        case .printerError(let s): return "Printer reports: \(s)"
        case .timeout(let s): return "Timed out waiting for \(s)"
        case .compression(let s): return "Compression failed: \(s)"
        case .transport(let s): return "Connection problem: \(s)"
        case .notConnected: return "No printer connected"
        }
    }
}
