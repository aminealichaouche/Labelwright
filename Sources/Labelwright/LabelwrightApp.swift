import SwiftUI

@main
struct LabelwrightApp: App {
    var body: some Scene {
        WindowGroup("Labelwright") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
