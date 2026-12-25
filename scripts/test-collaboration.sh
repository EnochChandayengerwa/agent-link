#!/bin/sh
set -eu
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/agent-link-collaboration.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT
trap 'exit 1' HUP INT TERM
sources="$project_dir/native/Sources"
swiftc -swift-version 6 -I "$sources/CSQLite" -module-cache-path "$build_dir/modules" \
  "$sources/AgentLink/SQLiteStore.swift" \
  "$sources/AgentLink/LinkCore.swift" \
  "$sources/AgentLink/Collaboration.swift" \
  "$project_dir/tests/collaboration-smoke.swift" \
  -o "$build_dir/collaboration-smoke"
"$build_dir/collaboration-smoke"
