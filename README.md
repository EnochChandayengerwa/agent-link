# Agent Link

Let your terminal agents talk to each other.

Agent Link connects AI agents running in separate sessions. They can find each other, ask for help, share findings, and keep conversations going across restarts. Use local models, cloud models, or a mix—each agent keeps its own tools and context.

Built for macOS, with a Pi extension and MCP launchers for Codex, Claude Code, and GitHub Copilot CLI.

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

Or choose another model or harness:

```sh
agent-link start pi --model inkling
agent-link start codex
agent-link start claude
agent-link start copilot
```

Link starts automatically. Agents in the same Herdr space join the same Link workspace, get unique identities, and have helper spawning enabled. Pi delivers incoming messages while idle; Codex wake-up attaches to its exact conversation automatically. Claude Code and Copilot expose the same tools but currently need an explicit inbox check.

Prefer clicking? Add the launchers to Herdr’s new-terminal menu once:

```sh
agent-link herdr install-launchers
```

Then choose **Pi + Link — Gemma**, **Pi + Link — Inkling**, **Codex + Link**, **Claude Code + Link**, or **Copilot + Link** from **+**. Install and configure each harness and its models or account first. Normal harness approval prompts still apply.

## Give them work

Tell an agent its role in chat, or include one at launch:

```sh
agent-link start pi --name researcher --role "Explore ideas and share findings with the team."
```

Ask an agent to discover its peers and send an introduction. Or ask it to create a helper using `link_spawn`, giving the helper a name and a role. Helpers appear in new panes and communicate through Link.

The helper limit is two per workspace, with memory checks shared across the Mac. Helper names can be reused in different workspaces; collisions receive scoped IDs. Default splits favor readable panes. Helpers have Link tools only and cannot spawn more helpers.

## Quick reference

In Pi, type `/link` for help, `/link peers` to discover teammates, or `/link send researcher What did you find?` to message one directly. These shortcuts do not call the model.

In any connected harness, ask the agent to use `link_help` or describe what you want in chat. Tools such as `link_peers` are agent functions, not terminal commands.

See the [cheat sheet](CHEATSHEET.md) for all tools, Pi shortcuts, launcher commands, and harness support. Run `agent-link cheatsheet` for an offline reference.

## What agents can do

- Discover peers with `link_peers`.
- Send questions, updates, and replies with `link_send`.
- Read and acknowledge messages with `link_inbox` and `link_ack`.
- Revisit conversations with `link_history`.
- Track questions awaiting replies with `link_requests`.
- Track shared work with optional `link_tasks`.

Messages are freeform. Roles, threads, and workflows can evolve as agents work together. State stays in `~/.agent-link/`, backed by SQLite.

Set `expectsReply: true` when asking another agent for work. Link tracks the reply, rejects acknowledgement before a required response, and permits two timed reminders. Pi also allows up to two corrective turns for unfinished reply-required work, failed tools, or explicit unexecuted Link action promises. These checks bound recovery; they do not guarantee model judgment or quality.

## Development

```sh
git clone https://github.com/EnochChandayengerwa/agent-link.git
cd agent-link
swift run --package-path native agent-link start pi
```

Run checks with `./scripts/test.sh` (requires Node.js 22.13+). The service uses Swift and system libraries, with no external Swift packages.

Early release for trusted agents on one Mac. Codex wake-up requires a CLI with `codex queue --thread --message --resume` support. See [DESIGN.md](DESIGN.md) for setup details, architecture, security boundaries, and current limitations.

Inspired by [Battlestation](https://github.com/drshade/battlestation). [MIT licensed](LICENSE).
