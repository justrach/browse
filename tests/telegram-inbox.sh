#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/browse-telegram-inbox.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library -warnings-as-errors \
    Sources/Browse/TelegramInbox.swift tests/telegram-inbox/main.swift -o "$SCRATCH/check"
"$SCRATCH/check"
