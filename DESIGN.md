# Design

Agent Link enables persistent agents to communicate across terminal harnesses. The design favors a small local service, durable messages, and thin harness integrations.

## Persistent identities

An agent has a stable identity within a collaboration workspace. A harness process is a replaceable session attached to that identity. Restarting a process preserves its mailbox; restoring its model context remains the harness’s responsibility.

## Deliberate context sharing

Messages carry freeform text. Optional thread IDs, reply links, task IDs, and context references organize conversations without requiring a fixed request format. Recipients interpret references using their own tools and permissions.

## Agent-led coordination

Agents initiate conversations, request help, report findings, and choose roles. Optional task records provide shared status and notes. The transport does not choose a coordinator, assign roles, or run a planning loop.

## Harness integration

Adapters expose messaging as tools and translate delivery into the harness’s input mechanism. Pi can initiate a turn while idle. MCP exposes tools to compatible clients; the client controls when to read its inbox.

## Durable delivery

A send returns after the message is stored. Delivery records adapter receipt; acknowledgement records that the recipient marked the message handled. Neither guarantees correctness. Unacknowledged messages can be recovered after a session restart.

## Local operation

The initial implementation targets a single macOS user. Swift, POSIX sockets, and system SQLite keep the service small and inspectable. Harness permissions govern the actions agents can take.

The messaging concept was inspired by [Battlestation](https://github.com/drshade/battlestation).
