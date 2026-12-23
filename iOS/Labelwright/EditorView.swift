import LabelKit
import LabelwrightCore
import SwiftUI

/// The whole app on one screen: preview, text, tools, print.
struct EditorView: View {
    @EnvironmentObject private var printer: PrinterModel
    @EnvironmentObject private var store: DesignStore
    @State private var tool: Tool = .text
    @State private var showPrinter = false
    @State private var showRecents = false
    @FocusState private var editingText: Bool
    @State private var keyboardUp = false

    enum Tool: String, CaseIterable, Identifiable {
        case text = "Text", qr = "QR", image = "Image", layout = "Layout"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .text: "textformat"
            case .qr: "qrcode"
            case .image: "photo"
            case .layout: "rectangle.dashed"
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabelPreview(design: store.design, material: printer.material)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .listRowBackground(Color.clear)
                    if let problem = printer.status?.errors.first {
                        ProblemBanner(text: problem.prefix(1).uppercased() + problem.dropFirst())
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                }

                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        TextField(store.design.dateLine ? "What's in it?" : "Type your label",
                                  text: $store.design.text, axis: .vertical)
                            .font(.title3)
                            .lineLimit(1...6)
                            .focused($editingText)
                            .submitLabel(.return)
                        if !store.design.text.isEmpty {
                            Button {
                                store.design.text = ""
                                editingText = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title2)
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 44, minHeight: 30)   // easy to hit
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear text")
                        }
                    }
                }

                Section {
                    Picker("Tool", selection: $tool) {
                        ForEach(Tool.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                switch tool {
                case .text: TextPanel(design: $store.design)
                case .qr: QRPanel(design: $store.design)
                case .image: ImagePanel(design: $store.design)
                case .layout: LayoutPanel(design: $store.design, sizes: sizes, detected: printer.material)
                }
            }
            .listSectionSpacing(.compact)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Labelwright")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button { startNew(withDate: true) } label: {
                            Label("New label with date", systemImage: "calendar")
                        }
                        Button { startNew(withDate: false) } label: {
                            Label("New blank label", systemImage: "square.and.pencil")
                        }
                        Divider()
                        Button { showRecents = true } label: { Label("Recent labels", systemImage: "clock") }
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New label")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PrinterChip(phase: printer.phase, hasProblem: printer.status?.hasError == true) { showPrinter = true }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { hideKeyboard() }.bold()
                }
            }
            .safeAreaInset(edge: .bottom) {
                // Hidden while typing so it doesn't ride on top of the
                // keyboard; "Done" on the keyboard brings it back.
                if !keyboardUp {
                    PrintBar(copies: $store.design.copies, showPrinter: $showPrinter) {
                        editingText = false
                        let design = store.design
                        printer.print(design) { store.remember(design) }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardUp = false
            }
            .sheet(isPresented: $showPrinter) { PrinterSheet() }
            .sheet(isPresented: $showRecents) {
                RecentsView { picked in
                    store.design = picked
                    showRecents = false
                }
            }
            .overlay(alignment: .top) { NoticeToast(notice: $printer.notice) }
        }
        .onChange(of: printer.material) { _, m in
            // The roll knows its own size: follow it.
            guard let m, m.widthMM > 0, m.heightMM > 0 else { return }
            store.design.size = LabelSize(Int(m.widthMM), Int(m.heightMM))
        }
    }

    /// Start a new label and put the cursor straight in the text box.
    private func startNew(withDate: Bool) {
        tool = .text
        store.newLabel(withDate: withDate)
        editingText = true
    }

    /// Close the keyboard whichever box is being typed in (label or QR).
    private func hideKeyboard() {
        editingText = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var sizes: [LabelSize] {
        var s = printer.family.mediaMM
        if !s.contains(store.design.size) { s.insert(store.design.size, at: 0) }
        return s
    }
}

// MARK: - Preview

/// The label exactly as it will print: every dot, on a white label.
struct LabelPreview: View {
    let design: LabelDesign
    let material: MaterialInfo?

    var body: some View {
        let bmp = LabelRenderer.render(design)
        VStack(spacing: 8) {
            Image(decorative: LabelRenderer.previewImage(bmp), scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(CGFloat(bmp.width) / CGFloat(bmp.height), contentMode: .fit)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .frame(maxHeight: 240)
                .padding(.horizontal, 24)
                .accessibilityLabel("Label preview: \(design.text)")
            Text(caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var caption: String {
        var parts = ["\(design.size.widthMM) × \(design.size.heightMM) mm"]
        if let left = material?.remaining, material?.widthMM ?? 0 > 0 { parts.append("\(left) labels left") }
        return parts.joined(separator: " · ")
    }
}

struct ProblemBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.orange)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Printer chip

struct PrinterChip: View {
    let phase: PrinterModel.Phase
    let hasProblem: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Printer: \(title)")
    }

    private var title: String {
        switch phase {
        case .connected: hasProblem ? "Check printer" : "Ready"
        case .connecting: "Connecting…"
        case .notConnected, .starting: "Not connected"
        case .bluetoothOff: "Bluetooth off"
        case .unauthorized: "No permission"
        case .unsupported: "No Bluetooth"
        }
    }

    private var color: Color {
        switch phase {
        case .connected: hasProblem ? .orange : .green
        case .connecting: .yellow
        case .notConnected, .starting: .gray
        default: .red
        }
    }
}

// MARK: - Print bar

struct PrintBar: View {
    @EnvironmentObject private var printer: PrinterModel
    @Binding var copies: Int
    @Binding var showPrinter: Bool
    let print: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CopiesControl(copies: $copies)
            Button {
                if printer.isConnected { print() } else { showPrinter = true }
            } label: {
                HStack(spacing: 8) {
                    if printer.printing {
                        ProgressView().tint(.white)
                        Text(progressText)
                    } else if printer.isConnected {
                        Image(systemName: "printer.fill")
                        Text(copies == 1 ? "Print" : "Print \(copies)")
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                        Text("Connect printer")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(printer.busy)
        }
        .padding(.horizontal)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    private var progressText: String {
        guard let p = printer.progress, p > 0 else { return "Printing…" }
        return "Printing \(Int(p * 100))%"
    }
}

struct CopiesControl: View {
    @Binding var copies: Int
    var body: some View {
        HStack(spacing: 0) {
            Button { copies = max(1, copies - 1) } label: {
                Image(systemName: "minus").frame(width: 36, height: 50)
            }
            .disabled(copies <= 1)
            .accessibilityLabel("Fewer copies")
            Text("\(copies)")
                .font(.headline.monospacedDigit())
                .frame(minWidth: 24)
                .accessibilityLabel("\(copies) copies")
            Button { copies = min(99, copies + 1) } label: {
                Image(systemName: "plus").frame(width: 36, height: 50)
            }
            .disabled(copies >= 99)
            .accessibilityLabel("More copies")
        }
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Notice toast

struct NoticeToast: View {
    @Binding var notice: PrinterModel.Notice?

    var body: some View {
        if let n = notice {
            Label(n.text, systemImage: n.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(n.isError ? Color.red : Color.green)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .padding(.horizontal)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { notice = nil }
                .task(id: n.id) {
                    try? await Task.sleep(for: .seconds(n.isError ? 6 : 2.5))
                    withAnimation { if notice?.id == n.id { notice = nil } }
                }
        }
    }
}
