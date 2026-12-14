#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-http-probe.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/AgentMCPServer.swift Sources/Browse/MCPServerProbe.swift \
  Sources/Browse/MCPHTTPProbe.swift Sources/Browse/MCPStdioProbe.swift \
  tests/mcp-http-probe/main.swift -o "$SCRATCH/probe"
"$SCRATCH/probe"
