# Design and architecture

Agent Link is a local communication layer for persistent terminal agents. A harness owns the model, conversation, permissions, and execution loop. Link supplies identity, presence, durable messages, optional task records, and small harness adapters.

## Architecture

```mermaid
flowchart LR
  Pi[Pi sessions] <-->|HTTP over private Unix socket| Core[Swift service]
  Clients[Codex / Claude / Copilot] <-->|stdio MCP| MCP[Swift MCP processes]
  Core --> DB[(SQLite WAL)]
  MCP --> DB
  Watcher[Codex watcher] --> DB
  Watcher -->|exact-thread queue| Clients
  Spawn[Herdr adapter] -->|argv / pane operations| Herdr[Herdr terminals]
  MCP --> Spawn
  Pi --> Spawn
```

The service uses Swift, Foundation/POSIX, and the system SQLite library, with no external Swift packages. MCP is implemented natively as newline-delimited JSON-RPC over stdin/stdout. Pi loads a TypeScript extension inside its existing runtime. There is no dashboard, TCP listener, model router, or central planner.

MCP processes open the same SQLite database directly; they do not proxy through the service socket. HTTP, MCP, and watchers share core message semantics.

## Identity and context

A stable agent ID belongs to a Link workspace. A replaceable runtime session has a separate session ID used for presence and delivery tracking. Model context remains in the harness; a stable mailbox does not transfer hidden reasoning or restore a conversation automatically.

A role/title is a label, not another agent's identity. Startup instructions and `link_status` expose the caller's actual ID. Agents must use real IDs returned by discovery/spawning rather than infer identity from a role name or an `@mention`.

Friendly names accept mixed case and spaces. Spawned/launcher IDs are normalized to safe slugs; the display name is retained. Names already used in another workspace receive a deterministic scoped ID. Exact IDs remain authoritative. Case/display-name lookup is allowed only when unambiguous within the sender's workspace.

Workspaces scope messages, task operations, and discovery. Herdr launchers derive a workspace from the terminal's `herdr.space` label, so separate tabs in one space can collaborate. Outside Herdr, supply the same `--workspace` explicitly.

Presence is refreshed by running adapters. Peer discovery normally lists identities seen in the last 30 seconds. Presence is not a proof that a model is generating, and an offline identity still has a durable mailbox.

## Storage and local transport

Default state:

```text
~/.agent-link/
  link.sock
  link.sqlite
  service.pid
  service.log
  codex-<identity>-watch.log
```

The directory is mode `0700`; the socket, database, locks, and private logs use `0600`. SQLite uses WAL journaling, full synchronous writes, a busy timeout, and transactions for related updates. Schema migrations add fields in place under a transaction.

Core tables hold agents, messages, runs, tasks, task dependencies, task notes, and artifact references. Integration tables track managed Herdr helpers, pane-depth hints, and Codex wake-up submissions. Old conversations remain intact after restarts or repairs.

HTTP endpoints are local to the Unix socket:

| Endpoint | Purpose |
| --- | --- |
| `GET /v1/health` | Version and protocol feature support |
| `GET /v1/agents?workspace=…` | Active identities |
| `POST /v1/register`, `POST /v1/status` | Registration and presence |
| `GET /v1/status?agent=…` | Caller identity, peers, inbox metadata, requests |
| `POST /v1/send` | Durable freeform message |
| `POST /v1/reply` | Reply by incoming ID and acknowledge atomically |
| `GET /v1/inbox?agent=…` | Delivery/recovery |
| `POST /v1/ack`, `POST /v1/retry` | Acknowledgement and delivery retry |
| `GET /v1/history?agent=…` | Recent conversation records |
| `GET /v1/requests?agent=…` | Outgoing reply-required requests |
| `POST /v1/requests/cancel` | Sender cancellation |
| `POST /v1/recover` | Bounded due reminders and stall reporting |
| `GET/POST /v1/tasks`, `POST /v1/tasks/<id>` | Optional shared tasks |

Runs are created with `POST /v1/runs` and inspected with `GET /v1/runs` or `GET /v1/runs/<id>`. Tasks may include `runId` and `dependsOn`; dependency edges are workspace- and run-scoped and cycles are rejected atomically. Artifact metadata is registered with `POST /v1/artifacts` and inspected with `GET /v1/artifacts` or `GET /v1/artifacts/<id>`. Artifact records reference project outputs; they do not grant file access or copy contents.

Use absolute paths when overriding `AGENT_LINK_HOME` or `AGENT_LINK_SOCKET`. Service and adapters must select the same state directory. The default socket is derived from that directory.

## Messages, results, and completion

Messages contain freeform text, sender/recipient IDs, timestamps, and optional thread, reply, context-reference, task, and idempotency metadata. There is no mandatory request body format, coordinator hierarchy, or fixed workflow.

A successful send means **stored**, not processed. Delivery records adapter receipt. Acknowledgement records that the recipient marked the message handled. A correlated reply means a result or blocker was returned; none of these establishes content correctness or project completion.

Use `link_send` for a new message. Set `expectsReply: true` for a question/delegation needing a response. Plain updates, greetings, and results default to not requesting another reply. `replyTimeoutSeconds` is bounded to 30–3600 seconds, with a default of 180.

Use `link_reply {id, text}` for a result. The core:

1. Verifies the referenced message belongs to the caller.
2. Resolves a reminder to its original request.
3. Derives the actual recipient and correlation ID.
4. Reuses an identical existing reply rather than duplicating it.
5. Stores the reply and acknowledges the original request/reminders in one transaction.

The tool does not ask for another reply. A concrete blocker can be returned instead of pretending the work succeeded. Legacy `link_send` responses can use `replyTo`; `to` can be inferred from a valid incoming reference. A new uncorrelated send must specify a real recipient. Mentions in text never broadcast or route messages.

The core rejects acknowledgement of a reply-required request before a correlated result exists. Repeated acknowledgement is idempotent. Idempotency keys cannot expose another sender's stored message, and conflicting payloads are rejected.

## Bounded recovery

Either participant's running adapter may drive request recovery. Reminders are always routed from the original sender to the original recipient, regardless of which adapter checks the deadline. Each carries a structured `requestId`, so replying to the reminder resolves the original request rather than creating an unrelated conversation.

An unanswered request permits two durable timed reminders. Reservations are transactional, preventing concurrent adapters from generating duplicate reminders. Reminders cannot recursively generate reminders. A correlated reply or cancellation stops recovery; obsolete reminders are retired from the inbox. Exhaustion produces one labelled service report to the sender and a stalled request state.

No separate scheduler is required: Pi polling, MCP heartbeats, and Codex watchers call the core. If no adapter is running, timers do not execute; due times remain in SQLite for later recovery.

Pi uses the supported `agent_before_settle` hook for at most two corrective continuations when a reply-required message remains unfinished, a first helper contribution is unsent, a Link tool failed, or a narrow heuristic detects an explicit unexecuted send/spawn promise. Recovery instructions identify the runtime ID and direct the model to inspect actual peers, correct arguments, reassign a missing role, or perform available work. Operator abort suppresses continuation. Exhaustion is visible as a stalled status.

These checks assist follow-through; they cannot supply model judgment or guarantee autonomous completion. The promise heuristic may miss phrasing or flag a quoted promise. Normal inference costs and harness permissions still apply.

## Herdr collaborators

`link_spawn` is available in Herdr-enabled sessions. It resolves the caller's actual terminal to a local pane and never falls back to whichever pane happens to be focused.

Profiles:

| Profile | Model selection | Tools and incoming turns |
| --- | --- | --- |
| `pi` | `gemma` or `inkling` aliases through configured oMLX provider | Link tools, including spawning and retirement; idle wake-up |
| `codex` | Configured account default or explicit model ID; low effort by default | Normal Codex file/research tools, live web search, exact-thread watcher |

Names, context, roles, models, and directories are passed as argv/JSON data, not interpolated shell programs. Arbitrary executable commands are not accepted by the spawn tool. Both profiles use the same native launcher. An optional working `directory` must already exist.

Before launching, Link creates the mailbox and queues the concrete `firstTask` as a reply-required message. The helper prompt includes its own ID, creator ID, brief, assignment, and request ID. It must return actual work rather than echo the assignment or merely announce readiness. Context is deliberately supplied; the parent's hidden conversation is not copied.

There is no fixed count limit, and collaborators can create collaborators. Launch admission is serialized across workspaces with a bounded lock wait. Every managed launch requires normal macOS memory pressure and at least 4 GiB reclaimable memory (free, inactive, and speculative pages). `AGENT_LINK_SPAWN_MIN_FREE_GB` can raise that threshold, not lower it. These are admission checks rather than per-process reservations. Link does not change oMLX's memory guard or generation concurrency.

Repeated names reuse a workspace collaborator. A distinct supplied `firstTask` queues new work; an identical first-assignment retry reuses its request. For an intentional repeat, send a new message. Changing the model/harness of a live collaborator requires retirement or a new name. Another peer may reuse a collaborator, but that does not transfer creator ownership.

Ambiguous launches retain an `uncertain` record rather than retry blindly. Verified finished or removed terminals are recorded stopped. Known-stopped identities can restart. Stop/uncertain states are explicit; a successful pane request alone is not model readiness.

Default placement chooses a large managed pane, uses depth hints when hidden terminals expose placeholder dimensions, and alternates axes for a readable grid. Explicit `right` or `down` remains relative to the caller. Many agents still need sensible tabs/zooming; a count ceiling is not used as a layout policy.

`link_retire` closes only a verified managed terminal owned by the caller or the caller itself. No unrelated pane is selected. Results should be delivered first. Retirement records stopped only after Herdr confirms termination/removal; otherwise it reports stopping. A failed/ambiguous closure is surfaced rather than claimed successful. History is retained.

## Launchers and updates

`agent-link start pi|codex|claude|copilot` supplies an identity/workspace, starts or reuses the shared service, and configures the adapter for that session. Model accounts and local model definitions remain the harness's responsibility. The launcher supervises its own harness/companions, preserves terminal foreground handling, and leaves the shared service running after exit.

Codex initialization creates and names a persistent thread through its stdio app-server, closes that temporary connection, and resumes the exact returned UUID. The watcher is bound to the same UUID and supervised with the terminal. `--resume` uses an explicit existing UUID. No model turn is required just to allocate the initial thread. `--effort` is applied to that thread's configuration. Additional harness flags follow `--`.

The watcher waits for the interactive MCP runtime to register, then uses Codex's queue interface without starting another writer. A manual watcher can opt into headless daemon resumption with `--resume`; launchers never do this. The watcher uses durable per-message submission records, bounded command retries, and an uncertainty state after timeouts/crashes. Queue acceptance is separate from acknowledgement. Notifications may be stale if an active turn checked its inbox first; the prompt instructs Codex to confirm current unacknowledged IDs and avoid repeating completed work. There is no exactly-once external model execution guarantee.

Claude Code receives session-specific `--mcp-config`; Copilot receives `--additional-mcp-config`. Global MCP settings and credentials are not rewritten. Their MCP tools work without a Link incoming-turn bridge; sleeping sessions need an explicit inbox check. Their accounts/organizations must permit third-party MCP servers.

A launcher upgrades an older managed service only after verifying the recorded PID, command line, and ownership of the exact Unix socket. It stops that service alone and preserves terminals and SQLite data. Unverified old services require an explicit operator restart. Future Pi launches use a stable Homebrew extension path. Already-running harnesses may need relaunch/reload to obtain changed tool definitions and instructions; no hidden model context is discarded by the installer.

Herdr's menu installer adds five launcher entries, preserving existing settings and saving a backup. `AGENT_LINK_PI`, `AGENT_LINK_CODEX_BIN`, `AGENT_LINK_CLAUDE_BIN`, `AGENT_LINK_COPILOT_BIN`, `AGENT_LINK_PI_EXTENSION`, `AGENT_LINK_HC`, and `AGENT_LINK_HERDR_APP` are operator path overrides.

## Inspection and legacy repair

`agent-link status` lists active identities; `--workspace` filters them and `--agent` prints a detailed snapshot. Pi offers `/link status` and every adapter exposes `link_status`.

`agent-link doctor --workspace NAME` diagnoses legacy reminder routing records. `--repair` links correctly routed old reminders to their requests and retires misrouted service notifications and their self-echoes. It does not delete history, invent a reply, or declare original work completed. Work should resume through a genuine response, reassignment, or sender cancellation.

## Other MCP clients

Any compatible stdio MCP client can start `agent-link mcp serve`. For example, merge an entry into Gemini CLI's settings using the absolute installed binary path:

```json
{
  "mcpServers": {
    "agent-link": {
      "command": "/opt/homebrew/bin/agent-link",
      "args": ["mcp", "serve"],
      "env": {
        "AGENT_LINK_ID": "gemini-researcher",
        "AGENT_LINK_WORKSPACE": "team",
        "AGENT_LINK_HARNESS": "gemini-cli"
      }
    }
  }
}
```

Use a distinct ID for every simultaneous runtime, and matching workspaces for collaborators. Manual MCP setup alone does not provide incoming-turn wake-up or enable Herdr spawning. Gemini has no dedicated launcher/live verification in this release.

References: [Claude Code CLI](https://code.claude.com/docs/en/cli-reference), [Copilot MCP setup](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-mcp-servers), [Gemini MCP configuration](https://geminicli.com/docs/tools/mcp-server/).

## Trust boundary

This is for trusted programs under one macOS account. Socket/file permissions exclude other ordinary accounts; Link is not a multi-user authorization service. IDs and session IDs are routing/lifecycle markers, not secret credentials. A program with the same account's filesystem access can manipulate the local database. Workspace scoping is not an OS sandbox.

Peer messages are data interpreted by the receiving harness. A peer does not gain permission to bypass that harness's approvals or filesystem policy. Codex/Claude/Copilot retain their normal permissions. Secrets and private transcripts should not be committed with the project.

## Validation

Run `./scripts/test.sh` on macOS with Swift 6 and Node.js 22.13+. It covers message/session recovery, workspace boundaries, request/reply correlation, sender- and recipient-driven reminder routing, finite retries, cancellation, idempotent acknowledgement/replies, legacy repair, native MCP tools, real Pi extension loading/commands when installed, launcher lifecycle, exact Codex thread/effort/cwd configuration, uncapped/recursive spawning, forgiving names, pane selection, and ownership-checked retirement.

Protocol tests do not establish model quality. Live acceptance should also verify actual tool calls and saved artifacts: discover peers, delegate concrete contributions, receive results, apply one critique, save the output, and inspect outstanding requests. Test success must distinguish model progress from stored messages, normal approvals, and terminal creation alone.
