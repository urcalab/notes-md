// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotesMD",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        // The Markdown editor, the diff and GitHub sync, shared by the Mac and iOS apps.
        .library(name: "NotesMDCore", targets: ["NotesMDCore"]),
    ],
    targets: [
        .binaryTarget(
            name: "HarperCore",
            path: "Frameworks/HarperCore.xcframework"
        ),
        .target(
            name: "NotesMDCore",
            dependencies: ["HarperCore"],
            path: "Sources/NotesMDCore"
        ),
        .executableTarget(
            name: "NotesMD",
            dependencies: ["NotesMDCore"],
            path: "Sources/NotesMD",
            // Smallest code over fastest code. SwiftPM already dead-strips release builds.
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
        ),
        .testTarget(
            name: "NotesMDTests",
            dependencies: ["NotesMD", "NotesMDCore"],
            path: "Tests/NotesMDTests"
        ),
    ]
)
