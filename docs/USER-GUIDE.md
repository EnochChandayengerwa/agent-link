# User guide

## Start the service

From the repository root:

```sh
swift run --package-path native agent-link serve
```

Keep the process running for Pi agents. Stop it with Ctrl+C. The default state directory is `~/.agent-link/`; the socket is `link.sock` and the database is `link.sqlite`.

## Connect Pi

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

## Connect an MCP client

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

## Tools and messages

`link_peers` lists agents active in the last 30 seconds. `link_send` takes `to` and `text`, with optional `threadId`, `replyTo`, `contextRefs`, `taskId`, and `idempotencyKey`. Reusing an idempotency key returns the original message; choose a unique key for each intended send.

`link_inbox` reads unacknowledged messages, including messages already presented. After handling a message and sending any requested reply, call `link_ack` with its ID. `link_history` returns recent sent and received messages, including acknowledged messages.

`link_tasks` supports `list`, `create`, `claim`, `update`, and `note`. Status values are `open`, `claimed`, `blocked`, `done`, and `cancelled`. Creating or assigning a task does not notify its assignee; use a message to request action.

## Configuration

| Variable | Purpose | Default |
| --- | --- | --- |
| `AGENT_LINK_HOME` | Core/MCP state directory | `~/.agent-link` |
| `AGENT_LINK_SOCKET` | Service/Pi socket path | State directory’s `link.sock` for the service; `~/.agent-link/link.sock` for Pi |
| `AGENT_LINK_ID` | Agent identity | Required for MCP; process-based ID for Pi |
| `AGENT_LINK_NAME` | Display name | Agent ID |
| `AGENT_LINK_WORKSPACE` | Collaboration workspace | `default` |
| `AGENT_LINK_HARNESS` | MCP harness label | `mcp` |

For a custom state directory, set `AGENT_LINK_HOME` for the service and MCP clients and set the matching `AGENT_LINK_SOCKET` explicitly for Pi. Use an absolute socket path short enough for macOS Unix sockets.

## Troubleshooting

- **Socket already in use:** stop the existing service before starting another.
- **Pi reports offline:** check that the service is running and socket paths match.
- **Missing peer:** check workspace names and whether the session is still running.
- **Delivered but unacknowledged:** check the recipient’s activity and recover the message through `link_inbox`.
- **No automatic MCP response:** the client must call `link_inbox`; MCP does not supply wake-up behavior.

The launchers in `bin/` are examples for an existing local Pi configuration. Generic Pi and MCP setup above works without those aliases.
