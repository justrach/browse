#!/usr/bin/env python3
"""End-to-end test of browse-mcp (modelcontextprotocol/swift-sdk) talking to browse.app.

Build first (`./build.sh`), then `python3 tests/mcp-live.py`.
Starts browse-mcp over stdio before browse.app in a hidden test world,
tests declined, concurrent and manual pairing, then open, snapshot, scroll,
press_key, hover, wait_for, and screenshot (inline image + save_to PNG).
"""
import base64
import http.server
import json
import os
from pathlib import Path
import queue
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/browse.app"
MCP_BIN = APP / "Contents/MacOS/browse-mcp"

HTML = """<!doctype html>
<html><head><title>MCP Test Page</title><style>
body { font-family: -apple-system; margin: 20px; height: 2400px; }
#box { width: 220px; height: 80px; background: #2563eb; color: white; padding: 12px; }
#tip { display: none; }
#box:hover + #tip { display: block; }
</style></head>
<body>
<h1>MCP Playground</h1>
<input id="q" type="text" placeholder="Search items" />
<input id="pw" type="password" value="supersecret123" />
<button id="btn" onclick="document.getElementById('status').textContent = 'Clicked ' + document.getElementById('q').value">Run Action</button>
<div id="status">Idle</div>
<div id="box" onmouseenter="document.getElementById('hoverState').textContent='Hovered'">Hover Card</div>
<div id="tip">Tooltip</div>
<div id="hoverState">None</div>
<div id="keyState">NoKey</div>
<script>
document.getElementById('q').addEventListener('keydown', function (e) {
  document.getElementById('keyState').textContent = 'Key:' + e.key;
});
</script>
</body></html>"""


def run_checks():
    assert MCP_BIN.exists(), f"Missing {MCP_BIN} — run ./build.sh first"
    world = "mcp-live-" + uuid.uuid4().hex[:8]
    suite = "com.codegraff.search.test." + world
    profile = Path.home() / "Library/Application Support" / f"browse ({world})"
    sock = profile / "bench.sock"
    connect_json = profile / "Agent/connect.json"

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            data = HTML.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{srv.server_port}/"

    def bench_ask(verb, **params):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
            c.settimeout(15)
            c.connect(str(sock))
            c.sendall((json.dumps({"do": verb, **params}) + "\n").encode())
            data = b""
            while b"\n" not in data:
                chunk = c.recv(65536)
                if not chunk:
                    break
                data += chunk
        return json.loads(data.split(b"\n")[0])

    def until(pred, what, timeout=20):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            try:
                v = pred()
                if v:
                    return v
            except Exception:
                pass
            time.sleep(0.15)
        raise AssertionError(f"Timed out waiting for {what}")

    for k, kind, val in [
        ("bench", "-bool", "true"),
        ("welcomed", "-bool", "true"),
    ]:
        subprocess.run(["defaults", "write", suite, k, kind, val], check=True)

    # Read asynchronously so a stalled discovery or duplicate pairing fails the
    # test promptly, including when two responses arrive on the same pipe read.
    def lines(stream):
        output = queue.Queue()

        def drain():
            for line in stream:
                output.put(line)
            output.put(None)

        threading.Thread(target=drain, daemon=True).start()
        return output

    def pairing_code(logs):
        def next_code():
            while not logs.empty():
                line = logs.get_nowait()
                if line and (match := re.search(r"verify code (\d{6})", line)):
                    return match[1]

        return until(next_code, "a pairing code", timeout=8)

    command = [str(MCP_BIN), "--name", "TestAgent", "--world", world]
    mcp_proc = None
    pair_procs = []
    try:
        # Launch browse-mcp over stdio.
        mcp_proc = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )

        replies, logs = lines(mcp_proc.stdout), lines(mcp_proc.stderr)

        req_id = [0]
        def send(method, params=None):
            req_id[0] += 1
            msg = {"jsonrpc": "2.0", "id": req_id[0], "method": method}
            if params is not None:
                msg["params"] = params
            mcp_proc.stdin.write(json.dumps(msg) + "\n")
            mcp_proc.stdin.flush()
            return req_id[0]

        def receive(ids, timeout=15):
            results = {}
            for _ in ids:
                try:
                    line = replies.get(timeout=timeout)
                except queue.Empty:
                    raise AssertionError(f"Timed out waiting for MCP replies {ids}") from None
                assert line, "Unexpected EOF from browse-mcp"
                resp = json.loads(line)
                results[resp["id"]] = resp
            assert set(results) == set(ids), results
            return [results[i] for i in ids]

        def rpc(method, params=None):
            resp, = receive([send(method, params)])
            assert "error" not in resp, resp
            return resp["result"]

        # 1. MCP initialize
        init = rpc("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "mcp-live-test", "version": "1.0"},
        })
        assert init["serverInfo"]["name"] == "browse", init
        mcp_proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        mcp_proc.stdin.flush()
        print("PASS MCP initialize via swift-sdk StdioTransport")

        # 2. A closed browser and the disabled switch both leave no connect.json.
        missing, = receive([send("tools/list", {})], timeout=5)
        assert "result" not in missing and "Connected apps" in missing["error"]["message"], missing
        print("PASS Unavailable browse returns actionable MCP setup guidance")

        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}", str(APP)], check=True)
        until(sock.exists, "browse socket")
        assert not connect_json.exists(), "External access must be off at first launch"
        # Exercise the same local tools check as the sidebar, independent
        # of pairing, even if the initial configuration write fails.
        config = profile / "Agent/mcp.json"
        config.mkdir(parents=True)
        failed = bench_ask("agent-context", action="check-mcp")
        assert failed["failed"] and not failed["tools"]
        config.rmdir()
        ready = bench_ask("agent-context", action="check-mcp")
        assert not ready["failed"] and "read_pages" in ready["tools"]
        assert config.stat().st_mode & 0o777 == 0o600
        assert not connect_json.exists()
        print(f"PASS The sidebar recovered {len(ready['tools'])} browser tools without enabling external access")
        # Block publication with a nonempty directory. Retry should recover
        # without deleting a directory that happens to have the same name.
        connect_json.mkdir(parents=True)
        marker = connect_json / "keep"
        marker.touch()
        bench_ask("ui", connectedApps=True)
        time.sleep(0.4)
        assert marker.exists()
        marker.unlink()
        connect_json.rmdir()
        bench_ask("ui", retryConnect=True)
        until(connect_json.is_file, "connect.json after retry")
        assert connect_json.stat().st_mode & 0o777 == 0o600
        print("PASS External access defaults off and discovery recovers from a blocked write")

        # Simulate a client starting just before the discovery file appears.
        publishing = connect_json.with_suffix(".publishing")
        connect_json.rename(publishing)
        requests = [send("tools/list", {}) for _ in range(2)]
        time.sleep(0.25)
        publishing.rename(connect_json)
        pairing_code(logs)
        bench_ask("ui", connect="no")
        for denied in receive(requests, timeout=5):
            assert "result" not in denied and "declined" in denied["error"]["message"], denied
        print("PASS Concurrent discovery shares one declined pairing across a late startup")

        # Start two fresh CLI processes together. The running agent must also
        # resume the same pending request without a second confirmation.
        for _ in range(2):
            pair_procs.append(subprocess.Popen(command + ["--pair-only"], stderr=subprocess.PIPE, text=True))
        codes = [pairing_code(lines(proc.stderr)) for proc in pair_procs]
        assert codes[0] == codes[1], "Simultaneous CLI verification codes differ"
        requests = [send("tools/list", {}) for _ in range(2)]
        assert pairing_code(logs) == codes[0], "CLI and MCP verification codes differ"
        bench_ask("ui", connect="yes")
        for proc in pair_procs:
            assert proc.wait(timeout=5) == 0
        first, second = receive(requests, timeout=5)
        listed = first["result"]
        assert second["result"] == listed, "Concurrent discovery returned different catalogs"
        # No responder remains. A fresh process must reuse the approved identity.
        subprocess.run(command + ["--pair-only"], check=True, timeout=5, capture_output=True)
        print("PASS Simultaneous --pair-only processes and the running MCP client share one approval")

        # A revoked ID cannot claim to be paired. A long-lived process should
        # also pick up the replacement grant without erasing it or prompting.
        bench_ask("ui", revokeApp="TestAgent")
        fresh = subprocess.Popen(command + ["--pair-only"], stderr=subprocess.PIPE, text=True)
        pair_procs.append(fresh)
        pairing_code(lines(fresh.stderr))
        bench_ask("ui", connect="yes")
        assert fresh.wait(timeout=5) == 0
        assert rpc("tools/list", {})["tools"] == listed["tools"]
        print("PASS Revocation requires fresh consent and a running MCP client picks up the new approval")

        # A verified process must notice a revocation immediately. A second
        # request must not silently turn that revocation into a new prompt.
        bench_ask("ui", revokeApp="TestAgent")
        for _ in range(2):
            revoked, = receive([send("tools/list", {})], timeout=5)
            assert "result" not in revoked and "--pair-only" in revoked["error"]["message"], revoked
        # A second app already holds the approval sheet. Never resurrect
        # the revoked ID from disk and keep polling it until timeout.
        other = subprocess.Popen([str(MCP_BIN), "--name", "OtherAgent", "--world", world, "--pair-only"],
                                 stderr=subprocess.PIPE, text=True)
        pair_procs.append(other)
        pairing_code(lines(other.stderr))
        busy = subprocess.run(command + ["--pair-only"], capture_output=True, text=True, timeout=5)
        assert busy.returncode != 0 and "another request is open" in busy.stderr, busy.stderr
        bench_ask("ui", connect="no")
        assert other.wait(timeout=5) != 0
        print("PASS Re-pairing a revoked client stops promptly when another app is awaiting approval")
        replacement = subprocess.Popen(command + ["--pair-only"], stderr=subprocess.PIPE, text=True)
        pair_procs.append(replacement)
        pairing_code(lines(replacement.stderr))
        bench_ask("ui", connect="yes")
        assert replacement.wait(timeout=5) == 0
        assert rpc("tools/list", {})["tools"] == listed["tools"]
        assert not bench_ask("probe")["connectedAppDriving"], "Discovery showed a page activity indicator"
        print("PASS Repeated calls after revocation require explicit re-pairing and recover after approval")

        by_name = {t["name"]: t for t in listed["tools"]}
        names = set(by_name.keys())
        assert not names.intersection({"run_js", "theme"}), names
        for expected in (
            "open", "open_tab", "snapshot", "page_info", "read_markdown",
            "scroll", "press_key", "hover", "wait_for", "screenshot", "click", "click_at", "type",
        ):
            assert expected in names, f"Missing tool {expected} in {names}"
        assert by_name["snapshot"].get("annotations", {}).get("readOnlyHint") is True, by_name["snapshot"]
        assert by_name["click"].get("annotations", {}).get("readOnlyHint") is False, by_name["click"]
        assert "Requires permission" in by_name["open_tab"]["description"]
        refused = rpc("tools/call", {"name": "open_tab", "arguments": {"url": url}})
        assert refused["isError"] and "Read and act in your tabs" in refused["content"][0]["text"]
        print(f"PASS Listed {len(names)} scoped MCP tools with annotations")

        # 2b. resources/list & resources/read (browse://tabs)
        res_list = rpc("resources/list", {})
        uris = {r["uri"] for r in res_list.get("resources", [])}
        assert "browse://tabs" in uris and "browse://active" in uris, res_list
        tabs_res = rpc("resources/read", {"uri": "browse://tabs"})
        tabs_json = json.loads(tabs_res["contents"][0]["text"])
        assert "the user's tabs" in tabs_json, tabs_json
        print("PASS MCP resources/list and resources/read (browse://tabs) work")

        # 3. open + snapshot (secret redaction) + page_info + read_markdown
        opened = rpc("tools/call", {"name": "open", "arguments": {"url": url}})
        assert not opened.get("isError"), opened
        assert bench_ask("probe")["connectedAppDriving"], "Page activity was not shown"
        snap = rpc("tools/call", {"name": "snapshot", "arguments": {}})
        snap_text = snap["content"][0]["text"]
        assert "[button]" in snap_text and "Run Action" in snap_text, snap_text
        assert "[secret]" in snap_text and "supersecret123" not in snap_text, snap_text
        info = rpc("tools/call", {"name": "page_info", "arguments": {}})
        info_data = json.loads(info["content"][0]["text"])
        assert info_data.get("title") == "MCP Test Page" and info_data.get("viewportWidth", 0) > 0, info_data
        md = rpc("tools/call", {"name": "read_markdown", "arguments": {}})
        md_text = md["content"][0]["text"]
        assert "# MCP Playground" in md_text, md_text
        print("PASS snapshot (with secret redaction), page_info, and read_markdown work")

        # 4. type + press_key + click + click_at + wait_for + hover + scroll
        rpc("tools/call", {"name": "type", "arguments": {"selector": "#q", "text": "hello"}})
        rpc("tools/call", {"name": "press_key", "arguments": {"selector": "#q", "key": "Enter"}})
        rpc("tools/call", {"name": "click", "arguments": {"selector": "#btn"}})
        waited = rpc("tools/call", {"name": "wait_for", "arguments": {"selector": "#status", "text": "Clicked hello", "timeout": 5}})
        assert not waited.get("isError"), waited
        clicked_xy = rpc("tools/call", {"name": "click_at", "arguments": {"x": 30, "y": 30}})
        assert not clicked_xy.get("isError"), clicked_xy
        rpc("tools/call", {"name": "hover", "arguments": {"selector": "#box"}})
        waited_hover = rpc("tools/call", {"name": "wait_for", "arguments": {"selector": "#hoverState", "text": "Hovered", "timeout": 5}})
        assert not waited_hover.get("isError"), waited_hover
        scrolled = rpc("tools/call", {"name": "scroll", "arguments": {"direction": "down", "amount": 500}})
        scroll_data = json.loads(scrolled["content"][0]["text"])
        assert scroll_data.get("scrollY", 0) >= 400, scroll_data
        print("PASS type, press_key, click, click_at, hover, wait_for, and scroll work end to end")

        # 5. screenshot (element crop + save_to PNG + inline MCP image)
        with tempfile.TemporaryDirectory() as tmp:
            shot_path = os.path.join(tmp, "box.png")
            shot = rpc("tools/call", {"name": "screenshot", "arguments": {"selector": "#box", "save_to": shot_path}})
            assert not shot.get("isError"), shot
            img_blocks = [c for c in shot["content"] if c.get("type") == "image"]
            assert img_blocks and len(base64.b64decode(img_blocks[0]["data"])) > 100, shot
            assert os.path.exists(shot_path) and os.path.getsize(shot_path) > 100
        print("PASS screenshot returns inline MCP image block and saves PNG to disk")

        # A client may still have the old address cached while the sidebar
        # continues to use the same listener. The switch must reject it.
        old = connect_json.read_bytes()
        bench_ask("ui", connectedApps=False)
        assert not connect_json.exists()
        connect_json.write_bytes(old)
        try:
            blocked, = receive([send("tools/list", {})], timeout=5)
            assert "error" in blocked and "result" not in blocked, "Signed access survived switch-off"
            assert "Connected apps" in blocked["error"]["message"]
        finally:
            connect_json.unlink(missing_ok=True)
        bench_ask("ui", connectedApps=True)
        until(connect_json.is_file, "discovery after re-enabling")
        assert rpc("tools/list", {})["tools"] == listed["tools"]
        print("PASS Switching off rejects signed access even with cached discovery, and switching back restores the pairing")
    finally:
        for proc in pair_procs:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
        if mcp_proc and mcp_proc.poll() is None:
            mcp_proc.stdin.close()
            try:
                mcp_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                mcp_proc.terminate()
        found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
        for pid in set(found.stdout.split()):
            executable = subprocess.check_output(["ps", "-p", pid, "-ww", "-o", "comm="], text=True).strip()
            if executable == str(APP / "Contents/MacOS/Browse"):
                os.kill(int(pid), signal.SIGTERM)
        time.sleep(0.3)
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        shutil.rmtree(profile, ignore_errors=True)
        srv.shutdown()


if __name__ == "__main__":
    run_checks()
