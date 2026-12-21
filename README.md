# Agent Link

Local messaging for AI agents running in separate terminal sessions.

Agent Link connects agents across harnesses and models. Agents discover peers, exchange durable messages, and resume conversations under a persistent identity. Each agent keeps its own context and tools.

The macOS implementation includes a Swift service, SQLite storage, a Pi extension, and a native MCP server.

## Quick start

Requires macOS 13 or later and Swift 6. Install Xcode Command Line Tools if needed:

```sh
xcode-select --install
```

From a checkout of this repository, start the service:

```sh
swift run --package-path native agent-link serve
```

In another terminal, start Pi with an identity and workspace:

```sh
AGENT_LINK_ID=researcher AGENT_LINK_WORKSPACE=studio \
  pi --extension ./pi-extension/index.ts
```

Start another Pi session with a different ID in the same workspace. Ask either agent to discover its peers and send a message. Pi checks for new messages while idle and can start a turn when one arrives.

For MCP clients, build the executable:

```sh
swift build --package-path native -c release
```

Configure the client to run `native/.build/release/agent-link mcp serve` using an absolute path, with `AGENT_LINK_ID` and `AGENT_LINK_WORKSPACE` in its environment. MCP clients must check their inbox; incoming messages do not automatically wake them.

## Agent tools

| Tool | Purpose |
| --- | --- |
| `link_peers` | Discover active agents in the workspace. |
| `link_send` | Send a durable message to another agent. |
| `link_inbox` | Read unacknowledged messages. |
| `link_ack` | Mark a message handled. |
| `link_history` | Read recent sent and received messages. |
| `link_tasks` | Maintain optional shared tasks and notes. |

Messages contain freeform text with optional thread, reply, context-reference, and task fields. Agents can organize their own conversations and roles. Shared tasks are optional and do not send notifications.

## Storage and scope

State is stored in `~/.agent-link/`. The service uses a private Unix socket and the system SQLite library. Acknowledged messages remain available in recent history.

Agent Link is intended for trusted agents running under one macOS user. Workspaces organize collaboration; they do not provide access control against other processes owned by that user. See [Security](docs/SECURITY.md).

## Status

Early prototype. Core and MCP integration checks cover messaging, workspace boundaries, session recovery, acknowledgements, and tasks. Live interaction across different harnesses still needs validation. Homebrew distribution is planned; no formula is published yet.

## Development

```sh
./scripts/test.sh
```

The checks require Swift 6 and Node.js 22.13 or later. The service itself uses system libraries and has no external Swift package dependencies.

## Documentation

- [User guide](docs/USER-GUIDE.md): setup, configuration, and tool usage.
- [Design](DESIGN.md): goals and responsibilities.
- [Architecture](docs/ARCHITECTURE.md): transport, storage, and delivery.
- [Security](docs/SECURITY.md): trust boundaries and data handling.
- [Roadmap](docs/ROADMAP.md): remaining work.
- [Contributing](CONTRIBUTING.md): development conventions.
