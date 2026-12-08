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
        // In-app terminal panel. Pinned below 1.99 (that line needs swift-tools 6.2 and extra packages).
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", .upToNextMinor(from: "1.21.0")),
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
