#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

bash -n publish.sh
python3 tests/release-notes/test_release_notes.py
