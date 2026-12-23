// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Passage",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PassageCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Passage", dependencies: ["PassageCore"]),
        .testTarget(name: "PassageCoreTests", dependencies: ["PassageCore"]),
    ],
    swiftLanguageModes: [.v5]
)
