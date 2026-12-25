import Foundation

let linkOperatingContract = """
Tools: link_help, link_status, link_peers, link_send, link_reply, link_inbox, link_ack, link_history, link_requests, link_tasks; link_spawn when Herdr-enabled. Use actual tool calls instead of narrating future ones.
Your runtime ID is immutable; a role/title never makes you another peer. Use link_status when unsure. Link tools are functions, not shell commands. @mentions do not deliver messages.
Act now on authorized reversible work. Failed tool calls are NOT queued or executed: correct the arguments, inspect link_status, reassign a missing role, or do the work yourself. Never wait for a nonexistent peer or an unsuccessful send.
For results, prefer link_reply {id,text}: it derives the recipient, handles reminders, and acknowledges after storing the reply. Do not request a reply to a result/FYI. Use link_send {to,text,expectsReply:true} for new questions or delegated work. Use actual IDs from tool results/peers.
Spawning has no fixed count ceiling and accepts mixed case/spaces in names. Memory admission still applies. Pi collaborators have Link tools; Codex collaborators have their normal files/research tools and automatic wake-up. Spawn only for concrete useful work, reuse peers, and return actual contributions rather than greeting or forwarding assignments.
Keep updates brief. Choose provisional assumptions when safe, finish an observable deliverable, and have a file-capable peer save it. Do not ask the operator to say go again; preserve harness permissions. Stop only at completion or a concrete blocker/dependency.
"""

// Stable namespace for friendly-name collisions; not a cryptographic identifier.
func linkScopedID(_ name:String, workspace:String) -> String {
    let hash = (workspace + "\0" + name).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    return "h-" + String(hash,radix:16) + "-" + String(name.prefix(42))
}

func linkAgentSlug(_ display:String) -> String {
    let pieces = display.lowercased().unicodeScalars.map { scalar -> String in
        let n=scalar.value
        return (n>=97 && n<=122) || (n>=48 && n<=57) || "._-".unicodeScalars.contains(scalar) ? String(scalar) : "-"
    }.joined().split(separator:"-",omittingEmptySubsequences:true).joined(separator:"-")
    let safe=String(pieces.trimmingCharacters(in:CharacterSet(charactersIn:"._-")).prefix(64))
    return safe.isEmpty ? linkScopedID("agent",workspace:display) : safe
}

struct CollaborationError: Error {
    let status: Int
    let message: String

    init(_ status: Int, _ message: String) {
        self.status = status
        self.message = message
    }
}

struct Collaboration {
    let store: SQLiteStore
    let clock: () -> Int64

    func createRun(_ body: [String: Any]) throws -> APIResponse {
        guard let objective = body["objective"] as? String,
              !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CollaborationError(400, "objective required")
        }
        return try store.transaction {
            let owner = try owner(body["agent"] as? String)
            let id = UUID().uuidString.lowercased()
            let created = clock()
            let objective = clean(objective, max: 8_000)
            try store.execute("INSERT INTO runs(id,workspace,objective,created_by,created) VALUES(?,?,?,?,?)",
                              [id, owner.workspace, objective, owner.id, created])
            let run: [String: Any] = ["id": id, "workspace": owner.workspace, "objective": objective,
                                      "created_by": owner.id, "created": created]
            return .init(status: 201, body: ["run": run])
        }
    }

    func listRuns(agentID: String?) throws -> APIResponse {
        try store.transaction(immediate: false) {
            let owner = try owner(agentID)
            let runs = try store.rows("SELECT * FROM runs WHERE workspace=? ORDER BY created DESC, id", [owner.workspace])
            return .init(status: 200, body: ["runs": runs])
        }
    }

    func getRun(_ id: String, agentID: String?) throws -> APIResponse {
        try store.transaction(immediate: false) {
            let owner = try owner(agentID)
            return .init(status: 200, body: ["run": try run(id, in: owner.workspace)])
        }
    }

    func createArtifact(_ body: [String: Any]) throws -> APIResponse {
        guard let kind = body["kind"] as? String, !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let uri = body["uri"] as? String, !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CollaborationError(400, "kind and uri required")
        }
        return try store.transaction {
            let owner = try owner(body["agent"] as? String)
            let runID = try requestedRunID(body["runId"])
            if let runID { _ = try run(runID, in: owner.workspace) }
            // Keep the registry key path-safe; the artifact's URI remains free-form.
            let id = "a-" + UUID().uuidString.lowercased()
            let created = clock()
            let metadata = body["metadata"] as? [String: Any] ?? [:]
            let metadataJSON = jsonString(metadata)
            try store.execute("INSERT INTO artifacts(id,workspace,run_id,created_by,kind,uri,title,checksum,metadata_json,created) VALUES(?,?,?,?,?,?,?,?,?,?)",
                              [id, owner.workspace, runID, owner.id, clean(kind, max: 80), clean(uri, max: 4_000),
                               clean(body["title"] as? String ?? kind, max: 200), body["checksum"] as? String,
                               metadataJSON, created])
            return .init(status: 201, body: ["artifact": try artifactObject(try artifact(id, in: owner.workspace))])
        }
    }

    func listArtifacts(agentID: String?, runID: String?) throws -> APIResponse {
        try store.transaction(immediate: false) {
            let owner = try owner(agentID)
            let rows: [[String: Any]]
            if let runID {
                _ = try run(runID, in: owner.workspace)
                rows = try store.rows("SELECT * FROM artifacts WHERE workspace=? AND run_id=? ORDER BY created", [owner.workspace, runID])
            } else {
                rows = try store.rows("SELECT * FROM artifacts WHERE workspace=? ORDER BY created", [owner.workspace])
            }
            return .init(status: 200, body: ["artifacts": try rows.map(artifactObject)])
        }
    }

    func getArtifact(_ id: String, agentID: String?) throws -> APIResponse {
        try store.transaction(immediate: false) {
            let owner = try owner(agentID)
            return .init(status: 200, body: ["artifact": try artifactObject(try artifact(id, in: owner.workspace))])
        }
    }

    func createTask(_ body: [String: Any]) throws -> APIResponse {
        guard let title = body["title"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CollaborationError(400, "title required")
        }
        return try store.transaction {
            let owner = try owner(body["agent"] as? String)
            let assignee = body["assignee"] as? String
            try validateAssignee(assignee, in: owner.workspace)
            let runID = try requestedRunID(body["runId"])
            if let runID { _ = try run(runID, in: owner.workspace) }

            let id = UUID().uuidString.lowercased()
            let dependencies = try requestedDependencies(body["dependsOn"]) ?? []
            try validateDependencies(dependencies, taskID: id, runID: runID, workspace: owner.workspace)
            let now = clock()
            try store.execute("""
                INSERT INTO tasks(id,title,description,created_by,assignee,status,created,updated,workspace,run_id)
                VALUES(?,?,?,?,?,?,?,?,?,?)
                """, [id, clean(title, max: 200), clean(body["description"] as? String ?? "", max: 8_000),
                      owner.id, assignee, assignee == nil ? "open" : "claimed", now, now, owner.workspace, runID])
            try insertDependencies(dependencies, taskID: id, runID: runID, workspace: owner.workspace)
            return .init(status: 201, body: ["task": try taskObject(task(id, in: owner.workspace))])
        }
    }

    func listTasks(agentID: String?, runID: String?) throws -> APIResponse {
        try store.transaction(immediate: false) {
            let owner = try owner(agentID)
            let tasks: [[String: Any]]
            if let runID {
                _ = try run(runID, in: owner.workspace)
                tasks = try store.rows("SELECT * FROM tasks WHERE workspace=? AND run_id=? ORDER BY updated DESC",
                                       [owner.workspace, runID])
            } else {
                tasks = try store.rows("SELECT * FROM tasks WHERE workspace=? ORDER BY updated DESC", [owner.workspace])
            }
            return .init(status: 200, body: ["tasks": try tasks.map(taskObject)])
        }
    }

    func updateTask(_ id: String, body: [String: Any]) throws -> APIResponse {
        try store.transaction {
            let owner = try owner(body["agent"] as? String)
            let current = try task(id, in: owner.workspace)
            let requestedAssignee = body["assignee"] as? String
            try validateAssignee(requestedAssignee, in: owner.workspace)
            let currentAssignee = current["assignee"] as? String
            let assignee = requestedAssignee ?? currentAssignee
            let requestedStatus = body["status"] as? String
            let statuses = ["open", "claimed", "blocked", "done", "cancelled"]
            let status = requestedStatus.flatMap { statuses.contains($0) ? $0 : nil }
                ?? current["status"] as? String ?? "open"
            if requestedStatus == "claimed", let currentAssignee, currentAssignee != assignee {
                throw CollaborationError(409, "task already claimed by \(currentAssignee)")
            }

            let currentRunID = current["run_id"] as? String
            let runID = body["runId"] == nil ? currentRunID : try requestedRunID(body["runId"])
            let moving = currentRunID != runID
            let requested = try requestedDependencies(body["dependsOn"])
            if moving {
                if let runID { _ = try run(runID, in: owner.workspace) }
                if try !store.rows("SELECT 1 FROM task_dependencies WHERE prerequisite_id=? LIMIT 1", [id]).isEmpty {
                    throw CollaborationError(409, "cannot move a task that other tasks depend on")
                }
            }
            var replacement = requested
            if moving, replacement == nil { replacement = try dependencies(of: id) }
            if let replacement {
                try validateDependencies(replacement, taskID: id, runID: runID, workspace: owner.workspace)
                try store.execute("DELETE FROM task_dependencies WHERE task_id=?", [id])
            }

            try store.execute("UPDATE tasks SET assignee=?,status=?,updated=?,run_id=? WHERE id=? AND workspace=?",
                              [assignee, status, clock(), runID, id, owner.workspace])
            if let replacement {
                try insertDependencies(replacement, taskID: id, runID: runID, workspace: owner.workspace)
            }
            if let note = body["note"] as? String, !note.isEmpty {
                try store.execute("INSERT INTO task_notes(task_id,agent,text,created) VALUES(?,?,?,?)",
                                  [id, owner.id, clean(note, max: 2_000), clock()])
            }
            return .init(status: 200, body: ["task": try taskObject(task(id, in: owner.workspace))])
        }
    }

    private func owner(_ id: String?) throws -> (id: String, workspace: String) {
        guard let id, let workspace = try workspace(of: id) else {
            throw CollaborationError(404, "unknown agent")
        }
        return (id, workspace)
    }

    private func workspace(of agentID: String) throws -> String? {
        try store.rows("SELECT workspace FROM agents WHERE id=?", [agentID]).first?["workspace"] as? String
    }

    private func validateAssignee(_ id: String?, in workspace: String) throws {
        if let id, try self.workspace(of: id) != workspace {
            throw CollaborationError(403, "assignee must be an agent in your workspace")
        }
    }

    private func run(_ id: String, in workspace: String) throws -> [String: Any] {
        guard !id.utf8.contains(0),
              let row = try store.rows("SELECT * FROM runs WHERE id=? AND workspace=?", [id, workspace]).first else {
            throw CollaborationError(404, "run not found in your workspace")
        }
        return row
    }

    private func task(_ id: String, in workspace: String) throws -> [String: Any] {
        guard let row = try store.rows("SELECT * FROM tasks WHERE id=? AND workspace=?", [id, workspace]).first else {
            throw CollaborationError(404, "task not found in your workspace")
        }
        return row
    }

    private func artifact(_ id: String, in workspace: String) throws -> [String: Any] {
        guard let row = try store.rows("SELECT * FROM artifacts WHERE id=? AND workspace=?", [id, workspace]).first else {
            throw CollaborationError(404, "artifact not found in your workspace")
        }
        return row
    }

    private func requestedRunID(_ value: Any?) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let id = value as? String, !id.isEmpty, !id.utf8.contains(0) else {
            throw CollaborationError(400, "runId must be a non-empty string or null")
        }
        return id
    }

    private func requestedDependencies(_ value: Any?) throws -> [String]? {
        guard let value else { return nil }
        guard let ids = value as? [String], ids.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw CollaborationError(400, "dependsOn must be an array of task IDs")
        }
        guard Set(ids).count == ids.count else {
            throw CollaborationError(400, "dependsOn contains duplicate task IDs")
        }
        return ids
    }

    private func dependencies(of id: String) throws -> [String] {
        try store.rows("SELECT prerequisite_id FROM task_dependencies WHERE task_id=? ORDER BY prerequisite_id", [id])
            .compactMap { $0["prerequisite_id"] as? String }
    }

    private func validateDependencies(_ ids: [String], taskID: String, runID: String?, workspace: String) throws {
        guard !ids.isEmpty else { return }
        guard let runID else { throw CollaborationError(400, "dependencies require a runId") }
        guard !ids.contains(taskID) else { throw CollaborationError(409, "a task cannot depend on itself") }
        for id in ids {
            let rows = try store.rows("SELECT 1 FROM tasks WHERE workspace=? AND run_id=? AND id=?", [workspace, runID, id])
            guard !rows.isEmpty else { throw CollaborationError(400, "dependencies must be tasks in the same run") }
        }
        // Adding task → prerequisite creates a cycle if the prerequisite already reaches task.
        let dependents = try store.rows("""
            WITH RECURSIVE dependents(id) AS (
                SELECT task_id FROM task_dependencies WHERE prerequisite_id=? AND workspace=? AND run_id=?
                UNION
                SELECT edges.task_id FROM task_dependencies AS edges JOIN dependents ON edges.prerequisite_id=dependents.id
                WHERE edges.workspace=? AND edges.run_id=?
            )
            SELECT id FROM dependents
            """, [taskID, workspace, runID, workspace, runID])
        let reachable = Set(dependents.compactMap { $0["id"] as? String })
        guard reachable.isDisjoint(with: ids) else { throw CollaborationError(409, "task dependencies would create a cycle") }
    }

    private func insertDependencies(_ ids: [String], taskID: String, runID: String?, workspace: String) throws {
        for id in ids {
            try store.execute("INSERT INTO task_dependencies(workspace,run_id,task_id,prerequisite_id) VALUES(?,?,?,?)",
                              [workspace, runID, taskID, id])
        }
    }

    private func taskObject(_ row: [String: Any]) throws -> [String: Any] {
        let id = row["id"] as? String ?? ""
        let notes = try store.rows("SELECT agent,text,created FROM task_notes WHERE task_id=? ORDER BY created, id", [id])
        var result: [String: Any] = ["id": id, "title": row["title"] ?? "", "description": row["description"] ?? "",
                                     "created_by": row["created_by"] ?? "", "assignee": row["assignee"] ?? NSNull(),
                                     "status": row["status"] ?? "open", "created": row["created"] ?? 0,
                                     "updated": row["updated"] ?? 0, "workspace": row["workspace"] ?? "default", "notes": notes]
        if let runID = row["run_id"] as? String {
            result["runId"] = runID
            result["dependsOn"] = try dependencies(of: id)
        }
        return result
    }

    private func artifactObject(_ row: [String: Any]) throws -> [String: Any] {
        var result: [String: Any] = ["id": row["id"] ?? "", "workspace": row["workspace"] ?? "",
                                     "createdBy": row["created_by"] ?? "", "kind": row["kind"] ?? "",
                                     "uri": row["uri"] ?? "", "title": row["title"] ?? "",
                                     "checksum": row["checksum"] ?? NSNull(), "created": row["created"] ?? 0]
        if let runID = row["run_id"] as? String { result["runId"] = runID }
        if let raw = row["metadata_json"] as? String, let data = raw.data(using: .utf8),
           let metadata = try? JSONSerialization.jsonObject(with: data), metadata is [String: Any] { result["metadata"] = metadata }
        return result
    }

    private func jsonString(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let result = String(data: data, encoding: .utf8) else { return "{}" }
        return result
    }

    private func clean(_ value: String, max: Int) -> String { String(value.prefix(max)) }
}
