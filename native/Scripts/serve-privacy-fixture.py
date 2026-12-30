#!/usr/bin/env python3
# Created by Cory McCabe
"""Disposable loopback account for testAccountPrivacy. No live requests."""
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path

base = run_path(str(Path(__file__).with_name("serve-membership-fixture.py")))
session = dict(base["session"], ownerId="privacy-sample", sessionId="privacy-session")


class Handler(base["Handler"]):
    def do_GET(self):
        if self.path == "/__fixture/privacy":
            self.server.deletes = 0
            return self.reply(session)
        if self.path == "/__fixture/state":
            return self.reply(dict(deletes=self.server.deletes))
        if self.path == "/api/native/workspace":
            data = base["snapshot"](self.server.end, 0)
            return self.reply(data)
        super().do_GET()

    def do_POST(self):
        if self.path == "/api/native/session":
            return self.reply(session)
        if self.path != "/api/native/delete-account":
            return self.send_error(404)
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if data.get("expectedOwner") != session["ownerId"]:
            return self.send_error(409)
        if data.get("confirm") != "DELETE":
            return self.send_error(400)
        self.server.deletes += 1
        if self.server.deletes == 1:
            self.send_response(503)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"error":"Try deleting again."}')
            return
        self.reply(dict(ok=True, calendarCleanupPending=False))


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 4579), Handler) as server:
        server.deletes = 0
        server.end = datetime.now(timezone.utc) + timedelta(days=8)
        server.verified = False
        server.used = 0
        server.approved = False
        server.serve_forever()
