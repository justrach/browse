#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-mcp-servers.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/AgentMCPServer.swift \
  Sources/Browse/MCPToolDirectory.swift \
  tests/agent-mcp-servers/main.swift \
  -o "$SCRATCH/servers"
# Use the same names Browse advertises, without starting the browser or MCP.
sed -nE 's/^[[:space:]]*tool\("([^"]+)".*/\1/p' Sources/Browse/AgentTools.swift | "$SCRATCH/servers"
