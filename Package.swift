// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Chamomile",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Chamomile", targets: ["Chamomile"]),
        .executable(name: "ChmPreview", targets: ["ChmPreview"]),
        .executable(name: "chmtool", targets: ["chmtool"]),
    ],
    targets: [
        .target(
            name: "ChmKit",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Chamomile",
            dependencies: ["ChmKit"]
        ),
        .executableTarget(
            name: "ChmPreview",
            dependencies: ["ChmKit"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]),
                .linkedFramework("QuickLookUI"),
            ]
        ),
        .executableTarget(
            name: "chmtool",
            dependencies: ["ChmKit"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
