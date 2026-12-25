import Foundation
import Dispatch

final class MCPServer {
    private let core: LinkCore
    private let id: String
    private let name: String
    private let workspace: String
    private let harness: String
    private let spawner: HerdrSpawner?
    private let sessionID: String

    init(core: LinkCore, id: String, name: String, workspace: String, harness: String, sessionID: String, spawner: HerdrSpawner? = nil) {
        self.spawner = spawner
        self.core = core
        self.id = id
        self.name = name
        self.workspace = workspace
        self.harness = harness
        self.sessionID = sessionID
    }

    func run() {
        let registered = core.handle(method: "POST", target: "/v1/register", body: ["id": id, "name": name, "workspace": workspace, "harness": harness, "sessionId": sessionID,"role":ProcessInfo.processInfo.environment["AGENT_LINK_ROLE"] ?? "","capabilities":spawner == nil ? ["link","reply-tool-v1"] : ["link","reply-tool-v1","spawn:pi","spawn:codex"]])
        guard registered.status < 300 else {
            fputs("Agent Link MCP: \(registered.body["error"] as? String ?? "registration failed")\n", stderr)
            return
        }
        let heartbeat = DispatchSource.makeTimerSource(queue: .global())
        heartbeat.schedule(deadline: .now() + 10, repeating: 10)
        heartbeat.setEventHandler { [core, id, sessionID] in
            _ = core.handle(method:"POST",target:"/v1/recover",body:["agent":id])
            _ = core.handle(method: "POST", target: "/v1/status", body: ["id": id, "sessionId": sessionID, "status": "online"])
        }
        heartbeat.resume()
        defer { heartbeat.cancel() }

        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let response = dispatch(request) {
                write(response)
            }
        }
    }

    private func dispatch(_ request: [String: Any]) -> [String: Any]? {
        let method = request["method"] as? String ?? ""
        let requestID = request["id"]
        if method == "notifications/initialized" { return nil }
        if method == "initialize" {
            return ["jsonrpc": "2.0", "id": requestID ?? NSNull(), "result": [
                "protocolVersion": ((request["params"] as? [String: Any])?["protocolVersion"] as? String) ?? "2024-11-05",
                "capabilities": ["tools": [String: Any]()],
                "instructions": "Identity: \(id); workspace: \(workspace).\n" + linkOperatingContract,
                "serverInfo": ["name": "agent-link", "version": "0.9.0"]
            ]]
        }
        if method == "ping" { return ["jsonrpc": "2.0", "id": requestID ?? NSNull(), "result": [String: Any]()] }
        if method == "tools/list" { return ["jsonrpc": "2.0", "id": requestID ?? NSNull(), "result": ["tools": tools]] }
        if method == "tools/call" {
            let params = request["params"] as? [String: Any] ?? [:]
            do {
                let value = try invoke(name: params["name"] as? String ?? "", arguments: params["arguments"] as? [String: Any] ?? [:])
                return ["jsonrpc": "2.0", "id": requestID ?? NSNull(), "result": ["content": [["type": "text", "text": json(value)]]]]
            } catch {
                return ["jsonrpc": "2.0", "id": requestID ?? NSNull(), "result": ["isError": true, "content": [["type": "text", "text": String(describing: error)]]]]
            }
        }
        guard let requestID else { return nil }
        return ["jsonrpc": "2.0", "id": requestID, "error": ["code": -32601, "message": "Method not found"]]
    }

    private var tools: [[String: Any]] {
        let empty: [String: Any] = ["type": "object", "properties": [String: Any](), "additionalProperties": false]
        var result: [[String: Any]] = [
            ["name": "link_help", "description": "Show Agent Link command and tool reference.", "inputSchema": empty],
            ["name":"link_status","description":"Inspect your actual immutable identity, roles, active peers, incoming messages, and pending requests. Use this after errors or when stuck.","inputSchema":empty],
            ["name":"link_reply","description":"Reply to an incoming message or reminder by ID. Routes to its real sender, correlates the original request, and acknowledges after storing the reply. Duplicate identical replies are reused. Results do not request another reply.","inputSchema":["type":"object","properties":["id":["type":"string"],"text":["type":"string","minLength":1,"maxLength":8000]],"required":["id","text"],"additionalProperties":false]],
            ["name": "link_peers", "description": "Discover online persistent agents in this workspace.", "inputSchema": empty],
            ["name": "link_send", "description": "Send a durable freeform message to another persistent agent. Optional thread, reply, context references and task metadata can organize the conversation.", "inputSchema": ["type": "object", "properties": ["to": ["type": "string"], "text": ["type": "string"], "taskId": ["type": "string"], "threadId": ["type": "string"], "replyTo": ["type": "string", "description":"Exact ID of the incoming message you are replying to, not its replyTo field"], "contextRefs": ["type": "array", "items": ["type": "string"]], "idempotencyKey": ["type": "string"],"expectsReply":["type":"boolean","description":"True only for a question or new assignment needing a reply. Leave false/omit for results, acknowledgements, and FYI updates."],"replyTimeoutSeconds":["type":"integer","minimum":30,"maximum":3600]], "required": ["text"], "additionalProperties": false]],
            ["name": "link_inbox", "description": "Read all unacknowledged messages for this agent, including messages presented automatically.", "inputSchema": empty],
            ["name": "link_ack", "description": "Acknowledge after acting and sending a required reply; reply-required requests reject premature acknowledgement.", "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"], "additionalProperties": false]],
            ["name":"link_requests", "description":"List outgoing reply-required requests and their waiting/answered/overdue/stalled status, or cancel one. Acknowledgement alone is not a reply.", "inputSchema":["type":"object","properties":["action":["type":"string","enum":["list","cancel"]],"id":["type":"string"]],"additionalProperties":false]],
            ["name": "link_history", "description": "Review recent messages sent or received by this agent.", "inputSchema": empty],
            ["name": "link_runs", "description": "Create or inspect a durable collaborative run.", "inputSchema": ["type": "object", "properties": ["action": ["type": "string", "enum": ["list", "create", "get"]], "runId": ["type": "string"], "objective": ["type": "string"]], "required": ["action"], "additionalProperties": false]],
            ["name": "link_artifacts", "description": "Register or inspect durable artifact references for collaborative work.", "inputSchema": ["type": "object", "properties": ["action": ["type": "string", "enum": ["list", "register", "get"]], "artifactId": ["type": "string"], "runId": ["type": "string"], "kind": ["type": "string"], "uri": ["type": "string"], "title": ["type": "string"], "checksum": ["type": "string"], "metadata": ["type": "object"]], "required": ["action"], "additionalProperties": false]],
            ["name": "link_tasks", "description": "Manage durable shared tasks and dependency graphs. Messages remain the communication primitive.", "inputSchema": ["type": "object", "properties": ["action": ["type": "string", "enum": ["list", "create", "claim", "update", "note"]], "taskId": ["type": "string"], "runId": ["type": "string"], "dependsOn": ["type": "array", "items": ["type": "string"]], "title": ["type": "string"], "description": ["type": "string"], "assignee": ["type": "string"], "status": ["type": "string", "enum": ["open", "claimed", "blocked", "done", "cancelled"]], "note": ["type": "string"]], "required": ["action"], "additionalProperties": false]]
        ]
        if spawner != nil {
            result.append(["name":"link_retire","description":"Close a managed collaborator after results are delivered. Only itself or its creator may retire it; no unrelated terminal can be closed. History is retained.","inputSchema":["type":"object","properties":["id":["type":"string"]],"required":["id"],"additionalProperties":false]])
            result.append(["name":"link_spawn","description":"Create/reuse a collaborator in Herdr. Names accept mixed case and spaces; returned id is authoritative. No fixed helper-count limit; Mac memory admission applies. Helpers can spawn collaborators. Give a concrete firstTask and meaningful context. harness=pi uses gemma/inkling with Link tools; harness=codex uses a cloud Codex session with files, live web search, low effort by default and automatic wake-up. Reuse existing peers before spawning.","inputSchema":["type":"object","properties":["name":["type":"string","minLength":1,"maxLength":80],"role":["type":"string","maxLength":2000],"context":["type":"string","maxLength":5500],"firstTask":["type":"string","maxLength":2000],"harness":["type":"string","enum":["pi","codex"]],"model":["type":"string","maxLength":100],"effort":["type":"string","enum":["low","medium","high"]],"directory":["type":"string","description":"Existing working directory for the helper"],"placement":["type":"string","enum":["right","down"]]],"required":["name","role"],"additionalProperties":false]])
        }
        let readOnly=Set(["link_help","link_status","link_peers","link_history","link_runs"])
        for index in result.indices {
            let name=result[index]["name"] as? String ?? ""
            if readOnly.contains(name) { result[index]["annotations"]=["readOnlyHint":true,"openWorldHint":false] }
        }
        return result
    }

    private func invoke(name tool: String, arguments: [String: Any]) throws -> Any {
        let response: APIResponse
        switch tool {
        case "link_help": return ["identity":id,"workspace":workspace,"reference":linkCommandReference,"operatingContract":linkOperatingContract]
        case "link_status":
            response = core.handle(method:"GET",target:"/v1/status?agent=\(queryValue(id))")
            return response.body
        case "link_reply":
            response = core.handle(method:"POST",target:"/v1/reply",body:["agent":id,"sessionId":sessionID,"id":arguments["id"] ?? "","text":arguments["text"] ?? ""])
            guard response.status < 300 else { throw MCPError(message:response.body["error"] as? String ?? "reply failed") }
            return response.body
        case "link_retire":
            guard let spawner else { throw MCPError(message:"Herdr integration is disabled") }; return try spawner.retire(arguments)
        case "link_spawn":
            guard let spawner else { throw MCPError(message: "Herdr spawning is disabled") }
            return try spawner.spawn(arguments)
        case "link_peers":
            response = core.handle(method: "GET", target: "/v1/agents?workspace=\(queryValue(workspace))")
            return ((response.body["agents"] as? [[String: Any]]) ?? []).filter { $0["id"] as? String != id }
        case "link_send":
            var body = arguments; body["from"] = id
            response = core.handle(method: "POST", target: "/v1/send", body: body)
            guard response.status < 300, let message = response.body["message"] else { throw MCPError(message: response.body["error"] as? String ?? "send failed") }
            return message
        case "link_inbox":
            response = core.handle(method: "GET", target: "/v1/inbox?agent=\(queryValue(id))&recover=1")
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "inbox failed") }
            return response.body["messages"] ?? []
        case "link_ack":
            response = core.handle(method: "POST", target: "/v1/ack", body: ["agent": id, "sessionId": sessionID, "id": arguments["id"] ?? ""])
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "ack failed") }
            return response.body
        case "link_requests":
            response = core.handle(method:arguments["action"] as? String == "cancel" ? "POST" : "GET",target:arguments["action"] as? String == "cancel" ? "/v1/requests/cancel" : "/v1/requests?agent=\(queryValue(id))",body:["agent":id,"id":arguments["id"] ?? ""])
            guard response.status < 300 else { throw MCPError(message:response.body["error"] as? String ?? "request query failed") }
            return response.body["requests"] ?? response.body
        case "link_history":
            response = core.handle(method: "GET", target: "/v1/history?agent=\(queryValue(id))")
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "history failed") }
            return response.body["messages"] ?? []
        case "link_runs":
            let action = arguments["action"] as? String ?? "list"
            if action == "create" {
                var body = arguments; body["agent"] = id
                response = core.handle(method: "POST", target: "/v1/runs", body: body)
            } else if action == "get" {
                guard let runID = arguments["runId"] as? String else { throw MCPError(message: "runId required") }
                response = core.handle(method: "GET", target: "/v1/runs/\(queryValue(runID))?agent=\(queryValue(id))")
            } else {
                response = core.handle(method: "GET", target: "/v1/runs?agent=\(queryValue(id))")
            }
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "run operation failed") }
            return response.body["run"] ?? response.body["runs"] ?? NSNull()
        case "link_artifacts":
            let action = arguments["action"] as? String ?? "list"
            if action == "register" {
                var body = arguments; body["agent"] = id
                response = core.handle(method: "POST", target: "/v1/artifacts", body: body)
            } else if action == "get" {
                guard let artifactID = arguments["artifactId"] as? String else { throw MCPError(message: "artifactId required") }
                response = core.handle(method: "GET", target: "/v1/artifacts/\(queryValue(artifactID))?agent=\(queryValue(id))")
            } else {
                let runQuery = (arguments["runId"] as? String).map { "&runId=\(queryValue($0))" } ?? ""
                response = core.handle(method: "GET", target: "/v1/artifacts?agent=\(queryValue(id))\(runQuery)")
            }
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "artifact operation failed") }
            return response.body["artifact"] ?? response.body["artifacts"] ?? NSNull()
        case "link_tasks":
            let action = arguments["action"] as? String ?? ""
            if action == "list" {
                let runQuery = (arguments["runId"] as? String).map { "&runId=\(queryValue($0))" } ?? ""
                response = core.handle(method: "GET", target: "/v1/tasks?agent=\(queryValue(id))\(runQuery)")
            } else if action == "create" {
                var body = arguments; body["agent"] = id
                response = core.handle(method: "POST", target: "/v1/tasks", body: body)
            } else {
                guard let taskID = arguments["taskId"] as? String else { throw MCPError(message: "taskId required") }
                var body: [String: Any] = ["agent": id]
                if action == "claim" { body["assignee"] = id; body["status"] = "claimed" }
                else { body["assignee"] = arguments["assignee"] ?? NSNull(); body["status"] = arguments["status"] ?? NSNull() }
                if let runID = arguments["runId"] { body["runId"] = runID }
                if let dependsOn = arguments["dependsOn"] { body["dependsOn"] = dependsOn }
                if let note = arguments["note"] { body["note"] = note }
                let encodedID = taskID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskID
                response = core.handle(method: "POST", target: "/v1/tasks/\(encodedID)", body: body)
            }
            guard response.status < 300 else { throw MCPError(message: response.body["error"] as? String ?? "task operation failed") }
            return response.body["task"] ?? response.body["tasks"] ?? NSNull()
        default: throw MCPError(message: "unknown tool: \(tool)")
        }
    }

    private func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    private func queryValue(_ value: String) -> String {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]), let line = String(data: data, encoding: .utf8) else { return }
        print(line)
        fflush(stdout)
    }
}

private struct MCPError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
