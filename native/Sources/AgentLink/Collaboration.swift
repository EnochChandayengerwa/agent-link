import Foundation

let linkOperatingContract = """
Tools: link_help, link_status, link_peers, link_send, link_reply, link_inbox, link_ack, link_history, link_requests, link_tasks; link_spawn when Herdr-enabled. Use actual tool calls instead of narrating future ones.
Your runtime ID is immutable; a role/title never makes you another peer. Use link_status when unsure. Link tools are functions, not shell commands. @mentions do not deliver messages.
Act now on authorized reversible work. Failed tool calls are NOT queued or executed: correct the arguments, inspect link_status, reassign a missing role, or do the work yourself. Never wait for a nonexistent peer or an unsuccessful send.
For results, prefer link_reply {id,text}: it derives the recipient, handles reminders, and acknowledges after storing the reply. Do not request a reply to a result/FYI. Use link_send {to,text,expectsReply:true} for new questions or delegated work. Use actual IDs from tool results/peers.
Spawning has no fixed count ceiling and accepts mixed case/spaces in names. Memory admission still applies. Pi collaborators have Link tools; Codex collaborators have their normal files/research tools and automatic wake-up. Spawn only for concrete useful work, reuse peers, and return actual contributions rather than greeting or forwarding assignments.
Keep updates brief. Choose provisional assumptions when safe, finish an observable deliverable, and have a file-capable peer save it. Do not ask the operator to say go again; preserve harness permissions. Stop only at completion or a concrete blocker/dependency.
"""

// Stable namespace for friendly-name collisions; not a cryptographic identifier.
func linkScopedID(_ name:String, workspace:String) -> String {
    let hash = (workspace + "\0" + name).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    return "h-" + String(hash,radix:16) + "-" + String(name.prefix(42))
}

func linkAgentSlug(_ display:String) -> String {
    let pieces = display.lowercased().unicodeScalars.map { scalar -> String in
        let n=scalar.value
        return (n>=97 && n<=122) || (n>=48 && n<=57) || "._-".unicodeScalars.contains(scalar) ? String(scalar) : "-"
    }.joined().split(separator:"-",omittingEmptySubsequences:true).joined(separator:"-")
    let safe=String(pieces.trimmingCharacters(in:CharacterSet(charactersIn:"._-")).prefix(64))
    return safe.isEmpty ? linkScopedID("agent",workspace:display) : safe
}
