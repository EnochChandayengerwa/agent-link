import Foundation

struct APIResponse {
    var status: Int
    var body: [String: Any]
}

final class LinkCore {
    private let store: SQLiteStore
    private let clock: () -> Int64
    private let messageLimit = 8_000

    init(store: SQLiteStore, clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.store = store
        self.clock = clock
    }

    func handle(method: String, target: String, body: [String: Any] = [:]) -> APIResponse {
        let url = URLComponents(string: "http://link.local\(target)")
        let path = url?.path ?? target
        let query = (url?.queryItems ?? []).reduce(into: [String: String]()) { result, item in
            if let value = item.value { result[item.name] = value }
        }
        do {
            if method == "GET" && path == "/v1/health" { return .init(status: 200, body: ["ok": true, "version": "0.8.0", "features":["reply-tracking"]]) }
            if method == "GET" && path == "/v1/agents" { return try listAgents(workspace: query["workspace"]) }
            if method == "POST" && path == "/v1/register" { return try register(body) }
            if method == "POST" && path == "/v1/status" { return try setStatus(body) }
            if method == "GET" && path == "/v1/requests" { return try requests(agentID:query["agent"] ?? "") }
            if method == "POST" && path == "/v1/requests/cancel" { return try cancelRequest(body) }
            if method == "POST" && path == "/v1/recover" { return try recoverRequests(agentID:body["agent"] as? String ?? "") }
            if method == "POST" && path == "/v1/send" { return try send(body) }
            if method == "GET" && path == "/v1/inbox" { return try inbox(agentID: query["agent"] ?? "", sessionID: query["session"], recover: query["recover"] == "1") }
            if method == "POST" && path == "/v1/ack" { return try acknowledge(body) }
            if method == "POST" && path == "/v1/retry" { return try retry(body) }
            if method == "GET" && path == "/v1/history" { return try history(agentID: query["agent"] ?? "") }
            if method == "GET" && path == "/v1/tasks" { return try listTasks(agentID: query["agent"] ?? "") }
            if method == "POST" && path == "/v1/tasks" { return try createTask(body) }
            if method == "POST" && path.hasPrefix("/v1/tasks/") {
                let taskID = String(path.dropFirst("/v1/tasks/".count))
                return try updateTask(taskID: taskID, body: body)
            }
            return .init(status: 404, body: ["error": "not found"])
        } catch let error as StoreError {
            return .init(status: 400, body: ["error": error.message])
        } catch {
            return .init(status: 500, body: ["error": String(describing: error)])
        }
    }

    private func listAgents(workspace: String?) throws -> APIResponse {
        let cutoff = clock() - 30_000
        let rows: [[String: Any]]
        if let workspace {
            rows = try store.rows("SELECT * FROM agents WHERE workspace=? AND last_seen>=? ORDER BY name,id", [workspace, cutoff])
        } else {
            rows = try store.rows("SELECT * FROM agents WHERE last_seen>=? ORDER BY workspace,name,id", [cutoff])
        }
        return .init(status: 200, body: ["agents": rows.map(agentObject)])
    }

    private func register(_ body: [String: Any]) throws -> APIResponse {
        guard let id = body["id"] as? String, validID(id) else { return .init(status: 400, body: ["error": "invalid agent id"]) }
        let name = clean(body["name"] as? String ?? id, max: 80)
        let harness = clean(body["harness"] as? String ?? "unknown", max: 80)
        let workspace = clean(body["workspace"] as? String ?? "default", max: 100)
        let sessionID = clean(body["sessionId"] as? String ?? "legacy-\(id)", max: 100)
        let status = clean(body["status"] as? String ?? "online", max: 20)
        let capabilities = body["capabilities"] as? [String] ?? []
        let now = clock()
        try store.execute("""
        INSERT INTO agents(id,name,harness,workspace,session_id,capabilities_json,status,last_seen)
        VALUES(?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET name=excluded.name,harness=excluded.harness,
        workspace=excluded.workspace,session_id=excluded.session_id,
        capabilities_json=excluded.capabilities_json,status=excluded.status,last_seen=excluded.last_seen
        """, [id, name, harness, workspace, sessionID, jsonString(capabilities), status, now])
        return .init(status: 200, body: ["agent": ["id": id, "name": name, "harness": harness, "workspace": workspace, "sessionId": sessionID, "capabilities": capabilities, "status": status, "last_seen": now]])
    }

    private func setStatus(_ body: [String: Any]) throws -> APIResponse {
        guard let id = body["id"] as? String else { return .init(status: 400, body: ["error": "id required"]) }
        guard let current = try agent(id) else { return .init(status: 404, body: ["error": "unknown agent"]) }
        let requestedSession = body["sessionId"] as? String
        if let requestedSession, requestedSession != current["session_id"] as? String {
            return .init(status: 409, body: ["error": "agent session has been replaced"])
        }
        let allowed = ["online", "thinking", "working", "blocked"]
        let status = (body["status"] as? String).flatMap { allowed.contains($0) ? $0 : nil } ?? "online"
        try store.execute("UPDATE agents SET status=?,last_seen=? WHERE id=?", [status, clock(), id])
        return .init(status: 200, body: ["id": id, "sessionId": current["session_id"] ?? "", "status": status])
    }

    private func send(_ body: [String: Any]) throws -> APIResponse {
        guard let from = body["from"] as? String, validID(from), let to = body["to"] as? String, validID(to),
              let text = body["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= messageLimit else {
            return .init(status: 400, body: ["error": "from, to and non-empty text (max \(messageLimit) chars) required"])
        }
        guard let sender = try agent(from), let recipient = try agent(to) else { return .init(status: 404, body: ["error": "unknown sender or recipient"]) }
        guard sender["workspace"] as? String == recipient["workspace"] as? String else { return .init(status: 403, body: ["error": "agents must share a workspace to exchange messages"]) }
        let key = body["idempotencyKey"] as? String
        if let key, let old = try store.rows("SELECT * FROM messages WHERE idempotency_key=?", [key]).first {
            return .init(status: 202, body: ["message": messageObject(old, status: "queued")])
        }
        let id = UUID().uuidString.lowercased()
        let taskID = body["taskId"] as? String
        let threadID = body["threadId"] as? String
        let replyTo = body["replyTo"] as? String
        let contextRefs = body["contextRefs"] as? [String] ?? []
        let expectsReply = body["expectsReply"] as? Bool ?? false
        let timeout = max(30,min(3600,body["replyTimeoutSeconds"] as? Int ?? 180)) * 1000
        let now = clock()
        if let replyTo {
            guard let original = try store.rows("SELECT from_id,to_id FROM messages WHERE id=?",[replyTo]).first,
                  original["from_id"] as? String == to, original["to_id"] as? String == from else {
                return .init(status:400,body:["error":"replyTo must be the exact ID of a message from this recipient to you; omit it for a new conversation"])
            }
        }
        do {
            try store.execute("""
            INSERT INTO messages(id,from_id,to_id,text,task_id,thread_id,reply_to,context_json,created,next_attempt,idempotency_key,expects_reply,reply_due,reply_timeout)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [id, from, to, text, taskID, threadID, replyTo, jsonString(contextRefs), now, now, key,expectsReply ? 1 : 0,expectsReply ? now + Int64(timeout) : nil,timeout])
        } catch {
            if let key, let old = try store.rows("SELECT * FROM messages WHERE idempotency_key=?", [key]).first {
                return .init(status: 202, body: ["message": messageObject(old, status: "queued")])
            }
            throw error
        }
        let saved = try store.rows("SELECT * FROM messages WHERE id=?",[id]).first!
        return .init(status:202,body:["message":messageObject(saved,status:"queued")])

    }

    private func inbox(agentID: String, sessionID: String?, recover: Bool) throws -> APIResponse {
        guard let agent = try agent(agentID) else { return .init(status: 404, body: ["error": "unknown agent"]) }
        if let sessionID, sessionID != agent["session_id"] as? String { return .init(status: 409, body: ["error": "agent session has been replaced"]) }
        let now = clock()
        if recover {
            let rows = try store.rows("SELECT * FROM messages WHERE to_id=? AND acknowledged IS NULL ORDER BY created DESC LIMIT 100", [agentID])
            return .init(status: 200, body: ["messages": rows.map { messageObject($0, status: ($0["delivered"] is NSNull) ? "queued" : "delivered") }])
        }
        let rows = try store.transaction { () throws -> [[String: Any]] in
            let found = try store.rows("""
            SELECT * FROM messages WHERE to_id=? AND acknowledged IS NULL AND
              ((? IS NULL AND next_attempt<=?) OR
               (? IS NOT NULL AND (delivered_session IS NULL OR delivered_session<>?)))
            ORDER BY created LIMIT 20
            """, [agentID, sessionID, now, sessionID, sessionID])
            for message in found {
                try store.execute("UPDATE messages SET delivered=?,delivered_session=?,attempts=attempts+1,next_attempt=? WHERE id=?", [now, sessionID, now + 60_000, message["id"]])
            }
            try store.execute("UPDATE agents SET status='online',last_seen=? WHERE id=?", [now, agentID])
            return found
        }
        return .init(status: 200, body: ["messages": rows.map { messageObject($0, status: "delivered") }])
    }

    private func acknowledge(_ body: [String: Any]) throws -> APIResponse {
        guard let id = body["id"] as? String, let agentID = body["agent"] as? String else { return .init(status: 400, body: ["error": "agent and id required"]) }
        if let sessionID = body["sessionId"] as? String {
            guard let current = try agent(agentID), current["session_id"] as? String == sessionID else { return .init(status: 409, body: ["error": "agent session has been replaced"]) }
        }
        let rows = try store.rows("SELECT * FROM messages WHERE id=?", [id])
        guard let row = rows.first, row["to_id"] as? String == agentID, row["acknowledged"] is NSNull else {
            return .init(status: 404, body: ["error": "message not found/already acknowledged"])
        }
        if row["expects_reply"] as? Int64 == 1, row["request_cancelled"] as? Int64 != 1,
           try store.rows("SELECT id FROM messages WHERE reply_to=? AND from_id=? AND to_id=?",[id,agentID,row["from_id"]]).isEmpty {
            return .init(status:409,body:["error":"Reply required before acknowledgement. Use link_send to the sender with replyTo=\(id), including your result or a concrete blocker."])
        }
        try store.execute("UPDATE messages SET acknowledged=? WHERE id=? AND to_id=? AND acknowledged IS NULL", [clock(), id, agentID])
        return .init(status: 200, body: ["id": id, "status": "acknowledged"])
    }

    private func retry(_ body: [String: Any]) throws -> APIResponse {
        guard let id = body["id"] as? String, let agentID = body["agent"] as? String else { return .init(status: 400, body: ["error": "agent and id required"]) }
        try store.execute("UPDATE messages SET next_attempt=?,delivered_session=NULL WHERE id=? AND to_id=? AND acknowledged IS NULL", [clock(), id, agentID])
        let rows = try store.rows("SELECT id FROM messages WHERE id=? AND to_id=? AND acknowledged IS NULL", [id, agentID])
        guard !rows.isEmpty else { return .init(status: 404, body: ["error": "message not found"] ) }
        return .init(status: 200, body: ["id": id, "status": "queued"])
    }

    private func history(agentID: String) throws -> APIResponse {
        guard try agent(agentID) != nil else { return .init(status: 404, body: ["error": "unknown agent"]) }
        let rows = try store.rows("SELECT * FROM messages WHERE from_id=? OR to_id=? ORDER BY created DESC LIMIT 100", [agentID, agentID])
        return .init(status: 200, body: ["messages": rows.map { messageObject($0, status: nil) }])
    }

    private func createTask(_ body: [String: Any]) throws -> APIResponse {
        guard let title = body["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .init(status: 400, body: ["error": "title required"]) }
        guard let ownerID = body["agent"] as? String, let owner = try agent(ownerID) else { return .init(status: 404, body: ["error": "unknown agent"]) }
        let assignee = body["assignee"] as? String
        if let assignee, let target = try agent(assignee), target["workspace"] as? String != owner["workspace"] as? String {
            return .init(status: 403, body: ["error": "assignee must be an agent in your workspace"])
        } else if let assignee, try agent(assignee) == nil { return .init(status: 403, body: ["error": "assignee must be an agent in your workspace"]) }
        let now = clock(), id = UUID().uuidString.lowercased()
        let task: [String: Any] = ["id": id, "title": clean(title, max: 200), "description": clean(body["description"] as? String ?? "", max: 8_000), "created_by": ownerID, "assignee": assignee as Any? ?? NSNull(), "status": assignee == nil ? "open" : "claimed", "created": now, "updated": now, "workspace": owner["workspace"] ?? "default", "notes": [Any]()]
        try store.execute("INSERT INTO tasks(id,title,description,created_by,assignee,status,created,updated,workspace) VALUES(?,?,?,?,?,?,?,?,?)", [id, task["title"] as? String, task["description"] as? String, ownerID, assignee, task["status"] as? String, now, now, owner["workspace"] as? String])
        return .init(status: 201, body: ["task": task])
    }

    private func listTasks(agentID: String) throws -> APIResponse {
        guard let owner = try agent(agentID), let workspace = owner["workspace"] as? String else { return .init(status: 404, body: ["error": "unknown agent"]) }
        let rows = try store.rows("SELECT * FROM tasks WHERE workspace=? ORDER BY updated DESC", [workspace])
        let tasks = try rows.map { row -> [String: Any] in
            let notes = try store.rows("SELECT agent,text,created FROM task_notes WHERE task_id=? ORDER BY created", [row["id"]])
            return taskObject(row, notes: notes)
        }
        return .init(status: 200, body: ["tasks": tasks])
    }

    private func updateTask(taskID: String, body: [String: Any]) throws -> APIResponse {
        guard let ownerID = body["agent"] as? String, let owner = try agent(ownerID), let workspace = owner["workspace"] as? String else { return .init(status: 404, body: ["error": "unknown agent"]) }
        let rows = try store.rows("SELECT * FROM tasks WHERE id=? AND workspace=?", [taskID, workspace])
        guard let task = rows.first else { return .init(status: 404, body: ["error": "task not found in your workspace"]) }
        let assignee: String? = body["assignee"] as? String ?? task["assignee"] as? String
        if let requestedAssignee = body["assignee"] as? String {
            guard let target = try agent(requestedAssignee), target["workspace"] as? String == workspace else { return .init(status: 403, body: ["error": "assignee must be an agent in your workspace"]) }
        }
        let statusValues = ["open", "claimed", "blocked", "done", "cancelled"]
        let status = (body["status"] as? String).flatMap { statusValues.contains($0) ? $0 : nil } ?? task["status"] as? String ?? "open"
        if body["status"] as? String == "claimed", let current = task["assignee"] as? String, current != assignee {
            return .init(status: 409, body: ["error": "task already claimed by \(current)"])
        }
        try store.execute("UPDATE tasks SET assignee=?,status=?,updated=? WHERE id=? AND workspace=?", [assignee, status, clock(), taskID, workspace])
        if let note = body["note"] as? String, !note.isEmpty {
            try store.execute("INSERT INTO task_notes(task_id,agent,text,created) VALUES(?,?,?,?)", [taskID, ownerID, clean(note, max: 2_000), clock()])
        }
        let updated = try store.rows("SELECT * FROM tasks WHERE id=?", [taskID]).first ?? task
        let notes = try store.rows("SELECT agent,text,created FROM task_notes WHERE task_id=? ORDER BY created", [taskID])
        return .init(status: 200, body: ["task": taskObject(updated, notes: notes)])
    }

    // Reply tracking is optional and independent of receipt/acknowledgement.
    private func requests(agentID:String) throws -> APIResponse {
        guard try agent(agentID) != nil else { return .init(status:404,body:["error":"unknown agent"]) }
        let rows = try store.rows("""
        SELECT m.*, EXISTS(SELECT 1 FROM messages r WHERE r.reply_to=m.id AND r.from_id=m.to_id AND r.to_id=m.from_id) AS answered
        FROM messages m WHERE m.from_id=? AND m.expects_reply=1 ORDER BY m.created DESC LIMIT 100
        """,[agentID])
        let result = rows.map { row -> [String:Any] in
            var value = messageObject(row,status:nil)
            value["requestStatus"] = (row["request_cancelled"] as? Int64 == 1) ? "cancelled" : (row["answered"] as? Int64 == 1) ? "answered" : (row["reply_reminders"] as? Int64 ?? 0) >= 2 && (row["reply_due"] as? Int64 ?? 0) <= clock() ? "stalled" : (row["reply_due"] as? Int64 ?? 0) <= clock() ? "overdue" : "waiting"
            return value
        }
        return .init(status:200,body:["requests":result])
    }

    private func cancelRequest(_ body:[String:Any]) throws -> APIResponse {
        guard let id = body["id"] as? String, let owner = body["agent"] as? String,
              !(try store.rows("SELECT id FROM messages WHERE id=? AND from_id=? AND expects_reply=1",[id,owner])).isEmpty else { return .init(status:404,body:["error":"outgoing request not found"]) }
        try store.execute("UPDATE messages SET request_cancelled=1 WHERE id=? AND from_id=?",[id,owner])
        return .init(status:200,body:["id":id,"status":"cancelled"])
    }

    private func recoverRequests(agentID:String) throws -> APIResponse {
        guard try agent(agentID) != nil else { return .init(status:404,body:["error":"unknown agent"]) }
        let counts = try store.transaction { () throws -> (Int,Int) in
            let now = clock()
            let due = try store.rows("""
            SELECT m.* FROM messages m WHERE (m.to_id=? OR m.from_id=?) AND m.expects_reply=1 AND m.request_cancelled=0
            AND m.reply_due<=? AND m.reply_reminders<2
            AND NOT EXISTS(SELECT 1 FROM messages r WHERE r.reply_to=m.id AND r.from_id=m.to_id AND r.to_id=m.from_id)
            ORDER BY m.created LIMIT 4
            """,[agentID,agentID,now])
            for message in due {
                let id = message["id"] as? String ?? ""
                let text = "Link follow-up: request \(id) still has no correlated reply. Do the requested work, then link_send your result (or a concrete blocker) to \(message["from_id"] ?? "") with replyTo=\(id), before link_ack. Original request: \(message["text"] ?? "")"
                // A reminder is not itself a request, so it cannot recursively generate reminders.
                try store.execute("INSERT INTO messages(id,from_id,to_id,text,created,next_attempt,kind) VALUES(?,?,?,?,?,?,'reminder')",[UUID().uuidString.lowercased(),message["from_id"],agentID,text,now,now])
                try store.execute("UPDATE messages SET reply_reminders=reply_reminders+1,reply_due=? WHERE id=?",[now + (message["reply_timeout"] as? Int64 ?? 180000),id])
            }
            let stalled = try store.rows("""
            SELECT m.* FROM messages m WHERE (m.to_id=? OR m.from_id=?) AND m.expects_reply=1 AND m.request_cancelled=0
            AND m.reply_reminders>=2 AND m.reply_due<=? AND m.reply_stall_reported=0
            AND NOT EXISTS(SELECT 1 FROM messages r WHERE r.reply_to=m.id AND r.from_id=m.to_id AND r.to_id=m.from_id)
            ORDER BY m.created LIMIT 4
            """,[agentID,agentID,now])
            for message in stalled {
                let text = "Link service report, not a peer reply: request \(message["id"] ?? "") to \(message["to_id"] ?? "") has no correlated answer after two reminders. Automatic reminders have stopped. Check link_requests and peer availability; choose a bounded next step or report the concrete blocker."
                try store.execute("INSERT INTO messages(id,from_id,to_id,text,created,next_attempt,kind) VALUES(?,?,?,?,?,?,'stall')",[UUID().uuidString.lowercased(),message["to_id"],message["from_id"],text,now,now])
                try store.execute("UPDATE messages SET reply_stall_reported=1 WHERE id=?",[message["id"]])
            }
            return (due.count,stalled.count)
        }
        return .init(status:200,body:["reminders":counts.0,"stalls":counts.1])
    }

    private func agent(_ id: String) throws -> [String: Any]? { try store.rows("SELECT * FROM agents WHERE id=?", [id]).first }

    private func agentObject(_ row: [String: Any]) -> [String: Any] {
        let capabilities = (row["capabilities_json"] as? String).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        return ["id": row["id"] ?? "", "name": row["name"] ?? "", "harness": row["harness"] ?? "unknown", "workspace": row["workspace"] ?? "default", "sessionId": row["session_id"] ?? "", "capabilities": capabilities, "status": row["status"] ?? "online", "last_seen": row["last_seen"] ?? 0]
    }

    private func messageObject(_ row: [String: Any], status: String?) -> [String: Any] {
        let refs = (row["context_json"] as? String).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        var result: [String: Any] = ["id": row["id"] ?? "", "from": row["from_id"] ?? "", "to": row["to_id"] ?? "", "text": row["text"] ?? "", "taskId": row["task_id"] ?? NSNull(), "threadId": row["thread_id"] ?? NSNull(), "replyTo": row["reply_to"] ?? NSNull(), "contextRefs": refs, "created": row["created"] ?? 0, "attempts": row["attempts"] ?? 0]
        result["kind"] = row["kind"] ?? "message"
        result["expectsReply"] = (row["expects_reply"] as? Int64 ?? 0) == 1
        result["replyDue"] = row["reply_due"] ?? NSNull()
        result["replyReminders"] = row["reply_reminders"] ?? 0
        result["delivered"] = row["delivered"] ?? NSNull()
        result["acknowledged"] = row["acknowledged"] ?? NSNull()
        if let status { result["status"] = status }
        return result
    }

    private func taskObject(_ row: [String: Any], notes: [[String: Any]]) -> [String: Any] {
        ["id": row["id"] ?? "", "title": row["title"] ?? "", "description": row["description"] ?? "", "created_by": row["created_by"] ?? "", "assignee": row["assignee"] ?? NSNull(), "status": row["status"] ?? "open", "created": row["created"] ?? 0, "updated": row["updated"] ?? 0, "workspace": row["workspace"] ?? "default", "notes": notes]
    }

    private func validID(_ value: String) -> Bool {
        guard value.utf8.count <= 64 else { return false }
        return value.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]*$", options: .regularExpression) != nil
    }
    private func clean(_ value: String, max: Int) -> String { String(value.prefix(max)) }
    private func jsonString(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }
}
