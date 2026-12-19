// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tandem",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TandemCore", targets: ["TandemCore"]),
        .executable(name: "TandemApp", targets: ["TandemApp"]),
        .executable(name: "tandem", targets: ["TandemCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", .upToNextMinor(from: "1.0.0")),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0")
    ],
    targets: [
        .target(name: "TandemCore"),
        .target(name: "TandemMCP", dependencies: [
            "TandemCore",
            .product(name: "MCP", package: "swift-sdk"),
            .product(name: "Logging", package: "swift-log")
        ]),
        .executableTarget(name: "TandemApp", dependencies: ["TandemCore"]),
        .executableTarget(name: "TandemCLI", dependencies: ["TandemCore", "TandemMCP"]),
        .executableTarget(name: "TandemScript"),
        .testTarget(name: "TandemAppTests", dependencies: ["TandemApp", "TandemCore"]),
        .testTarget(name: "TandemCoreTests", dependencies: ["TandemCore"]),
        .testTarget(name: "TandemMCPTests", dependencies: [
            "TandemMCP", "TandemCore", .product(name: "MCP", package: "swift-sdk")
        ])
    ]
)
