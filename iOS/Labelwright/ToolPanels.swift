import LabelKit
import LabelwrightCore
import PhotosUI
import SwiftUI

// MARK: - Text

struct TextPanel: View {
    @Binding var design: LabelDesign

    var body: some View {
        Section {
            Toggle(isOn: $design.dateLine.animation()) {
                Label("Today's date at the bottom", systemImage: "calendar")
            }
        } footer: {
            if design.dateLine {
                Text("Prints the day you print it, like \(LabelRenderer.dateText()). Reprinting from Recent labels uses that day's date.")
            } else {
                Text("Handy for food: adds the date each label is printed.")
            }
        }

        Section {
            NavigationLink {
                FontList(selection: $design.fontFamily)
            } label: {
                LabeledContent("Font") {
                    Text(design.fontFamily).font(.custom(design.fontFamily, size: 17))
                }
            }
            Toggle("Bold", isOn: $design.bold)
            LabeledContent("Alignment") {
                Picker("Alignment", selection: $design.align) {
                    Image(systemName: "text.alignleft").tag(LabelDesign.Align.leading)
                    Image(systemName: "text.aligncenter").tag(LabelDesign.Align.center)
                    Image(systemName: "text.alignright").tag(LabelDesign.Align.trailing)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            Toggle("Fit text to label", isOn: $design.autoFit)
            if !design.autoFit {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Text size: \(Int(design.fontSize))")
                    Slider(value: $design.fontSize, in: 6...120, step: 1) {
                        Text("Text size")
                    } minimumValueLabel: {
                        Image(systemName: "textformat.size.smaller")
                    } maximumValueLabel: {
                        Image(systemName: "textformat.size.larger")
                    }
                }
            }
        } footer: {
            Text(design.autoFit ? "Text is made as large as it can be while fitting the label." : "")
        }
    }
}

/// Every font installed on this device, each shown in its own typeface.
struct FontList: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private static let favourites = [
        "Helvetica Neue", "Avenir Next", "Futura", "Gill Sans", "Georgia", "Baskerville",
        "American Typewriter", "Chalkboard SE", "Marker Felt", "Noteworthy", "Rockwell", "Menlo",
    ].filter { UIFont.familyNames.contains($0) }
    private static let all = UIFont.familyNames.sorted()

    var body: some View {
        List {
            if search.isEmpty {
                Section("Popular") { rows(Self.favourites) }
                Section("All fonts") { rows(Self.all) }
            } else {
                rows(Self.all.filter { $0.localizedCaseInsensitiveContains(search) })
            }
        }
        .searchable(text: $search, prompt: "Search fonts")
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rows(_ names: [String]) -> some View {
        ForEach(names, id: \.self) { name in
            Button {
                selection = name
                dismiss()
            } label: {
                HStack {
                    Text(name).font(.custom(name, size: 19)).foregroundStyle(.primary)
                    Spacer()
                    if name == selection { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
            }
        }
    }
}

// MARK: - QR code

struct QRPanel: View {
    @Binding var design: LabelDesign

    private var on: Binding<Bool> {
        Binding(get: { design.qrPlacement != .none },
                set: { design.qrPlacement = $0 ? (design.text.isEmpty ? .only : .right) : .none })
    }

    var body: some View {
        Section {
            Toggle("Add a QR code", isOn: on)
            if design.qrPlacement != .none {
                TextField("Link or text to encode", text: $design.qrText, axis: .vertical)
                    .lineLimit(1...3)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Position", selection: $design.qrPlacement) {
                    Text("Left").tag(LabelDesign.QRPlacement.left)
                    Text("Right").tag(LabelDesign.QRPlacement.right)
                    Text("QR only").tag(LabelDesign.QRPlacement.only)
                }
                .pickerStyle(.segmented)
            }
        } footer: {
            if design.qrPlacement != .none, design.qrText.isEmpty {
                Text("Type a link or some text and the code appears on the label.")
            } else {
                Text("Made on your iPhone. Scanning it opens whatever you typed.")
            }
        }
    }
}

// MARK: - Image

struct ImagePanel: View {
    @Binding var design: LabelDesign
    @State private var pick: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        Section {
            PhotosPicker(selection: $pick, matching: .images) {
                Label(design.image == nil ? "Choose a photo" : "Choose a different photo",
                      systemImage: "photo.on.rectangle")
            }
            if loading { ProgressView() }
            if design.image != nil {
                Picker("Style", selection: $design.imageMode) {
                    Text("Sharp").tag(LabelDesign.ImageMode.threshold)
                    Text("Photo").tag(LabelDesign.ImageMode.dither)
                }
                .pickerStyle(.segmented)
                if design.imageMode == .threshold {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Darker or lighter")
                        Slider(value: $design.imageThreshold, in: 0.1...0.9) {
                            Text("Threshold")
                        } minimumValueLabel: {
                            Image(systemName: "sun.max")
                        } maximumValueLabel: {
                            Image(systemName: "moon.fill")
                        }
                    }
                }
                Button("Remove photo", role: .destructive) { design.image = nil }
            }
        } footer: {
            Text("“Sharp” suits logos and drawings, “Photo” suits pictures. Text is printed on top. Photos stay on this iPhone.")
        }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            loading = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let image = data.flatMap { LabelImage(data: $0) }
                await MainActor.run {
                    if let image { design.image = image }
                    loading = false
                    pick = nil
                }
            }
        }
    }
}

// MARK: - Layout

struct LayoutPanel: View {
    @Binding var design: LabelDesign
    let sizes: [LabelSize]
    let detected: MaterialInfo?

    var body: some View {
        Section {
            Picker("Label size", selection: $design.size) {
                ForEach(sizes, id: \.self) { Text("\($0.widthMM) × \($0.heightMM) mm").tag($0) }
            }
            Picker("Direction", selection: $design.alongFeed) {
                Text("Across").tag(false)
                Text("Along").tag(true)
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 4) {
                Text("Margin: \(design.marginMM, specifier: "%.1f") mm")
                Slider(value: $design.marginMM, in: 0...6, step: 0.5) { Text("Margin") }
            }
            Toggle("Border", isOn: $design.border)
            Toggle("White on black", isOn: $design.invert)
        } header: {
            Text("Label")
        } footer: {
            if let m = detected, m.widthMM > 0 {
                Text("Size detected from the roll in the printer. “Along” turns the content to run down the length of the label.")
            } else {
                Text("“Along” turns the content to run down the length of the label.")
            }
        }

        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Darkness: \(design.density)")
                Slider(value: Binding(get: { Double(design.density) }, set: { design.density = Int($0.rounded()) }),
                       in: 0...15, step: 1) {
                    Text("Darkness")
                } minimumValueLabel: {
                    Text("Light").font(.caption)
                } maximumValueLabel: {
                    Text("Dark").font(.caption)
                }
            }
            Toggle("Print upside down", isOn: $design.flip180)
        } header: {
            Text("Printing")
        } footer: {
            Text("Raise darkness if prints look faint. Turn on “upside down” if labels come out the wrong way round.")
        }
    }
}
