// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Kestrel",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kestrel", targets: ["Kestrel"]),
        .library(name: "KestrelCore", targets: ["KestrelCore"]),
    ],
    targets: [
        // Platform-neutral logic: command grammar, safety gate, prompt/context, Gemini payloads, harness loop.
        .target(name: "KestrelCore", path: "Sources/KestrelCore"),
        // The macOS app: SwiftUI chat window, voice, screen capture, accessibility, input, Keychain.
        .executableTarget(
            name: "Kestrel",
            dependencies: ["KestrelCore"],
            path: "Sources/Kestrel"
        ),
        .testTarget(name: "KestrelCoreTests", dependencies: ["KestrelCore"], path: "Tests/KestrelCoreTests"),
    ]
)
