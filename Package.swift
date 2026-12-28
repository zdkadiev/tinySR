// swift-tools-version: 6.0
import Foundation
import PackageDescription

let library = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".deps/tinyasr/target/release").path

let package = Package(
    name: "KeyMic",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CTinyASR"),
        .executableTarget(
            name: "KeyMic",
            dependencies: ["CTinyASR"],
            linkerSettings: [.unsafeFlags(["-L", library])]
        ),
        .testTarget(
            name: "KeyMicTests",
            dependencies: ["KeyMic"],
            linkerSettings: [.unsafeFlags(["-L", library])]
        )
    ]
)
