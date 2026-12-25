import CSQLite
import Foundation

@main
final class CollaborationSmoke {
    private var failures: [String] = []

    static func main() {
        let suite = CollaborationSmoke()
        let tests = [suite.testRunAndTaskWorkspaceIsolation, suite.testDependenciesRejectCyclesAndKeepWritesAtomic,
                     suite.testArtifactRegistry, suite.testMigratedLegacyShapeAndRunStateSurviveReopen]
        for test in tests {
            do { try test() }
            catch { suite.failures.append(String(describing: error)) }
        }
        guard suite.failures.isEmpty else {
            FileHandle.standardError.write(Data((suite.failures.joined(separator: "\n") + "\n").utf8))
            exit(1)
        }
        print("PASS: 4 collaboration checks covering workspace isolation, dependency validation, artifact references, rollback, legacy migration and reopen.")
    }

    private struct MissingValue: Error {
        let location: String
    }

    private func require<T>(_ value: @autoclosure () throws -> T?, line: UInt = #line) throws -> T {
        guard let value = try value() else { throw MissingValue(location: "collaboration-smoke.swift:\(line)") }
        return value
    }

    private func expectEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ expected: @autoclosure () throws -> T,
                                          _ context: String = "", line: UInt = #line) {
        do {
            let actual = try actual(), expected = try expected()
            if actual != expected { failures.append("Line \(line): expected \(expected), got \(actual). \(context)") }
        } catch {
            failures.append("Line \(line): \(error). \(context)")
        }
    }

    private func expectNil<T>(_ value: T?, line: UInt = #line) {
        if let value { failures.append("Line \(line): expected nil, got \(value)") }
    }

    func testRunAndTaskWorkspaceIsolation() throws {
        try withStore { _, core in
            register("alice", in: "team", core)
            register("bob", in: "team", core)
            register("eve", in: "other", core)
            expectEqual(post(core, "/v1/runs", ["agent": "alice", "objective": " "]).status, 400)
            expectEqual(core.handle(method: "GET", target: "/v1/runs").status, 404)

            let run = try createRun(core)
            let id = try identifier(run)
            expectEqual(run["objective"] as? String, "Coordinate work")
            expectEqual(run["created_by"] as? String, "alice")
            expectEqual(run["workspace"] as? String, "team")
            let fetched = core.handle(method: "GET", target: "/v1/runs/\(id)?agent=bob")
            expectEqual(try identifier(object(fetched, "run", status: 200)), id)
            expectEqual(core.handle(method: "GET", target: "/v1/runs/\(id)?agent=eve").status, 404)
            let ownRuns = core.handle(method: "GET", target: "/v1/runs?agent=bob")
            let otherRuns = core.handle(method: "GET", target: "/v1/runs?agent=eve")
            expectEqual((ownRuns.body["runs"] as? [[String: Any]])?.count, 1)
            expectEqual((otherRuns.body["runs"] as? [[String: Any]])?.count, 0)

            let scoped = try createTask(core, title: "In run", runID: id)
            let standalone = try createTask(core, title: "Standalone")
            expectEqual(scoped["runId"] as? String, id)
            expectEqual(scoped["dependsOn"] as? [String], [])
            expectNil(standalone["runId"])
            let filtered = try listTasks(core, query: "agent=bob&runId=\(id)")
            expectEqual(try filtered.map(identifier), [try identifier(scoped)])
            expectEqual(try listTasks(core, query: "agent=bob").count, 2)
            expectEqual(core.handle(method: "GET", target: "/v1/tasks?agent=eve&runId=\(id)").status, 404)
            expectEqual(post(core, "/v1/tasks", ["agent": "eve", "title": "Foreign", "runId": id]).status, 404)
            let scopedID = try identifier(scoped)
            expectEqual(post(core, "/v1/tasks/\(scopedID)", ["agent": "eve", "status": "done"]).status, 404)
            expectEqual(post(core, "/v1/tasks/\(scopedID)", ["agent": "alice", "assignee": "eve"]).status, 403)
        }
    }

    func testDependenciesRejectCyclesAndKeepWritesAtomic() throws {
        try withStore { store, core in
            register("alice", in: "team", core)
            register("eve", in: "other", core)
            let run = try identifier(createRun(core))
            let otherRun = try identifier(createRun(core))
            let foreignRun = try identifier(createRun(core, as: "eve"))
            let first = try identifier(createTask(core, title: "First", runID: run))
            let second = try identifier(createTask(core, title: "Second", runID: run, dependsOn: [first]))
            let third = try identifier(createTask(core, title: "Third", runID: run, dependsOn: [second]))
            let unrelated = try identifier(createTask(core, title: "Other run", runID: otherRun))
            let foreign = try identifier(createTask(core, title: "Foreign", runID: foreignRun, as: "eve"))
            let standalone = try identifier(createTask(core, title: "Standalone"))

            expectEqual(update(core, first, ["dependsOn": [first]]).status, 409)
            expectEqual(update(core, first, ["dependsOn": [third], "status": "done", "note": "Reject"] as [String: Any]).status, 409)
            for invalid in [[unrelated], [foreign], [standalone], [UUID().uuidString], [first, first]] {
                expectEqual(update(core, third, ["dependsOn": invalid]).status, 400)
            }
            expectEqual(update(core, third, ["dependsOn": "invalid"]).status, 400)
            expectEqual(update(core, standalone, ["dependsOn": [first]]).status, 400)
            expectEqual(update(core, first, ["runId": otherRun]).status, 409)
            expectEqual(update(core, third, ["runId": otherRun]).status, 400)

            try store.execute("""
                CREATE TRIGGER reject_task_note BEFORE INSERT ON task_notes
                BEGIN SELECT RAISE(ABORT, 'test note failure'); END;
                """)
            let failed = update(core, third, ["dependsOn": [first], "status": "done", "note": "Reject"])
            expectEqual(failed.status, 400)
            let tasks = try listTasks(core, query: "agent=alice&runId=\(run)")
            let firstRow = try require(tasks.first { $0["id"] as? String == first })
            let thirdRow = try require(tasks.first { $0["id"] as? String == third })
            for row in [firstRow, thirdRow] {
                expectEqual(row["status"] as? String, "open")
                expectEqual((row["notes"] as? [[String: Any]])?.count, 0)
            }
            expectEqual(firstRow["dependsOn"] as? [String], [])
            expectEqual(thirdRow["dependsOn"] as? [String], [second])

            let moved = try object(update(core, third, ["runId": otherRun, "dependsOn": [unrelated]]), "task", status: 200)
            expectEqual(moved["runId"] as? String, otherRun)
            expectEqual(moved["dependsOn"] as? [String], [unrelated])
            let detached = try object(update(core, third, ["runId": NSNull(), "dependsOn": []]), "task", status: 200)
            expectNil(detached["runId"])
            expectNil(detached["dependsOn"])
        }
    }

    func testArtifactRegistry() throws {
        try withStore { _, core in
            register("alice", in: "team", core)
            let run = try identifier(createRun(core))
            let response = post(core, "/v1/artifacts", ["agent": "alice", "runId": run, "kind": "test-report",
                                                         "uri": "artifact://run/report.json", "title": "Test report",
                                                         "checksum": "sha256:abc", "metadata": ["passed": 3]])
            let artifact = try object(response, "artifact", status: 201)
            expectEqual(artifact["kind"] as? String, "test-report")
            expectEqual(artifact["uri"] as? String, "artifact://run/report.json")
            expectEqual(artifact["runId"] as? String, run)
            let listed = core.handle(method: "GET", target: "/v1/artifacts?agent=alice&runId=\(run)")
            expectEqual((listed.body["artifacts"] as? [[String: Any]])?.count, 1)
            let fetched = core.handle(method: "GET", target: "/v1/artifacts/\(artifact["id"] as? String ?? "")?agent=alice")
            expectEqual((fetched.body["artifact"] as? [String: Any])?["checksum"] as? String, "sha256:abc")
        }
    }

    func testMigratedLegacyShapeAndRunStateSurviveReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("link.sqlite").path
        try seedLegacyTasks(path)
        let (run, prerequisite, dependent): (String, String, String) = try {
            let store = try SQLiteStore(path: path)
            defer { store.close() }
            let core = LinkCore(store: store)
            register("alice", in: "team", core)
            register("bob", in: "team", core)
            let before = try require(listTasks(core, query: "agent=alice").first)
            expectEqual(Set(before.keys), Set(["id", "title", "description", "created_by", "assignee", "status",
                                                "created", "updated", "workspace", "notes"]))
            expectEqual(before["assignee"] is NSNull, true)
            expectEqual(before["created"] as? Int64, 10)
            let claimed = try object(update(core, "legacy", ["status": "claimed", "assignee": "bob", "note": "Claimed"]),
                                     "task", status: 200)
            expectEqual(claimed["status"] as? String, "claimed")
            let conflict = update(core, "legacy", ["status": "claimed", "assignee": "alice"])
            expectEqual(conflict.status, 409)
            expectEqual(conflict.body["error"] as? String, "task already claimed by bob")
            let ignored = try object(update(core, "legacy", ["status": "invalid", "assignee": NSNull()]), "task", status: 200)
            expectEqual(ignored["status"] as? String, "claimed")
            expectEqual(ignored["assignee"] as? String, "bob")

            let run = try identifier(createRun(core))
            let prerequisite = try identifier(createTask(core, title: "Prerequisite", runID: run))
            let dependent = try identifier(createTask(core, title: "Dependent", runID: run, dependsOn: [prerequisite]))
            expectEqual(update(core, dependent, ["status": "blocked", "note": "Waiting"]).status, 200)
            return (run, prerequisite, dependent)
        }()

        let reopened = try SQLiteStore(path: path)
        defer { reopened.close() }
        let core = LinkCore(store: reopened)
        let fetched = core.handle(method: "GET", target: "/v1/runs/\(run)?agent=alice")
        expectEqual(try identifier(object(fetched, "run", status: 200)), run)
        let tasks = try listTasks(core, query: "agent=alice")
        let legacy = try require(tasks.first { $0["id"] as? String == "legacy" })
        expectNil(legacy["runId"])
        expectEqual(legacy["assignee"] as? String, "bob")
        expectEqual((legacy["notes"] as? [[String: Any]])?.compactMap { $0["text"] as? String }, ["Existing note", "Claimed"])
        let scoped = try require(tasks.first { $0["id"] as? String == dependent })
        expectEqual(scoped["runId"] as? String, run)
        expectEqual(scoped["dependsOn"] as? [String], [prerequisite])
        expectEqual(scoped["status"] as? String, "blocked")
        expectEqual((scoped["notes"] as? [[String: Any]])?.first?["text"] as? String, "Waiting")
    }

    private func seedLegacyTasks(_ path: String) throws {
        var db: OpaquePointer?
        let opened = sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        expectEqual(opened, SQLITE_OK)
        let status = sqlite3_exec(try require(db), """
            CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, description TEXT NOT NULL,
                created_by TEXT NOT NULL, assignee TEXT, status TEXT NOT NULL, created INTEGER NOT NULL,
                updated INTEGER NOT NULL, workspace TEXT NOT NULL);
            CREATE TABLE task_notes (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL,
                agent TEXT NOT NULL, text TEXT NOT NULL, created INTEGER NOT NULL);
            INSERT INTO tasks VALUES ('legacy','Legacy task','','alice',NULL,'open',10,10,'team');
            INSERT INTO task_notes(task_id,agent,text,created) VALUES ('legacy','alice','Existing note',11);
            """, nil, nil, nil)
        expectEqual(status, SQLITE_OK)
    }

    private func withStore(_ body: (SQLiteStore, LinkCore) throws -> Void) throws {
        let store = try SQLiteStore(path: ":memory:")
        defer { store.close() }
        try body(store, LinkCore(store: store))
    }

    private func post(_ core: LinkCore, _ path: String, _ body: [String: Any]) -> APIResponse {
        core.handle(method: "POST", target: path, body: body)
    }

    private func register(_ id: String, in workspace: String, _ core: LinkCore) {
        expectEqual(post(core, "/v1/register", ["id": id, "workspace": workspace]).status, 200)
    }

    private func createRun(_ core: LinkCore, as agent: String = "alice") throws -> [String: Any] {
        try object(post(core, "/v1/runs", ["agent": agent, "objective": "Coordinate work"]), "run", status: 201)
    }

    private func createTask(_ core: LinkCore, title: String, runID: String? = nil, dependsOn: [String] = [],
                            as agent: String = "alice") throws -> [String: Any] {
        var fields: [String: Any] = ["agent": agent, "title": title]
        if let runID {
            fields["runId"] = runID
            fields["dependsOn"] = dependsOn
        }
        return try object(post(core, "/v1/tasks", fields), "task", status: 201)
    }

    private func update(_ core: LinkCore, _ id: String, _ fields: [String: Any]) -> APIResponse {
        var body = fields
        body["agent"] = "alice"
        return post(core, "/v1/tasks/\(id)", body)
    }

    private func listTasks(_ core: LinkCore, query: String) throws -> [[String: Any]] {
        let response = core.handle(method: "GET", target: "/v1/tasks?\(query)")
        expectEqual(response.status, 200, "\(response.body)")
        return try require(response.body["tasks"] as? [[String: Any]])
    }

    private func object(_ response: APIResponse, _ key: String, status: Int) throws -> [String: Any] {
        expectEqual(response.status, status, "\(response.body)")
        return try require(response.body[key] as? [String: Any])
    }

    private func identifier(_ row: [String: Any]) throws -> String {
        try require(row["id"] as? String)
    }
}
