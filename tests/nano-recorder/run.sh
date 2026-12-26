#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -warnings-as-errors -parse-as-library Sources/Browse/NanoRecorder.swift \
    tests/nano-recorder/main.swift -o "$scratch/check"
"$scratch/check"
