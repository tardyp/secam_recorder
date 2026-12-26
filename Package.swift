// swift-tools-version:5.5
import PackageDescription

let release: [SwiftSetting] = [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]

let package = Package(
    name: "SecamRecorder",
    platforms: [.macOS(.v10_15)],
    targets: [
        .target(name: "SecamKernels"),
        .target(name: "SecamCore", dependencies: ["SecamKernels"], swiftSettings: release),
        .target(name: "SecamSnapshot", dependencies: ["SecamCore"]),
        .executableTarget(name: "SecamRecorder", dependencies: ["SecamCore"], swiftSettings: release),
        .executableTarget(name: "secam-pipeline", dependencies: ["SecamCore", "SecamSnapshot"], path: "Sources/SecamPipelineCLI", swiftSettings: release),
        .testTarget(name: "SecamCoreTests", dependencies: ["SecamCore", "SecamSnapshot"])
    ]
)
