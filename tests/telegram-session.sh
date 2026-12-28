#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/browse-telegram-session.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/AgentSignIn.swift Sources/Browse/TelegramInboxIntent.swift Sources/Browse/TelegramAPI.swift Sources/Browse/TelegramSession.swift \
  Sources/Browse/BrowseGuide.swift Sources/Browse/GuideIntent.swift \
  tests/telegram-session/main.swift -o "$SCRATCH/check"
"$SCRATCH/check"
swiftc -swift-version 5 -warnings-as-errors Sources/Browse/TelegramInboxIntent.swift \
  tests/telegram-inbox-intent/main.swift -o "$SCRATCH/intent"
"$SCRATCH/intent"
