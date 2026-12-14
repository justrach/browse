#!/usr/bin/env python3
"""Run after ./build.sh. Pass --visible to also bring a test Little Window forward."""

import http.server
import os
from pathlib import Path
import runpy
import shutil
import signal
import subprocess
import sys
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
        route = self.path.partition("?")[0]
        if route == "/focused/authorize":
            # Check on the first script, before a later click could mask
            # loading the page in an invisible or unfocused web view.
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(b"""<!doctype html><body><form hidden>Sign in<input type=email></form>
              <script>
                if (!document.hidden && document.hasFocus() && innerWidth && innerHeight) {
                  document.querySelector('form').hidden = false;
                  if (document.querySelector('input').offsetWidth) fetch('form-ready');
                }
              </script></body>""")
            return
        if route == "/blank/authorize":
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"<!doctype html><body><div id=app></div></body>")
            return
        if route.endswith("/authorize"):
            # Hold back even the response headers. WebKit hasn't committed a
            # document yet, so a timer that starts at didCommit can't help.
            self.server.respond.wait(20)
            if route == "/empty/authorize":
                self.send_response(204)
                self.end_headers()
                return
            self.send_response(302)
            self.send_header("Location", "log-in")
            self.end_headers()
            return
        if route.endswith("/form-ready"):
            self.send_response(204)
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
        if not route.endswith("/log-in") and route != "/callback":
            self.send_error(404)
            return
        # A parser-blocking script after the form keeps didFinish from firing.
        body = b"""<!doctype html><html><head>
          <script>window.headFirst = document.documentElement.firstElementChild === document.head</script>
          <title>Sign in</title></head><body>Sign in<input type=email>
          <script>
            if (document.querySelector('input').offsetWidth > 0) fetch('form-ready');
          </script>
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


def open_external(sock, url):
    # Address the isolated process directly. Asking Launch Services to open
    # the link by bundle ID could send it to an installed copy instead.
    executable = APP / "Contents/MacOS/Browse"
    pids = subprocess.check_output(["lsof", "-t", str(sock)], text=True).split()
    pid = next(p for p in pids if subprocess.check_output(
        ["ps", "-p", p, "-o", "comm="], text=True).strip() == str(executable))
    subprocess.run(["swift", "-", pid, str(executable), url], check=True, text=True, input="""
import AppKit
import Carbon
let args = CommandLine.arguments
guard let pid = Int32(args[1]), let app = NSRunningApplication(processIdentifier: pid),
      app.executableURL?.resolvingSymlinksInPath().path == args[2] else { exit(1) }
let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass),
    eventID: AEEventID(kAEGetURL), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
event.setParam(NSAppleEventDescriptor(string: args[3]), forKeyword: AEKeyword(keyDirectObject))
_ = try event.sendEvent(options: [.noReply, .neverInteract], timeout: 3)
// Simulate the user bringing the window forward if macOS kept the sender active.
Thread.sleep(forTimeInterval: 1)
if !app.isActive { app.activate(options: []) }
""")


def run(visible):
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
    site.respond = threading.Event()
    site.release = threading.Event()
    site.recovered = False
    origin = f"http://127.0.0.1:{site.server_port}"
    threading.Thread(target=site.serve_forever, daemon=True).start()
    try:
        for key in ("bench", "welcomed", "links.little"):
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"], check=True)
        subprocess.run(["open", "-g", "-j", "-n", "--env", f"SEARCH_PROBE={world}", str(APP)], check=True)
        until(sock.exists, "bench socket")
        tab = active()["id"]
        if visible:
            link = "/focused/authorize?client_id=test&response_type=code"
            open_external(sock, origin + link)
            until(lambda: "/focused/form-ready" in site.requests and ask("probe")["littleRevealed"],
                  "visible Little Window with keyboard focus on its first script")
            assert site.requests.count(link) == 1 and active()["id"] == tab, site.requests
            ask("press", code=15, chars="r", mods=["cmd"])
            until(lambda: site.requests.count("/focused/form-ready") == 2, "reload in Little Window")
            assert site.requests.count(link) == 2 and active()["id"] == tab, site.requests
            ask("little", what="close")
            print("PASS External sign-in has focus on first load and reloads in Little Window")
        ask("ui", agent=True, agentfull=True)
        assert ask("probe")["talkOnStage"]
        path = ("/authorize?client_id=test&response_type=code&redirect_uri=http%3A%2F%2F127.0.0.1%2Fcallback"
                "&scope=openid%20email&state=a_b-c")
        ask("ui", arrive=origin + path)
        until(lambda: path in site.requests and ask("probe")["pageWaiting"], "external link waiting for headers")
        site.respond.set()
        until(lambda: "/slow.js" in site.requests, "sign-in form")
        assert active()["id"] == tab and not ask("probe")["talkOnStage"]
        assert not ask("probe")["pageWaiting"], "waiting message survived commit"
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

        for prefix in ("/little", "/kept", "/immediate"):
            site.respond.clear()
            start = prefix + path
            ask("little", what=origin + start)
            if prefix != "/immediate":
                until(lambda: start in site.requests and ask("probe")["littleWaiting"], "small window waiting for headers")
            if prefix != "/little":
                ask("little", what="keep")
                until(lambda: ask("probe")["pageWaiting"], "waiting message in kept tab")
            site.respond.set()
            # The form reports its own layout while it's still in Little.
            # Keeping the window just to evaluate JS could mask a blank page.
            until(lambda: prefix + "/form-ready" in site.requests, "redirected form layout")
            if prefix != "/little":
                until(lambda: ask("probe")["pageRevealed"], "form in kept tab")
                assert not ask("probe")["pageWaiting"]
                assert active()["url"] == origin + prefix + "/log-in"
            else:
                until(lambda: ask("probe")["littleRevealed"], "form in small window")
                assert not ask("probe")["littleWaiting"]
                ask("little", what="close")
            assert site.requests.count(start) == site.requests.count(prefix + "/log-in") == 1, site.requests
        print("PASS Small windows show pending links and reveal the form once, even when kept mid-load")

        site.respond.clear()
        ask("little", what=origin + "/empty" + path)
        until(lambda: ask("probe")["littleWaiting"], "pending empty authorization")
        site.respond.set()
        until(lambda: ask("probe")["littleFailure"], "empty authorization failure")
        assert not ask("probe")["littleWaiting"]
        assert site.requests.count("/empty" + path) == 1, site.requests
        ask("little", what="close")
        print("PASS An empty authorization response shows an error without replaying the request")

        ask("ui", arrive=origin + "/blank" + path)
        until(lambda: ask("probe")["emptySignIn"], "empty sign-in page recovery")
        blank = active()["id"]
        ask("eval", id=blank, js="document.getElementById('app').innerHTML = '<input type=email>'")
        until(lambda: not ask("probe")["emptySignIn"], "late form dismissing the recovery action")
        assert site.requests.count("/blank" + path) == 1
        print("PASS A late form dismisses the retry action without a second navigation")

        callback = origin + "/callback"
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
        site.respond.set()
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
    run("--visible" in sys.argv)
