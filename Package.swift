// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PanicButton",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "PanicButton", targets: ["PanicButton"])
    ],
    targets: [
        .target(
            name: "PanicButtonCore",
            path: "Sources/PanicButtonCore"
        ),
        .executableTarget(
            name: "PanicButton",
            dependencies: ["PanicButtonCore"],
            path: "Sources/PanicButton"
        ),
        .testTarget(
            name: "PanicButtonTests",
            dependencies: ["PanicButtonCore"],
            path: "Tests/PanicButtonTests"
        )
    ]
)
