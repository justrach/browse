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


def check(scratch, enabled, *, work=False, picker=None):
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
        if picker:
            log.with_suffix(".picker").write_text(picker)
            for key, value in [("agent.effort", "high"), ("agent.serviceTier", "ultrafast")]:
                subprocess.run(["defaults", "write", suite, key, "-string", value], check=True)
            # Initially the same model is cached without any speed options.
            catalog = profile / "Agent/catalogs/graff.json"
            catalog.parent.mkdir(parents=True)
            catalog.write_text(json.dumps({"schemaVersion": 1, "savedAt": time.time(), "models": [{
                "provider": "test", "name": "research", "context": 0, "effortLevels": ["medium", "high"],
                "fastSupported": False, "ultrafastSupported": False, "serviceTiers": []}]}))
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
        if picker:
            assert state["agent"]["pickerEffort"] == "high" and not state["agent"]["pickerSpeeds"]
            ask("agent-context", action="prewarm")
            deadline = time.monotonic() + 8
            def prewarmed():
                if picker == "ready":
                    return json.loads(catalog.read_text())["models"][0]["ultrafastSupported"]
                return log.exists() and picker in log.read_text()

            while not prewarmed():
                assert time.monotonic() < deadline, "Prewarm did not reach " + picker
                time.sleep(0.05)
            ask("ui", agent=True, agentfull=True)
            log.with_suffix(".resume").touch()
            while True:
                agent = ask("probe")["agent"]
                if agent["serviceTier"] == "ultrafast" and log.read_text().count('"graff/models"') >= 2:
                    break
                assert time.monotonic() < deadline, "Missing speed after prewarm"
                time.sleep(0.05)
            assert agent["pickerEffort"] == "high" and agent["pickerSpeeds"] == ["default", "fast", "ultrafast"]
            assert not agent["entries"]
            requests = [json.loads(line) for line in log.read_text().splitlines()]
            assert len(set(r["id"] for r in requests)) == len(requests)
            assert sum(r.get("method") == "graff/models" for r in requests) == 2
            assert [r["params"]["value"] for r in requests if r.get("method") == "session/set_config_option"] == ["high"]
            assert [blocks[-1]["text"] for blocks in prompts()] == ["/fast ultrafast"]
            print(f"PASS CodeGraff restores effort and speed exactly once (prewarm state {picker})")
            return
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
            blank = tabs()
            draft = state["agent"]["draft"]
            assert press(17, "t", "cmd")["newTabHome"]
            state = press(13, "w", "cmd")
            assert state["talkOnStage"] and state["agent"]["draft"] == draft
            assert tabs() == blank and not prompts()
            print("PASS ⌘T then ⌘W restores the chat on a fresh window's empty page")
            ask("ui", agent=True, agentfull=False)
            ask("picture", path=str(scratch / "sidebar.png"), page=False)
            ask("ui", agent=False)
            assert press(17, "t", "cmd")["newTabHome"]
            assert press(7, "x")["addressText"] == "x", "The outgoing sidebar field took the first keystroke"
            print("PASS Search receives the first key when ⌘T follows closing the sidebar")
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

        def back_on_page(state):
            assert tabs() == before, "Closing a temporary view changed the underlying tabs"
            assert not state["field"] and not state["newTabHome"] and not state["talkOnStage"]
            assert state["keys"] == tab[:8].lower(), "The underlying page did not regain keyboard focus"

        assert press(17, "t", "cmd")["field"]
        assert press(7, "x")["addressText"] == "x"
        back_on_page(press(13, "w", "cmd"))
        print("PASS ⌘W dismisses a pending new tab and returns the keyboard to the page")

        # The bench appended the active page last. ⌘9 explicitly reselects it.
        assert before[-1][0] == tab
        assert press(17, "t", "cmd")["field"]
        back_on_page(press(25, "9", "cmd"))
        print("PASS Selecting the underlying tab by number cancels a pending new tab")

        if not enabled:
            print("PASS Opting out restores the classic blank tab and cancellable ⌘T field")
            return

        def active():
            return next(i for i, selected, _ in tabs() if selected)

        def release_control():
            ask("press", code=59, chars="", mods=[], flagsChanged=True)
            return ask("probe")

        def extra_page(name):
            other = ask("open", url=page + "#" + name)["id"]
            ask("wait", id=other, seconds=5)
            return other

        previous = extra_page("previous")
        ask("select", id=previous)
        ask("select", id=tab)
        unseen = extra_page("background")
        state = press(48, "\t", "ctrl")
        assert state["tabCycleVisible"] and state["tabCycleTarget"].lower().startswith(previous)
        assert active() == tab
        press(53, "\x1b", "ctrl")
        assert not release_control()["tabCycleVisible"] and active() == tab
        press(48, "\t", "ctrl")
        assert not release_control()["tabCycleVisible"] and active() == previous
        ask("press", code=48, chars="\t", mods=["ctrl"], releaseControl=True)
        assert active() == tab and not ask("probe")["tabCycleVisible"]
        print("PASS Control-Tab follows visited tabs, Escape cancels and release switches")

        state = press(40, "k", "cmd")
        for _ in range(len(tabs())):
            if state["switcherTarget"].lower().startswith(unseen):
                break
            state = press(125, "\uf701")
        assert state["switcherTarget"].lower().startswith(unseen)
        press(13, "w", "cmd")
        assert active() == tab and {i for i, _, _ in tabs()} == {i for i, _, _ in before} | {previous}
        press(53, "\x1b")
        print("PASS ⌘W in tab search closes just the highlighted background tab")

        # Both a previously visited page and the original blank tab are open.
        # Neither is a substitute for a fresh, focused right-hand pane.
        row = tabs()
        split = press(2, "d", "cmd")["split"]
        fresh = active()
        assert split["shown"] and split["left"].lower().startswith(tab)
        assert split["right"].lower().startswith(fresh) and (fresh, True, "") in tabs()
        assert fresh not in {i for i, _, _ in row} and len(tabs()) == len(row) + 1
        assert press(7, "x")["addressText"] == "x", "Left page kept keyboard focus after ⌘D"
        assert not press(13, "w", "cmd")["split"] and tabs() == row
        print("PASS ⌘D opens and focuses a fresh right pane, and ⌘W restores the left page")

        x, y, width, height = ask("carry", id=previous, x=1.0, y=1.0)["stage"]
        ask("carry", id=previous, x=x + 0.75 * width, y=y + 0.5 * height)
        assert ask("carry", id=previous, drop=True)["shown"]
        split = ask("probe")["split"]
        assert split["right"].lower().startswith(previous) and active() == previous
        assert not press(2, "d", "cmd")["split"] and active() == previous
        ask("select", id=tab)
        assert tabs() == row
        print("PASS Dragging brings an existing tab to the right, and ⌘D leaves Split View")

        right = extra_page("right")
        press(17, "t", "cmd")
        press(33, "[", "cmd", "shift")
        assert active() == right and not ask("probe")["field"]
        press(33, "[", "cmd", "shift")
        assert active() == previous
        press(13, "w", "cmd")
        assert active() == right
        back_on_page(press(13, "w", "cmd"))
        print("PASS Previous Tab starts from New Tab, and ⌘W selects the right then left neighbour")

        assert press(17, "t", "cmd")["newTabHome"]
        assert press(48, "\t")["newTabAsking"]
        assert press(7, "x")["newTabAsking"]
        back_on_page(press(13, "w", "cmd"))
        assert not prompts()
        print("PASS ⌘W in Ask returns to the page without sending the question")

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
        chat = active()
        conversations = tabs()
        assert chat != tab and len(conversations) == len(before) + 1
        assert [(i, url) for i, _, url in conversations if i != chat] == [(i, url) for i, _, url in before]
        print("PASS Escape keeps the Ask draft and sending omits the underlying page")

        ask("agent-context", draft="Keep this draft")
        press(17, "t", "cmd")
        press(7, "x")
        state = press(36, "\r", "cmd")
        assert state["talkOnStage"] and active() != chat and state["agent"]["draft"] == "x"
        state = press(13, "w", "cmd")
        assert active() == chat and state["agent"]["draft"] == "Keep this draft"
        assert len(prompts()) == 1, "⌘Return sent an existing draft"
        print("PASS ⌘Return leaves a pending draft for review")

        original = state["agent"]["chatID"]
        assert not ask("agent-context", action="branch")["branched"]
        ask("hit", x=26.0, y=75.0, click=True)
        assert ask("probe")["chatHistoryShown"]
        state = press(53, "\x1b")
        assert not state["chatHistoryShown"] and state["talkOnStage"]
        assert state["agent"]["draft"] == "Keep this draft"
        print("PASS History opens and Escape returns to the chat with the pending draft intact")

        assert original and press(17, "t", "cmd")["newTabHome"]
        assert press(7, "x")["addressText"] == "x"
        state = press(13, "w", "cmd")
        assert state["talkOnStage"] and not state["field"] and not state["newTabHome"]
        assert state["agent"]["chatID"] == original and state["agent"]["draft"] == "Keep this draft"
        assert tabs() == conversations
        press(19, "2", "cmd")
        assert active() == tab and not ask("probe")["talkOnStage"]
        assert not ask("probe")["agent"]["hasDraft"]
        state = press(20, "3", "cmd")
        assert active() == chat and state["talkOnStage"] and state["agent"]["chatID"] == original
        assert state["agent"]["draft"] == "Keep this draft" and len(prompts()) == 1
        assert tabs() == conversations
        print("PASS ⌘W returns from New Tab to the same chat and its draft survives switching to a page")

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
        assert tabs() == conversations
        print("PASS Branching preserves the original chat and replays only the selected prefix after reopening")

        state = press(45, "n", "cmd", "shift")
        assert any(t["active"] and t["shy"] for t in ask("tabs")["tabs"])
        assert not state["newTabHome"] and not state["agent"]["hasDraft"]
        assert len(prompts()) == 3
        print("PASS Escape preserves the page, ⌘L edits its URL and private tabs omit the home")

        private = active()
        split = press(2, "d", "cmd")["split"]
        assert split["shown"] and split["left"].lower().startswith(private)
        assert split["right"].lower().startswith(active()) and active() != private
        assert any(t["active"] and t["shy"] and not t["url"] for t in ask("tabs")["tabs"])
        assert press(7, "x")["addressText"] == "x"
        print("PASS ⌘D from a blank private tab opens a focused private pane")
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
        for request in ("session/new", "graff/models", "ready"):
            check(scratch, enabled=True, picker=request)
