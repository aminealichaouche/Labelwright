import SwiftUI

@main
struct LabelwrightApp: App {
    @StateObject private var printer = PrinterModel()
    @StateObject private var store = DesignStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            EditorView()
                .environmentObject(printer)
                .environmentObject(store)
        }
        .onChange(of: scenePhase) { _, phase in
            // Catch up on lid / roll changes made while the app was away.
            if phase == .active, printer.isConnected { printer.refreshStatus() }
        }
    }
}
