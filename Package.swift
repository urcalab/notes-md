// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotesMD",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NotesMD",
            path: "Sources/NotesMD",
            // Smallest code over fastest code. SwiftPM already dead-strips release builds.
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
        ),
        .testTarget(
            name: "NotesMDTests",
            dependencies: ["NotesMD"],
            path: "Tests/NotesMDTests"
        ),
    ]
)
