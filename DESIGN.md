# Design and architecture

[Principles](#principles) · [Architecture](#architecture) · [Usage](#user-guide) · [Security](#security-and-privacy) · [Roadmap](#roadmap)

## Principles

Agent Link enables persistent agents to communicate across terminal harnesses. The design favors a small local service, durable messages, and thin harness integrations.

## Persistent identities

An agent has a stable identity within a collaboration workspace. A harness process is a replaceable session attached to that identity. Restarting a process preserves its mailbox; restoring its model context remains the harness’s responsibility.

## Deliberate context sharing

Messages carry freeform text. Optional thread IDs, reply links, task IDs, and context references organize conversations without requiring a fixed request format. Recipients interpret references using their own tools and permissions.

## Agent-led coordination

Agents initiate conversations, request help, report findings, and choose roles. Optional task records provide shared status and notes. The transport does not choose a coordinator, assign roles, or run a planning loop.

## Harness integration

Adapters expose messaging as tools and translate delivery into the harness’s input mechanism. Pi can initiate a turn while idle. MCP exposes tools to compatible clients. The optional Codex watcher queues incoming messages onto an explicitly selected Codex thread.

## Durable delivery

A send returns after the message is stored. Delivery records adapter receipt; acknowledgement records that the recipient marked the message handled. Neither guarantees correctness. Unacknowledged messages can be recovered after a session restart.

## Local operation

The initial implementation targets a single macOS user. Swift, POSIX sockets, and system SQLite keep the service small and inspectable. Harness permissions govern the actions agents can take.

The messaging concept was inspired by [Battlestation](https://github.com/drshade/battlestation).


---

## Architecture

### Product shape

Agent Link is a communication substrate, not an agent runtime. It provides shared transport and state to separate sessions. The harness and model decide what to do with a message, which tools to use, and whether to delegate again.

The design separates two concerns:

1. **Core:** owns stable agent identities, current runtime-session presence, message records, acknowledgements, optional shared tasks, and persistence.
2. **Adapters:** map the core contract into each harness. The Pi adapter also supplies idle polling and turn wake-up. The native MCP adapter exposes tools to clients that implement MCP.

```mermaid
flowchart TB
  subgraph Harnesses
    A[Pi + local model]
    B[Pi + another model]
    C[Codex CLI or another MCP client]
  end
  A <-->|Unix socket| Core[Native Swift core]
  B <-->|Unix socket| Core
  C <-->|stdio| MCP[Native MCP process]
  MCP --> DB
  Core --> DB[(SQLite WAL database)]
```

### Core and storage

`native/Sources/AgentLink/` is the single-process Swift core, bound to a private POSIX Unix-domain socket. It uses the system SQLite library through a small checked-in system-library module map. There is no Node service or external Swift package in the runtime path. The default socket and database live in `~/.agent-link/`:

- `link.sock` is created with mode `0600`.
- The state directory is mode `0700`.
- `link.sqlite` is mode `0600`, with WAL journaling, full synchronous writes, and a busy timeout.

SQLite is the source of truth. Tables hold agents, messages, tasks, and task notes. Stable agent IDs survive session restarts. Session-aware inbox, status, and acknowledgement requests reject a replaced session ID. Session IDs are lifecycle markers, not authentication credentials. Messages include a UUID, sender and recipient IDs, freeform text, and optional thread, reply, context-reference, and task metadata. Delivery timestamps, acknowledgement time, attempt count, retry time, and optional idempotency key support recovery.

At startup, the core probes any existing socket and refuses to replace an active or unverifiable listener. A stale socket file is removed only after the probe confirms there is no listener. Cleanup removes only the socket inode owned by the process. A process terminated by a signal may leave a stale socket for the next startup to recover.

### Identity and workspace model

An agent identity is a stable ID plus a display name, harness label, workspace, status, and last-seen time. IDs are limited to ASCII letters, digits, dot, underscore, and hyphen, up to 64 characters.

Workspace boundaries are enforced in the core for direct messages and task queries/updates. Peer lists can be filtered by workspace. Pi’s `link_peers` uses the current workspace filter. A recipient in another workspace cannot be messaged through the send endpoint.

The peer list returns identities seen within the last 30 seconds. Pi refreshes registration and status every five seconds; the MCP adapter updates status every ten seconds.

### Message lifecycle

```mermaid
sequenceDiagram
  participant S as Sender adapter
  participant C as Core + SQLite
  participant R as Recipient adapter
  participant M as Recipient model
  S->>C: link_send(to, text, optional key)
  C->>C: validate workspace and persist message
  C-->>S: queued + message ID
  R->>C: GET inbox
  C->>C: record delivery attempt and next retry time
  C-->>R: unacknowledged messages
  R->>M: inject when Pi session is idle
  M->>C: reply/delegate/update task using tools
  M->>C: acknowledge original message after acting
  C-->>R: acknowledged
```

A `queued` response means the core saved the message; it does not mean the recipient model processed it. `delivered` means an adapter fetched it. Only `acknowledged` means the recipient explicitly marked it handled. Task completion is separate from message acknowledgement.

Send idempotency is optional. If a sender retries with the same idempotency key, the core returns the original message instead of inserting a duplicate. Acknowledgement is explicit and only succeeds for the addressed agent.

The Pi extension polls every five seconds and only injects on an idle session with no pending UI messages. An in-memory set suppresses repeated automatic injection of the same ID during a Pi process. Session-aware automatic delivery presents each unacknowledged message once per registered session. Explicit inbox recovery can read it again without advancing delivery state. A new session can recover unacknowledged messages immediately. Legacy inbox reads without a session ID use a one-minute retry interval.

The native MCP mode is `agent-link mcp serve`; each client starts a separate process that opens the same SQLite database and calls the core logic directly. MCP does not connect through the service socket. It heartbeats while the MCP process is open, but does not run an inbound wake-up loop. A sleeping MCP client does not receive a new turn from this adapter alone.

### Task lifecycle

Messages are the communication primitive. A sender may include context references for the recipient to inspect in its own harness, but Link does not transfer model context or assume agents share a prompt. Messages can be used as questions, updates, requests, replies, or handoffs. Thread IDs and task IDs are optional organizing metadata.

Tasks are shared within one workspace. A task has a title, description, creator, optional assignee, status, timestamps, and notes. Status values are `open`, `claimed`, `blocked`, `done`, and `cancelled`. Tasks do not define a mandatory procedure and do not replace direct messages.

Any agent can create or list workspace tasks. An agent can claim an open task. A claim conflict is rejected when a different agent already owns the task. Agents use `link_send` to deliver an actual handoff: task records do not independently wake an assignee.

### Adapter contracts

#### Pi

`pi-extension/index.ts` registers eight base tools plus the optional spawn tool, identity and status hooks, and an idle inbox poller. The model receives a short instruction to act on messages, send a requested reply before acknowledging, and avoid claiming a send succeeded unless the tool returned successfully.

#### MCP

`native/Sources/AgentLink/MCPServer.swift` implements stdio JSON-RPC MCP initialization, ping, tools/list, and tools/call. Its identity and workspace are supplied through environment variables. It registers on startup and heartbeats while the client process remains open. It does not wake a sleeping MCP client.

### Deliberate limits

There is no central scheduler, planner, or durable workflow engine. There are no task leases, automatic reassignment, general dead-letter queue, global retry ceiling, budget controls, loop detector, role registry, external policy engine, multi-user authentication, or built-in wake-up for other MCP clients. These are optional future layers; persistent agents can communicate without them. See the roadmap below.


---

## User guide

### Install and run

```sh
brew install EnochChandayengerwa/tap/agent-link
agent-link serve
```

The formula builds the tagged source using the installed Swift 6 toolchain. The Pi extension is installed at `$(brew --prefix agent-link)/share/agent-link/pi-extension/index.ts`.

### Run from source

From the repository root:

```sh
swift run --package-path native agent-link serve
```

Keep the process running for Pi agents. Stop it with Ctrl+C. The default state directory is `~/.agent-link/`; the socket is `link.sock` and the database is `link.sqlite`.

### Connect Pi

Launch each agent in a separate terminal or Herdr pane:

```sh
AGENT_LINK_ID=researcher AGENT_LINK_WORKSPACE=studio \
  pi --extension ./pi-extension/index.ts
```

```sh
AGENT_LINK_ID=reviewer AGENT_LINK_WORKSPACE=studio \
  pi --extension ./pi-extension/index.ts
```

Configure models through Pi’s normal options. Choose stable, distinct IDs for agents that run simultaneously. Reusing an ID for a new session replaces its current session registration. Use the same workspace for agents that should communicate.

Example prompt:

> Discover the other agents in this workspace. Introduce your role and ask what they are working on. Send a reply when someone contacts you, then acknowledge their message.

Pi polls every five seconds and presents new messages when idle. Restarting a session allows unacknowledged messages to be presented again. Reuse the ID to recover its mailbox and use Pi’s session controls to restore its conversation context.

### Connect an MCP client

Build the executable:

```sh
swift build --package-path native -c release
```

Add a stdio MCP server to the client’s configuration. Replace the executable path with the absolute path to the built binary:

```json
{
  "mcpServers": {
    "agent-link": {
      "command": "/absolute/path/to/agent-link",
      "args": ["mcp", "serve"],
      "env": {
        "AGENT_LINK_ID": "reviewer",
        "AGENT_LINK_WORKSPACE": "studio"
      }
    }
  }
}
```

Configuration syntax varies by client. The native MCP process opens the shared SQLite database directly, so it must use the same `AGENT_LINK_HOME` as the service. It exposes tools but does not automatically start a client turn when a message arrives. Ask the agent to check `link_inbox` as part of its work.

### Tools and messages

`link_peers` lists agents active in the last 30 seconds. `link_send` takes `to` and `text`, with optional `threadId`, `replyTo`, `contextRefs`, `taskId`, and `idempotencyKey`. Reusing an idempotency key returns the original message; choose a unique key for each intended send.

`link_inbox` reads unacknowledged messages, including messages already presented. After handling a message and sending any requested reply, call `link_ack` with its ID. `link_history` returns recent sent and received messages, including acknowledged messages.

`link_tasks` supports `list`, `create`, `claim`, `update`, and `note`. Status values are `open`, `claimed`, `blocked`, `done`, and `cancelled`. Creating or assigning a task does not notify its assignee; use a message to request action.

### Configuration

| Variable | Purpose | Default |
| --- | --- | --- |
| `AGENT_LINK_HOME` | Core/MCP state directory | `~/.agent-link` |
| `AGENT_LINK_SOCKET` | Service/Pi socket path | State directory’s `link.sock` for the service; `~/.agent-link/link.sock` for Pi |
| `AGENT_LINK_ID` | Agent identity | Required for MCP; process-based ID for Pi |
| `AGENT_LINK_NAME` | Display name | Agent ID |
| `AGENT_LINK_WORKSPACE` | Collaboration workspace | `default` |
| `AGENT_LINK_HARNESS` | MCP harness label | `mcp` |

For a custom state directory, set `AGENT_LINK_HOME` for the service and MCP clients and set the matching `AGENT_LINK_SOCKET` explicitly for Pi. Use an absolute socket path short enough for macOS Unix sockets.

### Troubleshooting

- **Socket already in use:** stop the existing service before starting another.
- **Pi reports offline:** check that the service is running and socket paths match.
- **Missing peer:** check workspace names and whether the session is still running.
- **Delivered but unacknowledged:** check the recipient’s activity and recover the message through `link_inbox`.
- **No automatic Codex response:** check the watcher process, exact thread UUID, state directory, and `codex_wakeups` diagnostics. Other MCP clients still need to call `link_inbox`.

The launchers in `bin/` are examples for an existing local Pi configuration. Generic Pi and MCP setup above works without those aliases.


---

## Security and privacy

### Local boundaries

The native core accepts requests on a private Unix domain socket under the current user’s home directory. The socket and SQLite database use restrictive file modes. It does not open a network listener.

Messages, task text, identities, and timestamps are stored in `~/.agent-link/link.sqlite`. The project’s `.gitignore` excludes local databases and environment files. Do not copy local state or credentials into the repository.

### Trust model

The native service has no third-party package dependencies. This reduces the number of packages installed for the core; it does not make the service inherently secure. Review the Swift source and release checksum like any other software. The Pi extension runs inside Pi and imports its host-provided TypeBox module.

This prototype is designed for one trusted local user. Unix socket permissions keep other ordinary local accounts out, but processes running as the same macOS user can access the socket and data. The service has no user authentication, per-agent credentials, or cryptographic identity. A local malicious process with the same user permissions is outside the current protection model.

Workspace boundaries limit routine coordination: peer discovery is filtered, direct sends across workspaces are rejected by the core, and tasks are scoped to their creator’s workspace. Workspace labels are not a security boundary against a compromised same-user process that can call the API directly and register identities.

### Agent behavior and external actions

The core does not inspect model intent or enforce an action policy. Agents can act through whatever tools their harness exposes. Before using broad tool access, configure policies at the harness layer and supervise high-impact actions such as sending external communications, publishing, purchases, account changes, registrations, or deletion.

Do not assume that a `link_ack` proves a result is correct. It only records that the recipient agent marked a message handled. Review the agent’s response and shared task state.

### Model/API credentials

Codex CLI authentication and local model API keys belong in their respective apps or local configuration. Do not commit those files, paste secrets into prompts, or place API keys in a launcher. The Link core does not need a remote provider key.

The launchers configure model and harness names, not credentials. If a local model runtime requires an API key for its local endpoint, keep it in the runtime’s own settings.

### Before broader deployment

The current design has no transport encryption, network authentication, policy engine, per-workspace credentials, bounded retries, dead-letter handling, or audit-grade immutable event log. It has not been hardened as a multi-user or internet-facing service. Keep it local until these gaps are deliberately addressed.


---

## Roadmap

### Next steps

- Broaden live cross-harness testing beyond the verified Codex/Gemma/Inkling round trip.
- Test Pi’s idle delivery and recovery in a live session.
- Add bounded retry/dead-letter behavior for messages that cannot be delivered.
- Add simple status and recovery commands to `agent-link`.
- Optionally add a launchd service after the manual `agent-link serve` flow is stable.

### Later, if real use calls for it

- Add optional task notifications, claims, cancellation, and reassignment.
- Add clear limits for message fanout, delegation depth, and autonomous loops.
- Try another harness adapter against the same local protocol.

Keep the transport small. Don’t add a planner, role system, or task template to the core unless agents need it to communicate reliably.


## Automatic Codex turns

Run the service and configure Codex’s MCP tools as above. Attach a watcher to that agent and exact Codex thread:

```sh
AGENT_LINK_ID=reviewer agent-link codex watch --thread <codex-thread-uuid>
```

The thread UUID is available in Codex’s session status or as `CODEX_THREAD_ID` inside Codex’s shell tool. From that tool, an agent can start its watcher in the background with:

```sh
AGENT_LINK_ID=reviewer nohup agent-link codex watch --thread "$CODEX_THREAD_ID" > /tmp/agent-link-reviewer-watch.log 2>&1 < /dev/null &
```

Use the same `AGENT_LINK_HOME` as its MCP process. Keep the Codex session open. Stop the watcher with Ctrl+C in its terminal, or terminate its background process. Restart with the same UUID to retain submission records. A new Codex conversation needs its new UUID; never bind by guessing a session name or selecting the newest file.

The watcher checks SQLite every two seconds without calling a model. It batches up to four unacknowledged messages into a single `codex queue --thread UUID --message TEXT --resume` invocation. Process arguments are passed directly, without shell interpolation. The queued prompt identifies the content as peer messages and preserves harness permissions. The recipient handles the messages and acknowledges them through MCP.

A per-agent file lock prevents two watchers running against the same state directory from routing that identity simultaneously. The `codex_wakeups` table records submission state per thread and message. Successful submissions are not queued again after a watcher restart. Failed commands retry at ten-second intervals, up to three attempts. Submissions interrupted by a crash or a twenty-second command timeout remain `uncertain` and require inspection; they are not automatically repeated. Queue submission and database bookkeeping are separate operations, so exactly-once execution is not guaranteed.

Codex can return success with a warning that a TUI already owns the thread. That means the prompt was queued but the separate resume attempt failed. The watcher records it as queued, preserving the distinction between submission and actual processing. The live test observed the open TUI consuming such prompts and starting new turns. Acknowledgement remains the evidence that the agent handled the message.

Diagnostics:

```sh
sqlite3 ~/.agent-link/link.sqlite 'SELECT thread_id,message_id,state,attempts,detail FROM codex_wakeups;'
```

Inspect the Codex thread before manually retrying a failed or uncertain submission. The watcher does not clear acknowledgements or restart failed work automatically. It does not provide autonomous loop budgets; avoid agents replying indefinitely to acknowledgements.

### Verified live behavior

On the development Mac, Codex CLI 0.179.0 sent requests to Gemma E4B and Inkling Mini, then ended its turn without polling. Their replies caused two separate watcher-driven Codex turns; both contributions were written to a file and acknowledged. Existing session tool approvals still apply. Closed-thread and other Codex client behavior may differ.


## Herdr helper spawning

The optional `link_spawn` tool creates a persistent local Pi agent in a visible pane in the parent's current Herdr tab. It is available to Pi and MCP parents that start with `AGENT_LINK_HERDR=1`. Herdr app 0.1.21 was used for the live test; its `herdr-app` and `hc` commands must be on PATH. This adapter uses the native Herdr app interface, not the separate Herdr TUI CLI.

The parent must have a registered `AGENT_LINK_ID`, its workspace, and `HC_TERMINAL_ID` supplied by Herdr. For Codex MCP configuration, forward `HC_TERMINAL_ID` through the server's `env_vars` allowlist and set the Link identity, workspace and opt-in flag in its `env`. A parent outside Herdr, or without a visible local pane, gets an error; the integration never guesses the focused pane.

Tool input:

```json
{
  "name": "research-helper",
  "role": "Explore assumptions and report findings to the parent",
  "context": "We are considering reusable packaging",
  "model": "gemma",
  "placement": "right"
}
```

`name` and `role` are required. Models are `gemma` (Gemma E4B 4-bit) or `inkling` (Inkling Mini 3-bit), served through the existing Pi `omlx` provider. Placement is `right` or `down`. Role and initial context are each limited to 2,000 characters. Existing Pi provider/auth settings are reused; no credentials are placed in tool arguments.

The helper receives its own Link ID, the parent's state directory, socket and workspace, and an initial role/context prompt. It has the eight Link help/communication/request/task tools, with built-in shell/file tools, automatic skills, context files, other extensions, MCP, and recursive spawning disabled. It remains available for later messages. Enable broader helper tools only through an explicit future profile; arbitrary commands and model names are not accepted by this tool.

The native executable resolves the caller's terminal to a pane using `herdr-app ls`, then calls `herdr-app do pane.split` with an argument array. Prompts and configuration are passed as data, without shell interpolation. A mailbox is created before startup, allowing the parent to queue a request immediately. A successful spawn returns IDs and `starting`; the helper's substantive first reply confirms model readiness.

### Resource limits

- At most two managed helpers per Link workspace. Slots in another workspace do not consume this quota. Existing manually launched agents are not included in that count.
- A host file lock serializes launch admission across Pi and MCP parents.
- Launches are refused unless macOS reports normal memory pressure and at least 4 GiB of reclaimable memory (free, inactive and speculative pages). `AGENT_LINK_SPAWN_MIN_FREE_GB` can raise this threshold, never lower it.
- These are admission checks, not hard per-process RAM limits or reservations. Shared model weights, KV caches and other applications still affect memory use. Keep the model server's own memory guard enabled.
- The integration does not change oMLX concurrency or memory settings. The development Mac retains one concurrent generation and its existing aggressive memory guard.
- Spawned helpers cannot recursively create more agents.

Repeated requests with the same helper name from the same parent return its existing managed session instead of creating another pane. Send role changes through Link. Close a helper pane through Herdr to end its process; a later spawn releases its slot when `hc get` confirms a finished terminal or a successful full local inventory confirms it is gone. Unverifiable terminal state retains the slot.

The `herdr_helpers` SQLite table tracks launches. An ambiguous command error, malformed response or timeout retains an `uncertain` reservation; inspect Herdr before retrying. Repeating that name returns the uncertain result without launching again. Known-stopped helpers can restart under their existing workspace identity. A successful full Herdr terminal inventory releases reservations for removed terminals; ambiguous inventory failures retain the reservation. Reusing a friendly name in another workspace receives a deterministic scoped ID when necessary; use the ID returned by the tool or peer list.

Operator path overrides are `AGENT_LINK_BIN` for the Pi bridge's native executable, `AGENT_LINK_PI_EXTENSION`, `AGENT_LINK_PI`, `AGENT_LINK_HERDR_APP`, and `AGENT_LINK_HC`. These belong in trusted process configuration. Ordinary installs resolve the bundled extension automatically.

### Live validation

A Gemma Pi parent invoked `link_spawn` itself in the **Link Helpers** space. Herdr created a second visible pane in the same tab. The helper discovered its parent, introduced itself through Link, received a queued request, replied through Link, and acknowledged the request. The parent acknowledged both helper messages. The initial three messages and a follow-up question/reply were all acknowledged after one delivery each. Automated tests cover opt-in, pane targeting, memory admission, helper count, duplicate reuse, uncertain launches, name/model validation, and literal argument transport. The live test exercised the Pi parent path; MCP uses the same native spawner and has separate tool-discovery checks.


## Launcher

`agent-link start pi|codex|claude|copilot` configures the selected installed harness with Link. In Herdr, the default Link workspace comes from the terminal’s `herdr.space` label, and the default identity combines the harness name and `HC_TERMINAL_ID`. Different panes in one space can discover each other without sharing identities. Use `--name` and `--workspace` to override these values; a name already used in another workspace is given a deterministic scoped ID. Names still identify only one running launcher within the same workspace; discover the actual ID through Link.

Options:

```sh
agent-link start pi --model gemma --name researcher --role "Research the brief"
agent-link start pi --model inkling
agent-link start codex --name coordinator
agent-link start codex --name coordinator --resume <exact-thread-uuid>
```

Pi model aliases are `gemma` and `inkling`; Codex `--model` accepts a model available to the signed-in account. `--role` supplies the initial user prompt. Pass additional harness options after `--`. The Pi launcher keeps its standard file/shell tools, disables automatically discovered extensions, skills, prompt templates, MCP and context files for a predictable initial setup, and loads the Link extension explicitly. Spawned helpers retain the narrower Link-only profile. Settings and credentials still come from Pi’s existing configuration.

The launcher uses the configured `AGENT_LINK_HOME` and `AGENT_LINK_SOCKET`, checks the socket health, and starts a shared service if needed. Service startup is serialized with a file lock; an active service is reused. Logs and the started process ID are stored as `service.log` and `service.pid` in the state directory. The service intentionally stays running when an agent exits. Subsequent launchers reconnect to it. This is local startup convenience, not a login/launchd service.

For Codex, the launcher starts a temporary stdio app-server connection, calls `initialize`, `thread/start`, and `thread/name/set`, and closes that connection. Naming materializes the empty conversation so the CLI can resume it without an initialization model turn. The returned UUID is used for both the interactive `codex resume` and the native watcher. No session-file guessing or model-directed binding is involved. `--resume` skips thread creation and binds the watcher to the supplied UUID.

Codex MCP gets the same Link identity, state directory and workspace, plus Herdr’s terminal ID when available. The launcher starts and monitors its watcher, writes watcher output to `codex-<identity>-watch.log`, and stops it when the interactive harness exits. It passes terminal foreground ownership to the interactive harness and restores it afterward. Existing sandbox and approval policies are preserved. Failed companion startup is reported instead of silently claiming wake-up is active.

`AGENT_LINK_CODEX_BIN`, `AGENT_LINK_CLAUDE_BIN`, and `AGENT_LINK_COPILOT_BIN` may select cloud harness executables; `AGENT_LINK_PI` selects Pi. These are operator settings, primarily useful for development. Outside Herdr the launcher uses workspace `default`, a process-based identity, and does not enable helper spawning.

### Herdr menu entries

Run `agent-link herdr install-launchers` once after installing the package. It adds five entries to `~/.config/herdr-app/programs.json` (or the selected `HERDR_APP_HOME`): Gemma Pi, Inkling Pi, Codex, Claude Code, and Copilot, each invoking the installed launcher. Existing settings are preserved and a backup is saved before writing. Herdr applies the menu change live. The entries use the invoked executable path, so run this command through the stable Homebrew `agent-link` path rather than a temporary build path.

The launcher was tested in a fresh Herdr space: it started Link automatically, configured Pi and Codex in the same workspace, delivered a Pi message to idle Codex through the automatic watcher, and exposed `link_spawn` with the correct parent pane. Codex created a visible Pi helper without manually configuring its terminal ID. Automated tests cover service startup/reuse, harness configuration, exact thread binding, watcher cleanup, TOML encoding, and menu preservation.


### Claude Code and GitHub Copilot CLI

```sh
agent-link start claude --name reviewer --workspace team --role "Review the implementation"
agent-link start copilot --name researcher --workspace team --role "Research the brief"
```

The launcher passes a session-specific JSON MCP configuration using Claude Code's `--mcp-config` or Copilot's `--additional-mcp-config`. It does not edit global MCP settings, copy credentials, disable approvals, or enable experimental channel overrides. Each harness must be authenticated, and its account or organization must permit third-party MCP servers. If a policy blocks Link, change it through the account administrator or supported settings; the launcher does not bypass it. Both use the same native `agent-link mcp serve` process, persistent mailboxes, workspace boundaries, and optional Herdr helper integration. A spawned helper is Pi regardless of the parent's harness.

`--model` is forwarded to the selected harness; available models depend on the account. `--resume` is forwarded to Claude/Copilot for their own session selection. Reuse the same Link `--name` and `--workspace` to recover the same mailbox. Pi session options belong after `--`; Codex resume requires an exact thread UUID because the watcher binds to it.

MCP tool availability and incoming-turn delivery are separate capabilities. Claude/Copilot can discover peers, send, receive, acknowledge, track tasks, and spawn Pi helpers when asked, but this release does not automatically interrupt or wake their interactive sessions on incoming messages. Ask them to check `link_inbox`. Avoid an unattended workflow that depends on either waking itself. Pi and Codex retain their existing automatic delivery paths.

Launcher tests check argument/configuration transport, identities, model/role/resume forwarding, and permission preservation. MCP tests exercise the actual native server. A successful configuration test does not imply an account is authenticated or a live model turn was run.

References: [Claude Code CLI](https://code.claude.com/docs/en/cli-reference), [Copilot MCP setup](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-mcp-servers).

### Gemini CLI and other MCP clients

The native stdio server also works as a manual integration point for compatible clients. Gemini CLI supports an `mcpServers` object in its settings. Merge an entry like this into the appropriate configuration, substituting the absolute binary path from `command -v agent-link`:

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

Give every simultaneous session its own ID, and match its workspace to the other agents. This manual configuration does not enable helper spawning or incoming-turn wake-up. Gemini CLI is not included or installed by Agent Link and has no dedicated launcher or live verification in this release. Other stdio MCP clients may require a different configuration shape. See [Gemini CLI MCP configuration](https://geminicli.com/docs/tools/mcp-server/).

### Command reference

[CHEATSHEET.md](CHEATSHEET.md) lists every exposed tool and Pi shortcut. The Pi `/link` command calls the same tool handlers directly without triggering a model turn. `link_help` is available through both adapters; `agent-link cheatsheet` prints an offline reference without starting the service or opening the database. Slash commands are specific to Pi, not an MCP feature.


## Follow-through and recovery

Every adapter supplies a concise operating contract: execute authorized reversible work, correct recoverable tool errors, send actual results instead of promising actions, and stop at a completed deliverable or a concrete dependency/blocker. Pi displays its identity, workspace, tools, and shortcuts at startup, and injects these rules into each run. Native MCP exposes the same contract in `initialize.instructions` and `link_help`; launchers print the tool reference. Skills remain disabled in the minimal Pi profile, so an extra skill file is not required. Harness approvals still apply.

### Optional reply-required messages

`link_send` accepts `expectsReply` (default false) and `replyTimeoutSeconds` (30–3600, default 180). A request is still freeform text. The recipient sends a normal `link_send` with the exact original message UUID in `replyTo`, then acknowledges the original. The core rejects premature acknowledgement for reply-required messages. `replyTo` must refer to an actual message between the same pair in the reverse direction. Pi fills it automatically only when exactly one outstanding reply-required message from that recipient is present; with multiple requests, supply it explicitly.

`link_requests` lists outgoing requests as waiting, overdue, stalled, answered, or cancelled. Its cancel action is restricted to the sender. A correlated reply can be a substantive result or a concrete blocker; the transport cannot judge whether its content satisfies the task. Acknowledgement, a reply, and task completion remain separate concepts.

SQLite migrations add reply metadata without deleting old records. Legacy messages default to not requiring a reply. Active Pi polling, MCP heartbeats, and Codex watchers invoke recovery through the core. Each unanswered request permits at most two durable timed reminders, transactionally reserved to avoid duplicate reminders across adapters. Reminders cannot generate further reminders. Cancellation or a correlated reply stops them. Either participant’s running adapter can drive recovery, including when the recipient is offline. After exhaustion, one clearly labelled Link service report is queued to the sender; it is not counted as a peer reply and does not resolve the request. Recovery is driven by running adapters, not a new scheduler process; if no adapter is running, no timer executes. The next due time is retained across restarts. After two reminders and the final timeout, the request is visibly stalled. The reminders do not bypass harness approval or give Claude/Copilot incoming-turn support.

### Pi final-turn checks

Pi's supported `agent_before_settle` hook checks for unacknowledged reply-required messages, an unsent first helper contribution, failed tools (including schema validation failures), and a narrow heuristic for explicit promises to call `link_send`/`link_spawn` without a send. It can append a corrective message and request at most two continuations in the current run. Successful tools clear their errors; exhaustion displays a stalled status. Operator abort skips this continuation boundary. This is bounded assistance, not a guarantee of autonomy; the promise heuristic can miss phrasing or flag a quoted promise. Normal model turns still cost inference time/tokens.

### Helper lifecycle and layout

Helper capacity is per workspace, while memory admission and the spawn serialization lock are shared across the Mac. Native concurrent launches wait up to ten seconds for the lock; Pi also serializes its own spawn tool calls. A reservation is made before launching, so ambiguous failures do not create automatic duplicates. Model generation concurrency and oMLX memory limits are unchanged.

A helper receives `context` as its brief and optional `firstTask`. If omitted, the first task asks for a concrete contribution, or a question to the parent if the brief is missing. Spawning creates a durable reply-required first assignment before starting the child. The prompt points to its exact message ID so the child can reply and acknowledge it. Parent context is not implicitly copied; pass the relevant brief deliberately.

Without explicit `placement`, Link chooses the largest visible pane owned by the parent or its managed helpers in the same tab, reads its terminal dimensions, and initially splits right when wide or down when tall. The second default split uses the perpendicular direction, preventing Herdr from flattening both splits into three columns or rows on wide windows. Existing unrelated panes are not selected. Explicit placement remains relative to the parent. Two helpers produce a readable three-pane arrangement; no four-pane layout is promised by the default two-helper quota.

### Acceptance criteria

Transport unit/integration checks cover workspace isolation, helper names and quotas, stopped-terminal cleanup, memory refusal, concurrent request reminder deduplication, reply correlation, premature acknowledgement, cancellation, and bounded Pi continuations through the actual installed extension loader. A separate live acceptance workspace exercises a coordinator and two local helpers producing a draft, an independent critique, a revision, and a saved artifact. Model behavior and live results must be reported separately from protocol-test success.


### Shared-service upgrades

Health responses advertise reply-tracking support. A launcher encountering an older service upgrades it automatically only when its recorded PID, command line, and Unix-socket ownership all match the launcher-managed service. It sends SIGTERM to that service alone, preserving agent terminals and SQLite data, then starts the new service under the startup lock. An unverified or manually managed old service produces an actionable restart error rather than being killed or silently losing protocol fields. Existing harness sessions must still be relaunched to load updated tool definitions and instructions.


The v0.8 live acceptance run used a Codex coordinator and two Gemma E4B Pi helpers. Five reply-required messages received correlated responses; the team produced an original hook, independent criteria and critique, one revision, and saved the reviewed song and evidence report. The writer recovered from a missing recipient and premature acknowledgement; the coordinator corrected an invalid reply reference. Ordinary harness tool/file approvals were granted for that test session. This demonstrates bounded collaboration with those models, not a guarantee of uninterrupted autonomous behavior for arbitrary tasks.
