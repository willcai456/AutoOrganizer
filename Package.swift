// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AutoOrganizer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AutoOrganizer", targets: ["AutoOrganizerApp"]),
    ],
    targets: [
        .target(
            name: "OrganizerCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "QuarkAdapter",
            dependencies: ["OrganizerCore"]
        ),
        .target(
            name: "WebDashboard",
            dependencies: ["OrganizerCore"]
        ),
        .executableTarget(
            name: "AutoOrganizerApp",
            dependencies: ["OrganizerCore", "QuarkAdapter", "WebDashboard"]
        ),
        // Developer tool: inspect Quark and run read-only dry runs. It never presses Download.
        .executableTarget(
            name: "QuarkProbe",
            dependencies: ["OrganizerCore", "QuarkAdapter"]
        ),
        // Developer benchmark for scan performance on a large synthetic library.
        .executableTarget(
            name: "OrganizerBench",
            dependencies: ["OrganizerCore", "QuarkAdapter"]
        ),
        .testTarget(
            name: "OrganizerCoreTests",
            dependencies: ["OrganizerCore", "QuarkAdapter", "WebDashboard"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
