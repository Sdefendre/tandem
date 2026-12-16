// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tandem",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TandemCore", targets: ["TandemCore"]),
        .executable(name: "TandemApp", targets: ["TandemApp"]),
        .executable(name: "tandem", targets: ["TandemCLI"])
    ],
    targets: [
        .target(name: "TandemCore"),
        .executableTarget(name: "TandemApp", dependencies: ["TandemCore"]),
        .executableTarget(name: "TandemCLI", dependencies: ["TandemCore"]),
        .executableTarget(name: "TandemScript"),
        .testTarget(name: "TandemAppTests", dependencies: ["TandemApp", "TandemCore"]),
        .testTarget(name: "TandemCoreTests", dependencies: ["TandemCore"])
    ]
)
