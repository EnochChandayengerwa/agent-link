# Security and privacy

## Local boundaries

The native core accepts requests on a private Unix domain socket under the current user’s home directory. The socket and SQLite database use restrictive file modes. It does not open a network listener.

Messages, task text, identities, and timestamps are stored in `~/.agent-link/link.sqlite`. The project’s `.gitignore` excludes local databases and environment files. Do not copy local state or credentials into the repository.

## Trust model

The native service has no third-party package dependencies. This reduces the number of packages installed for the core; it does not make the service inherently secure. Review the Swift source and release checksum like any other software. The Pi extension runs inside Pi and imports its host-provided TypeBox module.

This prototype is designed for one trusted local user. Unix socket permissions keep other ordinary local accounts out, but processes running as the same macOS user can access the socket and data. The service has no user authentication, per-agent credentials, or cryptographic identity. A local malicious process with the same user permissions is outside the current protection model.

Workspace boundaries limit routine coordination: peer discovery is filtered, direct sends across workspaces are rejected by the core, and tasks are scoped to their creator’s workspace. Workspace labels are not a security boundary against a compromised same-user process that can call the API directly and register identities.

## Agent behavior and external actions

The core does not inspect model intent or enforce an action policy. Agents can act through whatever tools their harness exposes. Before using broad tool access, configure policies at the harness layer and supervise high-impact actions such as sending external communications, publishing, purchases, account changes, registrations, or deletion.

Do not assume that a `link_ack` proves a result is correct. It only records that the recipient agent marked a message handled. Review the agent’s response and shared task state.

## Model/API credentials

Codex CLI authentication and local model API keys belong in their respective apps or local configuration. Do not commit those files, paste secrets into prompts, or place API keys in a launcher. The Link core does not need a remote provider key.

The launchers configure model and harness names, not credentials. If a local model runtime requires an API key for its local endpoint, keep it in the runtime’s own settings.

## Before broader deployment

The current design has no transport encryption, network authentication, policy engine, per-workspace credentials, bounded retries, dead-letter handling, or audit-grade immutable event log. It has not been hardened as a multi-user or internet-facing service. Keep it local until these gaps are deliberately addressed.
