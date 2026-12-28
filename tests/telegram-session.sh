#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/browse-telegram-session.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/TelegramAPI.swift Sources/Browse/TelegramSession.swift \
  Sources/Browse/BrowseGuide.swift Sources/Browse/GuideIntent.swift \
  tests/telegram-session/main.swift -o "$SCRATCH/check"
"$SCRATCH/check"
