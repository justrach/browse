#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-cookieshield.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Sources/Browse/CookieShield.swift Sources/Browse/Shield.swift \
  tests/cookie-shield/main.swift tests/cookie-shield/Cosmetics.swift \
  -o "$SCRATCH/cookie-shield"
"$SCRATCH/cookie-shield"
