#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-mcp-stdio.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/AgentMCPServer.swift \
  Sources/Browse/MCPServerProbe.swift \
  Sources/Browse/MCPHTTPProbe.swift \
  Sources/Browse/MCPStdioProbe.swift \
  tests/mcp-stdio-probe/main.swift \
  -o "$SCRATCH/mock server"
BROWSE_TEST_TOKEN=sentinel "$SCRATCH/mock server"
