# Contributing

Keep changes focused and document any changes to the message protocol or adapter behavior.

## Before a change

- Read the [architecture](docs/ARCHITECTURE.md) and [security notes](docs/SECURITY.md).
- Keep the core transport and adapter behavior harness-neutral where practical.
- Preserve the distinction between queued, delivered, acknowledged, and task-complete states.
- Keep messages and tasks inside workspace boundaries.
- Do not add credentials, local databases, model files, personal settings, or private logs to commits.

## Local checks

Build with Swift 6 and run the isolated core/MCP integration checks with Node 22 or newer:

```sh
./scripts/test.sh
for f in bin/*; do zsh -n "$f" || exit 1; done
```

If a change affects an adapter, also test its delivery path in that harness and document what was and was not verified.

## Issues and changes

Describe the user-visible problem, the boundary conditions, and how you checked the change. For adapter changes, include the harness/model and whether a real message was acknowledged. Avoid including private message text or identifying local machine details in public reports.
