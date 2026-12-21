// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentLink",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "agent-link", targets: ["AgentLink"])],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .executableTarget(name: "AgentLink", dependencies: ["CSQLite"])
    ]
)
