// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClaudeTeam",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ClaudeTeamCore", targets: ["ClaudeTeamCore"]),
        .executable(name: "ClaudeTeam", targets: ["ClaudeTeam"]),
        .executable(name: "claudeteam-mcp", targets: ["ClaudeTeamMCP"]),
    ],
    dependencies: [
        // In-app terminal panel. Pinned to 1.10.1: from 1.13 SwiftTerm has Metal shaders (needs the Metal toolchain
        // component in Xcode) and later lines need newer swift-tools and more packages.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.10.1"),
    ],
    targets: [
        .target(name: "ClaudeTeamCore"),
        .executableTarget(name: "ClaudeTeam", dependencies: [
            "ClaudeTeamCore",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]),
        .executableTarget(name: "ClaudeTeamMCP", dependencies: ["ClaudeTeamCore"]),
        .testTarget(name: "ClaudeTeamCoreTests", dependencies: ["ClaudeTeamCore"]),
    ]
)
