#!/usr/bin/env python3
"""Offline model approvals and credential lifetime across launches."""
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]


def run():
    with tempfile.TemporaryDirectory(prefix="browse-billing-") as path:
        folder = Path(path)
        sources = []
        for name, ui in (("Account", "/// The approval page"), ("ModelBilling", "struct ModelBillingCard:")):
            swift = (ROOT / f"Sources/Browse/{name}.swift").read_text().split(ui, 1)[0]
            sources.append(folder / f"{name}.swift")
            sources[-1].write_text(swift)
        tool = folder / "check"
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", "-warnings-as-errors",
                        *sources, ROOT / "tests/model-billing/main.swift", "-o", tool], check=True)

        class Gateway(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def reply(self, message, status=200):
                self.send_response(status)
                self.end_headers()
                try:
                    self.wfile.write(json.dumps(message).encode())
                except BrokenPipeError:
                    pass

            def do_GET(self):
                assert self.path == "/v1/usage/summary"
                key = self.headers["Authorization"].split("_")[-1]
                (folder / ("seen-" + key)).touch()
                if key == "bad":
                    return self.reply({}, 401)
                if key == "slow":
                    time.sleep(1)
                owner = {"email": "member@example.invalid", "credits_micro_usd": 0}
                if key == "org":
                    owner.update(organization_name="Funded Group", credits_micro_usd=9000000)
                self.reply(owner)

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if self.path == "/v1/keys/revoke":
                    key = self.headers["Authorization"].split("_")[-1]
                    (folder / ("revoked-" + key)).touch()
                    return self.reply({"ok": True})
                if self.path == "/v1/device/start":
                    assert body == {"device_label": "browse-agent"}
                    return self.reply({"device_code": (folder / "choice").read_text(),
                                       "user_code": "TEST-CODE", "interval": 1,
                                       "verification_uri_complete": "http://127.0.0.1/"})
                assert self.path == "/v1/device/poll"
                self.reply({"status": "ok", "api_key": "cg_sk_" + body["device_code"],
                            "device_label": "browse-agent", "email": "member@example.invalid"})

        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                for stage in ("legacy", "activate", "reload", "lost"):
                    subprocess.run([tool, folder, stage], timeout=20, check=True,
                                   env=dict(os.environ, SEARCH_LOGIN_URL=f"http://127.0.0.1:{server.server_port}"))
            finally:
                server.shutdown()


if __name__ == "__main__":
    run()
