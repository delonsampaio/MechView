// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MechViewKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MechViewKit", targets: ["MechViewKit"]),
    ],
    targets: [
        .target(
            name: "MechViewKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MechViewKitTests",
            dependencies: ["MechViewKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
