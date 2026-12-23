import AppKit
import ImageIO
import LabelKit
import LabelwrightCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var session = PrinterSession()
    @State private var design = LabelDesign()
    @State private var showLog = false
    private let fontFamilies = NSFontManager.shared.availableFontFamilies

    var body: some View {
        HSplitView {
            controls
                .frame(minWidth: 320, idealWidth: 340, maxWidth: 420)
            VStack(spacing: 0) {
                printerBar
                Divider()
                preview
                if showLog { logView }
            }
            .frame(minWidth: 460)
        }
        .frame(minWidth: 860, minHeight: 560)
        .onAppear { session.refreshDevices() }
        .onChange(of: session.material) { m in
            guard let m, m.widthMM > 0, m.heightMM > 0 else { return }
            design.size = LabelSize(Int(m.widthMM), Int(m.heightMM))
        }
    }

    // MARK: Printer bar

    private var printerBar: some View {
        HStack(spacing: 10) {
            Picker("Printer", selection: $session.selectedID) {
                Text("Choose a printer").tag(String?.none)
                ForEach(session.available) { p in
                    Text(p.likelyPrinter ? p.name : "\(p.name) (not recognised)").tag(Optional(p.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)

            Button { session.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }
                .help("Rescan USB and paired Bluetooth devices")

            if session.connected == nil {
                Button("Connect") { session.connect() }
                    .disabled(session.selectedID == nil || session.busy)
            } else {
                Button("Disconnect") { session.disconnect() }.disabled(session.busy)
            }
            Spacer()
            statusBadge
        }
        .padding(10)
    }

    @ViewBuilder private var statusBadge: some View {
        if let p = session.progress {
            ProgressView(value: p).frame(width: 120)
        } else if session.busy {
            ProgressView().controlSize(.small)
        }
        if let c = session.connected {
            VStack(alignment: .trailing, spacing: 2) {
                Text(c.name).font(.callout.weight(.semibold))
                Text(statusLine).font(.caption).foregroundStyle(session.status?.hasError == true ? Color.red : Color.secondary)
            }
        } else {
            Text("Not connected").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var statusLine: String {
        var parts: [String] = []
        if let m = session.material, m.widthMM > 0 {
            parts.append("\(m.widthMM)×\(m.heightMM) mm")
            if let r = m.remaining { parts.append("\(r) left") }
        }
        if let s = session.status {
            parts += s.errors
            if s.lowBattery { parts.append("battery low") }
        }
        return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
    }

    // MARK: Preview

    private var preview: some View {
        let bmp = LabelRenderer.render(design)
        return VStack(spacing: 12) {
            Spacer(minLength: 8)
            GeometryReader { geo in
                let scale = max(1, min(geo.size.width / CGFloat(bmp.width), geo.size.height / CGFloat(bmp.height)))
                Image(decorative: LabelRenderer.previewImage(bmp), scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: CGFloat(bmp.width) * scale, height: CGFloat(bmp.height) * scale)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(radius: 3, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            Text("\(design.size.description) · \(bmp.width)×\(bmp.height) dots · exact 1-bit preview")
                .font(.caption).foregroundStyle(.secondary)
            if !session.message.isEmpty {
                Text(session.message).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            HStack {
                Button("Feed") { session.feed() }
                    .disabled(session.connected == nil || session.busy)
                Button("Status") { session.refreshStatus() }
                    .disabled(session.connected == nil || session.busy)
                Toggle("Log", isOn: $showLog).toggleStyle(.button)
                Spacer()
                Stepper("Copies: \(design.copies)", value: $design.copies, in: 1...99)
                    .fixedSize()
                Button {
                    session.print(design)
                } label: {
                    Label("Print", systemImage: "printer.fill").padding(.horizontal, 8)
                }
                .fixedSize()
                .keyboardShortcut("p", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(session.connected == nil || session.busy)
            }
            .padding([.horizontal, .bottom], 14)
        }
    }

    private var logView: some View {
        ScrollView {
            Text(session.log.joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(height: 140)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: Controls

    private var controls: some View {
        Form {
            Section("Label") {
                Picker("Size", selection: $design.size) {
                    ForEach(sizes, id: \.self) { Text($0.description).tag($0) }
                }
                Toggle("Content runs along the label", isOn: $design.alongFeed)
                Slider(value: $design.marginMM, in: 0...6, step: 0.5) { Text("Margin \(design.marginMM, specifier: "%.1f") mm") }
                Toggle("Border", isOn: $design.border)
                Toggle("Invert (white on black)", isOn: $design.invert)
            }
            Section("Text") {
                TextEditor(text: $design.text)
                    .font(.body)
                    .frame(minHeight: 70)
                Picker("Font", selection: $design.fontFamily) {
                    ForEach(fontFamilies, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Bold", isOn: $design.bold)
                Toggle("Today's date at the bottom (\(LabelRenderer.dateText()))", isOn: $design.dateLine)
                Picker("Align", selection: $design.align) {
                    ForEach(LabelDesign.Align.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Fit text to label", isOn: $design.autoFit)
                if !design.autoFit {
                    Slider(value: $design.fontSize, in: 6...120, step: 1) { Text("Size \(Int(design.fontSize)) pt") }
                }
            }
            Section("QR code") {
                Picker("Placement", selection: $design.qrPlacement) {
                    ForEach(LabelDesign.QRPlacement.allCases) { Text($0.rawValue).tag($0) }
                }
                if design.qrPlacement != .none {
                    TextField("QR contents (text or URL)", text: $design.qrText)
                }
            }
            Section("Image") {
                HStack {
                    Button(design.image == nil ? "Choose image…" : "Replace…") { pickImage() }
                    if design.image != nil { Button("Remove") { design.image = nil } }
                }
                if design.image != nil {
                    Picker("Style", selection: $design.imageMode) {
                        ForEach(LabelDesign.ImageMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if design.imageMode == .threshold {
                        Slider(value: $design.imageThreshold, in: 0.1...0.9) { Text("Threshold") }
                    }
                }
            }
            Section("Print") {
                Stepper("Darkness: \(design.density)", value: $design.density, in: 0...15)
                Toggle("Rotate 180° (if labels print upside down)", isOn: $design.flip180)
            }
            Section {
                Text("Offline by design: this app has no network access and sends nothing anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var sizes: [LabelSize] {
        var s = session.family.mediaMM
        if !s.contains(design.size) { s.insert(design.size, at: 0) }
        return s
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let img = LabelImage(data: data) else { return }
        design.image = img
    }
}
