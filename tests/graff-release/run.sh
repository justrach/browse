#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/GraffRelease.swift \
    tests/graff-release/main.swift -o "$scratch/check"
"$scratch/check" "$@"
