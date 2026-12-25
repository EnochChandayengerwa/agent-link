#!/bin/sh
set -eu
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
state_dir=$(mktemp -d "${TMPDIR:-/tmp}/agent-link-native.XXXXXX")
socket_path="$state_dir/link.sock"
binary="$project_dir/native/.build/release/agent-link"
server_pid=
cleanup() {
  if [ -n "$server_pid" ]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
  rm -rf "$state_dir"
}
trap cleanup EXIT HUP INT TERM
swift build --package-path "$project_dir/native" -c release
sh "$project_dir/scripts/test-collaboration.sh"
node "$project_dir/tests/handoff-recovery-smoke.mjs" "$binary"
AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" "$binary" serve >"$state_dir/server.log" 2>&1 &
server_pid=$!
i=0
while [ ! -S "$socket_path" ]; do
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then cat "$state_dir/server.log" >&2; exit 1; fi
  sleep 0.05
done
AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" node "$project_dir/tests/core-smoke.mjs"
AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" node "$project_dir/tests/requests-smoke.mjs" "$binary"
AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" node "$project_dir/tests/mcp-smoke.mjs" "$binary"
cd "$project_dir"
AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" node "$project_dir/tests/pi-commands-smoke.mjs"
for launcher in "$project_dir"/bin/*; do zsh -n "$launcher"; done
node "$project_dir/tests/codex-watch-smoke.mjs" "$binary"
node "$project_dir/tests/herdr-spawn-smoke.mjs" "$binary"
AGENT_LINK_HERDR=1 AGENT_LINK_HOME="$state_dir" AGENT_LINK_SOCKET="$socket_path" node "$project_dir/tests/mcp-smoke.mjs" "$binary"
node "$project_dir/tests/launcher-smoke.mjs" "$binary"
