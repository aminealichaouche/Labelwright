import LabelKit
import LabelwrightCore
import SwiftUI

/// Everything about the printer: state, roll, nearby printers, help.
/// Searching runs only while this screen is open, and nothing connects
/// until a printer is tapped.
struct PrinterSheet: View {
    @EnvironmentObject private var printer: PrinterModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    stateRow
                    if printer.isConnected {
                        if let m = printer.material, m.widthMM > 0 {
                            LabeledContent("Labels loaded", value: "\(m.widthMM) × \(m.heightMM) mm")
                            if let left = m.remaining { LabeledContent("Labels left", value: "\(left)") }
                        }
                        if let s = printer.status {
                            ForEach(s.errors, id: \.self) { e in
                                Label(e.prefix(1).uppercased() + e.dropFirst(), systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                            if s.lowBattery {
                                Label("Battery low: charge the printer", systemImage: "battery.25")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }

                if printer.isConnected {
                    Section {
                        Button { printer.feed() } label: { Label("Feed one blank label", systemImage: "arrow.down.to.line") }
                        Button { printer.refreshStatus() } label: { Label("Check printer again", systemImage: "arrow.clockwise") }
                        Button(role: .destructive) { printer.disconnect() } label: {
                            Label("Disconnect", systemImage: "xmark.circle")
                        }
                    } footer: {
                        Text("Disconnect lets another phone use the printer.")
                    }
                    .disabled(printer.busy)
                }

                if canSearch {
                    Section {
                        ForEach(printer.found) { p in row(p) }
                        if printer.scanning {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(printer.found.isEmpty ? "Looking for printers…" : "Still looking…")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Printers nearby")
                    } footer: {
                        Text("Tap a printer to connect. Printers are named after their serial number, printed underneath.")
                    }
                }

                Section("If something's not working") {
                    Tip(icon: "power", text: "Switch the printer on and wait a few seconds for it to appear above.")
                    Tip(icon: "iphone.gen3.radiowaves.left.and.right", text: "The printer talks to one device at a time. Disconnect other phones or close the Katasymbol app.")
                    Tip(icon: "rectangle.portrait.and.arrow.forward", text: "Open the lid and seat the roll firmly, with the end coming out of the slot. Close the lid until it clicks.")
                }

                Section {
                    DisclosureGroup("Connection log") {
                        Text(printer.log.suffix(80).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } footer: {
                    Text("Labelwright works entirely on this iPhone. It has no account, no internet access of its own, and sends nothing anywhere.")
                }
            }
            .navigationTitle("Printer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { if canSearch { printer.startSearching() } }
        .onDisappear { printer.stopSearching() }
        .onChange(of: printer.phase) { _, _ in
            // Search again if Bluetooth comes back while this screen is open.
            if canSearch { printer.startSearching() }
        }
    }

    private var canSearch: Bool {
        switch printer.phase {
        case .bluetoothOff, .unauthorized, .unsupported, .starting: false
        default: true
        }
    }

    private func row(_ p: DiscoveredPrinter) -> some View {
        let isThis = printer.connectedID == p.id
        let connectingThis: Bool = { if case .connecting(let n) = printer.phase { return n == p.name } else { return false } }()
        return Button { printer.connect(p) } label: {
            HStack(spacing: 12) {
                Image(systemName: "printer.fill").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).foregroundStyle(.primary)
                    if printer.lastUsedID == p.id, !isThis {
                        Text("Last used").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isThis {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.green)
                } else if connectingThis {
                    ProgressView()
                } else {
                    Text("Connect").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                }
            }
        }
        .disabled(isThis || printer.busy || connectingThis)
    }

    @ViewBuilder private var stateRow: some View {
        switch printer.phase {
        case .connected(let name):
            Label { Text("Connected to \(name)") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        case .connecting(let name):
            HStack {
                Label { Text("Connecting to \(name)…") } icon: { ProgressView() }
                Spacer()
                Button("Cancel") { printer.cancelConnecting() }
                    .buttonStyle(.borderless)
            }
        case .notConnected, .starting:
            Label("Not connected. Choose your printer below.", systemImage: "printer")
                .foregroundStyle(.secondary)
        case .bluetoothOff:
            Label("Bluetooth is off. Turn it on in Control Center.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .unauthorized:
            VStack(alignment: .leading, spacing: 8) {
                Label("Labelwright needs Bluetooth permission to reach the printer.", systemImage: "lock.fill")
                    .foregroundStyle(.red)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        case .unsupported:
            Label("This device doesn't support Bluetooth LE.", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }
}

private struct Tip: View {
    let icon: String
    let text: String
    var body: some View {
        Label { Text(text).font(.subheadline) } icon: { Image(systemName: icon).foregroundStyle(.tint) }
    }
}
