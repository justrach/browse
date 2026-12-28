#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/browse-telegram-api.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/TelegramAPI.swift tests/telegram-api/main.swift -o "$SCRATCH/check"
"$SCRATCH/check"
