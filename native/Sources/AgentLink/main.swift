import Foundation

func usage() {
    print("""
    Agent Link native core

    Usage:
      agent-link serve
      agent-link mcp serve
      agent-link version
      agent-link help

    Environment:
      AGENT_LINK_HOME    State directory (default: ~/.agent-link)
      AGENT_LINK_SOCKET  Unix socket path (default: <state directory>/link.sock)
    """)
}

let command = CommandLine.arguments.dropFirst().first ?? "serve"
if command == "help" || command == "--help" || command == "-h" { usage(); exit(0) }
if command == "version" || command == "--version" { print("agent-link 0.3.0"); exit(0) }
let mcpMode = command == "mcp" && CommandLine.arguments.dropFirst(2).first == "serve"
guard command == "serve" || mcpMode else { fputs("Unknown command: \(CommandLine.arguments.dropFirst().joined(separator: " "))\n", stderr); usage(); exit(2) }

let home = FileManager.default.homeDirectoryForCurrentUser
let defaultDirectory = home.appendingPathComponent(".agent-link", isDirectory: true).path
let stateDirectory = ProcessInfo.processInfo.environment["AGENT_LINK_HOME"] ?? defaultDirectory
let socketPath = ProcessInfo.processInfo.environment["AGENT_LINK_SOCKET"] ?? URL(fileURLWithPath: stateDirectory, isDirectory: true).appendingPathComponent("link.sock").path
do {
    try FileManager.default.createDirectory(atPath: stateDirectory, withIntermediateDirectories: true)
    _ = chmod(stateDirectory, 0o700)
    let databasePath = URL(fileURLWithPath: stateDirectory, isDirectory: true).appendingPathComponent("link.sqlite").path
    let store = try SQLiteStore(path: databasePath)
    _ = chmod(databasePath, 0o600)
    let core = LinkCore(store: store)
    if mcpMode {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["AGENT_LINK_ID"], !id.isEmpty else { throw RequestError(description: "Set AGENT_LINK_ID before starting the Link MCP server") }
        let name = environment["AGENT_LINK_NAME"] ?? id
        let workspace = environment["AGENT_LINK_WORKSPACE"] ?? "default"
        let harness = environment["AGENT_LINK_HARNESS"] ?? "mcp"
        let sessionID = environment["AGENT_LINK_SESSION_ID"] ?? UUID().uuidString.lowercased()
        MCPServer(core: core, id: id, name: name, workspace: workspace, harness: harness, sessionID: sessionID).run()
    } else {
        try HTTPServer(socketPath: socketPath, core: core).run()
    }
} catch {
    fputs("Agent Link: \(error)\n", stderr)
    exit(1)
}
