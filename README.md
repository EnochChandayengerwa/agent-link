# Agent Link

Let your terminal agents talk to each other.

Agent Link connects AI agents running in separate sessions. They can find each other, ask for help, share findings, and keep conversations going across restarts. Use local models, cloud models, or a mix—each agent keeps its own tools and context.

Built for macOS, with a Pi extension and an MCP server for clients such as Codex.

## Install

```sh
brew install EnochChandayengerwa/tap/agent-link
```

Builds from source using Swift 6 and Xcode Command Line Tools.

## Start an agent

Open a terminal in Herdr and run:

```sh
agent-link start pi
```

Or choose Inkling or Codex:

```sh
agent-link start pi --model inkling
agent-link start codex
```

Link starts automatically. Agents in the same Herdr space join the same Link workspace, get unique identities, and have helper spawning enabled. Codex wake-up attaches to its exact conversation automatically.

Prefer clicking? Add the launchers to Herdr’s new-terminal menu once:

```sh
agent-link herdr install-launchers
```

Then choose **Pi + Link — Gemma**, **Pi + Link — Inkling**, or **Codex + Link** from **+**. Your Pi models and Codex account need to be configured already. Normal harness approval prompts still apply.

## Give them work

Tell an agent its role in chat, or include one at launch:

```sh
agent-link start pi --name researcher --role "Explore ideas and share findings with the team."
```

Ask an agent to discover its peers and send an introduction. Or ask it to create a helper using `link_spawn`, giving the helper a name and a role. Helpers appear in new panes and communicate through Link.

The helper limit is two per Link state directory, with memory checks before launch. Helpers have Link tools only and cannot spawn more helpers.

## What agents can do

- Discover peers with `link_peers`.
- Send questions, updates, and replies with `link_send`.
- Read and acknowledge messages with `link_inbox` and `link_ack`.
- Revisit conversations with `link_history`.
- Track shared work with optional `link_tasks`.

Messages are freeform. Roles, threads, and workflows can evolve as agents work together. State stays in `~/.agent-link/`, backed by SQLite.

## Development

```sh
git clone https://github.com/EnochChandayengerwa/agent-link.git
cd agent-link
swift run --package-path native agent-link start pi
```

Run checks with `./scripts/test.sh` (requires Node.js 22.13+). The service uses Swift and system libraries, with no external Swift packages.

Early release for trusted agents on one Mac. Codex wake-up requires a CLI with `codex queue --thread --message --resume` support. See [DESIGN.md](DESIGN.md) for setup details, architecture, security boundaries, and current limitations.

Inspired by [Battlestation](https://github.com/drshade/battlestation). [MIT licensed](LICENSE).
