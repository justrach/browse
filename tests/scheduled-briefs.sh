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
test -z "${GRAFF_MCP_EAGER:-}"
if [ "$1" = "--help" ]; then
    test "$(cat "$GRAFF_MCP_CONFIG")" = '{"mcpServers":{}}'
    echo "--safe --yolo --no-local-tools --no-resume --json --lean"
    if [ ! -f "$base/old" ]; then echo "--max-run-tool-calls"; fi
    exit 0
fi
echo started >> "$base/calls"
case " $* " in *' --no-local-tools '*) ;; *) exit 1;; esac
case " $* " in *' --no-resume '*) ;; *) exit 1;; esac
case " $* " in
    *' --yolo '*) case " $* " in *' --json '*) ;; *) exit 1;; esac ;;
    *)
        test "$(cat "$GRAFF_MCP_CONFIG")" = '{"mcpServers":{}}'
        case " $* " in *' --safe '*) ;; *) exit 1;; esac
        case " $* " in *' --max-run-tool-calls 0 '*) ;; *) exit 1;; esac
        case " $* " in *' --max-tool-calls 0 '*) ;; *) exit 1;; esac
        ;;
esac
case " $* " in *' --json '*)
    exec python3 -c '
import json, os, stat, sys, time
from pathlib import Path
base, args = Path(sys.argv[1]), sys.argv[2:]
assert "-p" not in args
assert args[args.index("--model") + 1] == "provider/model"
assert not any("private message" in arg for arg in args)
settings = json.load(open(".harness/settings.json"))
assert settings["effort"] == "high" and settings["fallback_providers"] == []
request = json.load(sys.stdin)
assert request["type"] == "user" and set(request) == {"type", "text"}
prompt = request["text"]
assert "@[" not in prompt and "\n\nattached images" not in prompt.lower()
browser = prompt.startswith("Browser ")
assert ("--yolo" in args) == browser and ("--lean" in args) != browser
inbox = "unread Gmail" in args[args.index("--system-prompt") + 1]
policies = [
    {"action": action, "resource": "*", "effect": "deny"}
    for action in ("tool.use", "mcp.use", "skill.use", "plugin.use")
]
if inbox or browser:
    assert os.environ["GRAFF_CODEX_WEB_SEARCH"] == os.environ["GRAFF_XAI_WEB_SEARCH"] == "0"
    policies.append({"action": "websearch.use", "resource": "*", "effect": "deny"})
else:
    policies.append({"action": "tool.use", "resource": "web_search", "effect": "allow"})
if browser:
    assert not inbox and "--safe" not in args and "fixture-token" not in str(args)
    for flag in ("--max-run-tool-calls", "--max-tool-calls"):
        assert int(args[args.index(flag) + 1]) > 0
    assert {"--no-rlm", "--no-orchestrator", "--no-unharnessed", "--no-telemetry"} <= set(args)
    assert os.environ["GRAFF_FLEET"] == os.environ["GRAFF_LEARN_AUTO"] == "off"
    assert os.environ["GRAFF_XAI_X_SEARCH"] == "0" and os.environ["GRAFF_LEARNING_PRIVACY"] == "local"
    assert settings["skills"] == {"codedbpro": False, "muonry": False}
    config = Path(os.environ["GRAFF_MCP_CONFIG"])
    assert config.parent.resolve() == Path.cwd() and not Path(".mcp.json").exists()
    assert stat.S_IMODE(config.stat().st_mode) == 0o600
    assert stat.S_IMODE(config.parent.stat().st_mode) == 0o700
    assert json.loads(config.read_text()) == {
        "disabledMcpServers": {"nanocua": {}},
        "mcpServers": {"browse": {"url":"http://127.0.0.1:1/mcp", "eager":True,
                                   "headers":{"Authorization":"Bearer fixture-token"}}}
    }
    policies.append({"action":"mcp.use", "resource":"browse", "effect":"allow"})
    for name in ("search", "read", "click"):
        policies.append({"action":"tool.use", "resource":"mcp__browse__" + name, "effect":"allow"})
assert settings["policies"] == policies
print(json.dumps({"type":"text", "text":"draft"}))
print(json.dumps({"type":"thinking", "text":"progress"}))
if browser:
    (base / "starting").write_text(str(Path.cwd()))
    (base / "starting").rename(base / "working")
    print(json.dumps({"type":"tool_result", "text":"private page data"}))
    if prompt == "Browser wait":
        time.sleep(10)
elif inbox:
    assert json.loads(prompt) == [{"subject": "private message"}]
elif prompt == "quota":
    print(json.dumps({"type":"error", "message":"insufficient_quota subscription_sharing_usage_limit_exceeded"}))
    sys.exit(1)
elif prompt == "failure":
    print(json.dumps({"type":"error", "message":"sensitive details"}))
elif prompt != "partial":
    assert prompt.startswith("private message ") and "--yolo" in prompt
print(json.dumps({"type":"turn", "complete":prompt != "partial", "text":"Final answer"}))
' "$base" "$@"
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
