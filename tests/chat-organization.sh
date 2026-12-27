#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-chats.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/BrowseGuide.swift Sources/Browse/Chats.swift \
    tests/chat-organization/main.swift -o "$SCRATCH/chats"
"$SCRATCH/chats" "$SCRATCH"
