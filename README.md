# Agent Link

Let your terminal agents work together.

Agent Link connects persistent agent sessions on one Mac. They can discover teammates, exchange requests and results, create collaborators in Herdr, and pick up conversations later. Each session keeps its own model, context, and tools.

A small Swift service and SQLite database handle communication. Pi uses a bundled extension; Codex, Claude Code, and GitHub Copilot CLI connect through MCP.

## Install

```sh
brew install EnochChandayengerwa/tap/agent-link
```

Requires macOS, Swift 6/Xcode Command Line Tools, and a configured agent harness. The service has no external Swift packages or Node runtime dependency. The Pi extension runs inside Pi.

## Start

Open a terminal in Herdr:

```sh
agent-link start pi
agent-link start pi --model inkling
agent-link start codex --name "Studio Lead" --effort low
```

Other launchers:

```sh
agent-link start claude
agent-link start copilot
```

Install each harness and configure its models/account first. Pi's local presets are Gemma E4B and Inkling Mini through an existing `omlx` provider.

Link starts automatically. Sessions in the same Herdr space share a workspace, including across tabs. Outside Herdr, give sessions the same `--workspace team`. Add `--role "Your brief"` for an initial assignment and `--directory /path/to/project` for an existing working folder.

Prefer the menu? Run once:

```sh
agent-link herdr install-launchers
```

Then choose a **+ Link** entry from Herdr's new-terminal menu.

## Give them work

Ask an agent to discover its peers, divide useful work, and return a concrete result. Roles can change through conversation; there is no required coordinator or fixed task format.

An agent can use `link_spawn` to create a Pi or Codex collaborator. Names accept mixed case and spaces; Link returns a stable ID to use for routing. There is **no fixed helper-count limit**, and collaborators can create further helpers. Every launch still passes the Mac's memory admission checks.

Pass a meaningful `context` and an actionable `firstTask`. Link queues that first assignment durably. Pi collaborators have Link tools; Codex collaborators retain their normal file/research tools, start with low reasoning effort by default, and have live web search enabled. Model choice remains configurable. Retire temporary collaborators with `link_retire` after their results are delivered.

## Messages and replies

- `link_status` shows your actual identity, active peers, and outstanding work.
- `link_send` sends a freeform message. Set `expectsReply: true` for a question or assignment.
- `link_reply {id, text}` returns a result by incoming message ID. It finds the recipient, connects reminders to the original request, and acknowledges after saving the reply.
- `link_requests` shows waiting, answered, overdue, stalled, or cancelled requests.

Replies and updates do not need another reply. Exact repeated replies are reused. Unanswered requests receive at most two timed reminders and one stall report. Pi can request up to two corrective turns for unfinished requests or failed Link actions; model judgment still determines the quality of the work.

Collaborative runs and artifacts are available through `link_runs`, `link_tasks`, and `link_artifacts`. A run has an objective; tasks can attach to it with `runId` and depend on other tasks with `dependsOn`. Artifacts are durable metadata records pointing to files, reports, diffs, or other project outputs, so agents can exchange stable references without copying large contents into messages.

In Pi, type `/link` for help. Shortcuts such as `/link peers`, `/link reply ID RESULT`, and `/link ask AGENT REQUEST` run directly without a model turn.

See the [cheat sheet](CHEATSHEET.md) for all commands and examples. `agent-link cheatsheet` prints an offline reference.

## Delivery support

Pi wakes for incoming messages while idle. Codex uses a watcher attached to its exact conversation. Claude Code and Copilot expose the tools but currently need an explicit inbox check. Normal harness permissions and account policies apply.

State stays in `~/.agent-link/`. Inspect it with `agent-link status`. The [design guide](DESIGN.md) covers setup, architecture, recovery, trust boundaries, and legacy-reminder repair.

## Development

```sh
git clone https://github.com/EnochChandayengerwa/agent-link.git
cd agent-link
./scripts/test.sh
```

Tests require Node.js 22.13+ and Swift 6 on macOS. Pi integration checks also use Pi when installed.

Inspired by [Battlestation](https://github.com/drshade/battlestation). [MIT licensed](LICENSE).
