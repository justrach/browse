#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/browse-telegram-approval.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library -warnings-as-errors \
    Sources/Browse/TelegramMailbox.swift tests/telegram-approval/main.swift -o "$SCRATCH/check"
"$SCRATCH/check"
