#!/usr/bin/env python3
"""Run after ./build.sh debug. Stream two independent offline ACP chats."""
import json
import os
from pathlib import Path
import runpy
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/browse.app"
BENCH = runpy.run_path(str(ROOT / "bench"))


def until(predicate, message):
    deadline = time.monotonic() + 12
    while not predicate():
        assert time.monotonic() < deadline, message
        time.sleep(0.05)


def check(scratch):
    assert APP.exists(), "Run ./build.sh debug first"
    world = "chat-tabs-" + uuid.uuid4().hex[:10]
    profile = Path(BENCH["folder"](world))
    sock = profile / "bench.sock"
    suite = "com.codegraff.search.test." + world
    log = scratch / "acp.jsonl"
    graff = scratch / "graff"
    mock = str(ROOT / "tests/agent-recovery.py")
    session_tool = runpy.run_path(mock)["session_tool"]
    graff.write_text(f"#!{sys.executable}\nimport runpy, sys\nif 'acp' in sys.argv: runpy.run_path({mock!r})['mock_agent']()\n")
    graff.chmod(0o700)
    page = scratch / "page.html"
    page.write_text("<title>Reference page</title><p>Keep open while chatting.</p>")

    def ask(verb, **params):
        reply = BENCH["ask"](str(sock), {"do": verb, **params})
        assert "error" not in reply, reply
        return reply

    def press(code, chars, *mods):
        ask("press", code=code, chars=chars, mods=mods)
        # The hidden window defers layout and focus until it draws.
        ask("picture", path=str(scratch / "window.png"), page=False)
        return ask("probe")

    def tabs():
        return ask("tabs")["tabs"]

    def active():
        return next(t for t in tabs() if t["active"])

    def state():
        return ask("probe")["agent"]

    def prompts():
        if not log.exists():
            return []
        result = []
        for line in log.read_text().splitlines(keepends=True):
            if not line.endswith("\n"):
                break
            request = json.loads(line)
            if request.get("method") == "session/prompt":
                params = request["params"]
                result.append((params["prompt"][-1]["text"], params["sessionId"]))
        return result

    def send(text):
        ask("agent-context", draft=text)
        ask("agent-context", action="send")

    def finished(count):
        until(lambda: len(prompts()) >= count and state()["taskState"] == "Finished",
              f"Mock turn {count} did not finish")
        assert len(prompts()) == count, "Unexpected extra prompt"
        return state()

    def check_chat(tab, chat, draft, replies):
        assert active()["id"] == tab and active()["chat"]
        until(lambda: state()["chatID"] == chat, "Wrong chat selected")
        current = state()
        assert current["full"] and current["shown"]
        assert current["draft"] == draft, current["draft"]
        assert current["visibleReplies"] == replies, current["visibleReplies"]

    def tool_page(session, name, **params):
        result = session_tool(log, session, name, **params)
        assert not result.get("isError"), result
        return json.loads(result["content"][0]["text"])

    reference = None
    try:
        for key in ("bench", "welcomed"):
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"], check=True)
        for key, value in (("agent.path", str(graff)), ("search.engine", "custom"),
                           ("search.custom", "https://127.0.0.1/search?q=%s")):
            subprocess.run(["defaults", "write", suite, key, "-string", value], check=True)
        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}",
                        "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
        until(sock.exists, "The test window did not start")
        reference = ask("open", url=page.as_uri())["id"]
        ask("wait", id=reference, seconds=5)
        ask("select", id=reference)
        original = {t["id"] for t in tabs()}

        assert press(45, "n", "cmd")["talkOnStage"]
        first = active()["id"]
        assert first not in original and active()["chat"]
        question = "Which plan is listed at http://127.0.0.1:9/plans"
        send(question)
        one = finished(1)
        assert one["chatID"] and "amber plan" in one["visibleReplies"][0]
        send("FIRST STREAM")
        until(lambda: state()["visibleReplies"][-1:] == ["First stream"], "Missing first partial reply")
        assert state()["taskState"] == "Working"
        ask("agent-context", draft="First draft")
        ask("select", id=reference)
        assert not ask("probe")["talkOnStage"]

        assert press(17, "t", "cmd")["newTabHome"]
        assert press(48, "\t")["newTabAsking"]
        assert press(6, "z")["newTabAsking"]
        assert press(36, "\r")["talkOnStage"]
        second = active()["id"]
        two = finished(3)
        assert two["chatID"] and two["chatID"] != one["chatID"]
        assert second not in original | {first} and active()["chat"]
        assert two["visibleReplies"] == ["Finished."] and not two["draft"]
        assert {t["id"] for t in tabs()} == original | {first, second}
        (first_text, first_session), follow_up, (second_text, second_session) = prompts()
        assert follow_up == ("FIRST STREAM", first_session)
        assert (first_text, second_text) == (question, "z") and first_session != second_session
        print("PASS New Tab → Ask starts and finishes a separate chat while the first is streaming")

        send("SECOND STREAM")
        until(lambda: state()["visibleReplies"][-1:] == ["Second stream"], "Missing second partial reply")
        assert prompts()[3] == ("SECOND STREAM", second_session)
        assert state()["taskState"] == "Working"
        ask("agent-context", draft="Second draft")
        other = scratch / "second.html"
        other.write_text("<title>Second page</title><p>Only the second chat can read me.</p>")
        first_page = tool_page(first_session, "open", url=page.as_uri())["page"]
        second_page = tool_page(second_session, "open", url=other.as_uri())["page"]
        assert first_page != second_page
        for session, own, foreign in [(first_session, first_page, second_page), (second_session, second_page, first_page)]:
            assert [p["page"] for p in tool_page(session, "tabs")["your pages"]] == [own]
            for action in ("read", "close"):
                assert session_tool(log, session, action, page=foreign).get("isError")
        assert [p["id"] for p in state()["openPages"]] == [second_page]
        index = [t["id"] for t in tabs()].index(first)
        press([18, 19, 20, 21][index], str(index + 1), "cmd")
        check_chat(first, one["chatID"], "First draft", one["visibleReplies"] + ["First stream"])
        assert [p["id"] for p in state()["openPages"]] == [first_page]
        assert state()["taskState"] == "Working"
        tool_page(first_session, "close", page=first_page)
        tool_page(second_session, "close", page=second_page)
        print("PASS Concurrent workers each see their own pages and cannot read or close the other's pages")
        ask("press", code=48, chars="\t", mods=["ctrl"], releaseControl=True)
        check_chat(second, two["chatID"], "Second draft", two["visibleReplies"] + ["Second stream"])
        assert state()["taskState"] == "Working" and len(prompts()) == 4, "A tab switch changed the live turn"
        ask("agent-context", action="stop")
        until(lambda: state()["taskState"] == "Ready to continue", "Stop did not cancel the selected turn")
        two = state()
        assert two["draft"] == "Second draft"
        ask("select", id=first)
        assert state()["taskState"] == "Working"
        log.with_suffix(".release").touch()
        one = finished(4)
        assert one["draft"] == "First draft" and one["visibleReplies"][-1] == "First stream complete.", (one["draft"], one["visibleReplies"])
        cancels = [r["params"]["sessionId"] for r in map(json.loads, log.read_text().splitlines())
                   if r.get("method") == "session/cancel"]
        assert cancels == [second_session], cancels
        ask("select", id=second)
        check_chat(second, two["chatID"], "Second draft", two["visibleReplies"])
        print("PASS Both tabs stream independently, switching keeps drafts and Stop cancels only the selected turn")

        press(41, ";", "cmd")
        assert active()["id"] == reference and not state()["full"] and state()["shown"]
        assert state()["draft"] == "Second draft" and state()["chatID"] == two["chatID"]
        press(41, ";", "cmd", "shift")
        check_chat(second, two["chatID"], "Second draft", two["visibleReplies"])
        assert press(17, "t", "cmd")["newTabHome"]
        press(40, "k", "cmd")
        press(53, "\x1b")
        check_chat(second, two["chatID"], "Second draft", two["visibleReplies"])
        print("PASS Docking a chat and cancelling tab search preserve its draft and selection")

        send("Resume after stopping")
        resumed = finished(5)
        assert prompts()[4] == ("Resume after stopping", second_session)
        assert resumed["visibleReplies"] == two["visibleReplies"] + ["Finished."]

        press(13, "w", "cmd")
        assert {t["id"] for t in tabs()} == original | {first}
        press(17, "t", "cmd", "shift")
        restored = active()["id"]
        check_chat(restored, two["chatID"], "", resumed["visibleReplies"])
        assert {t["id"] for t in tabs()} == original | {first, restored}
        assert len(prompts()) == 5
        send("Follow up after reopening")
        finished(6)
        assert prompts()[5] == ("Follow up after reopening", second_session)
        ask("select", id=first)
        check_chat(first, one["chatID"], "First draft", one["visibleReplies"])
        ask("select", id=reference)
        assert active()["url"] == page.as_uri() and not ask("probe")["talkOnStage"]
        print("PASS ⌘W and ⇧⌘T restore the sent chat while preserving the page and the other draft")

        # The task button belongs to the trailing toolbar, including when
        # opening the sidebar widens the window.
        ask("ui", sidebar=False)
        ask("resize", width=1180.0, height=740.0, steps=1)
        def toggle_task(expected):
            window = ask("picture", path=str(scratch / "toolbar.png"), page=False)
            width = window["points"][0]
            ask("hit", x=width - 28.0, y=26.0, click=True)
            until(lambda: state()["shown"] is expected, "The right sidebar button did not toggle the task")
            assert not state()["full"] and active()["id"] == reference

        toggle_task(True)
        ask("agent-context", draft="Unsent on the page")
        toggle_task(False)
        toggle_task(True)
        assert state()["draft"] == "Unsent on the page" and len(prompts()) == 6
        print("PASS The top-right task button opens beside the page and keeps an unsent draft")
    finally:
        log.with_suffix(".release").touch()
        if reference and sock.exists():
            try:
                ask("close", id=reference)
            except (OSError, AssertionError):
                pass
        found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
        for pid in set(found.stdout.split()):
            exe = subprocess.run(["ps", "-p", pid, "-ww", "-o", "comm="], capture_output=True, text=True)
            if exe.stdout.strip() == str(APP / "Contents/MacOS/Browse"):
                os.kill(int(pid), signal.SIGTERM)
        time.sleep(0.3)
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="browse-chat-tabs-") as directory:
        check(Path(directory))
