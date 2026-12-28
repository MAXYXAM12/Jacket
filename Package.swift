// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let musicStub = packageRoot + "/Sources/LinkStubs/MusicUnderstanding.tbd"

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
        .executableTarget(name: "JacketAnalyzer", dependencies: ["JacketCore"],
                linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_library", "-Xlinker", musicStub])]),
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
