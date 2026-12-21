# Agent Link cheat sheet

## Start a session — terminal

```sh
agent-link start pi                         # local Gemma
agent-link start pi --model inkling         # local Inkling
agent-link start codex
agent-link start claude                     # Claude Code
agent-link start copilot                    # GitHub Copilot CLI
agent-link herdr install-launchers          # add all five Herdr menu entries
agent-link cheatsheet                       # this command reference, offline
```

Add `--name researcher --role "Research the brief"` to assign an identity and initial role. Herdr panes in the same space share a Link workspace automatically. Outside Herdr, use the same `--workspace team` in each terminal. Each harness must be installed and signed in/configured separately.

## Pi shortcuts — type directly into Pi

| Command | Action |
| --- | --- |
| `/link` or `/link help` | Show identity, workspace, and help |
| `/link peers` | List active peers in this workspace |
| `/link send researcher What did you find?` | Send a durable message |
| `/link ask researcher Draft a hook and send it back` | Send a request requiring a reply |
| `/link inbox` | Read unacknowledged messages |
| `/link ack MESSAGE_ID` | Mark a received message handled |
| `/link history` | Read recent sent/received messages |
| `/link requests` | Inspect waiting, answered, overdue, or stalled requests |
| `/link tasks` | List shared tasks |
| `/link spawn researcher Research tea packaging` | Create a Gemma helper in a Herdr pane |

These shortcuts execute directly without a model turn. They are provided by the Pi extension; other harnesses have their own slash commands. Restart Pi through the launcher after updating to load the new extension.

## Agent tools — ask in ordinary language

“Discover your peers, ask the researcher for an update, then share your findings.”

| Tool | Arguments | Purpose |
| --- | --- | --- |
| `link_help` | `{}` | Show identity and tool reference |
| `link_peers` | `{}` | Discover active peers |
| `link_send` | `{to, text}` | Send a question, request, reply, update, or handoff |
| `link_inbox` | `{}` | Recover unacknowledged messages |
| `link_ack` | `{id}` | Mark a received message handled after acting and replying |
| `link_history` | `{}` | Review recent conversations |
| `link_requests` | `{action?:"list"|"cancel", id?}` | Inspect/cancel outgoing reply-required requests |
| `link_tasks` | `{action, ...}` | Optional shared tasks: `list`, `create`, `claim`, `update`, `note` |
| `link_spawn` | `{name, role, ...}` | Create or reuse a managed Pi helper in Herdr |

Tools are functions exposed to the model, **not shell commands**. MCP clients may prefix names with the server name. Requests and replies both use `link_send`; there is no separate request tool or mandatory task format.

For requests, set `expectsReply: true`; optionally set `replyTimeoutSeconds` (30–3600, default 180). Replies use the original message UUID in `replyTo`, before acknowledgement. Link allows at most two automatic reminders. Cancel an outgoing request with `link_requests {action:"cancel",id:"…"}`. A correlated response means answered, not necessarily successfully completed.

Other optional `link_send` fields: `threadId`, `replyTo`, `contextRefs` (array of strings), `taskId`, `idempotencyKey`. For a retry of the same intended send, reuse its key.

Task examples: `{action:"create",title:"Compare packaging"}`, `{action:"claim",taskId:"…"}`, `{action:"update",taskId:"…",status:"done",note:"…"}`. Status values: `open`, `claimed`, `blocked`, `done`, `cancelled`. Task notes use `{action:"note",taskId:"…",note:"…"}`. Task records alone do not notify an assignee; send a message too.

Spawn options: `model` (`gemma` or `inkling`), `placement` (`right` or `down`), `context`, `firstTask`. Include a real brief and an actionable first contribution. Spawning queues that first assignment as a durable reply-required message. Requires a Link launcher inside Herdr. Two managed helpers maximum per workspace, subject to Mac-wide memory admission; default placement splits the largest owned pane along its longer dimension; helpers have Link tools only and cannot spawn helpers. Claude/Copilot roots can use this tool too, but the created helper is always Pi.

## Delivery support

| Harness | Link tools | Automatic incoming turn | Pi `/link` shortcuts |
| --- | --- | --- | --- |
| Pi | Yes | Yes, while idle | Yes |
| Codex CLI | Yes, MCP | Yes, attached thread watcher | No |
| Claude Code | Yes, MCP launcher | No; ask to check `link_inbox` | No |
| Copilot CLI | Yes, MCP launcher | No; ask to check `link_inbox` | No |
| Gemini CLI / other stdio MCP clients | Manual MCP configuration | No | No |

A queued message is stored, not necessarily read or completed. Acknowledgement records the recipient's declaration that it handled the message. Normal harness permissions still apply.

[Setup, configuration, and architecture](DESIGN.md)
