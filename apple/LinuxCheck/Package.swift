// swift-tools-version: 6.2
import PackageDescription

// The app's non-UI code and its tests, built on Linux: a check without a Mac,
// run by `scripts/check-swift-linux.sh`. Nothing here ships. The folders under
// `Sources` and `Tests` are symlinks to the app's own files; what Linux lacks
// is in `Stubs`, under Apple's module names where the app imports a module.

/// `apple/Sparagne/project.yml`'s settings: Swift 6 mode, everything on the
/// main actor, and what SWIFT_APPROACHABLE_CONCURRENCY adds to Swift 6 mode.
let appSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "LinuxCheck",
    targets: [
        // The header, module map and static library the script puts there.
        .systemLibrary(name: "SparagneCoreFFI", path: "Generated"),
        .target(
            name: "SparagneCore",
            dependencies: ["SparagneCoreFFI"],
            linkerSettings: [
                .unsafeFlags(["-L\(Context.packageDirectory)/Generated"]),
                .linkedLibrary("sparagne_core"),
                .linkedLibrary("m"),
            ]
        ),
        .target(name: "Security", path: "Stubs/Security"),
        .target(name: "OSLog", path: "Stubs/OSLog"),
        .target(name: "CoreGraphics", path: "Stubs/CoreGraphics"),
        .target(name: "SwiftUI", path: "Stubs/SwiftUI"),
        .target(name: "AppKit", path: "Stubs/AppKit"),
        .target(name: "UserNotifications", path: "Stubs/UserNotifications"),
        .target(
            name: "Sparagne",
            dependencies: [
                "SparagneCore", "Security", "OSLog", "CoreGraphics", "SwiftUI", "AppKit", "UserNotifications",
            ],
            // Views, whose other code the script extracts.
            exclude: [
                "Support/AppShortcut.swift",
                "Support/Chrome.swift",
                "Support/Palette.swift",
                "Support/SystemAccessibility.swift",
                "Support/VaultExporter.swift",
            ],
            swiftSettings: appSettings
        ),
        .testTarget(
            name: "SparagneTests",
            dependencies: ["Sparagne", "SparagneCore", "Security", "CoreGraphics", "SwiftUI", "AppKit"],
            exclude: [
                "LedgerColumnsTests.swift",
            ],
            swiftSettings: appSettings
        ),
    ]
)
