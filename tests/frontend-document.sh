#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp/}browse-frontend-document.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 Sources/Browse/FrontendDocument.swift tests/frontend-document/main.swift -o "$scratch/check"
"$scratch/check"
