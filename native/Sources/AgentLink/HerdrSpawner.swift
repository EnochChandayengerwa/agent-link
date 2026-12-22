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
        guard let rawName = request["name"] as? String, !rawName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, rawName.count <= 80 else { throw StoreError(message:"name required, max 80 characters; mixed case and spaces are accepted") }
        let displayName = rawName.components(separatedBy:.whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator:" ")
        let requestedName = linkAgentSlug(displayName)
        guard requestedName != parent else { throw StoreError(message:"Choose a helper name distinct from your own runtime ID") }
        let harness = request["harness"] as? String ?? "pi"
        guard ["pi","codex"].contains(harness) else { throw StoreError(message:"harness must be pi or codex; Claude/Copilot currently have launchers but no automatic incoming-turn support") }
        guard let role = request["role"] as? String, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, role.count <= 2000 else { throw StoreError(message: "role required, max 2000 characters") }
        let context = request["context"] as? String ?? ""
        guard context.count <= 5500 else { throw StoreError(message: "context exceeds 5500 characters") }
        let firstTask = request["firstTask"] as? String ?? "Make one concrete contribution from the brief now, and send it to your parent. If the brief is missing, ask your parent for it using link_send with expectsReply=true."
        guard firstTask.count <= 2000 else { throw StoreError(message:"firstTask exceeds 2000 characters") }
        let model = request["model"] as? String ?? (harness == "pi" ? "gemma" : "")
        let models = ["gemma": "gemma-4-e4b-it-4bit", "inkling": "Inkling-2-Mini-MLX-3bit"]
        let modelID = models[model] ?? ""
        guard harness != "pi" || !modelID.isEmpty else { throw StoreError(message:"Pi model must be gemma or inkling; for cloud models select harness=codex") }
        guard model.count <= 100 else { throw StoreError(message:"model exceeds 100 characters") }
        let effort = request["effort"] as? String ?? "low"
        guard ["low","medium","high"].contains(effort) else { throw StoreError(message:"effort must be low, medium, or high") }
        let placement = request["placement"] as? String
        guard placement == nil || ["right", "down"].contains(placement!) else { throw StoreError(message: "placement must be right or down") }
        guard let owner = try store.rows("SELECT workspace FROM agents WHERE id=?", [parent]).first,
              owner["workspace"] as? String == workspace else { throw StoreError(message: "Parent must be registered in the configured Link workspace") }
        let state = environment["AGENT_LINK_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-link").path
        let lock = open(state + "/herdr-spawn.lock", O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw StoreError(message: "cannot open spawn lock") }
        defer { close(lock) }
        let deadline = Date().addingTimeInterval(10)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else { throw StoreError(message:"Helper launch queue is busy; retry after the current launch finishes") }
            Thread.sleep(forTimeInterval:0.05)
        }
        try store.execute("""
        CREATE TABLE IF NOT EXISTS herdr_helpers (
          id TEXT PRIMARY KEY, parent_id TEXT NOT NULL, workspace TEXT NOT NULL,
          terminal TEXT, pane TEXT, state TEXT NOT NULL, model TEXT NOT NULL
        );
        """)
        if !(try store.rows("PRAGMA table_info(herdr_helpers)")).contains(where: { $0["name"] as? String == "helper_name" }) {
            try store.execute("ALTER TABLE herdr_helpers ADD COLUMN helper_name TEXT NOT NULL DEFAULT ''")
            try store.execute("UPDATE herdr_helpers SET helper_name=id WHERE helper_name=''")
        }
        if !(try store.rows("PRAGMA table_info(herdr_helpers)")).contains(where: { $0["name"] as? String == "split_direction" }) {
            try store.execute("ALTER TABLE herdr_helpers ADD COLUMN split_direction TEXT NOT NULL DEFAULT ''")
        }
        if !(try store.rows("PRAGMA table_info(herdr_helpers)")).contains(where: { $0["name"] as? String == "harness" }) {
            try store.execute("ALTER TABLE herdr_helpers ADD COLUMN harness TEXT NOT NULL DEFAULT 'pi'")
        }
        try store.execute("CREATE TABLE IF NOT EXISTS herdr_panes(terminal TEXT PRIMARY KEY,depth INTEGER NOT NULL)")
        let hc = environment["AGENT_LINK_HC"] ?? "hc"
        let app = environment["AGENT_LINK_HERDR_APP"] ?? "herdr-app"
        let layout = try command(app, ["ls"])
        guard let spaces = layout["spaces"] as? [[String: Any]] else { throw StoreError(message: "Unsupported Herdr layout response") }
        var target: [String: Any]?
        var tabTerminals: [[String:Any]] = []
        var visibleTab=false
        for space in spaces where space["machine"] is NSNull || space["machine"] == nil {
            for tab in space["tabs"] as? [[String: Any]] ?? [] {
                for terminal in tab["terminals"] as? [[String: Any]] ?? [] where terminal["terminal"] as? String == parentTerminal { target = terminal; tabTerminals = tab["terminals"] as? [[String:Any]] ?? []; visibleTab=space["active"] as? Bool == true && tab["active"] as? Bool == true }
            }
        }
        guard var pane = target?["pane"] as? String else { throw StoreError(message: "Parent terminal has no local visible Herdr pane; refusing to split the focused pane") }
        // Keep a slot while terminal status cannot be verified; a heartbeat expiring
        // does not prove that its model process has exited.
        // A successful full local inventory proves a removed terminal no longer exists.
        let inventory = try? command(hc,["ls","--all","--json"])
        let known = (inventory?["terminals"] as? [[String:Any]]).map { Set($0.compactMap { $0["address"] as? String }) }
        for helper in try store.rows("SELECT * FROM herdr_helpers WHERE state IN ('live','starting','stopping')") {
            if let terminal = helper["terminal"] as? String,
               (known.map { !$0.contains(terminal) } == true || {
                   guard let status = try? command(hc,["get",terminal]), let state = status["state"] as? String else { return false }
                   return ["finished","exited","dead"].contains(state)
               }()) {
                try store.execute("UPDATE herdr_helpers SET state='stopped' WHERE id=?", [helper["id"]])
                try store.execute("UPDATE agents SET status='offline',last_seen=0 WHERE id=?",[helper["id"]])
            } else if let agent = try store.rows("SELECT session_id FROM agents WHERE id=?", [helper["id"]]).first,
                      let session = agent["session_id"] as? String, !session.hasPrefix("pending-") {
                try store.execute("UPDATE herdr_helpers SET state='live' WHERE id=?", [helper["id"]])
            }
        }
        let previous = try store.rows("SELECT * FROM herdr_helpers WHERE workspace=? AND helper_name=?",[workspace,requestedName]).first
        // Keep familiar IDs when available; namespace collisions across workspaces.
        let requestedIDExists = !(try store.rows("SELECT id FROM agents WHERE id=?",[requestedName])).isEmpty
        let name = previous?["id"] as? String ?? (!requestedIDExists ? requestedName : linkScopedID(requestedName,workspace:workspace))
        if let old = previous,
           ["live", "starting", "uncertain", "stopping"].contains(old["state"] as? String ?? "") {
            guard old["workspace"] as? String == workspace else { throw StoreError(message:"helper belongs to another workspace") }
            if let wanted=request["harness"] as? String, wanted != (old["harness"] as? String ?? "pi") { throw StoreError(message:"That name already runs another harness; reuse it, retire it before changing harness, or choose another name") }
            if let wanted=request["model"] as? String, wanted != (old["model"] as? String ?? "") { throw StoreError(message:"That live helper uses another model; retire it or choose a new name to change model") }
            var response = result(old,reused:true)
            if request["firstTask"] != nil, ["live","starting"].contains(old["state"] as? String ?? "") {
                let text=firstTask + "\nBrief: " + context
                if let previousTask=try store.rows("SELECT id FROM messages WHERE from_id=? AND to_id=? AND text=? AND expects_reply=1 ORDER BY created DESC LIMIT 1",[parent,name,text]).first {
                    response["assignmentId"]=previousTask["id"];response["assignmentReused"]=true
                } else {
                    let sent=LinkCore(store:store).handle(method:"POST",target:"/v1/send",body:["from":parent,"to":name,"text":text,"expectsReply":true])
                    guard sent.status<300, let message=sent.body["message"] as? [String:Any] else { throw StoreError(message:sent.body["error"] as? String ?? "Could not queue task to reused helper") }
                    response["assignmentId"]=message["id"];response["assignmentReused"]=false
                }
                response["note"]="Existing collaborator reused; inspect assignmentId/link_requests. Identical firstTask retries reuse the assignment; use link_send for an intentional repeat."
            }
            return response
        }
        let chosenIDExists = !(try store.rows("SELECT id FROM agents WHERE id=?",[name])).isEmpty
        guard previous != nil || !chosenIDExists else { throw StoreError(message: "agent ID already exists; choose another helper name") }
        let active = try store.rows("SELECT id FROM herdr_helpers WHERE workspace=? AND state IN ('live','starting','uncertain')",[workspace]).count
        var chosenTerminal = parentTerminal
        var chosenDepth = (try store.rows("SELECT depth FROM herdr_panes WHERE terminal=?",[parentTerminal]).first?["depth"] as? Int64).map(Int.init) ?? 0
        var direction = placement ?? (active == 0 ? "right" : "down")
        if placement == nil {
            let helpers = try store.rows("SELECT terminal,split_direction FROM herdr_helpers WHERE workspace=? AND parent_id=? AND state IN ('live','starting')",[workspace,parent])
            let candidates = Set([parentTerminal] + helpers.compactMap { $0["terminal"] as? String })
            var largest = 0, shallowest = Int.max
            for terminal in tabTerminals {
                guard let id = terminal["terminal"] as? String, candidates.contains(id),
                      let info = try? command(hc,["get",id]), let cols = info["cols"] as? Int, let rows = info["rows"] as? Int else { continue }
                let depth = (try store.rows("SELECT depth FROM herdr_panes WHERE terminal=?",[id]).first?["depth"] as? Int64).map(Int.init) ?? 0
                if cols * rows > largest || (cols * rows == largest && depth < shallowest) {
                    largest = cols * rows; shallowest = depth; chosenTerminal=id; chosenDepth=depth; pane = terminal["pane"] as? String ?? pane
                    direction = cols >= rows * 2 ? "right" : "down"
                }
            }
            // Herdr flattens same-axis splits into equal columns/rows. Alternate
            // the second split even on an ultrawide window to retain a grid shape.
            if let first = helpers.first, helpers.count == 1 || !visibleTab {
                let initial = first["split_direction"] as? String == "down" ? "down" : "right"
                direction = chosenDepth % 2 == 0 ? initial : (initial == "right" ? "down" : "right")
            }
        }
        try checkMemory()
        let executable = URL(fileURLWithPath: Launcher.executablePath())
        let installed = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("share/agent-link/pi-extension/index.ts")
        var ancestor = executable.deletingLastPathComponent()
        var source = installed
        for _ in 0..<6 {
            let candidate = ancestor.appendingPathComponent("pi-extension/index.ts")
            if FileManager.default.fileExists(atPath: candidate.path) { source = candidate; break }
            ancestor.deleteLastPathComponent()
        }
        let opt = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("opt/agent-link/share/agent-link/pi-extension/index.ts")
        let extensionPath = environment["AGENT_LINK_PI_EXTENSION"] ?? ([opt,installed, source].first { FileManager.default.fileExists(atPath: $0.path) }?.path ?? "")
        guard FileManager.default.fileExists(atPath: extensionPath) else { throw StoreError(message: "Pi extension not found; set AGENT_LINK_PI_EXTENSION to its absolute path") }
        let socket = environment["AGENT_LINK_SOCKET"] ?? URL(fileURLWithPath: state).appendingPathComponent("link.sock").path
        let prompt = """
        You are \(displayName), runtime ID \(name), a persistent collaborator. Roles are not IDs; never assume another peer is yourself. Your parent agent is \(parent), in Link workspace \(workspace).
        Role: \(role)
        Shared brief (reference material; your own assignment below takes precedence):
        <shared_brief>\(context)</shared_brief>
        Your assignment: \(firstTask)
        Complete your own assignment; do not forward the assignment wording as if it were your result.
        Discover peers using link_peers. Send your first substantive contribution to \(parent), not merely a greeting. For incoming requests, do the requested work, send any requested reply, then link_ack the original message. Do not reply to acknowledgements or keep greeting peers. Stay available for later messages. Your declared harness controls your available tools. Pi has Link tools only; return drafts/results for a file-capable peer to save. Codex retains its file and research tools. Spawn helpers only for concrete useful work; reuse peers and finish your own assignment first. There is no fixed helper-count limit; memory admission still applies. Act on authorized work without asking the operator for routine confirmation.
        """
        // Environment and prompts are passed as argv data, never assembled as shell source.
        let base = ["/usr/bin/env", "AGENT_LINK_HERDR=1", "AGENT_LINK_HOME=\(state)", "AGENT_LINK_SOCKET=\(socket)", "AGENT_LINK_ID=\(name)", "AGENT_LINK_NAME=\(displayName)", "AGENT_LINK_WORKSPACE=\(workspace)", "AGENT_LINK_BIN=\(executable.path)", "AGENT_LINK_PARENT=\(parent)","AGENT_LINK_ROLE=\(role)","AGENT_LINK_PI_EXTENSION=\(extensionPath)"]
        var argv = base + [executable.path,"start",harness,"--name",name,"--display-name",displayName,"--workspace",workspace]
        if harness == "codex" { argv += ["--effort",effort] }
        if !model.isEmpty { argv += ["--model",model] }
        if let directory = request["directory"] as? String { argv += ["--directory",directory] }
        argv += ["--role",prompt]
        try store.execute("INSERT OR REPLACE INTO herdr_helpers(id,parent_id,workspace,state,model,helper_name,split_direction,harness) VALUES(?,?,?,'uncertain',?,?,?,?)", [name,parent,workspace,model,requestedName,direction,harness])
        // Pre-register a mailbox so the parent can send immediately during Pi startup.
        _ = LinkCore(store: store).handle(method: "POST", target: "/v1/register", body: ["id": name, "name": displayName, "workspace": workspace, "harness": harness, "status": "starting", "sessionId": "pending-\(UUID().uuidString)"])
        let assignment = LinkCore(store:store).handle(method:"POST",target:"/v1/send",body:["from":parent,"to":name,"text":firstTask + "\nBrief: " + context,"expectsReply":true])
        guard assignment.status < 300, let initial = assignment.body["message"] as? [String:Any], let requestID = initial["id"] as? String else { throw StoreError(message:"Could not queue helper's initial assignment") }
        argv[argv.count-1] += "\nYour initial assignment is a reply-required message in link_inbox (id: \(requestID)). Read it, then use link_reply with id=\(requestID) and your actual result; it routes the response and acknowledges the assignment."
        if harness == "codex" { argv += ["--","--search"] } else { argv += ["--","--no-builtin-tools","--tools","link_*"] }
        let args: [String: Any] = ["pane": pane, "direction": direction, "argv": argv]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        // Any ambiguous failure holds its slot, preventing an automatic duplicate.
        let created = try command(app, ["do", "pane.split", json])
        guard let terminal = created["terminal"] as? String, let childPane = created["pane"] as? String else { throw StoreError(message: "Herdr response missing terminal/pane; launch is uncertain, inspect Herdr before retrying") }
        try store.execute("UPDATE herdr_helpers SET terminal=?,pane=?,state='starting' WHERE id=?", [terminal, childPane, name])
        try store.execute("INSERT OR REPLACE INTO herdr_panes(terminal,depth) VALUES(?,?)",[chosenTerminal,chosenDepth+1])
        try store.execute("INSERT OR REPLACE INTO herdr_panes(terminal,depth) VALUES(?,?)",[terminal,chosenDepth+1])
        return result(["id": name, "terminal": terminal, "pane": childPane, "state": "starting", "model": model,"displayName":displayName,"harness":harness], reused: false)
    }

    func retire(_ request:[String:Any]) throws -> [String:Any] {
        guard environment["AGENT_LINK_HERDR"] == "1", let caller=environment["AGENT_LINK_ID"], let workspace=environment["AGENT_LINK_WORKSPACE"], let id=request["id"] as? String else { throw StoreError(message:"retire requires an id and a Herdr-enabled Link session") }
        guard !(try store.rows("SELECT name FROM sqlite_master WHERE name='herdr_helpers'")).isEmpty else { throw StoreError(message:"No managed helpers exist yet") }
        guard let row=try store.rows("SELECT * FROM herdr_helpers WHERE id=? AND workspace=?",[id,workspace]).first,
              id == caller || row["parent_id"] as? String == caller else { throw StoreError(message:"Only a collaborator itself or its creator can retire its managed terminal; ask other peers to retire themselves") }
        guard let terminal=row["terminal"] as? String else { throw StoreError(message:"Uncertain launch has no verified terminal; inspect Herdr before retiring it") }
        let app=environment["AGENT_LINK_HERDR_APP"] ?? "herdr-app"
        let layout=try command(app,["ls"])
        var pane:String?
        for space in layout["spaces"] as? [[String:Any]] ?? [] where space["machine"] == nil || space["machine"] is NSNull {
            for tab in space["tabs"] as? [[String:Any]] ?? [] { for item in tab["terminals"] as? [[String:Any]] ?? [] where item["terminal"] as? String == terminal { pane=item["pane"] as? String } }
        }
        guard let pane else { throw StoreError(message:"Managed terminal is not in a visible local Herdr layout; no unrelated pane was closed") }
        try store.execute("UPDATE herdr_helpers SET state='stopping' WHERE id=?",[id])
        try store.execute("UPDATE agents SET status='offline',last_seen=0 WHERE id=?",[id])
        do {
            _ = try command(app,["do","pane.close",String(decoding:try JSONSerialization.data(withJSONObject:["pane":pane]),as:UTF8.self)])
        } catch {
            try? store.execute("UPDATE herdr_helpers SET state='uncertain' WHERE id=?",[id])
            try? store.execute("UPDATE agents SET status='blocked',last_seen=? WHERE id=?",[Int64(Date().timeIntervalSince1970*1000),id])
            throw error
        }
        let hc=environment["AGENT_LINK_HC"] ?? "hc"
        let deadline=Date().addingTimeInterval(3)
        var stopped=false
        repeat {
            if let info=try? command(hc,["get",terminal]), ["finished","exited","dead"].contains(info["state"] as? String ?? "") { stopped=true;break }
            if let inventory=try? command(hc,["ls","--all","--json"]), let list=inventory["terminals"] as? [[String:Any]], !list.contains(where: { $0["address"] as? String == terminal }) { stopped=true;break }
            Thread.sleep(forTimeInterval:0.05)
        } while Date()<deadline
        if stopped { try store.execute("UPDATE herdr_helpers SET state='stopped' WHERE id=?",[id]) }
        return ["id":id,"status":stopped ? "stopped" : "stopping","note":"Closure requested only for the verified managed terminal. Send results before retirement; history is retained."]
    }

    private func result(_ row: [String: Any], reused: Bool) -> [String: Any] {
        ["id": row["id"] ?? "", "parentId":row["parent_id"] ?? environment["AGENT_LINK_ID"] ?? "", "displayName":row["displayName"] ?? row["helper_name"] ?? row["id"] ?? "", "harness":row["harness"] ?? "pi", "terminal": row["terminal"] ?? NSNull(), "pane": row["pane"] ?? NSNull(), "status": row["state"] ?? "uncertain", "model": row["model"] ?? "gemma", "reused": reused, "note": reused ? "Existing collaborator reused; no task is replayed unless a distinct firstTask is supplied. Inspect status; do not assign work to an uncertain/stopping session." : "Mailbox and initial assignment exist. Wait for the substantive result; use link_requests to track it."]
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
