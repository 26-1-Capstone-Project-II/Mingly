// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeechContrast",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "SpeechContrast", targets: ["SpeechContrast"])
    ],
    targets: [
        .target(name: "SpeechContrast"),
        .testTarget(name: "SpeechContrastTests", dependencies: ["SpeechContrast"])
    ]
)
