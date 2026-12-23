import LabelwrightCore
import SwiftUI

/// Labels printed before, newest first. Tap one to use it again.
struct RecentsView: View {
    @EnvironmentObject private var store: DesignStore
    @Environment(\.dismiss) private var dismiss
    let pick: (LabelDesign) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if store.recents.isEmpty {
                    ContentUnavailableView("No labels yet", systemImage: "clock",
                                           description: Text("Labels you print show up here, so you can print them again."))
                } else {
                    List {
                        ForEach(Array(store.recents.enumerated()), id: \.offset) { _, d in
                            Button { pick(d) } label: { RecentRow(design: d) }
                        }
                        .onDelete { store.deleteRecents(at: $0) }
                    }
                }
            }
            .navigationTitle("Recent labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if !store.recents.isEmpty { ToolbarItem(placement: .primaryAction) { EditButton() } }
            }
        }
    }
}

private struct RecentRow: View {
    let design: LabelDesign

    var body: some View {
        let bmp = LabelRenderer.render(design)
        HStack(spacing: 14) {
            Image(decorative: LabelRenderer.previewImage(bmp), scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(CGFloat(bmp.width) / CGFloat(bmp.height), contentMode: .fit)
                .frame(width: 84, height: 60)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(design.text.isEmpty ? (design.qrText.isEmpty ? "Picture" : design.qrText) : design.text)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                Text("\(design.size.widthMM) × \(design.size.heightMM) mm")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
