// swift-tools-version:5.5
import PackageDescription

let package = Package(
    name: "SecamRecorder",
    platforms: [.macOS(.v10_15)],
    targets: [
        .executableTarget(name: "SecamRecorder", swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))])
    ]
)
