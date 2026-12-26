#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-chat-artifact.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/ChatArtifact.swift \
  tests/chat-artifact/main.swift \
  -o "$SCRATCH/check"
export BROWSE_TEST_VIEW_ROOT="$SCRATCH/view fixtures"
mkdir "$BROWSE_TEST_VIEW_ROOT"
env -u SEARCH_PROBE "$SCRATCH/check" production
SEARCH_PROBE=chat-artifact "$SCRATCH/check"
