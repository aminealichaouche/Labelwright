import Foundation
import LabelwrightCore

/// The label being edited, plus recently printed labels. Saved as JSON in
/// this app's own Application Support folder on the device. Nothing is
/// synced or sent anywhere.
@MainActor
final class DesignStore: ObservableObject {
    @Published var design: LabelDesign {
        didSet { scheduleSave() }
    }
    @Published private(set) var recents: [LabelDesign]

    static let maxRecents = 30
    private var saveWork: DispatchWorkItem?

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Labelwright", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var designURL: URL { folder.appendingPathComponent("current.json") }
    private static var recentsURL: URL { folder.appendingPathComponent("recents.json") }

    init() {
        design = Self.load(LabelDesign.self, from: Self.designURL) ?? LabelDesign()
        recents = Self.load([LabelDesign].self, from: Self.recentsURL) ?? []
    }

    /// Remember a label that was just printed (most recent first).
    func remember(_ d: LabelDesign) {
        recents.removeAll { $0.sameLabel(as: d) }
        recents.insert(d, at: 0)
        if recents.count > Self.maxRecents { recents.removeLast(recents.count - Self.maxRecents) }
        Self.save(recents, to: Self.recentsURL)
    }

    func deleteRecents(at offsets: IndexSet) {
        recents.remove(atOffsets: offsets)
        Self.save(recents, to: Self.recentsURL)
    }

    /// Start a fresh, empty label (optionally the dated template: text on
    /// top, today's date below), keeping the label size and print settings.
    func newLabel(withDate: Bool) {
        var d = LabelDesign()
        d.text = ""
        d.size = design.size
        d.density = design.density
        d.flip180 = design.flip180
        d.fontFamily = design.fontFamily
        d.bold = design.bold
        d.dateLine = withDate
        design = d
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let d = design
        let work = DispatchWorkItem { Self.save(d, to: Self.designURL) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func save<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
