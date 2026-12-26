#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'for file in "$scratch/check" "$scratch/voice.aiff" "$scratch/voice.wav"; do
    if [ -f "$file" ]; then unlink "$file"; fi
done; rmdir "$scratch"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/NanoTranscription.swift \
    tests/nano-transcription/main.swift -o "$scratch/check"
if [ "${1:-}" = "--speech" ]; then
    /usr/bin/say -v Samantha -o "$scratch/voice.aiff" "Welcome to the city of London."
    /usr/bin/afconvert "$scratch/voice.aiff" "$scratch/voice.wav" -f WAVE -d LEI16@16000 -c 1
fi
"$scratch/check" "$@"
