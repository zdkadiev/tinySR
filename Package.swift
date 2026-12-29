// swift-tools-version: 6.0
import Foundation
import PackageDescription

let library = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".deps/tinyasr/target/release").path

let package = Package(
    name: "TinySR",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CTinyASR"),
        .executableTarget(
            name: "TinySR",
            dependencies: ["CTinyASR"],
            linkerSettings: [.unsafeFlags(["-L", library])]
        ),
        .testTarget(
            name: "TinySRTests",
            dependencies: ["TinySR"],
            linkerSettings: [.unsafeFlags(["-L", library])]
        )
    ]
)
