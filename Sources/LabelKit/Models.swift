import Foundation

/// A printer family: head geometry and the label sizes it takes.
public struct PrinterFamily: Hashable, Sendable {
    public let name: String
    public let dotsPerMM: Int
    public let headDots: Int
    public let mediaMM: [LabelSize]

    public var headWidthMM: Double { Double(headDots) / Double(dotsPerMM) }
}

/// Width is across the printhead, height along the feed.
public struct LabelSize: Hashable, Codable, Sendable, CustomStringConvertible {
    public var widthMM: Int
    public var heightMM: Int
    public init(_ w: Int, _ h: Int) { widthMM = w; heightMM = h }
    public var description: String { "\(widthMM) × \(heightMM) mm" }
}

public enum PrinterModels {
    /// The family this app is built and tested around (T50M / T50M Pro /
    /// Katasymbol T50 and the Bluetooth-only E10–E16 on the same driver).
    public static let t50 = PrinterFamily(
        name: "T50 series", dotsPerMM: 8, headDots: 384,
        mediaMM: [LabelSize(40, 30), LabelSize(40, 40), LabelSize(40, 50), LabelSize(40, 60),
                  LabelSize(40, 70), LabelSize(40, 80), LabelSize(30, 15), LabelSize(30, 20),
                  LabelSize(30, 30), LabelSize(30, 40), LabelSize(48, 30), LabelSize(48, 45),
                  LabelSize(48, 70), LabelSize(25, 25), LabelSize(50, 30)])

    /// T80: wider head. Same protocol; untested here.
    public static let t80 = PrinterFamily(
        name: "T80 series", dotsPerMM: 8, headDots: 568,
        mediaMM: t50.mediaMM + [LabelSize(60, 30), LabelSize(60, 40), LabelSize(70, 40), LabelSize(72, 45)])

    public static let usbVendorID = 0x1820

    /// USB product IDs → (model name, family).
    public static let usbProducts: [Int: (String, PrinterFamily)] = [
        0x2072: ("T50M", t50), 0x2073: ("T50M Pro", t50), 0x2074: ("T50M Plus", t50),
        0x2076: ("T50s", t50), 0x2077: ("T50s Pro", t50),
        0x2075: ("T80M", t80), 0x207A: ("T80M Pro", t80),
    ]

    /// Bluetooth names these printers advertise: either a model-ish name
    /// (T50…, E10…, Katasymbol…) or the unit serial (e.g. T0117A2410211517).
    public static func looksLikePrinter(bluetoothName name: String) -> Bool {
        let n = name.uppercased()
        if n.contains("KATASYMBOL") || n.contains("SUPVAN") { return true }
        return n.range(of: #"^[TGEDK]\d{2}"#, options: .regularExpression) != nil
    }

    public static func family(forBluetoothName name: String) -> PrinterFamily {
        name.uppercased().hasPrefix("T80") ? t80 : t50
    }
}
