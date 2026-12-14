#!/usr/bin/env python3
"""Exercise browse's ACP recovery against an offline agent, in a fresh test world."""
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/browse.app"


def mock_agent():
    log = Path(os.environ["BROWSE_AGENT_TEST_LOG"])
    question = None
    session = None
    for line in sys.stdin:
        request = json.loads(line)
        with log.open("a") as output:
            output.write(json.dumps(request) + "\n")
        method = request.get("method")
        result = {}

        def update(value):
            print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": session, "update": value}}), flush=True)

        if method in ("session/new", "session/load"):
            if login := os.environ.get("BROWSE_AGENT_REQUIRE_LOGIN"):
                if not Path(login).exists():
                    print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {
                        "code": -32001, "message": "Authentication required — graff login"}}), flush=True)
                    continue
            session = request["params"].get("sessionId", "test-" + uuid.uuid4().hex)
            result = {"sessionId": session, "configOptions": [{
                "id": "thought_level", "category": "thought_level", "type": "select",
                "currentValue": "medium", "options": [{"value": "medium", "name": "Medium"}]}]}
        elif method == "graff/models":
            result = {"models": [{"provider": "test", "name": "research", "authenticated": True}],
                      "current": {"provider": "test", "model": "research"}}
        elif method == "session/prompt":
            words = request["params"]["prompt"][-1].get("text", "")
            if words == "QUESTION":
                question = request["id"]
                update({"sessionUpdate": "gui_ask_user", "question": "Which source should I use?", "input": {"options": ["First", "Second"]}})
                continue
            if words == "FAILED":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {"code": -32001, "message": "Test connection interrupted"}}), flush=True)
                continue
            if words == "STOPPED":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {"stopReason": "cancelled"}}), flush=True)
                continue
            if words == "CRASH":
                sys.exit(2)
            if words == "FORGET":
                log.with_suffix(".forget").touch()
            if words == "WAIT FOR TAB":
                log.with_suffix(".waiting").touch()
                deadline = time.monotonic() + 10
                while not log.with_suffix(".release").exists() and time.monotonic() < deadline:
                    time.sleep(0.025)
            if words == "STALL":
                update({"sessionUpdate": "tool_call", "toolCallId": "waiting-" + uuid.uuid4().hex[:8],
                        "title": "Waiting for researcher", "kind": "other", "status": "in_progress"})
                continue  # Ignore cancellation too: reconnect must replace this process.
            update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Finished."}})
            result = {"stopReason": "end_turn"}
        elif method == "session/answer" and question is not None:
            print(json.dumps({"jsonrpc": "2.0", "id": question, "result": {"stopReason": "end_turn"}}), flush=True)
            question = None
        if "id" in request:
            reply = {"jsonrpc": "2.0", "id": request["id"], "result": result}
            if method == "session/load" and log.with_suffix(".forget").exists():
                log.with_suffix(".forget").unlink()
                reply = {"jsonrpc": "2.0", "id": request["id"], "error": {
                    "code": -32602, "message": "Session not found"}}
            print(json.dumps(reply), flush=True)


def check_comparison(ask, until, log):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from threading import Thread

    pages = {"/a": "Amber plan", "/b": "Blue plan", "/c": "Unselected copper plan"}

    class Site(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.path not in pages:
                return self.send_error(404)
            body = f"<title>Plan {self.path}</title><p>{pages[self.path]}</p>".encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    def prompts():
        complete = (line for line in log.read_text().splitlines(keepends=True) if line.endswith("\n"))
        return [r["params"]["prompt"] for r in map(json.loads, complete) if r.get("method") == "session/prompt"]

    with ThreadingHTTPServer(("127.0.0.1", 0), Site) as site:
        origin = f"http://127.0.0.1:{site.server_port}"
        Thread(target=site.serve_forever, daemon=True).start()

        def arrive(path):
            # The bench's open command makes a script-owned tab, which is ineligible.
            ask("ui", arrive=origin + path)
            def loaded():
                return next((t["id"] for t in ask("tabs")["tabs"] if t["active"] and not t["bench"]
                             and not t["loading"] and t["view"] == origin + path and t["title"] == "Plan " + path), None)
            until(loaded)
            return loaded()

        try:
            ask("ui", agentfull=False)
            ask("agent-context", drafts=False, tabChats=False, withPage=True)
            first, second = arrive("/a"), arrive("/b")
            before = len(prompts())
            focus = "Monthly fixture prices"
            assert ask("agent-context", action="compare", ids=[first, second], focus=focus)["prepared"]
            arrive("/c")
            state = ask("probe")["agent"]
            assert state["draft"] == "/compare " + focus and state["withPage"] and not state["full"]
            assert len(prompts()) == before, "Preparing a comparison sent a prompt"
            ask("agent-context", action="send")
            until(lambda: len(prompts()) > before and ask("probe")["agent"]["taskState"] == "Finished")
            blocks, = prompts()[before:]
            resources = [b["resource"] for b in blocks if b["type"] == "resource"]
            assert sorted(r["uri"] for r in resources) == [origin + "/a", origin + "/b"]
            assert all(pages[r["uri"][len(origin):]] in r["text"] for r in resources)
            assert focus in blocks[-1]["text"] and pages["/c"] not in json.dumps(blocks)

            # A navigation after review must reopen the picker and preserve
            # the user's draft. The newly loaded page must not reach ACP.
            assert ask("agent-context", action="compare", ids=[first, second], focus=focus)["prepared"]
            ask("go", id=second, url=origin + "/c")
            ask("wait", id=second, seconds=10)
            ask("agent-context", action="send")
            until(lambda: any("SheetPresentation" in w["kind"] for w in ask("probe")["windows"]))
            assert ask("probe")["agent"]["draft"] == "/compare " + focus
            assert len(prompts()) == before + 1
        finally:
            site.shutdown()


def run_checks():
    assert APP.exists(), "Run ./build.sh debug first"
    world = "agent-recovery-" + uuid.uuid4().hex[:8]
    suite = "com.codegraff.search.test." + world
    profile = Path.home() / "Library/Application Support" / f"browse ({world})"
    socket_path = profile / "bench.sock"
    opened = []
    checks = []

    def ask(verb, **params):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(15)
            client.connect(str(socket_path))
            client.sendall((json.dumps({"do": verb, **params}) + "\n").encode())
            data = b""
            while b"\n" not in data:
                chunk = client.recv(65536)
                if not chunk:
                    break
                data += chunk
        reply = json.loads(data.split(b"\n")[0])
        assert "error" not in reply, reply
        return reply

    def until(predicate):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            try:
                if predicate():
                    return
            except (FileNotFoundError, ConnectionRefusedError):
                pass
            time.sleep(0.1)
        raise AssertionError("Timed out waiting for the test agent")

    with tempfile.TemporaryDirectory(prefix="browse-agent-") as scratch:
        scratch = Path(scratch)
        log = scratch / "acp.jsonl"
        program = scratch / "graff"
        program.write_text(f"#!{sys.executable}\n" + Path(__file__).read_text())
        program.chmod(0o700)
        page = scratch / "page.html"
        page.write_text("<html><title>Focus check</title><input autofocus><p id='passage'>A claim to check against the original evidence.</p><p>Unselected background.</p><input id='password' type='password' value='fake-test-password'></html>")
        subprocess.run(["defaults", "write", suite, "bench", "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", suite, "agent.drafts", "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", suite, "welcomed", "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", suite, "agent.path", "-string", str(program)], check=True)
        # These descriptors only ever reach the offline mock ACP process.
        servers_fixture = [
            {"id": str(uuid.uuid4()), "name": name, "transport": kind, "endpoint": endpoint,
             "arguments": args, "enabled": False}
            for name, kind, endpoint, args in [
                ("design", "http", "https://design.example.test/mcp", []),
                ("project", "stdio", "/example path/server", ["--workspace", "team notes"]),
            ]
        ]
        subprocess.run(["defaults", "write", suite, "agent.mcpServers", "-data",
                        json.dumps(servers_fixture).encode().hex()], check=True)
        try:
            subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}",
                            "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
            until(lambda: socket_path.exists())
            tab = ask("open", url=page.as_uri())["id"]
            opened.append(tab)
            ask("wait", id=tab, seconds=10)
            ask("select", id=tab)
            ask("key", id=tab, text="x")
            assert ask("probe")["keys"] == tab[:8].lower()
            ask("ui", agent=True)
            until(lambda: ask("probe")["agent"]["connected"])
            # The agent can connect before the mock has logged its first session.
            def new_session():
                for line in log.read_text().splitlines(keepends=True):
                    if line.endswith("\n"):
                        request = json.loads(line)
                        if request.get("method") == "session/new":
                            return request

            until(new_session)
            servers = new_session()["params"]["mcpServers"]
            assert len(servers) == 1 and servers[0]["type"] == "http" and servers[0]["name"] == "browse"
            assert servers[0]["url"].startswith("http://127.0.0.1:")
            assert servers[0]["headers"][0]["name"] == "Authorization"
            # Prove the ACP descriptor can reach the actual browser tools;
            # neither its token nor its descriptor is printed by this test.
            descriptor = servers[0]
            payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}).encode()
            req = urllib.request.Request(descriptor["url"], data=payload, headers={
                **{h["name"]: h["value"] for h in descriptor["headers"]}, "Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=10) as response:
                listed = json.load(response)
            assert any(t["name"] == "read_pages" for t in listed["result"]["tools"])
            diagnostic = ask("agent-context", action="check-mcp")
            assert not diagnostic["failed"] and diagnostic["tools"] == sorted(t["name"] for t in listed["result"]["tools"])
            checks.append("ACP advertises the authenticated browser server and its descriptor lists real page-reading tools")
            assert ask("probe")["keys"] == tab[:8].lower(), "Appearance stole page focus"
            ask("acp", ask="Background turn")
            ask("acp", update={"sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": "A streamed answer"}})
            time.sleep(0.2)
            assert ask("probe")["keys"] == tab[:8].lower(), "Streaming stole page focus"
            ask("acp", done=True)
            checks.append("Agent appearance and streaming preserve page keyboard focus")

            # Launch with a saved preference. Never toggle it before this check.
            source = ask("open", url=page.as_uri())["id"]
            opened.append(source)
            ask("wait", id=source, seconds=10)
            third = ask("open", url=page.as_uri())["id"]
            opened.append(third)
            ask("wait", id=third, seconds=10)
            ask("select", id=third)
            ask("agent-context", action="attachments", id=source, withPage=False, draft="")
            state = ask("probe")["agent"]
            assert state["hasDraft"] and state["images"] == state["mentionedTabs"] == state["mentionedHistory"] == 1, state
            ask("select", id=tab)
            state = ask("probe")["agent"]
            assert not state["hasDraft"] and state["withPage"], state
            assert state["images"] == state["mentionedTabs"] == state["mentionedHistory"] == 0, state
            ask("select", id=third)
            state = ask("probe")["agent"]
            assert state["hasDraft"] and not state["withPage"] and state["mentionedTabs"] == 1, state
            ask("select", id=tab)
            ask("close", id=source)
            opened.remove(source)
            ask("select", id=third)
            state = ask("probe")["agent"]
            assert state["mentionedTabs"] == 0 and state["images"] == state["mentionedHistory"] == 1, state
            assert '"session/prompt"' not in log.read_text()
            ask("select", id=tab)
            ask("agent-context", drafts=False)
            ask("select", id=third)
            assert ask("probe")["agent"]["images"] == 0
            ask("agent-context", drafts=True)
            assert ask("probe")["agent"]["images"] == 1
            ask("select", id=tab)
            ask("agent-context", drafts=False)
            ask("close", id=third)
            opened.remove(third)
            ask("eval", id=tab, js="document.querySelector('input').focus()")
            ask("key", id=tab, text="x")
            checks.append("Saved draft mode isolates images, tab and history mentions, and removes closed references without sending")

            # A printable shortcut must never take punctuation from an editor.
            ask("ui", agent=False)
            ask("press", code=47, chars=".")
            assert not ask("probe")["agent"]["shown"], "Period in a page input opened the agent"
            ask("key", id=tab, text=".")
            assert "." in ask("eval", id=tab, js="document.querySelector('input').value")["value"]
            ask("eval", id=tab, js="document.activeElement.blur()")
            time.sleep(0.2)
            ask("key", id=tab, text="x")
            ask("press", code=47, chars=".")
            state = ask("probe")
            assert state["agent"]["shown"] and not state["agent"]["full"], state
            # Hidden windows defer SwiftUI layout until the bench renders them.
            ask("picture", path=str(scratch / "period-open.png"), page=False)
            before = log.read_text().count('"session/prompt"')
            ask("agent-context", draft="Check these notes. $summ")
            ask("picture", path=str(scratch / "insert-skill.png"), page=False)
            ask("press", code=36, chars="\r")
            until(lambda: ask("probe")["agent"]["draft"].startswith("Check these notes. Summarize"))
            assert log.read_text().count('"session/prompt"') == before
            ask("agent-context", draft="")
            checks.append("Return inserts a skill after existing text without sending a message")
            ask("ui", agent=False)
            ask("press", code=37, chars="l", mods=["cmd"])
            ask("picture", path=str(scratch / "address-focus.png"), page=False)
            ask("press", code=47, chars=".")
            assert not ask("probe")["agent"]["shown"], "Address-field punctuation opened the agent"
            ask("press", code=53, chars="\x1b")
            checks.append("Period opens the side agent while reading and leaves form/address punctuation alone")

            ask("ui", ask="STALL")
            until(lambda: ask("probe")["agent"]["pendingTools"] == 1)
            ask("ui", ask="QUEUED")
            assert ask("probe")["agent"]["queue"] == 1
            ask("ui", reconnect=True)
            until(lambda: log.exists() and '"session/load"' in log.read_text())
            until(lambda: ask("probe")["agent"]["phase"] == "")
            state = ask("probe")["agent"]
            assert state["pendingTools"] == 0 and state["queue"] == 1, state
            records = [json.loads(line) for line in log.read_text().splitlines()]
            load = next(row for row in records if row.get("method") == "session/load")
            initial = next(row for row in records if row.get("method") == "session/prompt")
            assert load["params"]["sessionId"] == initial["params"]["sessionId"]
            assert sum(row.get("method") == "session/new" for row in records) == 1
            time.sleep(0.3)
            assert sum('"session/prompt"' in line for line in log.read_text().splitlines()) == 1
            checks.append("Reconnect restores the session, settles pending tools and holds the queue")

            ask("ui", ask="CONTINUE")
            until(lambda: ask("probe")["agent"]["queue"] == 0)
            until(lambda: sum('"session/prompt"' in line for line in log.read_text().splitlines()) == 3)
            records = [json.loads(line) for line in log.read_text().splitlines()]
            sent = [row["params"]["prompt"][-1]["text"] for row in records if row.get("method") == "session/prompt"]
            assert sent == ["STALL", "CONTINUE", "QUEUED"], sent
            checks.append("Queued messages resume after an explicit send, in order")

            ask("ui", ask="CRASH")
            until(lambda: ask("probe")["agent"]["phase"] == "Stopped")
            ask("ui", reconnect=True)
            until(lambda: sum('"session/load"' in line for line in log.read_text().splitlines()) == 2)
            until(lambda: ask("probe")["agent"]["phase"] == "")
            checks.append("Recovery after a process exit loads the saved conversation")

            ask("ui", ask="FORGET")
            until(lambda: log.with_suffix(".forget").exists())
            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("ui", reconnect=True)
            until(lambda: sum('"session/new"' in line for line in log.read_text().splitlines()) == 2)
            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("ui", ask="AFTER FALLBACK")
            until(lambda: '"AFTER FALLBACK"' in log.read_text())
            records = [json.loads(line) for line in log.read_text().splitlines()]
            fallback = next(row for row in records if row.get("method") == "session/prompt"
                            and row["params"]["prompt"][-1].get("text") == "AFTER FALLBACK")
            assert any("Earlier in this conversation" in block.get("text", "")
                       for block in fallback["params"]["prompt"])
            checks.append("An unavailable saved session carries the transcript into the next prompt")

            ask("ui", ask="/feedback-extra")
            until(lambda: '"/feedback-extra"' in log.read_text())
            assert not ask("probe")["agent"]["feedback"]
            checks.append("Other slash-command names remain agent prompts")

            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("ui", ask="STALL")
            until(lambda: ask("probe")["agent"]["pendingTools"] == 1)
            ask("ui", ask="/feedback The agent stopped responding")
            until(lambda: ask("probe")["agent"]["feedback"])
            state = ask("probe")["agent"]
            assert state["phase"] == "Working…" and state["queue"] == 0
            assert sum('"session/prompt"' in line for line in log.read_text().splitlines()) == 8
            checks.append("/feedback opens a local review during a stuck run without queuing or prompting")

            # The actual selection reader and draft route, with no prompt sent on capture.
            ask("ui", agentfeedback=False, chat="none")
            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("select", id=tab)
            select_passage = "document.activeElement.blur();var r=document.createRange();r.selectNodeContents(document.querySelector('#passage'));getSelection().removeAllRanges();getSelection().addRange(r);"
            ask("eval", id=tab, js=select_passage)
            assert not ask("agent-context", action="selection")["attached"], "Selection action should start off"
            ask("agent-context", enabled=True, draft="Keep my existing question", withPage=False)
            before = log.read_text().count('"session/prompt"')
            ask("agent-context", action="selection")
            state = ask("probe")["agent"]
            assert state["draft"] == "Keep my existing question", state
            assert state["passage"]["text"] == "A claim to check against the original evidence.", state
            assert log.read_text().count('"session/prompt"') == before, "Capturing a selection sent a prompt"
            original = state["passage"].copy()
            other = scratch / "other.html"
            other.write_text("<html><title>Different source</title><p>Unrelated text on another page.</p></html>")
            other_tab = ask("open", url=other.as_uri())["id"]
            opened.append(other_tab)
            ask("wait", id=other_tab, seconds=10)
            ask("select", id=other_tab)
            ask("agent-context", draft="SELECTED QUESTION")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            records = [json.loads(line) for line in log.read_text().splitlines()]
            prompt = next(row["params"]["prompt"] for row in records if row.get("method") == "session/prompt" and row["params"]["prompt"][-1].get("text") == "SELECTED QUESTION")
            resources = [block["resource"] for block in prompt if block["type"] == "resource"]
            assert len(resources) == 1 and resources[0]["uri"] == original["url"] and resources[0]["text"] == original["text"], resources
            assert not ask("probe")["agent"]["passage"]
            checks.append("Selection is optional, preserves the draft, waits for Send and keeps its source across tab switches")

            ask("select", id=tab)
            ask("eval", id=tab, js="getSelection().removeAllRanges();var p=document.querySelector('#password');p.focus();p.select();")
            assert not ask("agent-context", action="selection")["attached"], "Password selection became an attachment"
            checks.append("Password selections never become agent attachments")

            ask("ui", ask="STALL")
            until(lambda: ask("probe")["agent"]["pendingTools"] == 1)
            assert ask("probe")["agent"]["taskState"] == "Working"
            ask("eval", id=tab, js=select_passage)
            ask("agent-context", action="selection")
            ask("agent-context", draft="QUEUED PASSAGE")
            ask("agent-context", action="send")
            assert ask("probe")["agent"]["queue"] == 1
            ask("eval", id=tab, js="document.querySelector('#passage').textContent='Changed after queuing';")
            ask("ui", reconnect=True)
            until(lambda: ask("probe")["agent"]["phase"] == "")
            assert ask("probe")["agent"]["taskState"] == "Ready to continue"
            ask("ui", ask="CONTINUE QUEUE")
            until(lambda: '"QUEUED PASSAGE"' in log.read_text())
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            records = [json.loads(line) for line in log.read_text().splitlines()]
            queued = next(row["params"]["prompt"] for row in records if row.get("method") == "session/prompt" and row["params"]["prompt"][-1].get("text") == "QUEUED PASSAGE")
            assert any(block.get("resource", {}).get("text") == original["text"] for block in queued), queued
            checks.append("Queued excerpts survive reconnect and retain the text captured before the page changed")

            ask("agent-context", action="pin", on=True)
            ask("select", id=other_tab)
            ask("agent-context", draft="PINNED QUESTION")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            records = [json.loads(line) for line in log.read_text().splitlines()]
            pinned = next(row["params"]["prompt"] for row in records if row.get("method") == "session/prompt" and row["params"]["prompt"][-1].get("text") == "PINNED QUESTION")
            assert any(block.get("resource", {}).get("uri") == page.as_uri() for block in pinned), pinned
            assert not any(block.get("resource", {}).get("uri") == other.as_uri() for block in pinned), pinned
            ask("agent-context", action="pin", on=False)
            ask("agent-context", draft="NO PAGE")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            records = [json.loads(line) for line in log.read_text().splitlines()]
            excluded = next(row["params"]["prompt"] for row in records if row.get("method") == "session/prompt" and row["params"]["prompt"][-1].get("text") == "NO PAGE")
            assert all(block["type"] != "resource" for block in excluded), excluded
            checks.append("Pinned context follows its original tab; excluding context sends no page resource")

            ask("ui", ask="QUESTION")
            until(lambda: ask("probe")["agent"]["taskState"] == "Needs your answer")
            ask("agent-context", draft="First")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            ask("ui", ask="FAILED")
            until(lambda: ask("probe")["agent"]["taskState"] == "Interrupted")
            ask("ui", ask="STOPPED")
            until(lambda: ask("probe")["agent"]["taskState"] == "Ready to continue")
            checks.append("Task status distinguishes working, questions, completion, interrupted and stopped turns")

            # Use the real local MCP server; only the isolated world's token is read.
            config = json.loads((profile / "Agent/mcp.json").read_text())["mcpServers"]["browse"]
            def tool(name, arguments):
                payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}).encode()
                req = urllib.request.Request(config["url"], data=payload, headers={**config["headers"], "Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=20) as response:
                    reply = json.load(response)
                assert "error" not in reply, reply
                return reply
            ask("select", id=tab)
            ask("key", id=tab, text="x")
            keys = ask("probe")["keys"]
            tool("open", {"url": other.as_uri()})
            until(lambda: len(ask("probe")["agent"]["openPages"]) == 1)
            assert ask("probe")["keys"] == keys, "Agent page updates stole page focus"
            agent_page = ask("probe")["agent"]["openPages"][0]
            tool("go", {"page": agent_page["id"], "url": page.as_uri()})
            until(lambda: ask("probe")["agent"]["openPages"][0]["title"] == "Focus check")
            ask("agent-context", action="inspect", id=agent_page["id"])
            assert ask("probe")["keys"] == keys
            tool("close", {"page": agent_page["id"]})
            assert not ask("probe")["agent"]["openPages"]
            tool("open", {"url": other.as_uri()})
            ask("ui", chat="none")
            assert not ask("probe")["agent"]["openPages"]
            checks.append("Agent page navigation updates the list without taking focus; close and new-chat actions clear it")
            # Draft separation is opt-in; excerpts and context choices travel
            # with the unsent words, without creating an ACP prompt.
            ask("select", id=tab)
            ask("agent-context", action="pin", on=False, drafts=True, draft="Page one question", withPage=False)
            ask("eval", id=tab, js=select_passage)
            ask("agent-context", action="selection")
            passage = ask("probe")["agent"]["passage"]
            before = log.read_text().count('"session/prompt"')
            ask("select", id=other_tab)
            state = ask("probe")["agent"]
            assert state["draft"] == "" and not state["passage"], state
            ask("agent-context", draft="Page two question")
            ask("select", id=tab)
            state = ask("probe")["agent"]
            assert state["draft"] == "Page one question" and state["passage"] == passage, state
            ask("agent-context", prepare="Research instructions")
            assert ask("probe")["agent"]["draft"] == "Page one question\n\nResearch instructions"
            assert log.read_text().count('"session/prompt"') == before
            checks.append("Opt-in tab drafts restore words and excerpts; task preparation appends without prompting")
            ask("agent-context", action="pin", on=True)
            ask("select", id=other_tab)
            assert ask("probe")["agent"]["draft"].startswith("Page one question")
            ask("agent-context", action="pin", on=False)
            assert ask("probe")["agent"]["draft"] == "Page two question"
            ask("agent-context", drafts=False)
            ask("select", id=tab)
            assert ask("probe")["agent"]["draft"] == "Page two question"
            checks.append("Pinned chat keeps its draft; unpin restores the current tab and disabling preserves current words")
            ask("agent-context", drafts=True)
            assert ask("probe")["agent"]["draft"].startswith("Page one question")
            ask("agent-context", draft="Tab one follow-up")
            ask("select", id=other_tab)
            ask("agent-context", draft="Tab two follow-up")
            ask("select", id=tab)
            ask("ui", ask="QUESTION")
            until(lambda: ask("probe")["agent"]["taskState"] == "Needs your answer")
            ask("select", id=other_tab)
            ask("agent-context", prepare="Do not put a task into an answer")
            assert ask("probe")["agent"]["draft"] == ""
            ask("agent-context", draft="Use the original source")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            assert ask("probe")["agent"]["draft"] == "Tab two follow-up"
            checks.append("A pending agent question keeps its answer field across tab switches, then restores the tab draft")
            ask("select", id=tab)
            ask("agent-context", draft="Pinned tab question", action="pin", on=True)
            ask("select", id=other_tab)
            ask("ui", chat="none")
            until(lambda: ask("probe")["agent"]["phase"] == "")
            assert ask("probe")["agent"]["draft"] == "Tab two follow-up"
            checks.append("Starting a new chat releases the old pin and restores the current tab draft")

            # Per-tab conversation mode restores chats locally. Starting a
            # follow-up loads the matching ACP session, even after rapid switches.
            ask("agent-context", tabChats=True, draft="TAB TWO")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            two = ask("probe")["agent"]["chatID"]
            ask("select", id=tab)
            assert not ask("probe")["agent"]["chatID"]
            ask("agent-context", draft="TAB ONE")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            one = ask("probe")["agent"]["chatID"]
            assert one and two and one != two
            ask("agent-context", draft="One draft")
            before = log.read_text().count('"session/prompt"')
            for destination, chat in [(other_tab, two), (tab, one), (other_tab, two)]:
                ask("select", id=destination)
                state = ask("probe")["agent"]
                assert state["chatID"] == chat and not state["waitingForTab"], state
                assert state["draft"] == ("One draft" if chat == one else ""), state
            assert log.read_text().count('"session/prompt"') == before
            ask("agent-context", draft="TAB TWO AGAIN")
            ask("agent-context", action="send")
            until(lambda: '"TAB TWO AGAIN"' in log.read_text() and ask("probe")["agent"]["taskState"] == "Finished")
            sessions = {r["params"]["prompt"][-1].get("text"): r["params"]["sessionId"]
                        for r in map(json.loads, log.read_text().splitlines()) if r.get("method") == "session/prompt"}
            assert sessions["TAB TWO AGAIN"] == sessions["TAB TWO"] != sessions["TAB ONE"]
            checks.append("Separate tab chats restore their own transcript, draft and ACP session, with no prompt on switch")
            ask("agent-context", draft="WAIT FOR TAB")
            ask("agent-context", action="send")
            until(lambda: log.with_suffix(".waiting").exists())
            ask("select", id=tab)
            assert ask("probe")["agent"]["waitingForTab"]
            blocked = tool("read", {"page": "active"})
            assert "switched tabs" in json.dumps(blocked), blocked
            log.with_suffix(".release").touch()
            until(lambda: ask("probe")["agent"]["chatID"] == one)
            assert ask("probe")["agent"]["draft"] == "One draft"
            checks.append("A running turn finishes on its original tab before automatic switching, and cannot follow the active page")
            ask("select", id=other_tab)
            ask("agent-context", action="pin", on=True)
            ask("select", id=tab)
            assert ask("probe")["agent"]["chatID"] == two
            ask("agent-context", action="pin", on=False)
            assert ask("probe")["agent"]["chatID"] == one
            ask("agent-context", draft="QUESTION")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Needs your answer")
            ask("agent-context", draft="Answer on the original tab")
            ask("select", id=other_tab)
            state = ask("probe")["agent"]
            assert state["chatID"] == one and state["waitingForTab"] and not state["draft"], state
            ask("select", id=tab)
            assert ask("probe")["agent"]["draft"] == "Answer on the original tab"
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            ask("agent-context", draft="STALL")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["pendingTools"] == 1)
            ask("agent-context", draft="Queued on tab one")
            ask("agent-context", action="send")
            ask("agent-context", draft="Original draft")
            ask("agent-context", action="editQueue")
            ask("select", id=other_tab)
            state = ask("probe")["agent"]
            assert state["waitingForTab"] and state["draft"] == "Queued on tab one", state
            ask("agent-context", action="cancelEdit")
            assert ask("probe")["agent"]["draft"] == ""
            ask("agent-context", draft="Do not queue here")
            ask("agent-context", action="send")
            state = ask("probe")["agent"]
            assert state["draft"] == "Do not queue here" and state["queue"] == 1 and state["chatID"] == one, state
            ask("select", id=tab)
            assert ask("probe")["agent"]["draft"] == "Original draft"
            ask("ui", reconnect=True)
            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("ui", ask="CONTINUE TAB ONE")
            until(lambda: '"Queued on tab one"' in log.read_text() and ask("probe")["agent"]["taskState"] == "Finished")
            assert '"Do not queue here"' not in log.read_text()
            ask("select", id=other_tab)
            state = ask("probe")["agent"]
            assert state["chatID"] == two and state["draft"] == "Do not queue here", state
            ask("agent-context", tabChats=False)
            ask("select", id=tab)
            assert ask("probe")["agent"]["chatID"] == two
            checks.append("Pins, questions, queue edits and live work survive tab changes, and Shared carries the current chat")

            ask("agent-context", drafts=False, draft="Unsent words stay here")
            ask("ui", agentfull=True, agentenabled=False)
            state = ask("probe")["agent"]
            assert not state["enabled"] and not state["shown"] and not state["full"] and not state["connected"], state
            assert state["draft"] == "Unsent words stay here"
            before = len(log.read_text().splitlines())
            ask("agent-context", action="send")
            time.sleep(0.3)
            assert len(log.read_text().splitlines()) == before
            assert ask("probe")["agent"]["draft"] == "Unsent words stay here"
            # An explicit opening still enables graff again.
            ask("press", code=41, chars=";", mods=["cmd"])
            until(lambda: ask("probe")["agent"]["connected"])
            assert ask("probe")["agent"]["enabled"]
            ask("agent-context", draft="AFTER RE-ENABLE")
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            checks.append("Disabling graff closes both modes, preserves the draft and prevents sends; explicit opening enables it again")

            before = len([r for r in map(json.loads, log.read_text().splitlines()) if r.get("method") == "session/prompt"])
            # Send and disable in one main-thread action, before the page's
            # asynchronous preparation can finish. Reopening must not send it.
            ask("ui", ask="DO NOT SEND AFTER DISABLE", agentenabled=False)
            time.sleep(0.3)
            assert not ask("probe")["agent"]["connected"]
            ask("ui", agent=True)
            until(lambda: ask("probe")["agent"]["connected"])
            time.sleep(0.3)
            after = len([r for r in map(json.loads, log.read_text().splitlines()) if r.get("method") == "session/prompt"])
            assert after == before, "A late page preparation revived a stopped prompt"
            checks.append("Late page preparation cannot restart graff or send into a later conversation after disabling it")
            def sessions():
                return [r for r in map(json.loads, log.read_text().splitlines())
                        if r.get("method") in ("session/new", "session/load")]

            before = len(sessions())
            for name in ("design", "project"):
                assert ask("agent-context", action="toggle-mcp", server=name, on=True)["pending"]
            assert len(sessions()) == before, "Changing servers interrupted the live conversation"
            ask("ui", reconnect=True)
            until(lambda: len(sessions()) > before and ask("probe")["agent"]["phase"] == "")
            session = sessions()[-1]
            assert session["method"] == "session/load"
            expected = [
                {"type": "http", "name": "design", "url": "https://design.example.test/mcp", "headers": []},
                {"name": "project", "command": "/example path/server", "args": ["--workspace", "team notes"], "env": []},
            ]
            assert session["params"]["mcpServers"][1:] == expected
            assert not ask("agent-context", action="toggle-mcp", server="project", on=True)["pending"]
            assert ask("agent-context", action="toggle-mcp", server="project", on=False)["pending"]
            before = len(sessions())
            ask("ui", chat="none")
            until(lambda: len(sessions()) > before and ask("probe")["agent"]["phase"] == "")
            session = sessions()[-1]
            assert session["method"] == "session/new"
            assert session["params"]["mcpServers"][1:] == expected[:1]
            for filename in ["Agent/mcp.json", "Agent/.mcp.json"]:
                assert set(json.loads((profile / filename).read_text())["mcpServers"]) == {"browse"}
            checks.append("Optional MCP servers reach restored and new chats individually, without changing shared configuration")
            check_comparison(ask, until, log)
            checks.append("A shared comparison sends only selected pages and requires review after navigation")
            for check in checks:
                print("PASS", check)
        finally:
            for tab in opened:
                try:
                    ask("close", id=tab)
                except (OSError, AssertionError):
                    pass
            found = subprocess.run(["lsof", "-t", str(socket_path)], capture_output=True, text=True)
            for pid in set(found.stdout.split()):
                executable = subprocess.check_output(["ps", "-p", pid, "-ww", "-o", "comm="], text=True).strip()
                if executable == str(APP / "Contents/MacOS/Browse"):
                    os.kill(int(pid), signal.SIGTERM)
            subprocess.run(["defaults", "delete", suite], capture_output=True)
            time.sleep(0.3)
            shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    if "acp" in sys.argv:
        mock_agent()
    else:
        run_checks()
