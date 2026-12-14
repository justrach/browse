#!/usr/bin/env python3
"""Run after ./build.sh. Exercise external links in a hidden, isolated Browse."""

import http.server
import os
from pathlib import Path
import runpy
import shutil
import signal
import subprocess
import threading
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/browse.app"
BENCH = runpy.run_path(str(ROOT / "bench"))


class Site(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.server.requests.append(self.path)
        if self.path.startswith("/authorize?"):
            self.send_response(302)
            self.send_header("Location", "/log-in")
            self.end_headers()
            return
        if self.path == "/slow.js":
            self.server.release.wait(20)
            self.send_response(204)
            self.end_headers()
            return
        if self.path == "/callback" and not self.server.recovered:
            self.close_connection = True  # A local app that quit before replying.
            return
        if self.path not in ("/log-in", "/callback"):
            self.send_error(404)
            return
        # A parser-blocking script after the form keeps didFinish from firing.
        body = b"""<!doctype html><html><head>
          <script>window.headFirst = document.documentElement.firstElementChild === document.head</script>
          <title>Sign in</title></head><body>Sign in<input type=email>
          <script src="/slow.js"></script></body></html>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def until(check, description):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.1)
    raise AssertionError(f"Timed out waiting for {description}")


def run():
    world = "page-load-" + uuid.uuid4().hex[:10]
    suite = "com.codegraff.search.test." + world
    profile = Path(BENCH["folder"](world))
    sock = profile / "bench.sock"

    def ask(verb, **args):
        reply = BENCH["ask"](str(sock), {"do": verb, **args})
        assert "error" not in reply, reply
        return reply

    def active():
        return next(t for t in ask("tabs")["tabs"] if t["active"])

    site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    site.requests = []
    site.release = threading.Event()
    site.recovered = False
    threading.Thread(target=site.serve_forever, daemon=True).start()
    try:
        for key in ("bench", "welcomed"):
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"], check=True)
        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}", str(APP)], check=True)
        until(sock.exists, "bench socket")
        tab = active()["id"]
        ask("ui", agent=True, agentfull=True)
        assert ask("probe")["talkOnStage"]
        path = "/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%2Fcallback&scope=openid%20email&state=a_b-c"
        ask("ui", arrive=f"http://127.0.0.1:{site.server_port}{path}")
        until(lambda: "/slow.js" in site.requests, "sign-in form")
        assert active()["id"] == tab and not ask("probe")["talkOnStage"]
        until(lambda: ask("probe")["pageRevealed"], "form to be revealed")
        assert active()["loading"], "slow script should still be pending"
        assert ask("eval", id=tab, js="window.headFirst && document.querySelector('input').offsetWidth > 0")["value"]
        site.release.set()
        until(lambda: not active()["loading"], "script to finish")
        assert site.requests.count(path) == site.requests.count("/log-in") == 1, site.requests
        print("PASS External link reveals the form during a stalled script without repeating the redirect")

        # srcdoc takes precedence over src, so no Google request leaves the test.
        scheme = ask("eval", id=tab, js="""(() => {
          document.body.style.colorScheme = 'dark';
          const frame = document.createElement('iframe');
          frame.srcdoc = '<p>test</p>';
          frame.src = 'https://accounts.google.com/gsi/test';
          document.body.appendChild(frame);
          return getComputedStyle(frame).colorScheme;
        })()""")["value"]
        assert scheme == "light", scheme
        print("PASS Sign-in frame styling works without placing a node before the head")

        callback = f"http://127.0.0.1:{site.server_port}/callback"
        ask("peek", url=callback)
        until(lambda: ask("probe")["peekFailure"], "Peek failure")
        ask("peek", url="close")
        ask("little", what=callback)
        until(lambda: ask("probe")["littleFailure"], "small window failure")
        ask("little", what="keep")
        kept = active()["id"]
        assert ask("wait", id=kept, seconds=3).get("failure")
        site.recovered = True
        ask("press", code=15, chars="r", mods=["cmd"])
        until(lambda: active()["title"] == "Sign in", "retry")
        assert not ask("wait", id=kept, seconds=3).get("failure")
        print("PASS Failed callbacks surface in Peek and small windows and clear on retry")
    finally:
        site.release.set()
        site.shutdown()
        site.server_close()
        found = subprocess.run(["lsof", "-t", str(sock)], capture_output=True, text=True)
        for pid in set(found.stdout.split()):
            exe = subprocess.run(["ps", "-p", pid, "-o", "comm="], capture_output=True, text=True)
            if exe.stdout.strip() == str(APP / "Contents/MacOS/Browse"):
                os.kill(int(pid), signal.SIGTERM)
        time.sleep(0.3)
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == "__main__":
    run()
