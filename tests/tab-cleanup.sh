#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-tab-cleanup.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/TabCleanup.swift tests/tab-cleanup/main.swift -o "$SCRATCH/cleanup"
"$SCRATCH/cleanup"
