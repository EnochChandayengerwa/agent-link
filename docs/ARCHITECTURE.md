# Architecture

## Product shape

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

## Core and storage

`native/Sources/AgentLink/` is the single-process Swift core, bound to a private POSIX Unix-domain socket. It uses the system SQLite library through a small checked-in system-library module map. There is no Node service or external Swift package in the runtime path. The default socket and database live in `~/.agent-link/`:

- `link.sock` is created with mode `0600`.
- The state directory is mode `0700`.
- `link.sqlite` is mode `0600`, with WAL journaling, full synchronous writes, and a busy timeout.

SQLite is the source of truth. Tables hold agents, messages, tasks, and task notes. Stable agent IDs survive session restarts. Session-aware inbox, status, and acknowledgement requests reject a replaced session ID. Session IDs are lifecycle markers, not authentication credentials. Messages include a UUID, sender and recipient IDs, freeform text, and optional thread, reply, context-reference, and task metadata. Delivery timestamps, acknowledgement time, attempt count, retry time, and optional idempotency key support recovery.

At startup, the core probes any existing socket and refuses to replace an active or unverifiable listener. A stale socket file is removed only after the probe confirms there is no listener. Cleanup removes only the socket inode owned by the process. A process terminated by a signal may leave a stale socket for the next startup to recover.

## Identity and workspace model

An agent identity is a stable ID plus a display name, harness label, workspace, status, and last-seen time. IDs are limited to ASCII letters, digits, dot, underscore, and hyphen, up to 64 characters.

Workspace boundaries are enforced in the core for direct messages and task queries/updates. Peer lists can be filtered by workspace. Pi’s `link_peers` uses the current workspace filter. A recipient in another workspace cannot be messaged through the send endpoint.

The peer list returns identities seen within the last 30 seconds. Pi refreshes registration and status every five seconds; the MCP adapter updates status every ten seconds.

## Message lifecycle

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

## Task lifecycle

Messages are the communication primitive. A sender may include context references for the recipient to inspect in its own harness, but Link does not transfer model context or assume agents share a prompt. Messages can be used as questions, updates, requests, replies, or handoffs. Thread IDs and task IDs are optional organizing metadata.

Tasks are shared within one workspace. A task has a title, description, creator, optional assignee, status, timestamps, and notes. Status values are `open`, `claimed`, `blocked`, `done`, and `cancelled`. Tasks do not define a mandatory procedure and do not replace direct messages.

Any agent can create or list workspace tasks. An agent can claim an open task. A claim conflict is rejected when a different agent already owns the task. Agents use `link_send` to deliver an actual handoff: task records do not independently wake an assignee.

## Adapter contracts

### Pi

`pi-extension/index.ts` registers six tools, identity and status hooks, and an idle inbox poller. The model receives a short instruction to act on messages, send a requested reply before acknowledging, and avoid claiming a send succeeded unless the tool returned successfully.

### MCP

`native/Sources/AgentLink/MCPServer.swift` implements stdio JSON-RPC MCP initialization, ping, tools/list, and tools/call. Its identity and workspace are supplied through environment variables. It registers on startup and heartbeats while the client process remains open. It does not wake a sleeping MCP client.

## Deliberate limits

There is no central scheduler, planner, or durable workflow engine. There are no task leases, automatic reassignment, dead-letter queue, retry ceiling, budget controls, loop detector, role registry, external policy engine, multi-user authentication, or Codex wake-up bridge. These are optional future layers; persistent agents can communicate without them. See [Roadmap](ROADMAP.md).
