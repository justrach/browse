#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
for v in 1 2; do
    printf '#include <stdio.h>\nint main(void) { puts("graff %s.2.3.4"); }\n' "$v" |
        /usr/bin/cc -x c - -o "$scratch/graff-$v"
    /usr/bin/codesign --force -s - --identifier graff "$scratch/graff-$v" 2>/dev/null
done
swiftc -swift-version 5 -parse-as-library Sources/Browse/CodeGraffUpdate.swift \
    tests/codegraff-update/main.swift -o "$scratch/check"
BROWSE_TEST_PRIVATE=keep-out "$scratch/check" "$scratch"
