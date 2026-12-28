// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Jacket",
    platforms: [
        .macOS("14.2")
    ],
    products: [
        .executable(name: "JacketAnalyzer", targets: ["JacketAnalyzer"]),
        .executable(name: "Jacket", targets: ["Jacket"]),
        .executable(name: "JacketChecks", targets: ["JacketChecks"])
    ],
    targets: [
        .executableTarget(name: "JacketAnalyzer", dependencies: ["JacketCore"]),
        .target(name: "JacketResearch", path: "Sources/JacketResearch", publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("Accelerate")]),
        .target(
            name: "JacketCore",
            dependencies: ["JacketResearch"],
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
    ],
    cxxLanguageStandard: .cxx20
)
