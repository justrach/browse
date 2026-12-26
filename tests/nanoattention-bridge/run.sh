#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Compile the real pipe without bringing the browser window and Agent into this test.
{ echo 'import Foundation'; sed -n '/^final class AcpPipe:/,$p' Sources/Browse/AgentTransport.swift; } > "$scratch/Pipe.swift"
swiftc -swift-version 5 -parse-as-library "$scratch/Pipe.swift" \
    Sources/Browse/NanoAttentionBridge.swift tests/nanoattention-bridge/main.swift -o "$scratch/check"
HARNESS_CHAT_ID=sentinel HARNESS_DEVICE_ID=sentinel HARNESS_IPC_TOKEN=sentinel HARNESS_IPC_PORT=1 \
    NANOATTENTION_API_KEY=sentinel "$scratch/check" "$PWD/tests/nanoattention-bridge/harness.py" "$scratch"
