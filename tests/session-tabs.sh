#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Compile the live observers and methods intact, without starting a window,
# extensions, or WebKit. Only the window services and page objects are stubs.
sed -nE '
    /^    @Published var (tabs|activeID):/,/^    }/p
    /^    private weak var cachedActive:/,/^    var active:/p
    /^    (private )?func (writeSession|kept|restoreSession|restoredTab|restoredRow|loadRow|adopt|step|showRow|closeSelectedTabFromSwitcher)\(/,/^    }/p
' Sources/Browse/Browser.swift > "$scratch/members"
sed -nE '/^    (var shownSplit:|func wakePair\()/,/^    }/p' Sources/Browse/Split.swift >> "$scratch/members"
sed -n '/^struct Split: Equatable {/,/^}/p' Sources/Browse/Split.swift > "$scratch/split"
sed -n '/^struct Parked {/,/^}/p' Sources/Browse/Spaces.swift >> "$scratch/split"
sed -nE '/^(enum TabSwitcherMode|final class TabSwitcherState):/,/^}/p' Sources/Browse/Browser.swift >> "$scratch/split"
sed -nE '/^    struct (Entry|Shape):/,/^    }/p' Sources/Browse/Session.swift > "$scratch/session"
sed -e "/INSERT_BROWSER/r $scratch/members" -e "/INSERT_SPLIT/r $scratch/split" \
    -e "/INSERT_SESSION/r $scratch/session" tests/session-tabs/main.swift > "$scratch/main.swift"
swiftc -swift-version 5 "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
