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

        # Use a regular tab. Tabs made with the bench's "open" command
        # are deliberately exempt from sleep.
        article = origin + "/sleep/log-in"
        ask("ui", arrive=article)
        until(lambda: "/sleep/form-ready" in site.requests and not active()["loading"], "ordinary page")
        page = active()["id"]
        assert ask("sleep", id=page)["said"] == "on screen"
        ask("eval", id=page, js="document.querySelector('input').focus()")
        ask("key", id=page, text="draft")
        assert ask("eval", id=page, js="document.querySelector('input').value")["value"] == "draft"
        ask("select", id=kept)
        assert ask("sleep", id=page)["said"] == "holding something typed"
        ask("eval", id=page, js="document.querySelector('input').value = ''")
        result = ask("sleep", id=page)
        assert result["asleep"] and result["said"] == "asleep", result
        asleep = next(t for t in ask("tabs")["tabs"] if t["id"] == page)
        assert not asleep["view"] and not asleep["process"], asleep
        ask("select", id=page)
        until(lambda: active()["view"] == article and not active()["loading"], "page to wake")
        assert ask("eval", id=page, js="document.querySelector('input').offsetWidth > 0")["value"]
        print("PASS Inactive tabs release their web view and wake again, while drafts stay awake")

        # Count reads in the same isolated world as the form relay. Synthetic
        # clicks on inert content shouldn't walk the input collection.
        counts = ask("eval", id=page, world="search", js="""(() => {
          const user = document.querySelector('input');
          let types = 0, rects = 0;
          Object.defineProperty(user, 'type', {get() { types++; return 'email' }, configurable: true});
          const pass = document.createElement('input');
          pass.type = 'password';
          pass.getBoundingClientRect = function () {
            rects++;
            return Element.prototype.getBoundingClientRect.call(this);
          };
          document.body.appendChild(pass);
          document.body.click();
          const onClick = types;
          user.focus();
          if (!rects) user.dispatchEvent(new FocusEvent('focusin', {bubbles: true}));
          const onFocus = rects;
          user.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}));
          delete user.type;
          pass.remove();
          return [onClick, onFocus, rects - onFocus];
        })()""")["value"]
        assert counts == [0, 1, 1], counts
        print("PASS Inert clicks skip input scans and form focus and Enter each measure the password once")

        # A burst of actions on an unchanged grid should scan it once. A
        # sign-in in that grid must still be found as soon as it appears.
        grid = ask("eval", id=page, world="search", js="""(() => {
          const rows = document.createElement('div');
          rows.innerHTML = '<input type=checkbox>'.repeat(256) +
            '<button type=button>Update</button><form><input type=email><input type=text></form>';
          document.body.appendChild(rows);
          let reads = 0;
          for (const box of rows.querySelectorAll('[type=checkbox]')) {
            Object.defineProperty(box, 'type', {get() { reads++; return 'checkbox' }});
          }
          const button = rows.querySelector('button');
          button.click();
          rows.appendChild(rows.firstElementChild);
          button.textContent = 'Updated';
          button.click();
          const [user, field] = rows.querySelectorAll('form input');
          user.focus();
          user.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}));
          const has = window.__officeForms.hasPassword;
          const result = [has(), reads];
          field.setAttribute('type', 'PaSsWoRd');
          result.push(has());
          field.hidden = true;
          result.push(has());
          button.click();
          field.hidden = false;
          result.push(has());
          field.remove();
          button.click();
          const pass = document.createElement('input');
          pass.type = 'password';
          user.after(pass);
          result.push(has());
          pass.remove();
          button.click();
          const panel = document.createElement('section');
          panel.innerHTML = '<div><input type="PASSWORD"></div>';
          rows.appendChild(panel);
          result.push(has());
          rows.remove();
          return result;
        })()""")["value"]
        assert grid == [False, 256, True, False, True, True, True], grid
        print("PASS Large grids skip repeat scans and immediately detect changed or added password fields")

        # Repeated interactions on shorter forms should stop re-reading types.
        # A form can also shadow DOM methods with its named inputs.
        small = ask("eval", id=page, world="search", js="""(() => {
          const root = document.createElement('section');
          root.innerHTML = '<button>Review</button>' + '<input type=checkbox>'.repeat(12);
          document.body.append(root);
          const button = root.querySelector('button');
          let reads = 0;
          for (const box of root.querySelectorAll('input')) {
            Object.defineProperty(box, 'type', {get() { reads++; return 'checkbox' }});
          }
          for (let i = 0; i < 20; i++) button.click();
          const result = [reads];
          const form = document.createElement('form');
          form.innerHTML = '<input name=nodeType><input name=matches><input name=querySelector>' +
            '<input name=querySelectorAll><input type=email><input type=password>';
          root.append(form);
          const forms = window.__officeForms;
          result.push(forms.hasPassword(), forms.hasPassword());
          // Only the synthetic inputs in this isolated test page are filled.
          result.push(forms.fill('sample', 'example'));
          result.push(root.querySelector('[type=email]').value === 'sample');
          root.remove();
          return result;
        })()""")["value"]
        assert 0 < small[0] <= 24 and small[1:] == [True, True, True, True], small
        print("PASS Short forms skip repeated scans and named controls cannot hide a new sign-in")

        # A grid operated by keyboard should synchronously report the new
        # caret and schedule at most one end-of-turn check across a burst.
        focus = ask("eval", id=page, world="search", js="""(() => {
          const grid = document.createElement('section');
          grid.innerHTML = '<input>'.repeat(100);
          document.body.append(grid);
          const fields = grid.querySelectorAll('input');
          let reads = 0, deferred = 0;
          Object.defineProperty(fields[99], 'type', {get() { reads++; return 'text' }});
          const original = window.setTimeout;
          window.setTimeout = function(fn, ms) {
            if (ms === 0) deferred++;
            return original.call(window, fn, ms);
          };
          try {
            for (let i = 0; i < 20; ++i) fields[i].focus({preventScroll:true});
            const result = [reads, deferred, document.activeElement === fields[19]];
            fields[90].type = 'password';
            result.push(window.__officeForms.hasPassword());
            return result;
          } finally {
            window.setTimeout = original;
            grid.remove();
          }
        })()""")["value"]
        assert focus[0] == 1 and focus[1] <= 1 and focus[2:] == [True, True], focus
        print("PASS Rapid keyboard focus changes share a scan and a single deferred caret check")

        # After root variable isolation starts, a newly loaded rule using it
        # must restore normal inheritance. Then repeat to exercise re-arming.
        for prop in ("--first-motion", "--second-motion"):
            ask("eval", id=page, js="""(() => {
              const set = n => document.documentElement.style.setProperty('%s', String(n));
              set(1);
              queueMicrotask(() => { set(2); queueMicrotask(() => set(3)); });
            })()""" % prop)
            guard = "!!document.getElementById('__browse_root_var_opt')"
            until(lambda: ask("eval", id=page, js=guard)["value"], "root property isolation")
            ask("eval", id=page, js="""(() => {
              const sheet = document.createElement('style');
              sheet.textContent = 'input { z-index: var(%s); }';
              document.head.appendChild(sheet);
            })()""" % prop)
            until(lambda: not ask("eval", id=page, js=guard)["value"], "stylesheet revalidation")
            assert ask("eval", id=page, js="getComputedStyle(document.querySelector('input')).zIndex")["value"] == "3"
        print("PASS Stylesheet watching resumes on demand and restores inherited variables used by new rules")

        # One burst across html and body must share the inline-style scan.
        # A child still needs to inherit the variable it actively uses.
        ask("eval", id=page, world="search", js="""(() => {
          const child = document.createElement('div');
          child.style.zIndex = 'var(--used-motion)';
          document.body.append(child);
          const original = document.querySelectorAll;
          let scans = 0;
          document.querySelectorAll = function(selector) {
            if (selector === '[style]') scans++;
            return original.call(this, selector);
          };
          const set = n => {
            document.documentElement.style.setProperty('--horizontal', String(n));
            document.body.style.setProperty('--vertical', String(n));
            document.body.style.setProperty('--used-motion', String(n));
            if (n < 3) queueMicrotask(() => set(n + 1));
            else queueMicrotask(() => {
              document.querySelectorAll = original;
              const css = document.getElementById('__browse_root_var_opt')?.textContent || '';
              window.batchResult = [scans, css.includes('--horizontal'), css.includes('--vertical'),
                                    css.includes('--used-motion'), getComputedStyle(child).zIndex];
              child.remove();
            });
          };
          set(1);
        })()""")
        batch = ask("eval", id=page, world="search", js="window.batchResult")["value"]
        assert batch == [1, True, True, False, "3"], batch
        print("PASS Root variables share a single scan and preserve inline references")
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
