// swift-tools-version:5.9
//
// Labelwright — an open-source, offline label app for Supvan / Katasymbol
// thermal label printers. No network code, no telemetry, no dependencies
// beyond Apple's frameworks and the public-domain LZMA SDK (vendored).

import PackageDescription

let package = Package(
    name: "Labelwright",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .executable(name: "Labelwright", targets: ["Labelwright"]),
        .library(name: "LabelKit", targets: ["LabelKit"]),
        .library(name: "LabelwrightCore", targets: ["LabelwrightCore"]),
    ],
    targets: [
        // Public-domain LZMA SDK encoder/decoder (Igor Pavlov), single-threaded.
        .target(
            name: "CLzma",
            path: "Sources/CLzma",
            exclude: ["LICENSE.txt"],
            cSettings: [.define("Z7_ST")]
        ),
        // Platform-independent protocol core: frames, status parsing, raster
        // buffers, compression, print flow. Foundation only, fully testable.
        .target(
            name: "LabelKit",
            dependencies: ["CLzma"],
            path: "Sources/LabelKit"
        ),
        // Shared by the Mac and iPhone apps: the label design model, the
        // renderer (CoreText / CoreGraphics / CoreImage, all on-device) and
        // the Bluetooth LE link. Apple frameworks only.
        .target(
            name: "LabelwrightCore",
            dependencies: ["LabelKit"],
            path: "Sources/LabelwrightCore"
        ),
        // The macOS app: SwiftUI editor + IOBluetooth / IOKit HID transports.
        .executableTarget(
            name: "Labelwright",
            dependencies: ["LabelKit", "LabelwrightCore"],
            path: "Sources/Labelwright",
            exclude: ["Resources/Info.plist", "Resources/Labelwright.entitlements"],
            linkerSettings: [
                // Embed Info.plist in the binary so macOS sees the Bluetooth
                // usage description even when run outside an .app bundle.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Sources/Labelwright/Resources/Info.plist",
                ]),
            ]
        ),
        .testTarget(
            name: "LabelKitTests",
            dependencies: ["LabelKit"],
            path: "Tests/LabelKitTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "LabelwrightCoreTests",
            dependencies: ["LabelwrightCore"],
            path: "Tests/LabelwrightCoreTests"
        ),
    ]
)
