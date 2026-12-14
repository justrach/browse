#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-connect.XXXXXX")
trap 'rm -f "$SCRATCH/checks"; rmdir "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/ConnectSetup.swift tests/connect-setup.swift -o "$SCRATCH/checks"
"$SCRATCH/checks"
