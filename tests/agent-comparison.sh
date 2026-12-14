#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-comparison.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/AgentMention.swift Sources/Browse/ComparisonPages.swift \
  tests/agent-comparison/main.swift -o "$SCRATCH/comparison"
"$SCRATCH/comparison"
