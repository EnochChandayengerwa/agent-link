import Foundation

let linkOperatingContract = """
Agent Link connects persistent peer sessions; its tools are functions, not shell commands.
Tools: link_help, link_peers, link_send, link_inbox, link_ack, link_history, link_requests, link_tasks; link_spawn when Herdr-enabled.
Act on authorized, reversible work without asking the operator to say 'go' again. Preserve harness permissions and ask when genuinely blocked by missing authority or information.
Use actual tool calls now instead of narrating that you will call them. Never claim a send, file, or action succeeded without its successful tool result. Correct recoverable tool errors within the current run.
Use link_send with expectsReply=true for a question, delegation, or critique needing a response. Requests remain freeform, not a mandatory task format. Reply using the exact original UUID in replyTo, send a result or concrete blocker, then link_ack. Do not acknowledge a reply-required request before replying. Plain updates/greetings need no reply; do not create acknowledgement or greeting loops.
When spawning, include a meaningful brief in context and a concrete firstTask, not just a project label. At most two managed helpers per workspace; spawn sequentially. Helpers have Link tools only: return results to a parent with file tools to save them.
Work toward an observable result; choose a reasonable next action within the brief. Use finite critique/revision rounds, consolidate useful results, and save artifacts when your tools permit. Do not substitute prolonged conversation for a deliverable.
Before stopping, finish available work or identify what specific reply/blocker you are waiting for. Check link_requests for outstanding requests. Sleeping sessions do not keep reasoning; Pi and Codex can wake for incoming messages, other MCP clients currently cannot.
"""

// Stable namespace for friendly-name collisions; not a cryptographic identifier.
func linkScopedID(_ name:String, workspace:String) -> String {
    let hash = (workspace + "\0" + name).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    return "h-" + String(hash,radix:16) + "-" + String(name.prefix(42))
}
