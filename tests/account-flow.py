#!/usr/bin/env python3
"""Exercise device web approval and agent recovery with an offline gateway."""
import http.server
import json
import os
from pathlib import Path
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


def run_checks():
    world = "account-flow-" + uuid.uuid4().hex[:8]
    suite = "com.codegraff.search.test." + world
    profile = Path.home() / "Library/Application Support" / f"browse ({world})"
    sock = profile / "bench.sock"
    login = profile / "codegraff-login.json"
    model = profile / "model-billing.json"
    state = {"status": "pending", "starts": 0, "revoked": [], "choice": "browser", "labels": []}

    class Gateway(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path == "/v1/usage/summary":
                choice = self.headers["Authorization"].removeprefix("Bearer cg_sk_offline_")
                funded = choice in ("funded", "second")
                summary = {"credits_micro_usd": 100_000 if funded else 0,
                           "email": f"{choice}@example.invalid"}
                if funded:
                    summary["organization_name"] = "Test Studio"
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(summary).encode())
                return
            data = b"<html><title>Approve this test Mac</title><p>TEST-CODE</p></html>"
            self.send_response(200)
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            params = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if self.path == "/v1/device/start":
                state["starts"] += 1
                state["labels"].append(params["device_label"])
                reply = {"device_code": f"test-{state['starts']}", "user_code": "TEST-CODE",
                         "verification_uri_complete": f"http://127.0.0.1:{server.server_port}/approve",
                         "interval": 1, "expires_in": 60}
            elif self.path == "/v1/device/poll":
                reply = {"status": state["status"]}
                if state["status"] == "ok":
                    label = state["labels"][int(params["device_code"].split("-")[-1]) - 1]
                    choice = state["choice"] if label == "browse-agent" else "browser"
                    reply.update(api_key=f"cg_sk_offline_{choice}", email=f"{choice}@example.invalid", device_label=label)
            elif self.path == "/v1/keys/revoke":
                state["revoked"].append(self.headers["Authorization"].removeprefix("Bearer cg_sk_offline_"))
                reply = {}
            else:
                reply = {}
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(reply).encode())

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Gateway)
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def ask(verb, **params):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(15)
            client.connect(str(sock))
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
        raise AssertionError("Timed out waiting for device sign-in")

    with tempfile.TemporaryDirectory(prefix="browse-account-") as scratch:
        scratch = Path(scratch)
        program = scratch / "graff"
        program.write_text(f"#!{sys.executable}\n" + (ROOT / "tests/agent-recovery.py").read_text())
        program.chmod(0o700)
        log = scratch / "acp.jsonl"
        for key, kind, value in [("bench", "-bool", "true"), ("welcomed", "-bool", "true"),
                                 ("agent.path", "-string", str(program))]:
            subprocess.run(["defaults", "write", suite, key, kind, value], check=True)
        try:
            subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}",
                            "--env", f"SEARCH_LOGIN_URL=http://127.0.0.1:{server.server_port}",
                            "--env", f"BROWSE_AGENT_REQUIRE_LOGIN={login}",
                            "--env", f"BROWSE_AGENT_TEST_LOG={log}", str(APP)], check=True)
            until(lambda: sock.exists())
            ask("ui", agent=True)
            until(lambda: ask("probe")["agent"]["phase"] == "Signed out")
            assert ask("probe")["agent"]["signInTarget"] == "codeGraff"
            ask("agent-context", draft="Keep this question through setup")

            # Repeated sign-in cancels the old attempt; its completion must
            # leave the latest code visible, and cancellation must stay put.
            ask("ui", signin=True)
            until(lambda: ask("probe")["account"]["phase"] == "waiting")
            ask("ui", signin=True)
            until(lambda: state["starts"] == 2)
            time.sleep(1.2)
            assert ask("probe")["account"]["phase"] == "waiting"
            ask("ui", signincancel=True)
            time.sleep(1.2)
            assert ask("probe")["account"]["phase"] == "signed out"
            assert not login.exists()
            print("PASS Retrying and cancelling device approval preserve the latest attempt and save no key")

            for status in ("denied", "expired"):
                state["status"] = status
                ask("ui", signin=True)
                until(lambda: ask("probe")["account"]["phase"].startswith("failed:"))
                assert not login.exists()
            print("PASS Denied and expired codes report failure without signing in")

            state["status"] = "pending"
            ask("ui", signin=True)
            until(lambda: ask("probe")["account"]["phase"] == "waiting")
            tabs = ask("tabs")["tabs"]
            assert any("/approve" in t.get("url", "") for t in tabs), tabs
            state["status"] = "ok"
            until(lambda: ask("probe")["account"]["phase"] == "signed in")
            until(lambda: ask("probe")["agent"]["phase"] == "")
            assert login.stat().st_mode & 0o777 == 0o600
            assert ask("probe")["agent"]["draft"] == "Keep this question through setup"
            assert len([r for r in map(json.loads, log.read_text().splitlines()) if r.get("method") == "session/new"]) >= 2
            ask("agent-context", action="send")
            until(lambda: ask("probe")["agent"]["taskState"] == "Finished")
            print("PASS Approval saves only the isolated profile key, restarts the signed-out agent and permits the preserved draft to send")

            ask("ui", agentfull=True, signout=True)
            until(lambda: "browser" in state["revoked"] and ask("probe")["account"]["phase"] == "signed out")
            snapshot = ask("probe")["agent"]
            assert not login.exists() and not snapshot["enabled"] and not snapshot["connected"]
            assert not snapshot["shown"] and not snapshot["full"] and ask("probe")["sync"]["phase"] == "off"
            state["revoked"].clear()
            print("PASS Signing out of a shared personal account revokes the test key and stops chat and sync")

            def agent():
                return ask("probe")["agent"]

            def prompts():
                return [(r["payer"], r["params"]["sessionId"], r["params"]["prompt"][-1]["text"])
                        for r in map(json.loads, log.read_text().splitlines()) if r.get("method") == "session/prompt"]

            def select_payer(choice, success=True):
                state["choice"] = choice
                state["status"] = "ok" if success else "denied"
                ask("ui", modelBillingSignIn=True)
                until(lambda: ask("probe")["modelBilling"]["phase"] == ("ready" if success else "failed"))
                assert state["labels"][-1] == "browse-agent"
                if success:
                    selected = ask("probe")["modelBilling"]
                    assert selected["payer"] == ("Test Studio" if choice in ("funded", "second") else "Personal")
                    assert selected["email"] == f"{choice}@example.invalid"
                    assert model.stat().st_mode & 0o777 == 0o600
                assert json.loads(login.read_text())["api_key"] == "cg_sk_offline_browser"

            ask("ui", agent=True, reconnect=True)
            until(lambda: agent()["phase"] == "Signed out")
            state["choice"] = "personal"
            ask("ui", agentSignIn=True)
            until(lambda: ask("probe")["modelBilling"]["phase"] == "ready" and agent()["phase"] == "")
            assert state["labels"][-1] == "browse-agent" and not login.exists()
            ask("ui", signin=True)
            until(lambda: ask("probe")["account"]["phase"] == "signed in")
            assert state["labels"][-1].startswith("browse on ")
            print("PASS Agent sign-in requests the dedicated model chooser. Browser sign-in stays separate")
            ask("agent-context", withPage=False)
            ask("ui", ask="REPORT")
            until(lambda: agent()["billingIssue"])
            chat = agent()["chatID"]
            session = prompts()[-1][1]
            assert prompts()[-1] == ("personal", session, "REPORT")
            before = agent()["entries"]
            ask("agent-context", draft="Keep this new draft")
            select_payer("funded")
            assert len(prompts()) == 2 and "browser" not in state["revoked"]
            ask("ui", retryBilling=True)
            until(lambda: agent()["taskState"] == "Finished")
            assert prompts()[-1] == ("funded", session, "REPORT") and agent()["chatID"] == chat
            assert agent()["draft"] == "Keep this new draft" and agent()["entries"] == before + 1
            print("PASS Zero personal credits → funded organization retries the same request and chat with its draft intact")

            ask("ui", ask="WAIT FOR TAB")
            until(lambda: log.with_suffix(".waiting").exists())
            ask("ui", ask="QUEUED")
            until(lambda: agent()["queue"] == 1)
            select_payer("personal")
            assert "funded" not in state["revoked"] and prompts()[-1] == ("funded", session, "WAIT FOR TAB")
            log.with_suffix(".release").touch()
            until(lambda: "funded" in state["revoked"] and agent()["queue"] == 0 and agent()["taskState"] == "Finished")
            assert prompts()[-1] == ("personal", session, "QUEUED") and agent()["chatID"] == chat
            print("PASS A running turn keeps its payer until it finishes. The queued turn uses the new personal payer")

            select_payer("finance")
            ask("ui", ask="FINANCE")
            until(lambda: prompts()[-1] == ("finance", session, "FINANCE") and agent()["taskState"] == "Finished")
            print("PASS Personal-only and finance-only picker replies both stay on Personal")

            select_payer("second")
            for word in ("RESTRICTED", "LIMIT", "REVOKED"):
                ask("ui", ask=word)
                until(lambda: prompts()[-1] == ("second", session, word) and agent()["billingIssue"])
                assert agent()["signInTarget"] == ""
            count = len(prompts())
            ask("ui", retryBilling=True)
            until(lambda: len(prompts()) == count + 1 and agent()["billingIssue"])
            assert prompts()[-1] == ("second", session, "REVOKED")
            select_payer("funded", success=False)
            ask("ui", retryBilling=True)
            until(lambda: agent()["phase"] == "Stopped" and agent()["billingIssue"])
            assert len(prompts()) == count + 1 and agent()["chatID"] == chat
            print("PASS Model limits, spending limits, revocation and denied switches never fall back to personal credits")

            ask("ui", agentfull=True, signout=True)
            until(lambda: "browser" in state["revoked"] and ask("probe")["account"]["phase"] == "signed out")
            assert not login.exists() and model.exists() and agent()["enabled"]
            assert ask("probe")["sync"]["phase"] == "off" and not agent()["browserChat"]["on"]
            print("PASS Signing out of the browser closes sync and browser chat while retaining separate model access")
        finally:
            found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
            for pid in set(found.stdout.split()):
                executable = subprocess.check_output(["ps", "-p", pid, "-ww", "-o", "comm="], text=True).strip()
                if executable == str(APP / "Contents/MacOS/Browse"):
                    os.kill(int(pid), signal.SIGTERM)
            subprocess.run(["defaults", "delete", suite], capture_output=True)
            server.shutdown()


if __name__ == "__main__":
    run_checks()
