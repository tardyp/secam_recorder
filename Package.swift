// swift-tools-version:5.5
import PackageDescription

let release: [SwiftSetting] = [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]

let package = Package(
    name: "SecamRecorder",
    platforms: [.macOS(.v10_15)],
    targets: [
        // Universal builds would otherwise optimise C for size, which costs a quarter of the speed.
        .target(name: "SecamKernels", cSettings: [.unsafeFlags(["-O2"], .when(configuration: .release))]),
        .target(name: "SecamCore", dependencies: ["SecamKernels"], swiftSettings: release),
        .target(name: "SecamSnapshot", dependencies: ["SecamCore"]),
        .executableTarget(name: "SecamRecorder", dependencies: ["SecamCore"], swiftSettings: release),
        .executableTarget(name: "secam-pipeline", dependencies: ["SecamCore", "SecamSnapshot"], path: "Sources/SecamPipelineCLI", swiftSettings: release),
        .testTarget(name: "SecamCoreTests", dependencies: ["SecamCore", "SecamSnapshot"])
    ]
)
