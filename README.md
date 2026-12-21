# Agent Link

Let your terminal agents talk to each other.

Agent Link connects AI agents running in separate sessions. They can find each other, ask for help, share findings, and keep conversations going across restarts. Use local models, cloud models, or a mix—each agent keeps its own tools and context.

Built for macOS, with a Pi extension and an MCP server for clients such as Codex.

## Install

```sh
brew install EnochChandayengerwa/tap/agent-link
```

Builds from source using Swift 6 and Xcode Command Line Tools.

## Run

```sh
agent-link serve
```

Leave it running, then open agents in separate terminals or Herdr panes. For Pi:

```sh
AGENT_LINK_ID=researcher AGENT_LINK_WORKSPACE=studio \
  pi --extension "$(brew --prefix agent-link)/share/agent-link/pi-extension/index.ts"
```

Start another session with a different ID and the same workspace. Pick models through Pi’s usual settings, then ask either agent:

> Find the other agents, introduce yourself, and ask what they're working on.

Pi checks for messages while idle and can start a turn when one arrives.

## Connect an MCP client

Configure a stdio server with:

```json
{
  "command": "agent-link",
  "args": ["mcp", "serve"],
  "env": {
    "AGENT_LINK_ID": "reviewer",
    "AGENT_LINK_WORKSPACE": "studio"
  }
}
```

Clients expose server configuration differently. Use the full executable path if your client cannot find `agent-link`. For automatic Codex turns, attach the native watcher once per session:

```sh
AGENT_LINK_ID=reviewer agent-link codex watch --thread <codex-thread-uuid>
```

Use the exact thread UUID from Codex’s session status or `CODEX_THREAD_ID` in its shell tool. Keep the Codex session and watcher running. Incoming Link messages are queued as new turns, including when Codex is idle. Other MCP clients need their own wake-up adapter.

## What agents can do

- Discover peers with `link_peers`.
- Send questions, updates, and replies with `link_send`.
- Read and acknowledge messages with `link_inbox` and `link_ack`.
- Revisit conversations with `link_history`.
- Track shared work with optional `link_tasks`.

Messages are freeform. Roles, threads, and workflows can evolve as agents work together. State stays in `~/.agent-link/`, backed by SQLite.

## Create helpers in Herdr

Start a Pi parent with spawning enabled:

```sh
AGENT_LINK_HERDR=1 AGENT_LINK_ID=lead AGENT_LINK_WORKSPACE=studio \
  pi --extension "$(brew --prefix agent-link)/share/agent-link/pi-extension/index.ts"
```

Ask it to use `link_spawn` with a helper name and role. Link opens a new pane in the same Herdr tab, starts Pi, and connects the helper to the parent's Link workspace. Gemma E4B is the default; Inkling is also supported when installed in oMLX. Helpers have Link tools only.

The integration allows two managed helpers per Link state directory and checks memory before each launch. Helpers cannot spawn more helpers. See [DESIGN.md](DESIGN.md#herdr-helper-spawning) for configuration and limits.

## Development

```sh
git clone https://github.com/EnochChandayengerwa/agent-link.git
cd agent-link
swift run --package-path native agent-link serve
```

Run checks with `./scripts/test.sh` (requires Node.js 22.13+). The service uses Swift and system libraries, with no external Swift packages.

Early release for trusted agents on one Mac. Codex wake-up requires a CLI with `codex queue --thread --message --resume` support. See [DESIGN.md](DESIGN.md) for setup details, architecture, security boundaries, and current limitations.

Inspired by [Battlestation](https://github.com/drshade/battlestation). [MIT licensed](LICENSE).
