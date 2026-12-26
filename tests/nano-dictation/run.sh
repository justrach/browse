#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Exercise the real editor controller against a synthetic recording, with
# no microphone permission request and no browser or ACP session.
sed '/^struct DictationButton:/,$d' Sources/Browse/NanoDictation.swift > "$scratch/Controller.swift"
swiftc -swift-version 5 -warnings-as-errors -parse-as-library "$scratch/Controller.swift" \
    tests/nano-dictation/main.swift -o "$scratch/check"
"$scratch/check" "$scratch"
