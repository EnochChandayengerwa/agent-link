import Foundation

let linkCommandReference = """
Agent Link cheat sheet

Terminal:
  agent-link start pi [--model gemma|inkling]
  agent-link start codex --name "Studio Lead" --effort low
  agent-link start claude|copilot
  Options: --name, --workspace, --model, --role, --directory; Codex --resume UUID.
  agent-link herdr install-launchers
  agent-link status [--workspace NAME | --agent ID]
  agent-link doctor [--workspace NAME] [--repair]
  agent-link cheatsheet

Pi shortcuts (type in Pi, not bash):
  /link help
  /link status
  /link peers
  /link send AGENT MESSAGE
  /link ask AGENT REQUEST
  /link reply MESSAGE_ID RESULT
  /link inbox
  /link ack MESSAGE_ID
  /link history
  /link requests
  /link cancel MESSAGE_ID
  /link tasks
  /link spawn [pi|codex] NAME ROLE
  /link spawn {"name":"Brand Architect","role":"Architecture","firstTask":"Return three options"}
  /link retire AGENT_ID

Agent tools (functions, not shell commands):
  link_help {}                 Reference
  link_status {}               Actual identity, peers, incoming/outstanding work
  link_peers {}                Active peers in this workspace
  link_send {to,text,...}       New request/update; expectsReply=true for assignments
  link_reply {id,text}          Route a result, resolve reminders, acknowledge atomically
  link_inbox {}                Unacknowledged messages
  link_ack {id}                Mark handled after action/reply; idempotent
  link_history {}              Recent conversation
  link_requests {action?,id?}  list or cancel outgoing requests
  link_runs {action,...}       Durable collaborative run list/create/get
  link_tasks {action,...}      Durable task graph list/create/claim/update/note
  link_spawn {name,role,...}    Pi/Codex collaborator in Herdr
  link_retire {id}             Close self or creator-owned managed collaborator

No fixed helper-count ceiling. Collaborators can spawn; Mac memory admission applies.
Names accept mixed case/spaces; use the returned ID. @mentions do not route messages.
A failed tool call did not execute: inspect link_status and correct/reassign the work.
Spawn options: context, firstTask, harness pi|codex, model, effort, directory, placement.
Pi presets: gemma/inkling. Codex uses account default/explicit model, low effort, live search.
Distinct firstTask on a reused collaborator queues new work; identical retries are reused.
Use link_reply for results; results do not need another reply. Exact retries are deduplicated.
New send options: expectsReply, replyTimeoutSeconds, threadId, replyTo, contextRefs, taskId, idempotencyKey.
Task options: runId and dependsOn attach work to a run and enforce dependency cycles.
Two timed reminders maximum, then one stall report. A correlated reply is not proof of quality.
Pi/Codex wake automatically. Claude/Copilot need an explicit inbox check.
Normal harness permissions remain. Roles are labels, not identities or hidden shared context.
"""
