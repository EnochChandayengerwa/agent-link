import Foundation

func usage() {
    print("""
    Agent Link native core

    Usage:
      agent-link start pi|codex|claude|copilot [--name ID] [--workspace NAME] [--model MODEL] [--role TEXT]
      agent-link herdr install-launchers
      agent-link serve
      agent-link mcp serve
      agent-link codex watch --agent ID --thread UUID [--codex PATH] [--once] [--resume]
      agent-link status [--workspace NAME | --agent ID]
      agent-link doctor [--workspace NAME] [--repair]
      agent-link herdr retire   # JSON {id} on stdin
      agent-link herdr spawn    # JSON request on stdin; opt-in integration
      agent-link version
      agent-link cheatsheet
      agent-link help

    Environment:
      AGENT_LINK_HOME    State directory (default: ~/.agent-link)
      AGENT_LINK_SOCKET  Unix socket path (default: <state directory>/link.sock)
    """)
}

let command = CommandLine.arguments.dropFirst().first ?? "serve"
if command == "cheatsheet" { print(linkCommandReference); exit(0) }
if command == "help" || command == "--help" || command == "-h" { usage(); exit(0) }
if command == "version" || command == "--version" { print("agent-link 0.9.0"); exit(0) }
if command == "start" || (command == "herdr" && CommandLine.arguments.dropFirst(2).first == "install-launchers") {
    do {
        if command == "start" { try Launcher().run(Array(CommandLine.arguments.dropFirst(2))) }
        else { try Launcher.installMenus() }
        exit(0)
    } catch { fputs("Agent Link: \(error)\n", stderr); exit(1) }
}
let mcpMode = command == "mcp" && CommandLine.arguments.dropFirst(2).first == "serve"
let watchMode = command == "codex" && CommandLine.arguments.dropFirst(2).first == "watch"
let spawnMode = command == "herdr" && ["spawn","retire"].contains(CommandLine.arguments.dropFirst(2).first ?? "")
guard ["serve","status","doctor"].contains(command) || mcpMode || watchMode || spawnMode else { fputs("Unknown command: \(CommandLine.arguments.dropFirst().joined(separator: " "))\n", stderr); usage(); exit(2) }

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
    if command == "status" || command == "doctor" {
        let args=Array(CommandLine.arguments.dropFirst(2))
        func option(_ name:String) -> String? { guard let i=args.firstIndex(of:name), i+1<args.count else { return nil }; return args[i+1] }
        let workspace=option("--workspace") ?? ProcessInfo.processInfo.environment["AGENT_LINK_WORKSPACE"]
        let result:[String:Any]
        if command == "doctor" { result=try core.doctor(workspace:workspace,repair:args.contains("--repair")) }
        else if let id=option("--agent") ?? ProcessInfo.processInfo.environment["AGENT_LINK_ID"] { result=core.handle(method:"GET",target:"/v1/status?agent=\(id)").body }
        else { let suffix=workspace.map { "?workspace=" + ($0.addingPercentEncoding(withAllowedCharacters:CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn:"&=+#?"))) ?? $0) } ?? ""; result=core.handle(method:"GET",target:"/v1/agents"+suffix).body }
        print(String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
    } else if spawnMode {
        let data = try FileHandle.standardInput.read(upToCount: 96_001) ?? Data()
        guard data.count <= 96_000, let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StoreError(message: "Expected a JSON object on stdin, max 96000 bytes") }
        let adapter=HerdrSpawner(store:store)
        let result = try CommandLine.arguments.dropFirst(2).first == "retire" ? adapter.retire(request) : adapter.spawn(request)
        print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    } else if watchMode {
        let arguments = Array(CommandLine.arguments.dropFirst(3))
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let environment = ProcessInfo.processInfo.environment
        let agent = option("--agent") ?? environment["AGENT_LINK_ID"] ?? ""
        let thread = option("--thread") ?? environment["CODEX_THREAD_ID"] ?? ""
        try CodexWatcher(store: store, agent: agent, thread: thread, executable: option("--codex") ?? "codex",allowResume:arguments.contains("--resume")).run(stateDirectory: stateDirectory, once: arguments.contains("--once"))
    } else if mcpMode {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["AGENT_LINK_ID"], !id.isEmpty else { throw RequestError(description: "Set AGENT_LINK_ID before starting the Link MCP server") }
        let name = environment["AGENT_LINK_NAME"] ?? id
        let workspace = environment["AGENT_LINK_WORKSPACE"] ?? "default"
        let harness = environment["AGENT_LINK_HARNESS"] ?? "mcp"
        let sessionID = environment["AGENT_LINK_SESSION_ID"] ?? UUID().uuidString.lowercased()
        MCPServer(core: core, id: id, name: name, workspace: workspace, harness: harness, sessionID: sessionID, spawner: environment["AGENT_LINK_HERDR"] == "1" ? HerdrSpawner(store: store) : nil).run()
    } else {
        try HTTPServer(socketPath: socketPath, core: core).run()
    }
} catch {
    fputs("Agent Link: \(error)\n", stderr)
    exit(1)
}
