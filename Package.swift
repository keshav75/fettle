// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Fettle",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FettleCore", resources: [.embedInCode("Resources/rules.json")]),
        .testTarget(name: "FettleCoreTests", dependencies: ["FettleCore"]),
    ]
)
