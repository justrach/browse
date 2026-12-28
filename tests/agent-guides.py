#!/usr/bin/env python3
"""Run after ./build.sh debug. Exercise automatic agents against an offline ACP worker."""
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
    world = "guides-" + uuid.uuid4().hex[:10]
    profile = Path(BENCH["folder"](world))
    sock = profile / "bench.sock"
    suite = "com.codegraff.search.test." + world
    log = scratch / "acp.jsonl"
    graff = scratch / "graff"
    mock = str(ROOT / "tests/agent-recovery.py")
    graff.write_text(f"#!{sys.executable}\nimport runpy, sys\nif 'acp' in sys.argv: runpy.run_path({mock!r})['mock_agent']()\n")
    graff.chmod(0o700)

    def ask(verb, **params):
        reply = BENCH["ask"](str(sock), {"do": verb, **params})
        assert "error" not in reply, reply
        return reply

    def state():
        return ask("probe")["agent"]

    def active():
        return next(tab for tab in ask("tabs")["tabs"] if tab["active"])

    def prompts():
        if not log.exists():
            return []
        complete = log.read_text().split("\n")[:-1]
        return [row["params"] for row in map(json.loads, complete) if row.get("method") == "session/prompt"]

    sent = []

    def check_turn(params, guide):
        blocks = params["prompt"]
        instructions = "\n".join(block["text"] for block in blocks[:-1] if block["type"] == "text")
        found = {name for name in ("scout", "tally", "pip", "echo", "patch", "atlas", "sage", "muse") if name.title() in instructions}
        assert found == ({guide} if guide else set()), (guide, found)
        return params["sessionId"]

    def send(question, guide=""):
        assert len(prompts()) == len(sent), "Opening a tab sent a draft"
        ask("agent-context", draft=question)
        assert state()["draft"] == question
        ask("agent-context", action="send")
        sent.append(question)
        until(lambda: len(prompts()) >= len(sent) and state()["taskState"] == "Finished",
              f"Turn {len(sent)} did not finish")
        turns = prompts()
        assert [turn["prompt"][-1]["text"] for turn in turns] == sent, "Changed user text or extra turn"
        assert state()["visibleReplies"][-1] == "Finished."
        assert state()["guide"] == guide, (question, state()["guide"])
        return check_turn(turns[-1], guide)

    def select(tab, guide, draft):
        ask("select", id=tab)
        current = state()
        assert active()["id"] == tab and current["guide"] == guide, (tab, current["guide"])
        assert current["draft"] == draft, current["draft"]

    try:
        for key in ("bench", "welcomed"):
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", suite, "agent.path", "-string", str(graff)], check=True)
        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}",
                        "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
        until(sock.exists, "The test window did not start")
        ask("press", code=45, chars="n", mods=["cmd"])
        until(lambda: active()["chat"], "No chat tab")
        first = active()["id"]
        original = send("Check the evidence.")
        ask("agent-context", guides=True)
        assert send("Hi") == original
        assert send("Check the evidence.", "scout") == original
        assert send("Compare these totals.", "tally") == original
        assert send("Now draft a short reply with those numbers.", "pip") == original
        assert send("Plan a weekend in Kyoto.", "atlas") == original
        assert send("Translate the plan into French.", "echo") == original
        assert send("Summarize the plan.", "sage") == original
        assert send("Design a landing page.", "muse") == original
        assert send("Debug this function.", "patch") == original
        assert send("Thanks for checking the sources.") == original
        assert send("Show the difference.", "tally") == original
        assert active()["id"] == first
        print("PASS All eight automatic agents and ordinary replies share one graff session")

        ask("agent-context", draft="Unsent research")
        ask("press", code=45, chars="n", mods=["cmd"])
        until(lambda: active()["id"] != first, "A new conversation did not open")
        second = active()["id"]
        assert not state()["draft"] and not state()["guide"]
        other = send("Which sources agree?", "scout")
        assert other != original
        select(first, "tally", "Unsent research")
        select(second, "scout", "")
        saved = state()["chatID"]
        ask("press", code=13, chars="w", mods=["cmd"])
        until(lambda: active()["id"] != second, "The conversation did not close")
        ask("press", code=17, chars="t", mods=["cmd", "shift"])
        until(lambda: state()["chatID"] == saved, "The saved conversation did not reopen")
        assert state()["guide"] == "scout"
        print("PASS Unsent words never change the agent, and closing and reopening restores it")

        # A pending prompt keeps the worker busy until after the switch.
        sent.extend(["WAIT FOR TAB", "Explain the variance."])
        ask("agent-context", draft=sent[-2])
        ask("agent-context", action="send")
        until(log.with_suffix(".waiting").exists, "The worker did not receive the first prompt")
        ask("agent-context", draft=sent[-1])
        ask("agent-context", action="send")
        assert state()["queue"] == 1 and not state()["guide"]
        reopened = active()["id"]
        select(first, "tally", "Unsent research")
        assert not state()["queue"]
        log.with_suffix(".release").touch()
        until(lambda: len(prompts()) == len(sent), "Queued work did not start in the background")
        assert state()["guide"] == "tally" and state()["draft"] == "Unsent research"
        ask("select", id=reopened)
        until(lambda: state()["taskState"] == "Finished", "Queued work did not finish")
        assert state()["chatID"] == saved and state()["guide"] == "tally" and not state()["queue"]
        select(first, "tally", "Unsent research")
        turns = prompts()
        assert [turn["prompt"][-1]["text"] for turn in turns] == sent
        assert check_turn(turns[-2], "") == check_turn(turns[-1], "tally") == other
        print("PASS A queued follow-up picks its own agent and stays with the original session")

        ask("agent-context", guides=False)
        assert state()["draft"] == "Unsent research"
        assert send("Draft a reply.") == original
        ask("agent-context", guides=True)
        ask("acp", ask="When is it open?")
        assert not state()["guide"]
        ask("acp", update={"sessionUpdate": "tool_call", "toolCallId": "search-1",
                           "status": "in_progress", "title": "mcp__browse__search",
                           "rawInput": {"query": "Museum opening hours"}})
        assert state()["guide"] == "scout"
        ask("acp", done=True)
        print("PASS An actual graff search can bring in Scout for an ambiguous question")

        before = len(prompts())
        ask("resize", width=1190.0, height=780.0, steps=2)
        ask("press", code=17, chars="t", mods=["cmd"])
        until(lambda: ask("probe")["newTabHome"], "New tab did not open")
        time.sleep(0.4)
        ask("picture", path=str(scratch / "starters.png"), page=False)
        ask("hit", x=557.0, y=210.0, click=True)
        until(lambda: state()["draft"].startswith("Plan a weekend in Kyoto"), "Atlas did not prepare a draft")
        assert active()["chat"] and not state()["guide"] and not state()["entries"]
        assert len(prompts()) == before
        print("PASS Atlas opens an editable draft without sending or committing to an agent")
    finally:
        log.with_suffix(".release").touch()
        found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
        for pid in set(found.stdout.split()):
            exe = subprocess.run(["ps", "-p", pid, "-ww", "-o", "comm="], capture_output=True, text=True)
            if exe.stdout.strip() == str(APP / "Contents/MacOS/Browse"):
                os.kill(int(pid), signal.SIGTERM)
        time.sleep(0.3)
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="browse-guides-") as directory:
        check(Path(directory))
