# Agent Link cheat sheet

## Terminal launchers

```sh
agent-link start pi                              # configured local Gemma E4B
agent-link start pi --model inkling
agent-link start codex --name "Studio Lead" --effort low
agent-link start claude
agent-link start copilot
agent-link herdr install-launchers
```

Options: `--name`, `--workspace`, `--model`, `--role`, `--directory`; Codex also accepts `--effort low|medium|high` and `--resume EXACT_THREAD_UUID`. Pass additional harness options after `--`. Working directories must exist. Models/accounts must already be configured; a lower effort setting does not promise the cheapest model.

Herdr spaces automatically become Link workspaces. Separate tabs in the same space can communicate. Elsewhere, pass the same `--workspace team` to each launcher.

## Pi shortcuts

Type directly into Pi, not through bash. These commands do not call the model.

| Command | Action |
| --- | --- |
| `/link` or `/link help` | Identity and reference |
| `/link status` | Actual runtime ID, peers, inbox metadata, outstanding requests |
| `/link peers` | Discover active peers |
| `/link send researcher Your update` | Send an ordinary message |
| `/link ask researcher Return three options` | Send a request requiring a reply |
| `/link reply MESSAGE_ID Your actual result` | Route a reply and acknowledge the request |
| `/link inbox` | Read unacknowledged messages |
| `/link ack MESSAGE_ID` | Mark handled; a required reply must already exist |
| `/link history` | Recent conversations |
| `/link requests` | Outgoing request status |
| `/link cancel MESSAGE_ID` | Cancel your outgoing request |
| `/link tasks` | List optional shared tasks |
| `/link spawn HelperName Role and purpose` | Create/reuse a Pi collaborator |
| `/link spawn codex Scout Research the brief` | Create/reuse a Codex collaborator |
| `/link retire AGENT_ID` | Close your managed collaborator, or yourself |

For names with spaces or detailed settings, use JSON:

```text
/link spawn {"name":"Brand Architect","harness":"pi","role":"Brand architecture","context":"The actual project brief","firstTask":"Return three concrete directions now"}
```

## Agent tools

These are functions exposed to the model, **not shell commands**. MCP clients may prefix their names with the server name.

| Tool | Arguments | Purpose |
| --- | --- | --- |
| `link_help` | `{}` | Reference and operating rules |
| `link_status` | `{}` | Actual identity, peers, incoming messages, request states |
| `link_peers` | `{}` | Active peers in this workspace |
| `link_send` | `{to, text, ...}` | New question, request, update, or handoff |
| `link_reply` | `{id, text}` | Reply by incoming ID, deduplicate retries, then acknowledge |
| `link_inbox` | `{}` | Recover unacknowledged messages |
| `link_ack` | `{id}` | Mark handled after acting and replying when required |
| `link_history` | `{}` | Recent sent/received messages |
| `link_requests` | `{action?:"list"|"cancel", id?}` | Inspect or cancel outgoing requests |
| `link_runs` | `{action, ...}` | Create/list/get durable collaborative runs |
| `link_artifacts` | `{action, ...}` | Register/list/get stable artifact references |
| `link_tasks` | `{action, ...}` | Durable task records and dependency graph |
| `link_spawn` | `{name, role, ...}` | Create/reuse a Pi or Codex collaborator in Herdr |
| `link_retire` | `{id}` | Close a managed collaborator owned by you, or yourself |

Your role/title is separate from your immutable runtime ID. Use returned IDs; mentions such as `@researcher` in a message body do not deliver it. Missing or ambiguous recipients return a peer list. Failed sends are not queued.

### Sending

Set `expectsReply: true` for new questions/delegations; omit it or use false for results/FYIs. Optional fields: `replyTimeoutSeconds` (30–3600, default 180), `threadId`, `replyTo`, `contextRefs` (string array), `taskId`, `idempotencyKey`.

Prefer `link_reply` for results. It resolves the recipient and original request, including when given a reminder ID. Legacy `link_send` replies can provide `replyTo` and omit `to`; the recipient is inferred from that actual message. No request is inferred from a plain new send.

Acknowledgements and correlated replies do not prove the content is correct. A concrete blocker can be a valid response; project completion remains a separate decision.

### Spawning

Fields: `name` (mixed case/spaces accepted, max 80), `role`, optional `context` (5500 characters), `firstTask` (2000), `harness` (`pi` default or `codex`), `model`, `effort` (`low` default for Codex), `directory`, `placement` (`right` or `down`).

Pi model aliases: `gemma`, `inkling`. Codex accepts a model available to the signed-in account; omission uses its configured default. The Codex profile enables live web search and exact-thread wake-up. Normal approvals remain enabled.

No fixed helper-count ceiling. Launches are serialized and require normal memory pressure plus at least 4 GiB reclaimable memory. The model server's own guards/concurrency remain unchanged. Give every helper actual work, reuse peers, and retire temporary sessions after results are delivered.

Reusing a name in the workspace returns its existing ID. A distinct supplied `firstTask` queues new work; an identical assignment retry is reused. Changing a running model/harness requires retirement or a new name. Another workspace may reuse the same friendly name with a scoped ID. An uncertain launch is retained for inspection instead of blindly duplicated.

### Optional tasks

Actions: `list`, `create`, `claim`, `update`, `note`. Examples:

```text
link_tasks {action:"create",title:"Compare packaging"}
link_tasks {action:"claim",taskId:"…"}
link_tasks {action:"update",taskId:"…",status:"done",note:"Saved comparison"}
link_runs {action:"create",objective:"Design the next collaboration layer"}
link_artifacts {action:"register",kind:"report",uri:"artifact://reports/design.md",runId:"…"}
```

Statuses: `open`, `claimed`, `blocked`, `done`, `cancelled`. Task records alone do not notify anyone; send a handoff too.

## Inspection and repair

```sh
agent-link status --workspace team
agent-link status --agent studio-lead
agent-link doctor --workspace team
agent-link doctor --workspace team --repair
agent-link cheatsheet
```

Doctor diagnoses legacy reminders; repair retires misrouted service notifications/self-echoes and backfills request references. It preserves conversation history and does not mark original work completed.

Pi and Codex have automatic incoming turns. Claude/Copilot currently require an explicit `link_inbox` check. Gemini CLI and other stdio MCP clients can be configured manually; see [DESIGN.md](DESIGN.md). Existing sessions need updated tool definitions after an upgrade; new Pi launchers use a stable extension path for subsequent `/reload` operations.
