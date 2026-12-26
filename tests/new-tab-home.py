#!/usr/bin/env python3
"""Run after ./build.sh. Exercise new-tab keyboard focus in hidden test copies."""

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


def check(scratch, enabled, *, work=False):
    world = "tab-home-" + uuid.uuid4().hex[:10]
    suite = "com.codegraff.search.test." + world
    profile = Path(BENCH["folder"](world))
    sock = profile / "bench.sock"
    log = scratch / (world + ".jsonl")
    tab = None

    def ask(verb, **args):
        reply = BENCH["ask"](str(sock), {"do": verb, **args})
        assert "error" not in reply, reply
        return reply

    def press(code, chars, *mods):
        ask("press", code=code, chars=chars, mods=mods)
        # Hidden windows defer SwiftUI layout, including focus changes.
        ask("picture", path=str(scratch / "window.png"), page=False)
        return ask("probe")

    def tabs():
        return [(t["id"], t["active"], t["url"]) for t in ask("tabs")["tabs"]]

    def prompts():
        if not log.exists():
            return []
        return [event["params"]["prompt"] for event in map(json.loads, log.read_text().splitlines())
                if event.get("method") == "session/prompt"]

    def settled():
        deadline = time.monotonic() + 8
        while True:
            agent = ask("probe")["agent"]
            if agent["connected"] and not agent["phase"]:
                return agent
            assert time.monotonic() < deadline, "The mock agent did not settle"
            time.sleep(0.1)

    try:
        for key in ["welcomed", "bench"]:
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"], check=True)
        # Leave the fresh profile's defaults untouched unless testing the opt-out.
        if not enabled:
            subprocess.run(["defaults", "write", suite, "tabs.home", "-bool", "false"], check=True)
        # Even the search engine's favicon request stays on loopback.
        for key, value in [("agent.path", str(scratch / "graff")), ("search.engine", "custom"),
                           ("search.custom", "https://127.0.0.1/search?q=%s")]:
            subprocess.run(["defaults", "write", suite, key, "-string", value], check=True)
        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}",
                        "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
        deadline = time.monotonic() + 10
        while not sock.exists():
            assert time.monotonic() < deadline, "No bench socket"
            time.sleep(0.1)

        state = ask("probe")
        assert state["newTabHome"] == enabled and not state["newTabAsking"], "Unexpected blank-tab home"
        if work:
            # Exercise the visible cards with the optional Task library off.
            ask("resize", width=1200.0, height=800.0, steps=2)
            for index, (x, prompt) in enumerate([(306, "Compare the current contract"),
                                                 (602, "Compare actual spending"),
                                                 (863, "Compare the vendor proposals")]):
                if index:
                    ask("agent-context", draft="")
                    ask("hit", x=1174.0, y=75.0, click=True)
                ask("picture", path=str(scratch / "window.png"), page=False)
                assert ask("probe")["newTabHome"]
                ask("hit", x=354.0, y=452.0, click=True)
                time.sleep(0.4)
                ask("picture", path=str(scratch / "window.png"), page=False)
                ask("hit", x=float(x), y=620.0, click=True)
                state = ask("probe")
                assert state["talkOnStage"] and state["agent"]["draft"].startswith(prompt), state["agent"]["draft"]
                assert not state["agent"]["entries"] and not prompts()
            print("PASS Work opens each of the three starter drafts without sending anything")
            return
        if enabled:
            print("PASS A fresh profile opens on Search with Ask available by default")

        page = (scratch / "page.html").as_uri()
        tab = ask("open", url=page)["id"]
        loaded = ask("wait", id=tab, seconds=5)
        assert not loaded.get("failure") and not loaded.get("timeout"), loaded
        ask("select", id=tab)
        # Let WebKit take focus before opening the temporary new-tab field.
        ask("resize", width=1200.0, height=805.0, steps=1)
        ask("picture", path=str(scratch / "window.png"), page=False)
        ask("key", id=tab, text="x")
        assert ask("probe")["keys"] == tab[:8].lower()
        before = tabs()
        assert (tab, True, page) in before
        state = press(17, "t", "cmd")
        assert state["field"] and state["newTabHome"] == enabled and not state["newTabAsking"]
        assert tabs() == before, "⌘T created a tab before submission"
        if enabled:
            state = press(7, "x")
            assert state["addressText"] == "x" and state["addressHasOffers"], (state["addressText"], state["keys"])
            assert press(48, "\t")["newTabAsking"], "Tab selected a suggestion instead of Ask"
            assert press(6, "z")["newTabAsking"]
            state = press(48, "\t")
            assert state["newTabHome"] and not state["newTabAsking"]
            assert state["addressText"] == "x" and not state["agent"]["hasDraft"]
            print("PASS Tab switches fields with suggestions open and keeps the two drafts separate")

        state = press(53, "\x1b")
        assert not state["field"] and not state["newTabHome"] and tabs() == before
        if not enabled:
            print("PASS Opting out restores the classic blank tab and cancellable ⌘T field")
            return

        state = press(37, "l", "cmd")
        assert state["field"] and not state["newTabHome"] and state["addressText"] == page
        press(53, "\x1b")
        assert not prompts()

        press(17, "t", "cmd")
        assert press(48, "\t")["newTabAsking"]
        assert press(6, "z")["addressText"] == ""
        state = press(53, "\x1b")
        assert state["newTabHome"] and not state["newTabAsking"] and not state["addressText"]
        assert press(48, "\t")["newTabAsking"]
        state = press(36, "\r")
        assert state["talkOnStage"]
        deadline = time.monotonic() + 8
        while ask("probe")["agent"]["taskState"] != "Finished":
            assert time.monotonic() < deadline, "The mock agent did not finish"
            time.sleep(0.1)
        blocks, = prompts()
        assert blocks[-1]["text"] == "z" and all(b["type"] == "text" for b in blocks)
        assert tabs() == before
        print("PASS Escape keeps the Ask draft and sending omits the underlying page")

        ask("agent-context", draft="Keep this draft")
        press(17, "t", "cmd")
        press(7, "x")
        state = press(36, "\r", "cmd")
        assert state["talkOnStage"] and state["agent"]["draft"] == "Keep this draft\n\nx"
        assert len(prompts()) == 1, "⌘Return sent an existing draft"
        print("PASS ⌘Return leaves a pending draft for review")

        original = state["agent"]["chatID"]
        assert not ask("agent-context", action="branch")["branched"]
        ask("hit", x=26.0, y=75.0, click=True)
        assert ask("probe")["chatHistoryShown"]
        state = press(53, "\x1b")
        assert not state["chatHistoryShown"] and state["talkOnStage"]
        assert state["agent"]["draft"] == "Keep this draft\n\nx"
        print("PASS History opens and Escape returns to the chat with the pending draft intact")

        ask("agent-context", draft="Original follow-up")
        ask("agent-context", action="send")
        assert settled()["entries"] == 4
        assert ask("agent-context", action="branch", reply=0)["branched"]
        fork = settled()
        assert fork["chatID"] != original and fork["entries"] == 2 and len(prompts()) == 2
        # Leave and reopen the branch before it has ever sent anything.
        ask("ui", chat="1")
        source = settled()
        assert source["chatID"] == original and source["entries"] == 4
        ask("ui", chat="0")
        assert settled()["chatID"] == fork["chatID"]
        ask("agent-context", draft="Different follow-up")
        ask("agent-context", action="send")
        assert settled()["entries"] == 4
        prompt = prompts()[-1]
        assert prompt[-1]["text"] == "Different follow-up"
        history = "\n".join(block["text"] for block in prompt[:-1])
        assert "User: z" in history and "You: Finished." in history and "Original follow-up" not in history
        assert tabs() == before
        print("PASS Branching preserves the original chat and replays only the selected prefix after reopening")

        state = press(45, "n", "cmd", "shift")
        assert any(t["active"] and t["shy"] for t in ask("tabs")["tabs"])
        assert not state["newTabHome"] and not state["agent"]["hasDraft"]
        assert len(prompts()) == 3
        print("PASS Escape preserves the page, ⌘L edits its URL and private tabs omit the home")
    finally:
        if tab and sock.exists():
            ask("close", id=tab)
        found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
        for pid in set(found.stdout.split()):
            exe = subprocess.run(["ps", "-p", pid, "-o", "comm="], capture_output=True, text=True)
            if exe.stdout.strip() == str(APP / "Contents/MacOS/Browse"):
                os.kill(int(pid), signal.SIGTERM)
        time.sleep(0.3)
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="browse-home-") as directory:
        scratch = Path(directory)
        (scratch / "page.html").write_text("<title>Local test</title><p>Keep this page open.</p>")
        graff = scratch / "graff"
        mock = str(ROOT / "tests/agent-recovery.py")
        graff.write_text(f"#!{sys.executable}\nimport runpy, sys\nif 'acp' in sys.argv: runpy.run_path({mock!r})['mock_agent']()\n")
        graff.chmod(0o700)
        check(scratch, enabled=False)
        check(scratch, enabled=True)
        check(scratch, enabled=True, work=True)
