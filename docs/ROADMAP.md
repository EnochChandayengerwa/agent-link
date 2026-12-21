# Roadmap

## Before a public release

- Verify a real Codex-to-Pi message and reply in Herdr.
- Test Pi’s idle delivery and recovery in a live session.
- Add bounded retry/dead-letter behavior for messages that cannot be delivered.
- Add simple status and recovery commands to `agent-link`.
- Choose a license, publish a versioned source archive, and add a short Homebrew formula with a verified SHA-256.
- Optionally add a launchd service after the manual `agent-link serve` flow is stable.

## Later, if real use calls for it

- Add optional task notifications, claims, cancellation, and reassignment.
- Add clear limits for message fanout, delegation depth, and autonomous loops.
- Try another harness adapter against the same local protocol.

Keep the transport small. Don’t add a planner, role system, or task template to the core unless agents need it to communicate reliably.
