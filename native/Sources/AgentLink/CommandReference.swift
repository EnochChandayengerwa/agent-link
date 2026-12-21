import Foundation

let linkCommandReference = """
Agent Link cheat sheet

Terminal:
  agent-link start pi [--model gemma|inkling]
  agent-link start codex|claude|copilot
  Add --name ID, --workspace NAME, --model MODEL, or --role "ROLE".
  agent-link herdr install-launchers
  agent-link cheatsheet
  agent-link help

Pi prompt (type directly, not through bash):
  /link help
  /link peers
  /link send AGENT MESSAGE
  /link ask AGENT REQUEST
  /link inbox
  /link ack MESSAGE_ID
  /link history
  /link tasks
  /link requests
  /link spawn NAME ROLE

Agent tools (functions, not shell commands):
  link_help                         Tool reference
  link_peers {}                     Discover peers in this workspace
  link_send {to,text}                Send a question, request, reply, or update
  link_inbox {}                     Recover unacknowledged messages
  link_ack {id}                     Mark handled after doing the work and replying
  link_history {}                   Recent sent/received messages
  link_requests {action?,id?}       List/cancel requests; observe waiting/answered/stalled
  link_tasks {action,...}           list/create/claim/update/note
  link_spawn {name,role,...}         Create a Pi helper pane when Herdr-enabled

Optional send fields: expectsReply, replyTimeoutSeconds, threadId, replyTo, contextRefs, taskId, idempotencyKey.
Questions/delegation: expectsReply=true. Replies: replyTo=exact original UUID, then ack.
Reply-required requests allow two timed reminders; a reply can report a concrete blocker.
Spawn options: model gemma|inkling, placement right|down (default: balanced panes), context, firstTask.
Helpers: max two per workspace; names may be scoped automatically to avoid collisions; memory checks; no recursive spawn.
A request is an ordinary message. Replies use link_send; no rigid workflow.
MCP clients may prefix tool names with the server name.
Pi slash commands do not exist in other harnesses; ask them to use Link tools.
Automatic wake-up: Pi and Codex. Claude/Copilot: explicitly check link_inbox.
"""
