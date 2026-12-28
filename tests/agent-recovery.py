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
    billing = "BROWSE_AGENT_REQUIRE_LOGIN" in os.environ
    payer = next((name for name in ("browser", "funded", "personal", "finance", "second")
                  if os.environ.get("CODEGRAFF_API_KEY") == "cg_sk_offline_" + name), None)
    picker = log.with_suffix(".picker")
    tier = "default"
    question = None
    cancellable = None
    session = None
    for line in sys.stdin:
        request = json.loads(line)
        method = request.get("method")
        if method in ("session/new", "session/load"):
            # Associate each worker's advertised tools with its synthetic session.
            request["mockSession"] = request["params"].get("sessionId", "test-" + uuid.uuid4().hex)
        with log.open("a") as output:
            output.write(json.dumps({**request, "payer": payer} if billing else request) + "\n")
        result = {}
        if picker.exists() and picker.read_text() == method:
            deadline = time.monotonic() + 10
            while not log.with_suffix(".resume").exists():
                assert time.monotonic() < deadline, "Picker test did not resume"
                time.sleep(0.02)

        def update(value):
            print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": session, "update": value}}), flush=True)

        if method in ("session/new", "session/load"):
            if method == "session/load" and log.with_suffix(".expired").exists():
                log.with_suffix(".expired").unlink()
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {
                    "code": -32000, "message": "Sign in again (graff login chatgpt-new)"}}), flush=True)
                continue
            if billing:
                if not payer:
                    print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {
                        "code": -32001, "message": "Authentication required — graff login"}}), flush=True)
                    continue
            session = request["mockSession"]
            result = {"sessionId": session, "configOptions": [{
                "id": "thought_level", "category": "thought_level", "type": "select",
                "currentValue": "medium", "options": [{"value": "medium", "name": "Medium"}]}]}
            if picker.exists():
                result["configOptions"][0]["options"].append({"value": "high", "name": "High"})
        elif method == "graff/models":
            provider = "codegraff" if billing else "codex" if log.with_suffix(".summaries").exists() else "test"
            result = {"models": [{"provider": provider, "name": "research", "authenticated": True}],
                      "current": {"provider": provider, "model": "research"}}
            if picker.exists():
                result["models"][0].update(effortLevels=["medium", "high"], fastSupported=True, ultrafastSupported=True)
                result["current"]["serviceTier"] = tier
        elif method == "session/prompt":
            words = request["params"]["prompt"][-1].get("text", "")
            if billing:
                error = None
                if words == "REPORT" and payer == "personal":
                    error = {"message": "The current CodeGraff account is out of credits or billing allowance."}
                elif words == "LIMIT":
                    error = {"message": "Payment required", "data": {"detail": {
                        "provider": "codegraff", "code": "key_budget_exceeded", "http_status": 402}}}
                elif words == "RESTRICTED":
                    error = {"message": "Access to this model was denied (403)."}
                elif words == "REVOKED":
                    error = {"message": "Authentication required", "data": {
                        "provider": "codegraff", "kind": "api_key_rejected"}}
                if error:
                    print(json.dumps({"id": request["id"], "jsonrpc": "2.0",
                                      "error": dict(error, code=-32603)}), flush=True)
                    continue
            if picker.exists() and words == "/fast ultrafast":
                tier = "ultrafast"
            if words == "QUESTION":
                question = request["id"]
                update({"sessionUpdate": "gui_ask_user", "question": "Which source should I use?", "input": {"options": ["First", "Second"]}})
                continue
            if words == "SHARING LIMIT":
                error = {"code": -32603, "message": "OpenAI is out of credits or billing allowance. "
                         "(insufficient_quota subscription_sharing_usage_limit_exceeded)"}
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
                continue
            if words == "FAILED":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {"code": -32001, "message": "Test connection interrupted"}}), flush=True)
                continue
            if words in ("EXPIRED", "REAUTH", "KEY REJECTED"):
                error = {"code": -32000, "message": "ChatGPT plan (new sign-in) sign-in has expired: sign in again (graff login chatgpt-new)"}
                if words == "REAUTH":
                    error.update(message="Authentication required", data={
                        "kind": "reauth_required", "provider": "chatgpt-new",
                        "login": {"command": "ignored", "args": ["do-not-run"]}})
                elif words == "KEY REJECTED":
                    error.update(message="Authentication required", data={"kind": "api_key_rejected", "provider": "openai"})
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
                continue
            if words == "STOPPED":
                print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {"stopReason": "cancelled"}}), flush=True)
                continue
            if words == "CRASH":
                sys.exit(2)
            if words == "FORGET":
                log.with_suffix(".forget").touch()
            if words in ("FIRST STREAM", "SECOND STREAM"):
                update({"sessionUpdate": "agent_message_chunk", "content": {
                    "type": "text", "text": "First stream" if words == "FIRST STREAM" else "Second stream"}})
                if words == "SECOND STREAM":
                    cancellable = request["id"]
                    continue
                deadline = time.monotonic() + 45
                while not log.with_suffix(".release").exists():
                    assert time.monotonic() < deadline, "First stream was never released"
                    time.sleep(0.025)
            if words == "WAIT FOR TAB":
                log.with_suffix(".waiting").touch()
                deadline = time.monotonic() + 10
                while not log.with_suffix(".release").exists() and time.monotonic() < deadline:
                    time.sleep(0.025)
            if words == "STALL":
                update({"sessionUpdate": "tool_call", "toolCallId": "waiting-" + uuid.uuid4().hex[:8],
                        "title": "Waiting for researcher", "kind": "other", "status": "in_progress"})
                continue  # Ignore cancellation too: reconnect must replace this process.
            if words.endswith(("Build a violet storefront", "Make this one jade", "Show an ordinary HTML example")):
                cart = """<section id="cart">
                    <button id="buy" style="position:fixed;left:40px;top:60px;width:200px;height:50px"
                            value="private-cart-value" onclick="this.id='activated'">Buy</button>
                    <button id="other">Buy</button>
                    <button id="sold" disabled style="position:fixed;left:260px;top:60px;width:160px;height:50px">Sold out</button>
                </section>"""
                if words.endswith("Make this one jade") and "button#buy:nth-of-type(1)" in words:
                    cart = cart.replace('id="buy" style="', 'id="buy" style="background:#00a86b;')
                chunks = ("```html\n<!doctype html><html><body>", f"<h1>Violet</h1>{cart}", "</body></html>\n```")
            elif words.endswith("Truncate the storefront"):
                chunks = ("```html\n<html><body>Unfinished",)
            elif words.endswith("Make a poster"):
                path = Path.cwd() / "poster.html"
                assert path.parent.name == "Agent" and path.parent.parent.name.startswith("browse (agent-recovery-")
                path.write_text("<html><body>Sunday ride</body></html>")
                update({"sessionUpdate": "tool_call", "toolCallId": "poster", "kind": "edit",
                        "title": "poster.html", "rawInput": {"path": str(path)}, "status": "completed"})
                chunks = ("The poster is ready.",)
            elif words == "Reuse the scratch file":
                Path("poster.html").write_text("<html><body>Different poster</body></html>")
                chunks = ("Finished.",)
            elif words in ("Make interactive guides", "Make another guide"):
                # Current clients may receive both representations of one
                # result. Older saved chats only have the Markdown marker.
                more = words == "Make another guide"
                forms = [("e", "metadata")] if more else [
                    ("a", "metadata"), ("b", "legacy"), ("c", "both"), ("d", "failed")]
                for index, (key, form) in enumerate(forms, 1):
                    # Graff can restart the call counter on every prompt.
                    call = f"call-{index}"
                    path = log.with_name("views") / (key * 32 + ".html")
                    path.write_text(f"<h1>Guide {key}</h1>")
                    update({"sessionUpdate": "tool_call", "toolCallId": call, "kind": "other",
                            "title": "render_html", "status": "in_progress"})
                    result = {"sessionUpdate": "tool_call_update", "toolCallId": call,
                              "status": "failed" if form == "failed" else "completed"}
                    if form != "legacy":
                        result["_meta"] = {"graff/view": {"kind": "html", "id": path.stem, "path": str(path)}}
                    if form != "metadata":
                        result["content"] = [{"type": "content", "content": {
                            "type": "text", "text": f"[Rendered view]({path}) — saved."}}]
                    update(result)
                    if form == "both":
                        update(result)
                chunks = ("The new guide is ready." if more else "The guides are ready.",)
            elif words == "FIRST STREAM":
                chunks = (" complete.",)
            elif words.startswith("Which plan is listed at http://127.0.0.1:"):
                link = words.split()[-1]
                source = link.rsplit("/", 1)[0] + "/a#:~:text=Amber%20plan"
                chunks = (f"The [plans page]({link}) lists the amber plan. [Amber]({source})",)
            else:
                chunks = ("Finished.",)
            for chunk in chunks:
                update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": chunk}})
            if words == "Make another guide":
                update({"sessionUpdate": "plan", "entries": [{"content": "Save guide", "status": "completed"}]})
            result = {"stopReason": "end_turn"}
        elif method == "session/cancel" and cancellable is not None:
            assert request["params"]["sessionId"] == session
            print(json.dumps({"jsonrpc": "2.0", "id": cancellable, "result": {"stopReason": "cancelled"}}), flush=True)
            cancellable = None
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


def call_tool(config, name, arguments):
    assert config["url"].startswith("http://127.0.0.1:")
    payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                          "params": {"name": name, "arguments": arguments}}).encode()
    req = urllib.request.Request(config["url"], data=payload, headers={
        **config["headers"], "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as response:
        reply = json.load(response)
    assert "error" not in reply, reply
    return reply


def session_tool(log, session, name, **arguments):
    records = map(json.loads, reversed(log.read_text().split("\n")[:-1]))
    descriptor = next(r["params"]["mcpServers"][0] for r in records if r.get("mockSession") == session)
    assert descriptor["name"] == "browse"
    config = {"url": descriptor["url"], "headers": {h["name"]: h["value"] for h in descriptor["headers"]}}
    return call_tool(config, name, arguments)["result"]


def mock_login():
    log = Path(os.environ["BROWSE_AGENT_TEST_LOG"])
    with log.with_suffix(".login").open("a") as output:
        output.write(json.dumps(sys.argv[1:]) + "\n")
    if log.with_suffix(".wait").exists():
        time.sleep(8)
    if log.with_suffix(".grant").exists():
        print("✓ signed in to ChatGPT as test; plan usage is on.")
    else:
        print("✓ signed in to ChatGPT as test, but plan usage was not allowed.")


def check_sign_in(ask, until, log, chat_tab, login_tab):
    def state():
        return ask("probe")["agent"]

    ask("ui", ask="KEY REJECTED")
    until(lambda: state()["taskState"] == "Interrupted")
    assert state()["signInTarget"] == ""
    ask("ui", ask="EXPIRED")
    until(lambda: state()["taskState"] == "Sign in to ChatGPT")
    assert state()["signInTarget"] == "chatGPT"
    chat = state()["chatID"]
    ask("ui", chat="none")
    until(lambda: not state()["chatID"] and state()["phase"] == "")
    ask("ui", chat="0")
    until(lambda: state()["chatID"] == chat and state()["signInTarget"] == "chatGPT")
    sessions = log.read_text().count('"session/new"')
    log.with_suffix(".expired").touch()
    ask("ui", reconnect=True)
    until(lambda: not log.with_suffix(".expired").exists() and state()["phase"] == "Signed out")
    assert state()["signInTarget"] == "chatGPT" and log.read_text().count('"session/new"') == sessions
    ask("ui", reconnect=True)
    until(lambda: state()["taskState"] == "Ready to help")

    ask("ui", ask="REAUTH")
    until(lambda: state()["signInTarget"] == "chatGPT")
    ask("agent-context", draft="Keep this draft")
    before = log.read_text().count('"session/prompt"')
    attempts = log.with_suffix(".login")
    log.with_suffix(".wait").touch()
    ask("agent-context", tabChats=True)
    ask("ui", agentSignIn=True)
    until(lambda: attempts.exists() and state()["signingIn"])
    ask("select", id=login_tab)
    assert state()["chatID"] != chat and not state()["signingIn"]
    ask("select", id=chat_tab)
    assert state()["chatID"] == chat
    assert state()["signingIn"] and state()["draft"] == "Keep this draft"
    ask("agent-context", tabChats=False)
    ask("ui", cancelAgentSignIn=True)
    log.with_suffix(".wait").unlink()
    assert state()["signInTarget"] == "chatGPT" and not state()["signingIn"]
    ask("ui", agentSignIn=True)
    until(lambda: state()["loginFailed"])
    assert state()["signInTarget"] == "chatGPT"
    log.with_suffix(".grant").touch()
    ask("ui", agentSignIn=True)
    until(lambda: state()["taskState"] == "Ready to help")
    assert [json.loads(line) for line in attempts.read_text().splitlines()] == [["login", "chatgpt-new"]] * 3
    assert state()["chatID"] == chat and state()["draft"] == "Keep this draft"
    assert log.read_text().count('"session/prompt"') == before
    records = [json.loads(line) for line in log.read_text().splitlines()]
    loaded = [r["params"]["sessionId"] for r in records if r.get("method") == "session/load"]
    sent = [r["params"]["sessionId"] for r in records if r.get("method") == "session/prompt"]
    assert loaded[-1] == sent[-1]
    ask("agent-context", draft="")


def mock_nano():
    # CodeGraff's bridge receives a minimal environment. Keep this fixture's
    # state beside the test executable rather than in the user's app folders.
    catalog = Path(__file__).with_name("local-model.json")
    calls = Path(__file__).with_name("local-calls.jsonl")
    chat = str(uuid.uuid4())
    for line in sys.stdin:
        request = json.loads(line)
        if "id" not in request:
            continue
        if request["method"] == "initialize":
            result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                      "serverInfo": {"name": "fixture", "version": "1"}}
        else:
            assert request["method"] == "tools/call"
            params = request["params"]
            tool, args = params["name"], params["arguments"]
            with calls.open("a") as output:
                output.write(json.dumps(params) + "\n")
            if tool == "list_models":
                assert args["harness"] == "graff"
                rows = [{"id": "test/research", "label": "Other provider"}]
                if catalog.exists():
                    rows.append(json.loads(catalog.read_text()))
                data = {"harness": "graff", "models": rows}
            elif tool == "create_chat":
                assert args["harness"] == "graff" and args["model"] == "nanoattention/flint"
                assert args["wait"] is False and args["title"]
                data = {"harness": "graff", "model": args["model"], "chatId": chat}
            else:
                assert tool == "wait_for_turn" and args["chat"] == chat
                data = {"chatId": chat, "turn": {"outcome": "completed",
                        "replies": [{"role": "assistant", "text": "The local color is jade."}]}}
            result = {"isError": False, "structuredContent": data}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)


def check_nano(ask, until, log):
    def state():
        return ask("probe")["agent"]

    def send(words):
        ask("agent-context", draft=words, withPage=False)
        ask("agent-context", action="send")

    def prompts():
        return [call["arguments"]["prompt"] for call in map(json.loads, calls.read_text().splitlines())
                if call["name"] == "create_chat"]

    model = "nanoattention/flint"
    catalog = log.with_name("local-model.json")
    calls = log.with_name("local-calls.jsonl")
    before = log.read_text().count('"session/prompt"')
    assert not state()["nanoModel"] and not calls.exists(), "CodeGraff contacted before opt-in"
    catalog.write_text(json.dumps({"id": model, "label": "Flint"}))
    ask("agent-context", action="nano-refresh", nanoEnabled=True)
    until(lambda: state()["nanoModels"] == [model])
    ask("agent-context", action="nano-choose", model=model)
    until(lambda: state()["nanoModel"] == model and state()["phase"] == "")
    send("Choose a local color")
    until(lambda: state()["taskState"] == "Finished")
    first, = prompts()
    assert "Choose a local color" in first

    saved = state()["chatID"]
    assert saved
    ask("ui", chat="none")
    until(lambda: not state()["chatID"] and state()["phase"] == "")
    ask("ui", chat="0")
    until(lambda: state()["chatID"] == saved and state()["phase"] == "")
    assert state()["nanoModel"] == model
    send("Repeat that color")
    until(lambda: state()["taskState"] == "Finished")
    first, second = prompts()
    assert "Repeat that color" in second and "The local color is jade." in second

    # The model can stop between opening the picker and sending. Recheck
    # before creating a chat, without sending anything to the regular agent.
    catalog.unlink()
    send("Keep this follow-up local")
    until(lambda: state()["taskState"] == "Interrupted")
    assert prompts() == [first, second]
    assert log.read_text().count('"session/prompt"') == before
    ask("agent-context", action="nano-leave")
    until(lambda: not state()["nanoModel"] and state()["phase"] == "")
    ask("agent-context", nanoEnabled=False)
    ask("ui", chat="none")
    until(lambda: state()["connected"] and state()["phase"] == "")
    send("Use the regular agent")
    until(lambda: state()["taskState"] == "Finished")
    assert log.read_text().count('"session/prompt"') == before + 1
    assert "Keep this follow-up local" not in log.read_text()
    ask("ui", chat="none")
    until(lambda: state()["connected"] and state()["phase"] == "")


def check_frontend(ask, until, prompts):
    def state():
        return ask("probe")["agent"]

    def send(words, building=True):
        before = len(prompts())
        ask("agent-context", draft=words)
        ask("agent-context", action="send")
        until(lambda: len(prompts()) > before and state()["taskState"] == "Finished")
        blocks, = prompts()[before:]
        text = blocks[-1]["text"]
        if building:
            assert "self-contained HTML" in text and text.endswith(words)
            assert not any(b["type"] == "resource" for b in blocks), "The active tab leaked into the preview"
        else:
            assert text == words
        return state()

    before = len(prompts())
    first = "Build a violet storefront"
    ask("agent-context", draft=first, withPage=True)
    ask("agent-context", action="frontend")
    assert not state()["frontend"], "Frontend previews must be off by default"
    ask("agent-context", frontends=True)
    ask("agent-context", action="frontend")
    opened = state()
    assert opened["frontend"] and opened["full"] and opened["withPage"] and not opened["frontendHTML"]
    assert opened["draft"] == first and len(prompts()) == before

    # Use a real WebKit click inside the sandboxed frame. The button sits
    # 60 points below the preview toolbar, on the left at this window size.
    ask("resize", width=1200.0, height=760.0, steps=2)
    assert "<h1>Violet</h1>" in send(first)["frontendHTML"]
    change = "Make this one jade"
    before = len(prompts())
    ask("agent-context", draft=change)
    ask("agent-context", action="pick-element")
    assert state()["pickingElement"]
    ask("agent-context", action="send")
    assert state()["draft"] == change and len(prompts()) == before
    ask("press", code=53, chars="\x1b")
    assert not state()["pickingElement"] and not state()["selectedElement"]

    def click_button(x=140.0):
        hit = ask("hit", x=x, y=234.0, click=True)
        assert hit["view"] == "WKWebView", hit

    def pick_button(x=140.0):
        ask("agent-context", action="pick-element")
        assert state()["pickingElement"]
        time.sleep(0.2)  # Let the isolated frame receive the picker update.
        click_button(x)
        selected = state()
        assert not selected["pickingElement"] and selected["selectedElement"], selected
        return selected["selectedElement"]

    assert "button#sold" in pick_button(330.0), "Disabled controls should still be selectable"
    target = pick_button()
    assert "button#buy:nth-of-type(1)" in target, target
    ask("agent-context", action="parent-element")
    assert state()["selectedElement"].endswith("section#cart")
    ask("agent-context", action="clear-element")
    assert not state()["selectedElement"]
    # Switch to the centered 390px phone preview and point at the same control.
    ask("hit", x=70.0, y=126.0, click=True)
    assert pick_button(334.0) == target, "Picking activated the button or changed the page"
    assert state()["draft"] == change and len(prompts()) == before
    ask("press", code=7, chars="x")
    assert "x" in state()["draft"], "Selection should focus the editor"

    revised = send(change)["frontendHTML"]
    text = prompts()[-1][-1]["text"]
    assert target in text and "390 CSS pixels" in text, text
    assert "private-cart-value" not in text and "onclick" not in text
    assert 'id="buy" style="background:#00a86b;' in revised and '<button id="other">Buy</button>' in revised
    assert not state()["selectedElement"] and not state()["pickingElement"]

    # An ordinary click must still run the page's own onclick in the revision.
    time.sleep(0.5)
    ask("hit", x=32.0, y=126.0, click=True)
    click_button()
    assert "button#activated" in pick_button()
    ask("agent-context", action="clear-element")
    broken = send("Truncate the storefront")
    assert target not in prompts()[-1][-1]["text"]
    assert broken["frontendMissing"] and broken["frontendHTML"] == revised
    ask("agent-context", action="close-frontend")
    assert not state()["frontend"]
    ask("agent-context", action="frontend")
    assert state()["frontendHTML"] == revised

    # Ordinary replies can contain a valid HTML fence too. Only an explicit
    # builder prompt may change the preview recovered from this conversation.
    ask("agent-context", frontends=False)
    assert not state()["frontend"]
    assert not send("Show an ordinary HTML example", building=False)["frontendHTML"]
    ask("agent-context", frontends=True)
    ask("agent-context", action="frontend")
    assert state()["frontendHTML"] == revised

    # Some agents write the page and only return a report. Keep a snapshot
    # even if an unrelated turn later reuses the same file.
    poster = send("Make a poster")
    assert not poster["frontendMissing"] and poster["frontendHTML"] == "<html><body>Sunday ride</body></html>"
    ask("agent-context", action="inline-visual")
    assert not state()["requestsPage"]
    assert send("Explain the palette", building=False)["frontendHTML"] == poster["frontendHTML"]
    ask("agent-context", action="design-next")
    assert state()["requestsPage"]
    explanation = send("Ask me which color to use")
    assert not explanation["frontendMissing"] and not explanation["requestsPage"]
    assert send("Which one do you recommend?", building=False)["frontendHTML"] == poster["frontendHTML"]
    ask("agent-context", frontends=False)
    send("Reuse the scratch file", building=False)
    guides = send("Make interactive guides", building=False)
    expected = [key * 32 for key in "abc"]
    assert guides["artifacts"] == expected and not guides["frontend"]
    assert guides["full"] and guides["inlineArtifact"] == expected[-1], "A failed tool displaced the last saved guide"
    guides = send("Make another guide", building=False)
    expected.append("e" * 32)
    assert guides["artifacts"] == expected
    assert guides["full"] and guides["inlineArtifact"] == expected[-1], "The follow-up should replace the inline guide"
    assert guides["visibleReplies"][-1] == "The new guide is ready."
    ask("agent-context", frontends=True)

    # New conversations start clean. A restored chat shows its latest
    # saved guide, while the separate design editor stays closed.
    previous = state()["chatID"]
    before = len(prompts())
    ask("ui", chat="none")
    until(lambda: state()["phase"] == "")
    empty = state()
    assert empty["full"] and not empty["frontend"] and not empty["artifacts"] and not empty["inlineArtifact"]
    ask("agent-context", action="frontend")
    assert state()["frontend"] and not state()["frontendHTML"]
    ask("ui", chat="0")
    until(lambda: state()["chatID"] == previous and state()["phase"] == "")
    guides = state()
    assert not guides["frontend"] and guides["artifacts"] == expected
    assert guides["full"] and guides["inlineArtifact"] == expected[-1]
    assert guides["visibleReplies"][-1] == "The new guide is ready."
    # Measure the real WebKit surface at laptop width. Escape should return
    # to the same instance, with no second request or change to the draft.
    ask("resize", width=1200.0, height=800.0, steps=2)
    ask("agent-context", draft="Keep my filter")
    until(lambda: ask("probe").get("previewFrame", [0, 0, 0])[2] >= 800)
    time.sleep(0.35)
    inline = ask("probe")
    x, y, width, height = inline["previewFrame"]
    assert 800 <= width <= 850 and height >= 350, inline["previewFrame"]
    ask("hit", x=x + width - 20, y=y + 20, click=True)
    until(lambda: ask("probe").get("previewFrame", [0, 0, 0])[2] >= 960)
    expanded = ask("probe")
    assert expanded["previewInstance"] == inline["previewInstance"]
    ask("press", code=7, chars="x")
    ask("press", code=53, chars="\x1b")
    until(lambda: abs(ask("probe").get("previewFrame", [0, 0, 0])[2] - width) <= 1)
    closed = ask("probe")
    assert closed["previewInstance"] == inline["previewInstance"]
    assert closed["agent"]["draft"] == "Keep my filter" and len(prompts()) == before
    ask("agent-context", draft="")
    ask("agent-context", action="frontend")
    design = state()
    assert design["frontendHTML"] == poster["frontendHTML"] and len(prompts()) == before
    assert design["full"] and design["frontend"] and not design["inlineArtifact"], "The design takes the preview slot"
    ask("agent-context", frontends=False)
    assert state()["inlineArtifact"] == expected[-1]
    ask("ui", agentfull=False)
    assert not state()["inlineArtifact"], "The sidebar keeps compact preview buttons"


def check_chat_links(ask, until, prompts, origin):
    # Switching to a source tab would also switch the conversation and draft.
    ask("ui", agent=True, agentfull=True)
    link = origin + "/plans"
    ask("agent-context", tabChats=True, draft=f"Which plan is listed at {link}")
    expected = len(prompts()) + 1
    ask("agent-context", action="send")
    until(lambda: len(prompts()) >= expected and ask("probe")["agent"]["taskState"] == "Finished")
    draft = "What did the other source say?"
    ask("agent-context", draft=draft)
    original = ask("probe")["agent"]
    assert original["chatID"] and original["entries"]
    tabs = ask("tabs")["tabs"]
    owner = next((t["id"], t["url"]) for t in tabs if t["active"])

    def check_chat(preview, kept=False):
        probe = ask("probe")
        assert probe["talkOnStage"] and probe["peek"] == preview, probe["peek"]
        state = probe["agent"]
        assert state["chatID"] == original["chatID"] and state["entries"] == original["entries"]
        assert state["draft"] == draft, state
        current = ask("tabs")["tabs"]
        assert next((t["id"], t["url"]) for t in current if t["active"]) == owner
        assert len(current) == len(tabs) + int(kept)
        assert len(prompts()) == expected, "Reading a source sent another prompt"

    # Even a citation to an already open page should leave the chat in place.
    ask("resize", width=1200.0, height=760.0, steps=1)
    ask("agent-context", action="open-chat-link", url=origin + "/a#:~:text=Amber%20plan")
    until(lambda: ask("probe").get("peekFrame", [0])[0] > 400)
    check_chat(origin + "/a")

    # At the split threshold the chat is 440 pt wide. The framed layout
    # leaves the same 6 pt gap between panes and around the outside.
    ask("ui", sidebar=True, folded=False)
    until(lambda: ask("probe").get("peekRadius") == 14)
    ask("resize", width=1158.0, height=760.0, steps=1)
    split = ask("probe")
    x, y, width, height = split["peekFrame"]
    assert split["peekBottomOnly"] and x + width == 1158 - 6, split["peekFrame"]
    assert y == 52 + 46, "Source toolbar must align with the chat header"
    ask("resize", width=1157.0, height=760.0, steps=1)
    compact = ask("probe")
    assert compact["peekFrame"] == [x - 440 - 6, y, 919, height], compact["peekFrame"]
    assert compact["peekRadius"] == 14 and compact["peekBottomOnly"]
    check_chat(origin + "/a")
    ask("ui", sidebar=False)
    until(lambda: ask("probe").get("peekRadius") == 0)
    check_chat(origin + "/a")
    ask("press", code=53, chars="\x1b")
    check_chat("")

    # The hidden editor must not receive page keystrokes, even after Escape
    # previously put the caret back in the draft.
    ask("resize", width=740.0, height=690.0, steps=1)
    ask("agent-context", action="open-chat-link", url=link)
    until(lambda: ask("probe").get("peekFrame", [0, 0, 0])[2] > 700)
    ask("press", code=7, chars="x")
    check_chat(link)
    ask("press", code=33, chars="[", mods=["cmd"])
    check_chat("")

    ask("agent-context", action="open-chat-link", url=link)
    ask("press", code=13, chars="w", mods=["cmd"])
    check_chat("")

    ask("agent-context", action="open-chat-link", url=link)
    check_chat(link)
    ask("agent-context", action="keep-chat-link")
    until(lambda: any(t["view"] == link and t["title"] == "Plan /plans" and not t["loading"]
                      and not t["active"] for t in ask("tabs")["tabs"]))
    check_chat("", kept=True)
    ask("resize", width=1200.0, height=760.0, steps=1)
    ask("agent-context", tabChats=False, draft="")
    ask("ui", agentfull=False)


def check_page_context(ask, until, log, tool):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from threading import Thread

    pages = {"/a": "Amber plan", "/b": "The blue plan is billed monthly.", "/c": "Unselected copper plan",
             "/plans": "<button>Stay here</button><a href='/a'>Read the amber plan</a>"}

    class Site(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.path not in pages:
                return self.send_error(404)
            body = f"<title>Plan {self.path}</title><p>{pages[self.path]}</p><p>Unselected details</p>".encode()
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

        def wake_first():
            ask("select", id=first)
            until(lambda: any(t["id"] == first and not t["loading"] and t["view"] == origin + "/a"
                              for t in ask("tabs")["tabs"]))

        try:
            ask("ui", agentfull=False)
            ask("agent-context", drafts=False, tabChats=False, withPage=True)

            # The live preview follows WebKit automatically. The conversation
            # also needs a source for the destination after the page closes.
            opened = tool("open", {"url": origin + "/plans"})
            page = json.loads(opened["result"]["content"][0]["text"])["page"]
            entries = ask("probe")["agent"]["entries"]
            stayed = tool("click", {"page": page, "selector": "button"})
            assert not stayed["result"].get("isError"), stayed
            assert ask("probe")["agent"]["entries"] == entries
            followed = tool("click", {"page": page, "selector": "a"})
            assert json.loads(followed["result"]["content"][0]["text"])["url"] == origin + "/a"
            tool("close", {"page": page})
            assert ask("probe")["agent"]["entries"] == entries + 1, "Missing or duplicate link destination"

            first, second = arrive("/a"), arrive("/b")
            check_chat_links(ask, until, prompts, origin)
            check_frontend(ask, until, prompts)

            # A restored tab can appear in the @ picker before it has a web
            # view. Sending must neither wake it nor drop any part of the draft.
            assert ask("sleep", id=first)["asleep"]
            before = len(prompts())
            words = "Read the amber plan"
            ask("agent-context", action="attachments", id=first, draft=words, withPage=False)
            entries = ask("probe")["agent"]["entries"]
            ask("agent-context", action="send")
            state = ask("probe")["agent"]
            assert state["entries"] == entries, "A blocked draft should not leave a warning in chat history"
            assert state["draft"] == words and not state["withPage"] and not state["queue"], state
            assert state["images"] == state["mentionedTabs"] == state["mentionedHistory"] == 1, state
            assert next(t for t in ask("tabs")["tabs"] if t["id"] == first)["asleep"]
            assert len(prompts()) == before

            wake_first()
            ask("select", id=second)
            ask("agent-context", action="send")
            until(lambda: len(prompts()) > before and ask("probe")["agent"]["taskState"] == "Finished")
            blocks, = prompts()[before:]
            resource, = [b["resource"] for b in blocks if b["type"] == "resource"]
            assert resource["uri"] == origin + "/a" and pages["/a"] in resource["text"]
            assert any(b["type"] == "image" for b in blocks)
            assert "https://example.test/sample" in json.dumps(blocks) and words in json.dumps(blocks)

            # An explicit mention is still required when it duplicates the
            # current page. Recheck it after a turn in the queue.
            log.with_suffix(".waiting").unlink(missing_ok=True)
            log.with_suffix(".release").unlink(missing_ok=True)
            ask("agent-context", draft="WAIT FOR TAB")
            ask("agent-context", action="send")
            until(lambda: log.with_suffix(".waiting").exists())
            before = len(prompts())
            ask("select", id=first)
            ask("agent-context", action="attachments", id=first, draft="Queued amber plan", withPage=True)
            ask("agent-context", action="send")
            assert ask("probe")["agent"]["queue"] == 1
            ask("select", id=second)
            assert ask("sleep", id=first)["asleep"]
            log.with_suffix(".release").touch()
            until(lambda: ask("probe")["agent"]["queueHeld"])
            assert ask("probe")["agent"]["queue"] == 1 and len(prompts()) == before
            wake_first()
            ask("select", id=second)
            ask("agent-context", action="resumeQueue", withPage=False)
            until(lambda: len(prompts()) > before and ask("probe")["agent"]["taskState"] == "Finished")
            blocks, = prompts()[before:]
            resource, = [b["resource"] for b in blocks if b["type"] == "resource"]
            assert resource["uri"] == origin + "/a" and pages["/a"] in resource["text"]
            assert "Queued amber plan" in json.dumps(blocks) and any(b["type"] == "image" for b in blocks)

            # The toolbar gets the actual DOM selection. A one-click action
            # must leave a different draft alone and respect page exclusion.
            before = len(prompts())
            ask("eval", id=second, js="""(() => {
                const p = document.querySelector('p');
                getSelection().selectAllChildren(p);
                p.dispatchEvent(new MouseEvent('mouseup', {bubbles:true}));
            })()""")
            until(lambda: ask("probe")["selectionReady"])
            ask("agent-context", draft="Keep these notes")
            ask("agent-context", action="explain")
            assert ask("probe")["agent"]["draft"] == "Keep these notes" and len(prompts()) == before
            ask("agent-context", draft="")
            ask("agent-context", action="explain")
            until(lambda: len(prompts()) > before and ask("probe")["agent"]["taskState"] == "Finished")
            blocks, = prompts()[before:]
            resource, = [b["resource"] for b in blocks if b["type"] == "resource"]
            assert resource["uri"] == origin + "/b" and resource["text"] == pages["/b"]
            assert "Unselected details" not in json.dumps(blocks)

            # The same URL in a different tab must not steal the source link.
            # Find stays local to that page, without another prompt.
            duplicate = arrive("/b")
            assert duplicate != second
            count = len(ask("tabs")["tabs"])
            ask("agent-context", action="open-passage")
            until(lambda: ask("probe")["findMatches"] == 1)
            tabs = ask("tabs")["tabs"]
            assert len(tabs) == count and next(t["id"] for t in tabs if t["active"]) == second
            assert ask("probe")["findQuery"] == pages["/b"]
            ask("select", id=first)
            assert not ask("probe")["findQuery"] and len(prompts()) == before + 1
            ask("select", id=second)
            ask("agent-context", withPage=True)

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
        views = scratch / "views"
        views.mkdir()
        log = scratch / "acp.jsonl"
        log.with_suffix(".summaries").touch()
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
                            "--env", f"BROWSE_TEST_VIEW_ROOT={views}",
                            "--env", f"BROWSE_TEST_NANO_CLI={program}",
                            "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
            until(lambda: socket_path.exists())
            tab = ask("open", url=page.as_uri())["id"]
            opened.append(tab)
            ask("wait", id=tab, seconds=10)
            ask("select", id=tab)
            # Finish moving WebKit from the offscreen bench window into the
            # hidden browser window before checking who keeps the keyboard.
            ask("picture", path=str(scratch / "page-focus.png"), page=False)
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
            ask("acp", update={"sessionUpdate": "agent_thought_chunk",
                               "content": {"type": "resource", "text": "Ignored"}})
            summary = "Checking the museum’s opening times."
            for part in [summary[:12], summary[12:]]:
                ask("acp", update={"sessionUpdate": "agent_thought_chunk",
                                   "content": {"type": "text", "text": part}})
            until(lambda: ask("probe")["agent"]["thinkingSummaryLength"] == len(summary))
            ask("acp", update={"sessionUpdate": "tool_call", "toolCallId": "search-1", "status": "in_progress",
                               "title": "mcp__browse__search", "rawInput": {"query": "Museum opening hours"}})
            assert ask("probe")["agent"]["visibleReplies"] == ["A streamed answer"]
            assert ask("probe")["agent"]["thinkingSummaryLength"] == len(summary)
            ask("acp", update={"sessionUpdate": "tool_call_update", "toolCallId": "search-1", "status": "completed"})
            ask("acp", update={"sessionUpdate": "agent_message_chunk",
                               "content": {"type": "text", "text": "The follow-up."}})
            ask("acp", done=True)
            assert ask("probe")["agent"]["visibleReplies"] == ["A streamed answer", "The follow-up."]
            assert ask("probe")["agent"]["thinkingSummaryLength"] == len(summary)
            log.with_suffix(".summaries").unlink()
            checks.append("Thinking summaries stream into activity, survive searches and stay separate from answers")
            checks.append("Web searches keep earlier replies visible while running and after completion")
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
            ask("ui", ask="SHARING LIMIT")
            until(lambda: ask("probe")["agent"]["chatGPTLimit"])
            quota = ask("probe")["agent"]
            assert not quota["billingIssue"] and not quota["signInTarget"]
            checks.append("ChatGPT sharing limits show reset guidance without CodeGraff billing or reauthentication")
            ask("ui", ask="STOPPED")
            until(lambda: ask("probe")["agent"]["taskState"] == "Ready to continue")
            checks.append("Task status distinguishes working, questions, completion, interrupted and stopped turns")
            check_sign_in(ask, until, log, other_tab, tab)
            checks.append("Opening a sign-in tab keeps the ChatGPT callback and original per-tab draft alive")
            checks.append("ChatGPT recovery follows the provider across reopening and keeps API key failures separate")
            checks.append("Only confirmed ChatGPT plan access reconnects, preserving the draft without resending")

            # Use the real local MCP server; only the isolated world's token is read.
            config = json.loads((profile / "Agent/mcp.json").read_text())["mcpServers"]["browse"]
            def tool(name, arguments):
                return call_tool(config, name, arguments)
            ask("select", id=tab)
            ask("key", id=tab, text="x")
            keys = ask("probe")["keys"]
            assert keys == tab[:8].lower()

            def check_pages(active, *order):
                probe = ask("probe")
                assert probe["keys"] == keys, "Agent page updates stole page focus"
                agent = probe["agent"]
                assert [p["id"] for p in agent["openPages"]] == list(order)
                assert agent["activePageID"] == active, (agent["activePageID"], active)

            tool("open", {"url": other.as_uri()})
            until(lambda: len(ask("probe")["agent"]["openPages"]) == 1)
            first_id = ask("probe")["agent"]["openPages"][0]["id"]
            check_pages(first_id, first_id)
            tool("open", {"url": page.as_uri()})
            until(lambda: len(ask("probe")["agent"]["openPages"]) == 2)
            second_id = ask("probe")["agent"]["openPages"][1]["id"]
            assert first_id != second_id
            check_pages(second_id, first_id, second_id)
            read = tool("read", {"page": first_id})
            assert "Different source" in read["result"]["content"][0]["text"]
            check_pages(first_id, first_id, second_id)
            # Disposable readers must leave the persistent page selection alone.
            batch = tool("read_pages", {"urls": [page.as_uri()]})
            assert "Focus check" in batch["result"]["content"][0]["text"]
            check_pages(first_id, first_id, second_id)
            checks.append("Live browsing follows actions without reordering pages or switching to disposable readers")

            tool("go", {"page": first_id, "url": page.as_uri()})
            until(lambda: ask("probe")["agent"]["openPages"][0]["title"] == "Focus check")
            ask("agent-context", action="inspect", id=first_id)
            check_pages(first_id, first_id, second_id)
            tool("close", {"page": first_id})
            check_pages(second_id, second_id)
            tool("close", {"page": second_id})
            check_pages("")
            tool("open", {"url": other.as_uri()})
            assert ask("probe")["agent"]["activePageID"]
            ask("ui", chat="none")
            check_pages("")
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
                assert state["chatID"] == chat, state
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
            assert ask("probe")["agent"]["chatID"] == one
            assert ask("probe")["agent"]["draft"] == "One draft"
            background = session_tool(log, sessions["TAB TWO"], "read", page="active")
            assert "Focus check" not in json.dumps(background)
            assert background.get("isError") or "Different source" in json.dumps(background)
            ask("select", id=other_tab)
            assert ask("probe")["agent"]["taskState"] == "Working"
            log.with_suffix(".release").touch()
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            checks.append("A running turn stays on its original tab and cannot follow another chat's active page")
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
            assert state["chatID"] == two and state["taskState"] == "Finished" and not state["draft"], state
            ask("select", id=tab)
            assert ask("probe")["agent"]["taskState"] == "Needs your answer"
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
            assert state["chatID"] == two and not state["draft"] and not state["queue"], state
            ask("agent-context", draft="Parallel on tab two")
            ask("agent-context", action="send")
            until(lambda: '"Parallel on tab two"' in log.read_text() and ask("probe")["agent"]["taskState"] == "Finished")
            ask("agent-context", draft="Keep this on tab two")
            ask("select", id=tab)
            state = ask("probe")["agent"]
            assert state["chatID"] == one and state["queue"] == 1 and state["draft"] == "Queued on tab one", state
            ask("agent-context", action="cancelEdit")
            assert ask("probe")["agent"]["draft"] == "Original draft"
            ask("ui", reconnect=True)
            until(lambda: ask("probe")["agent"]["phase"] == "")
            ask("ui", ask="CONTINUE TAB ONE")
            until(lambda: '"Queued on tab one"' in log.read_text() and ask("probe")["agent"]["taskState"] == "Finished")
            assert '"Keep this on tab two"' not in log.read_text()
            ask("select", id=other_tab)
            state = ask("probe")["agent"]
            assert state["chatID"] == two and state["draft"] == "Keep this on tab two", state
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
            assert set(json.loads((profile / "Agent/mcp.json").read_text())["mcpServers"]) == {"browse"}
            project = profile / "Agent/.mcp.json"
            if project.exists():
                assert "browse" not in json.loads(project.read_text())["mcpServers"]
            checks.append("Optional MCP servers reach restored and new chats individually, without changing shared configuration")
            check_nano(ask, until, log)
            checks.append("NanoAttention routes local follow-ups through CodeGraff and stops if the model disappears")
            checks.append("Leaving NanoAttention restores regular ACP for a fresh conversation")
            check_page_context(ask, until, log, tool)
            checks.append("Following an agent link records one destination and clicking a button adds no source")
            checks.append("Opt-in frontend previews preserve drafts, exclude the active tab and keep the last complete revision")
            checks.append("Picking a preview element preserves the draft, targets one revision and leaves ordinary clicks intact")
            checks.append("Reopening the frontend ignores HTML examples from ordinary chat")
            checks.append("Inline visuals accept ordinary follow-ups and Design applies only to the next message")
            checks.append("A new chat starts empty and restoring a frontend needs an explicit preview action")
            checks.append("HTML artifacts survive chat restoration once per completed tool, including legacy results")
            checks.append("Reused tool IDs and late plans preserve both guide turns and the last answer on reopen")
            checks.append("Full chats show the latest successful guide inline, clear it for designs and restore it on return")
            checks.append("Expand and Escape keep the same WebKit page and protect the draft at laptop width")
            checks.append("Opening, dismissing and keeping sources preserves the full chat and its per-tab draft")
            checks.append("Sleeping mentions preserve the draft and all attachments until the tab is opened")
            checks.append("Queued mentions wait for a sleeping page and include it once when resumed")
            checks.append("Explain respects existing drafts and page exclusion, and the source finds the excerpt in its original tab")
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
    if "login" in sys.argv:
        mock_login()
    elif "acp" in sys.argv:
        mock_agent()
    elif "mcp" in sys.argv:
        mock_nano()
    else:
        run_checks()
