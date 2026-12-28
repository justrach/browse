#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp/}browse-briefs.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
swiftc -swift-version 5 -parse-as-library Sources/Browse/AgentTasks.swift Sources/Browse/BrowseGuide.swift Sources/Browse/Chats.swift \
    Sources/Browse/AgentSignIn.swift Sources/Browse/BriefCommand.swift Sources/Browse/ScheduledBriefs.swift tests/scheduled-briefs/main.swift -o "$SCRATCH/check"
cat > "$SCRATCH/mock" <<'MOCK'
#!/bin/sh
set -eu
base=$(dirname "$0")
test "$GRAFF_NO_LOCAL_TOOLS" = 1
test "$GRAFF_NO_PLUGINS" = 1
test "$BROWSE_TEST_BILLING" = applied
test "$(cat "$GRAFF_MCP_CONFIG")" = '{"mcpServers":{}}'
test -z "${GRAFF_MCP_EAGER:-}"
if [ "$1" = "--help" ]; then
    echo "--safe --no-local-tools --no-resume --json --lean"
    if [ ! -f "$base/old" ]; then echo "--max-run-tool-calls"; fi
    exit 0
fi
echo started >> "$base/calls"
case " $* " in *' --safe '*) ;; *) exit 1;; esac
case " $* " in *' --no-local-tools '*) ;; *) exit 1;; esac
case " $* " in *' --max-run-tool-calls 0 '*) ;; *) exit 1;; esac
case " $* " in *' --max-tool-calls 0 '*) ;; *) exit 1;; esac
case " $* " in *' --no-resume '*) ;; *) exit 1;; esac
case " $* " in *' --json '*)
    exec python3 -c '
import json, os, sys
args = sys.argv[1:]
assert "--lean" in args and "-p" not in args and "--yolo" not in args
assert args[args.index("--model") + 1] == "provider/model"
assert not any("private message" in arg for arg in args)
settings = json.load(open(".harness/settings.json"))
assert settings["effort"] == "high" and settings["fallback_providers"] == []
inbox = "unread Gmail" in args[args.index("--system-prompt") + 1]
if inbox:
    assert os.environ["GRAFF_CODEX_WEB_SEARCH"] == os.environ["GRAFF_XAI_WEB_SEARCH"] == "0"
    last = {"action": "websearch.use", "resource": "*", "effect": "deny"}
else:
    last = {"action": "tool.use", "resource": "web_search", "effect": "allow"}
assert settings["policies"] == [
    {"action": action, "resource": "*", "effect": "deny"}
    for action in ("tool.use", "mcp.use", "skill.use", "plugin.use")
] + [last]
request = json.load(sys.stdin)
assert request["type"] == "user" and set(request) == {"type", "text"}
prompt = request["text"]
assert "@[" not in prompt and "\n\nattached images" not in prompt.lower()
print(json.dumps({"type":"text", "text":"draft"}))
print(json.dumps({"type":"thinking", "text":"progress"}))
if inbox:
    assert json.loads(prompt) == [{"subject": "private message"}]
elif prompt == "quota":
    print(json.dumps({"type":"error", "message":"insufficient_quota subscription_sharing_usage_limit_exceeded"}))
    sys.exit(1)
elif prompt == "failure":
    print(json.dumps({"type":"error", "message":"sensitive details"}))
elif prompt != "partial":
    assert prompt.startswith("private message ") and "--yolo" in prompt
print(json.dumps({"type":"turn", "complete":prompt != "partial", "text":"Final answer"}))
' "$@"
    ;;
esac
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
