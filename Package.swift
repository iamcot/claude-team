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
    targets: [
        .target(name: "ClaudeTeamCore"),
        .executableTarget(name: "ClaudeTeam", dependencies: ["ClaudeTeamCore"]),
        .executableTarget(name: "ClaudeTeamMCP", dependencies: ["ClaudeTeamCore"]),
        .testTarget(name: "ClaudeTeamCoreTests", dependencies: ["ClaudeTeamCore"]),
    ]
)
