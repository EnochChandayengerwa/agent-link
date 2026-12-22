import Foundation
import Darwin

nonisolated(unsafe) private var launcherSignal: Int32 = 0

/// Starts the existing harnesses with a shared Link configuration. No model/router runtime.
final class Launcher {
    private var environment = ProcessInfo.processInfo.environment
    private var owned: [Process] = []
    private let executable = Launcher.executablePath()

    static func executablePath() -> String {
        let invoked = CommandLine.arguments[0]
        if invoked.contains("/") { return URL(fileURLWithPath:invoked).standardizedFileURL.path }
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":",omittingEmptySubsequences:false) {
            let candidate = URL(fileURLWithPath:directory.isEmpty ? FileManager.default.currentDirectoryPath : String(directory)).appendingPathComponent(invoked).standardizedFileURL.path
            if FileManager.default.isExecutableFile(atPath:candidate) { return candidate }
        }
        return Bundle.main.executableURL?.path ?? invoked
    }

    static func installMenus() throws {
        let directory = ProcessInfo.processInfo.environment["HERDR_APP_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/herdr-app").path
        let file = URL(fileURLWithPath: directory).appendingPathComponent("programs.json")
        guard FileManager.default.fileExists(atPath: directory) else { throw StoreError(message: "Start Herdr once before installing its launchers") }
        var root = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]) ?? [:]
        // Refuse to overwrite an existing malformed configuration.
        if FileManager.default.fileExists(atPath: file.path) { guard let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any] else { throw StoreError(message: "Herdr programs.json must be an object") }; root = parsed }
        guard root["programs"] == nil || root["programs"] is [String:Any] else { throw StoreError(message: "Herdr programs entry must be an object") }
        var programs = root["programs"] as? [String: Any] ?? [:]
        let binary = executablePath()
        for (id,name,args) in [("agent-link-pi","Pi + Link — Gemma",["start","pi"]),("agent-link-inkling","Pi + Link — Inkling",["start","pi","--model","inkling"]),("agent-link-codex","Codex + Link",["start","codex"]),("agent-link-claude","Claude Code + Link",["start","claude"]),("agent-link-copilot","Copilot + Link",["start","copilot"])] {
            programs[id] = ["name": name, "run": [binary] + args, "tile": "#4285f4"]
        }
        root["programs"] = programs
        if FileManager.default.fileExists(atPath: file.path) {
            let backup = file.appendingPathExtension("agent-link-backup-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: file, to: backup)
        }
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted,.sortedKeys]).write(to: file, options: .atomic)
        print("Added Pi + Link — Gemma, Pi + Link — Inkling, Codex + Link, Claude Code + Link, and Copilot + Link to Herdr's new-terminal menu.")
    }

    func run(_ arguments: [String]) throws {
        guard let kind = arguments.first, ["pi","codex","claude","copilot"].contains(kind) else { throw StoreError(message: "Use agent-link start pi|codex|claude|copilot [--name ID] [--workspace NAME] [--model MODEL] [--role TEXT] [--resume UUID] [-- harness options]") }
        var options: [String: String] = [:], extra: [String] = []
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--" { extra = Array(arguments.dropFirst(index+1)); break }
            guard ["--name","--workspace","--model","--role","--resume","--effort","--directory","--display-name"].contains(arg), index+1 < arguments.count else { throw StoreError(message: "Unknown or incomplete launcher option: \(arg)") }
            options[arg] = arguments[index+1]; index += 2
        }
        if let directory = options["--directory"] {
            guard FileManager.default.changeCurrentDirectoryPath((directory as NSString).expandingTildeInPath) else { throw StoreError(message:"directory must exist and be accessible") }
            environment["PWD"] = FileManager.default.currentDirectoryPath
        }
        guard kind != "pi" || options["--resume"] == nil else { throw StoreError(message: "For Pi session controls, pass options after --") }
        let terminal = environment["HC_TERMINAL_ID"]
        var workspace = options["--workspace"] ?? environment["AGENT_LINK_WORKSPACE"]
        if workspace == nil, let terminal {
            let info = try captured(environment["AGENT_LINK_HC"] ?? "hc", ["get",terminal])
            let value = try JSONSerialization.jsonObject(with: info) as? [String: Any]
            guard let labels = value?["labels"] as? [String: String], let space = labels["herdr.space"] else { throw StoreError(message: "Cannot identify the Herdr space; use --workspace explicitly") }
            workspace = "herdr-" + space
        }
        workspace = workspace ?? "default"
        let displayName = options["--display-name"] ?? options["--name"] ?? environment["AGENT_LINK_NAME"] ?? environment["AGENT_LINK_ID"] ?? (kind + "-" + (terminal ?? String(getpid())))
        guard displayName.count<=80 else { throw StoreError(message:"name exceeds 80 characters") }
        var id = linkAgentSlug(options["--name"] ?? environment["AGENT_LINK_ID"] ?? displayName)
        guard id.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$", options: .regularExpression) != nil else { throw StoreError(message: "Invalid agent name; use letters, numbers, dot, underscore or hyphen, max 64 characters") }
        guard let workspace, !workspace.isEmpty, workspace.count <= 100 else { throw StoreError(message: "Invalid workspace name") }
        let state = URL(fileURLWithPath: environment["AGENT_LINK_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-link").path).standardizedFileURL.path
        let socket = environment["AGENT_LINK_SOCKET"] ?? state + "/link.sock"
        try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
        _ = chmod(state,0o700)
        let identities = try SQLiteStore(path:state + "/link.sqlite")
        try identities.transaction {
            let known = try identities.rows("SELECT workspace FROM agents WHERE id=?",[id]).first
            if let previous = known?["workspace"] as? String, previous != workspace {
                id = linkScopedID(id,workspace:workspace)
                if let collision = try identities.rows("SELECT workspace FROM agents WHERE id=?",[id]).first,
                   collision["workspace"] as? String != workspace { throw StoreError(message:"Scoped identity collision; choose another --name") }
            }
            try identities.execute("INSERT OR IGNORE INTO agents(id,name,harness,workspace,status,last_seen) VALUES(?,?,?,?,?,?)",[id,id,kind,workspace,"starting",Int64(Date().timeIntervalSince1970 * 1000)])
        }
        identities.close()
        let lock = open(state + "/launcher-" + id + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw StoreError(message: "Cannot open identity lock") }
        defer { close(lock) }
        guard flock(lock,LOCK_EX | LOCK_NB) == 0 else { throw StoreError(message: "Agent \(id) already has a launcher; use another --name") }
        environment["AGENT_LINK_HOME"] = state; environment["AGENT_LINK_SOCKET"] = socket
        environment["AGENT_LINK_ID"] = id; environment["AGENT_LINK_WORKSPACE"] = workspace
        environment["AGENT_LINK_NAME"] = displayName; environment["AGENT_LINK_BIN"] = executable
        if terminal != nil { environment["AGENT_LINK_HERDR"] = "1" } else { environment.removeValue(forKey: "AGENT_LINK_HERDR") }
        try ensureService(state: state, socket: socket)
        log("\(id) · workspace \(workspace) · Link ready\(terminal == nil ? "" : " · helper spawning enabled")")
        log("Tools: link_help · link_status · link_peers · link_send · link_reply · link_inbox · link_ack · link_history · link_requests · link_tasks · link_spawn/link_retire (Herdr). These are agent tools, not shell commands. Pi: /link. Terminal: agent-link cheatsheet.")
        // Caught signal handlers reset on exec, so the harness retains normal Ctrl+C.
        let oldINT = signal(SIGINT, { _ in })
        let oldTERM = signal(SIGTERM, { value in launcherSignal = value })
        let oldHUP = signal(SIGHUP, { value in launcherSignal = value })
        defer { for child in owned.reversed() { stop(child) }; signal(SIGINT,oldINT); signal(SIGTERM,oldTERM); signal(SIGHUP,oldHUP) }
        if kind == "pi" {
            let model = options["--model"] ?? "gemma"
            let models = ["gemma":"gemma-4-e4b-it-4bit","inkling":"Inkling-2-Mini-MLX-3bit"]
            guard let modelID = models[model] else { throw StoreError(message: "Pi launcher model must be gemma or inkling") }
            let ext = try piExtension()
            let args = ["--provider","omlx","--model",modelID,"--thinking","off","--no-context-files","--no-skills","--no-prompt-templates","--no-extensions","--no-mcp","--extension",ext] + extra + (options["--role"].map { [$0] } ?? [])
            let child = try start(environment["AGENT_LINK_PI"] ?? "pi", args)
            try supervise(child)
        } else if kind == "claude" || kind == "copilot" {
            let harness = kind == "claude" ? "claude-code" : "copilot-cli"
            let server: [String:Any] = ["type":kind == "claude" ? "stdio" : "local", "command":executable, "args":["mcp","serve"], "env":mcpEnvironment(state:state,socket:socket,id:id,workspace:workspace,harness:harness)]
            var configured = server
            if kind == "copilot" { configured["tools"] = ["*"] }
            let config = json(["mcpServers":["agent-link":configured]])
            var args = [kind == "claude" ? "--mcp-config" : "--additional-mcp-config", config]
            if kind == "claude" {
                // A recognized fixed-arity option also terminates Claude's variadic --mcp-config.
                args += ["--append-system-prompt","Identity: \(id); workspace: \(workspace).\n" + linkOperatingContract]
            }
            if let model = options["--model"] { args += ["--model",model] }
            if let resume = options["--resume"] { args += ["--resume",resume] }
            args += extra
            if let role = options["--role"] { args += kind == "claude" ? ["--",role] : ["--interactive",role] }
            log("\(harness) · Link MCP configured · automatic inbox wake-up is not supported; ask the agent to check link_inbox")
            let key = kind == "claude" ? "AGENT_LINK_CLAUDE_BIN" : "AGENT_LINK_COPILOT_BIN"
            try supervise(start(environment[key] ?? kind,args))
        } else {
            let binary = environment["AGENT_LINK_CODEX_BIN"] ?? "codex"
            let mcpEnv = mcpEnvironment(state:state,socket:socket,id:id,workspace:workspace,harness:"codex-cli")
            var config: [String: Any] = ["mcp_servers.agent-link.command":executable,"mcp_servers.agent-link.args":["mcp","serve"],"mcp_servers.agent-link.env":mcpEnv]
            if let effort = options["--effort"] {
                guard ["low","medium","high"].contains(effort) else { throw StoreError(message:"--effort must be low, medium, or high") }
                config["model_reasoning_effort"] = effort
            }
            var flags: [String] = []
            for key in config.keys.sorted() { flags += ["-c",key + "=" + toml(config[key]!)] }
            if let model = options["--model"] { flags += ["--model",model] }
            let cwd = FileManager.default.currentDirectoryPath
            let thread: String
            if let resume = options["--resume"] {
                guard UUID(uuidString: resume) != nil else { throw StoreError(message: "--resume requires an exact Codex UUID") }
                thread = resume
            } else { thread = try createThread(binary: binary, cwd: cwd, config: config, model: options["--model"]) }
            let store = try SQLiteStore(path: state + "/link.sqlite")
            defer { store.close() }
            _ = LinkCore(store: store).handle(method: "POST", target: "/v1/register", body: ["id":id,"workspace":workspace,"harness":"codex-cli","status":"starting","sessionId":"launcher-\(UUID().uuidString)"])
            let child = try start(binary, ["resume",thread] + flags + extra + (options["--role"].map { [$0] } ?? []))
            let wakeLog = try logHandle(state + "/codex-" + id + "-watch.log")
            defer { try? wakeLog.close() }
            _ = try start(executable,["codex","watch","--agent",id,"--thread",thread,"--codex",binary],output: wakeLog)
            log("Codex thread \(thread) · automatic wake-up attached")
            try supervise(child)
        }
    }

    private func mcpEnvironment(state:String,socket:String,id:String,workspace:String,harness:String) -> [String:String] {
        var result = ["AGENT_LINK_HOME":state,"AGENT_LINK_SOCKET":socket,"AGENT_LINK_ID":id,"AGENT_LINK_NAME":environment["AGENT_LINK_NAME"] ?? id,"AGENT_LINK_WORKSPACE":workspace,"AGENT_LINK_HARNESS":harness]
        if let terminal = environment["HC_TERMINAL_ID"] { result["HC_TERMINAL_ID"] = terminal; result["AGENT_LINK_HERDR"] = "1" }
        for key in ["AGENT_LINK_PARENT","AGENT_LINK_ROLE","AGENT_LINK_CODEX_BIN","HERDR_APP_HOME","AGENT_LINK_PI_EXTENSION","AGENT_LINK_PI","AGENT_LINK_HC","AGENT_LINK_HERDR_APP","AGENT_LINK_SPAWN_MIN_FREE_GB"] { if let value = environment[key] { result[key] = value } }
        return result
    }

    private func supervise(_ process: Process) throws {
        let terminal = FileHandle.standardInput.fileDescriptor
        let foreground = tcgetpgrp(terminal)
        let previousTTOU = signal(SIGTTOU,SIG_IGN)
        if foreground >= 0 {
            guard tcsetpgrp(terminal,getpgid(process.processIdentifier)) == 0 else { throw StoreError(message: "Cannot give the harness terminal control") }
            kill(process.processIdentifier,SIGCONT)
        }
        defer {
            if foreground >= 0 { _ = tcsetpgrp(terminal,foreground) }
            signal(SIGTTOU,previousTTOU)
        }
        while process.isRunning {
            if launcherSignal != 0 { stop(process); break }
            // An adapter dying must be visible; do not silently claim wake-up remains active.
            if let failed = owned.first(where: { $0 !== process && !$0.isRunning }) { throw StoreError(message: "Launcher companion exited (\(failed.terminationStatus)); check the watcher log") }
            Thread.sleep(forTimeInterval: 0.2)
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw StoreError(message: "Harness exited with status \(process.terminationStatus)") }
    }

    private func start(_ binary: String, _ args: [String], output: FileHandle? = nil) throws -> Process {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = [binary] + args; process.environment = environment
        process.standardInput = output == nil ? FileHandle.standardInput : FileHandle.nullDevice
        process.standardOutput = output ?? FileHandle.standardOutput; process.standardError = output ?? FileHandle.standardError
        try process.run(); owned.append(process); return process
    }

    private func stop(_ process: Process) {
        guard process.isRunning else { return }; process.terminate()
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier,SIGKILL) }; process.waitUntilExit()
    }

    private func ensureService(state: String, socket: String) throws {
        let lock = open(state + "/service-start.lock",O_CREAT | O_RDWR | O_CLOEXEC,0o600)
        guard lock >= 0 else { throw StoreError(message: "Cannot open service-start lock") }; defer { close(lock) }
        guard flock(lock,LOCK_EX) == 0 else { throw StoreError(message: "Cannot lock service startup") }
        if let existing = serviceHealth(socket) {
            if (existing["features"] as? [String] ?? []).contains("reply-tool-v1") { return }
            // Upgrade only a launcher-recorded process proven to own this exact socket.
            let record = URL(fileURLWithPath:state + "/service.pid")
            guard let text = try? String(contentsOf:record,encoding:.utf8), let pid = Int32(text.trimmingCharacters(in:.whitespacesAndNewlines)), pid > 1,
                  let args = try? captured("/bin/ps",["-p",String(pid),"-o","command="]),
                  String(decoding:args,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix("/agent-link serve"),
                  let owners = try? captured("/usr/sbin/lsof",["-a","-p",String(pid),"-U","-Fn"]),
                  String(decoding:owners,as:UTF8.self).split(separator:"\n").contains(Substring("n" + socket)) else {
                throw StoreError(message:"An older Link service owns this socket. Restart its agent-link serve process, then relaunch; do not delete workspaces or the database.")
            }
            log("Upgrading the launcher-managed Link service; mailboxes and agent terminals are preserved")
            guard kill(pid,SIGTERM) == 0 else { throw StoreError(message:"Could not stop the old Link service") }
            let deadline = Date().addingTimeInterval(3)
            while kill(pid,0) == 0 && Date() < deadline { Thread.sleep(forTimeInterval:0.05) }
            guard serviceHealth(socket) == nil else { throw StoreError(message:"Old Link service has not stopped; retry shortly") }
        }
        let log = try logHandle(state + "/service.log"); defer { try? log.close() }
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = ["serve"]; process.environment = environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = log; process.standardError = log
        try process.run()
        let pidFile = state + "/service.pid"
        FileManager.default.createFile(atPath:pidFile,contents:Data(String(process.processIdentifier).utf8),attributes:[.posixPermissions:0o600])
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline {
            if healthy(socket) { return } // Shared service intentionally outlives this launcher.
            Thread.sleep(forTimeInterval: 0.1)
        }
        stop(process)
        throw StoreError(message: "Could not start Link; inspect \(state)/service.log")
    }

    private func serviceHealth(_ socket:String) -> [String:Any]? {
        guard let data = try? captured("/usr/bin/curl",["--silent","--fail","--max-time","1","--unix-socket",socket,"http://localhost/v1/health"],timeout:2),
              let value = try? JSONSerialization.jsonObject(with:data) as? [String:Any], value["ok"] as? Bool == true else { return nil }
        return value
    }

    private func healthy(_ socket:String) -> Bool {
        (serviceHealth(socket)?["features"] as? [String] ?? []).contains("reply-tool-v1")
    }

    private func piExtension() throws -> String {
        if let path = environment["AGENT_LINK_PI_EXTENSION"], FileManager.default.fileExists(atPath: path) { return path }
        let opt = URL(fileURLWithPath:executable).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("opt/agent-link/share/agent-link/pi-extension/index.ts")
        if FileManager.default.fileExists(atPath:opt.path) { return opt.path }
        var directory = URL(fileURLWithPath: executable).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            for suffix in ["share/agent-link/pi-extension/index.ts","pi-extension/index.ts"] {
                let candidate = directory.appendingPathComponent(suffix)
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate.path }
            }
            directory.deleteLastPathComponent()
        }
        throw StoreError(message: "Pi extension missing; reinstall Agent Link or set AGENT_LINK_PI_EXTENSION")
    }

    private func createThread(binary: String, cwd: String, config: [String:Any], model: String?) throws -> String {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = [binary,"app-server","--stdio"]; process.environment = environment
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.standardError
        try process.run(); defer { try? input.fileHandleForWriting.close(); stop(process) }
        func send(_ object: [String: Any]) throws { try input.fileHandleForWriting.write(contentsOf: Data((json(object)+"\n").utf8)) }
        var buffer = Data()
        func receive(_ id: Int) throws -> [String:Any] {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if let newline = buffer.firstIndex(of: 10) {
                    let line = buffer[..<newline]; buffer.removeSubrange(...newline)
                    if let value = try? JSONSerialization.jsonObject(with: line) as? [String:Any], value["id"] as? Int == id {
                        if let error = value["error"] { throw StoreError(message: "Codex thread creation: \(json(error))") }
                        return value["result"] as? [String:Any] ?? [:]
                    }
                    continue
                }
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor,events: Int16(POLLIN),revents: 0)
                if poll(&descriptor,1,100) > 0 {
                    let chunk = output.fileHandleForReading.availableData
                    guard !chunk.isEmpty else { throw StoreError(message: "Codex app-server closed before thread creation") }
                    buffer.append(chunk)
                    guard buffer.count < 2_000_000 else { throw StoreError(message: "Codex startup response too large") }
                }
                if launcherSignal != 0 { throw StoreError(message: "Launcher interrupted") }
            }
            throw StoreError(message: "Codex thread creation timed out")
        }
        try send(["method":"initialize","id":0,"params":["clientInfo":["name":"agent_link_launcher","version":"0.9.0"]]])
        _ = try receive(0); try send(["method":"initialized","params": [String:Any]()])
        var params: [String:Any] = ["cwd":cwd,"ephemeral":false,"config":config]
        if let model { params["model"] = model }
        try send(["method":"thread/start","id":1,"params":params])
        let result = try receive(1)
        guard let thread = result["thread"] as? [String:Any], let id = thread["id"] as? String, UUID(uuidString: id) != nil else { throw StoreError(message: "Codex did not return a thread UUID") }
        // Naming materializes a new empty thread so the CLI can resume it without
        // spending a model turn merely to initialize launcher state.
        try send(["method":"thread/name/set","id":2,"params":["threadId":id,"name":"Agent Link · " + (environment["AGENT_LINK_ID"] ?? "codex")]])
        _ = try receive(2)
        // Closing the protocol stream lets the server flush and release the writer.
        try input.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        return id
    }

    private func captured(_ binary: String, _ args: [String], timeout: TimeInterval = 10) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = [binary] + args; process.environment = environment
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        // These probes have small responses; bound the output and wait without blocking on EOF.
        var data = Data(); let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var descriptor = pollfd(fd:output.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)
            if poll(&descriptor,1,50) > 0 { let part = output.fileHandleForReading.availableData; data.append(part); if part.isEmpty { break } }
            if data.count > 1_000_000 { stop(process); throw StoreError(message:"Probe output too large") }
        }
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { stop(process); throw StoreError(message:"Probe timed out: \(binary)") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw StoreError(message:"Probe failed: \(binary)") }
        return data
    }

    private func logHandle(_ path: String) throws -> FileHandle {
        if !FileManager.default.fileExists(atPath:path) { FileManager.default.createFile(atPath:path,contents:nil,attributes:[.posixPermissions:0o600]) }
        let handle = try FileHandle(forWritingTo:URL(fileURLWithPath:path)); try handle.seekToEnd(); return handle
    }
    private func toml(_ value: Any) -> String {
        if let object = value as? [String:Any] { return "{" + object.keys.sorted().map { json($0) + "=" + toml(object[$0]!) }.joined(separator:",") + "}" }
        if let array = value as? [Any] { return "[" + array.map(toml).joined(separator:",") + "]" }
        return json(value)
    }
    private func json(_ value: Any) -> String { String(decoding:(try? JSONSerialization.data(withJSONObject:value,options:[.fragmentsAllowed,.withoutEscapingSlashes])) ?? Data("null".utf8),as:UTF8.self) }
    private func log(_ text: String) { fputs("Agent Link: \(text)\n",stderr) }
}
