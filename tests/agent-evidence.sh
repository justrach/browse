#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-agent-evidence.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/EvidenceLink.swift \
  Sources/Browse/Citations.swift \
  tests/agent-evidence/main.swift \
  -o "$SCRATCH/evidence"
"$SCRATCH/evidence"
