#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-briefs.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/AgentTasks.swift Sources/Browse/BrowseGuide.swift Sources/Browse/Chats.swift \
    Sources/Browse/ScheduledBriefs.swift tests/scheduled-briefs/main.swift -o "$SCRATCH/check"
cat > "$SCRATCH/mock" <<'MOCK'
#!/bin/sh
set -eu
base=$(dirname "$0")
test "$GRAFF_NO_LOCAL_TOOLS" = 1
test "$GRAFF_NO_PLUGINS" = 1
test "$(cat "$GRAFF_MCP_CONFIG")" = '{"mcpServers":{}}'
test -z "${GRAFF_MCP_EAGER:-}"
if [ "$1" = "--help" ]; then
    echo "--safe --no-local-tools --no-resume"
    if [ ! -f "$base/old" ]; then echo "--max-run-tool-calls"; fi
    exit 0
fi
echo started >> "$base/calls"
case " $* " in *' --safe '*) ;; *) exit 1;; esac
case " $* " in *' --no-local-tools '*) ;; *) exit 1;; esac
case " $* " in *' --max-run-tool-calls 0 '*) ;; *) exit 1;; esac
case " $* " in *' --no-resume '*) ;; *) exit 1;; esac
while [ "$1" != "-p" ]; do shift; done
test "$#" = 2
case "$2" in
    *timeout) exec sleep 10 ;;
    *failed) echo 'partial result'; exit 1 ;;
    *morning) echo 'Morning update' ;;
    *) exit 1 ;;
esac
MOCK
chmod +x "$SCRATCH/mock"
GRAFF_MCP_EAGER=unwanted "$SCRATCH/check" "$SCRATCH"
