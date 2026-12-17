// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Jacket",
    platforms: [
        .macOS("14.2")
    ],
    products: [
        .executable(name: "Jacket", targets: ["Jacket"]),
        .executable(name: "JacketChecks", targets: ["JacketChecks"])
    ],
    targets: [
        .target(
            name: "JacketCore",
            path: "Sources/JacketCore"
        ),
        .executableTarget(
            name: "Jacket",
            dependencies: ["JacketCore"],
            path: "Sources/Jacket"
        ),
        .executableTarget(
            name: "JacketChecks",
            dependencies: ["JacketCore"],
            path: "Tests/JacketTests"
        )
    ]
)
