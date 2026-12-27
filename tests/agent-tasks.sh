#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-tasks.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/AgentTasks.swift Sources/Browse/AgentSkills.swift tests/agent-tasks/main.swift -o "$SCRATCH/tasks"
"$SCRATCH/tasks"
swiftc -swift-version 5 -parse-as-library Sources/Browse/AgentTasks.swift Sources/Browse/AgentPassage.swift \
    Sources/Browse/PageSelection.swift tests/selection-tasks.swift -o "$SCRATCH/selection"
"$SCRATCH/selection"
swiftc -swift-version 5 Sources/Browse/AgentActivitySummary.swift Sources/Browse/AgentSteps.swift \
    tests/agent-activity/main.swift -o "$SCRATCH/activity"
"$SCRATCH/activity"
swiftc -swift-version 5 Sources/Browse/BrowseGuide.swift Sources/Browse/GuideIntent.swift \
    tests/guide-intent/main.swift -o "$SCRATCH/guide-intent"
"$SCRATCH/guide-intent"
