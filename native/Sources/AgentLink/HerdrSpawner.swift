import Foundation
import Darwin

/// Optional local harness adapter. Herdr owns terminals; Link owns identities/messages.
final class HerdrSpawner {
    private let store: SQLiteStore
    private let environment: [String: String]
    init(store: SQLiteStore, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.store = store; self.environment = environment
    }

    func spawn(_ request: [String: Any]) throws -> [String: Any] {
        guard environment["AGENT_LINK_HERDR"] == "1" else { throw StoreError(message: "Herdr spawning is disabled; set AGENT_LINK_HERDR=1 for the parent session") }
        let parent = environment["AGENT_LINK_ID"] ?? ""
        let workspace = environment["AGENT_LINK_WORKSPACE"] ?? "default"
        guard let parentTerminal = environment["HC_TERMINAL_ID"], !parentTerminal.isEmpty else { throw StoreError(message: "Run the parent inside Herdr; HC_TERMINAL_ID is required") }
        guard let name = request["name"] as? String, name.range(of: "^[a-z][a-z0-9_-]{0,31}$", options: .regularExpression) != nil, name != parent else { throw StoreError(message: "name must be a distinct lowercase agent ID, max 32 characters") }
        guard let role = request["role"] as? String, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, role.count <= 2000 else { throw StoreError(message: "role required, max 2000 characters") }
        let context = request["context"] as? String ?? ""
        guard context.count <= 2000 else { throw StoreError(message: "context exceeds 2000 characters") }
        let model = request["model"] as? String ?? "gemma"
        let models = ["gemma": "gemma-4-e4b-it-4bit", "inkling": "Inkling-2-Mini-MLX-3bit"]
        guard let modelID = models[model] else { throw StoreError(message: "model must be gemma or inkling") }
        let direction = request["placement"] as? String ?? "right"
        guard ["right", "down"].contains(direction) else { throw StoreError(message: "placement must be right or down") }
        guard let owner = try store.rows("SELECT workspace FROM agents WHERE id=?", [parent]).first,
              owner["workspace"] as? String == workspace else { throw StoreError(message: "Parent must be registered in the configured Link workspace") }
        let state = environment["AGENT_LINK_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-link").path
        let lock = open(state + "/herdr-spawn.lock", O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw StoreError(message: "cannot open spawn lock") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw StoreError(message: "another helper launch is in progress; inspect peers before retrying") }
        try store.execute("""
        CREATE TABLE IF NOT EXISTS herdr_helpers (
          id TEXT PRIMARY KEY, parent_id TEXT NOT NULL, workspace TEXT NOT NULL,
          terminal TEXT, pane TEXT, state TEXT NOT NULL, model TEXT NOT NULL
        );
        """)
        let hc = environment["AGENT_LINK_HC"] ?? "hc"
        let app = environment["AGENT_LINK_HERDR_APP"] ?? "herdr-app"
        let layout = try command(app, ["ls"])
        guard let spaces = layout["spaces"] as? [[String: Any]] else { throw StoreError(message: "Unsupported Herdr layout response") }
        var target: [String: Any]?
        for space in spaces where space["machine"] is NSNull || space["machine"] == nil {
            for tab in space["tabs"] as? [[String: Any]] ?? [] {
                for terminal in tab["terminals"] as? [[String: Any]] ?? [] where terminal["terminal"] as? String == parentTerminal { target = terminal }
            }
        }
        guard let pane = target?["pane"] as? String else { throw StoreError(message: "Parent terminal has no local visible Herdr pane; refusing to split the focused pane") }
        // Keep a slot while terminal status cannot be verified; a heartbeat expiring
        // does not prove that its model process has exited.
        for helper in try store.rows("SELECT * FROM herdr_helpers WHERE state IN ('live','starting')") {
            if let terminal = helper["terminal"] as? String,
               let status = try? command(hc, ["get", terminal]),
               let state = status["state"] as? String, ["finished", "exited", "dead"].contains(state) {
                try store.execute("UPDATE herdr_helpers SET state='stopped' WHERE id=?", [helper["id"]])
            } else if let agent = try store.rows("SELECT session_id FROM agents WHERE id=?", [helper["id"]]).first,
                      let session = agent["session_id"] as? String, !session.hasPrefix("pending-") {
                try store.execute("UPDATE herdr_helpers SET state='live' WHERE id=?", [helper["id"]])
            }
        }
        if let old = try store.rows("SELECT * FROM herdr_helpers WHERE id=?", [name]).first,
           ["live", "starting", "uncertain"].contains(old["state"] as? String ?? "") {
            guard old["parent_id"] as? String == parent, old["workspace"] as? String == workspace else { throw StoreError(message: "helper name already belongs to another parent") }
            return result(old, reused: true)
        }
        guard try store.rows("SELECT id FROM agents WHERE id=?", [name]).isEmpty else { throw StoreError(message: "agent ID already exists; choose another helper name") }
        let active = try store.rows("SELECT id FROM herdr_helpers WHERE state IN ('live','starting','uncertain')").count
        guard active < 2 else { throw StoreError(message: "Two-helper limit reached. Reuse a helper or close one before creating another") }
        try checkMemory()
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
        let installed = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("share/agent-link/pi-extension/index.ts")
        var ancestor = executable.deletingLastPathComponent()
        var source = installed
        for _ in 0..<6 {
            let candidate = ancestor.appendingPathComponent("pi-extension/index.ts")
            if FileManager.default.fileExists(atPath: candidate.path) { source = candidate; break }
            ancestor.deleteLastPathComponent()
        }
        let extensionPath = environment["AGENT_LINK_PI_EXTENSION"] ?? ([installed, source].first { FileManager.default.fileExists(atPath: $0.path) }?.path ?? "")
        guard FileManager.default.fileExists(atPath: extensionPath) else { throw StoreError(message: "Pi extension not found; set AGENT_LINK_PI_EXTENSION to its absolute path") }
        let socket = environment["AGENT_LINK_SOCKET"] ?? URL(fileURLWithPath: state).appendingPathComponent("link.sock").path
        let prompt = """
        You are \(name), a persistent helper. Your parent agent is \(parent), in Link workspace \(workspace).
        Role: \(role)
        Initial context: \(context)
        Discover peers using link_peers, then send one brief introduction with link_send to \(parent). For incoming requests, do the requested work, send any requested reply, then link_ack the original message. Do not reply to acknowledgements or keep greeting peers. Stay available for later messages. You have Link communication tools only. Do not create helpers.
        """
        // Environment and prompts are passed as argv data, never assembled as shell source.
        let argv = ["/usr/bin/env", "-u", "AGENT_LINK_HERDR", "AGENT_LINK_HOME=\(state)", "AGENT_LINK_SOCKET=\(socket)", "AGENT_LINK_ID=\(name)", "AGENT_LINK_NAME=\(name)", "AGENT_LINK_WORKSPACE=\(workspace)", "AGENT_LINK_BIN=\(executable.path)",
                    environment["AGENT_LINK_PI"] ?? "pi", "--provider", "omlx", "--model", modelID, "--thinking", "off", "--no-context-files", "--no-skills", "--no-prompt-templates", "--no-extensions", "--no-mcp", "--no-builtin-tools", "--tools", "link_*", "--extension", extensionPath, "--system-prompt", "You are a concise collaborative assistant. Communicate through the Link tools and preserve your role.", prompt]
        try store.execute("INSERT OR REPLACE INTO herdr_helpers(id,parent_id,workspace,state,model) VALUES(?,?,?,'uncertain',?)", [name,parent,workspace,model])
        // Pre-register a mailbox so the parent can send immediately during Pi startup.
        _ = LinkCore(store: store).handle(method: "POST", target: "/v1/register", body: ["id": name, "name": name, "workspace": workspace, "harness": "pi", "status": "starting", "sessionId": "pending-\(UUID().uuidString)"])
        let args: [String: Any] = ["pane": pane, "direction": direction, "argv": argv]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        // Any ambiguous failure holds its slot, preventing an automatic duplicate.
        let created = try command(app, ["do", "pane.split", json])
        guard let terminal = created["terminal"] as? String, let childPane = created["pane"] as? String else { throw StoreError(message: "Herdr response missing terminal/pane; launch is uncertain, inspect Herdr before retrying") }
        try store.execute("UPDATE herdr_helpers SET terminal=?,pane=?,state='starting' WHERE id=?", [terminal, childPane, name])
        return result(["id": name, "terminal": terminal, "pane": childPane, "state": "starting", "model": model], reused: false)
    }

    private func result(_ row: [String: Any], reused: Bool) -> [String: Any] {
        ["id": row["id"] ?? "", "terminal": row["terminal"] ?? NSNull(), "pane": row["pane"] ?? NSNull(), "status": row["state"] ?? "uncertain", "model": row["model"] ?? "gemma", "reused": reused, "note": "Mailbox exists; wait for the helper's Link introduction to confirm model readiness."]
    }

    private func checkMemory() throws {
        var pressure: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0, pressure == 1 else { throw StoreError(message: "Memory pressure is elevated or unavailable; helper launch refused") }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { throw StoreError(message: "Cannot read memory availability") }
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { throw StoreError(message: "Cannot read memory availability") }
        let available = (UInt64(statistics.free_count) + UInt64(statistics.inactive_count) + UInt64(statistics.speculative_count)) * UInt64(pageSize)
        let reserve = max(4, UInt64(environment["AGENT_LINK_SPAWN_MIN_FREE_GB"] ?? "4") ?? 4)
        guard available / 1_073_741_824 >= reserve else { throw StoreError(message: "Less than \(reserve) GiB reclaimable memory; reuse an existing agent") }
    }

    private func command(_ executable: String, _ args: [String]) throws -> [String: Any] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = [executable] + args
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("agent-link-herdr-\(UUID().uuidString).json")
        FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(at: path) }
        let handle = try FileHandle(forWritingTo: path); defer { try? handle.close() }
        process.standardOutput = handle; process.standardError = handle
        try process.run()
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); Thread.sleep(forTimeInterval: 0.1); if process.isRunning { kill(process.processIdentifier, SIGKILL) }; process.waitUntilExit(); throw StoreError(message: "Herdr command timed out; inspect panes before retrying") }
        process.waitUntilExit()
        let data = try Data(contentsOf: path)
        guard process.terminationStatus == 0, let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any], result["error"] == nil else { throw StoreError(message: "Herdr: \(String(decoding: data.prefix(2000), as: UTF8.self))") }
        return result
    }
}
