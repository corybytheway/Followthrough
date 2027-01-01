#!/usr/bin/env python3
# Created by Cory McCabe
"""Loopback-only workspace for testMembershipAndTrialExpiry. No account needed."""
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
import json

base = run_path(str(Path(__file__).with_name("serve-navigation-fixture.py")))
workspace = {**base["WORKSPACE"], "integrations": {"email": {"connected": True}}}
session = {**base["SESSION"], "ownerId": "membership-sample", "sessionId": "membership-sample"}


def snapshot(end, used):
    free = datetime.now(timezone.utc) >= end
    return {**workspace, "membership": {
        "status": "free" if free else "trial",
        "trialStartedAt": (end - timedelta(days=30)).isoformat(timespec="milliseconds"),
        "trialEndsAt": end.isoformat(timespec="milliseconds"),
        "hasPro": not free,
        "features": {name: not free for name in (
            "emailForwarding", "lockScreenWidgets", "controlCenterWidgets", "smartSuggestions"
        )},
        "freeUsage": {
            "aiCapturesThisWeek": {"used": used, "limit": 7},
            "handoffsToday": {"used": 0, "limit": 1},
        } if free else None,
    }}


class Handler(BaseHTTPRequestHandler):
    def forwarding(self):
        approved = getattr(self.server, "approved", False)
        self.reply({
            "active": datetime.now(timezone.utc) < self.server.end, "service": False,
            "address": "tasks@followthrough.link",
            "allowedSenders": ["user@example.com"] if approved else [],
            "verified": [] if approved else ["user@example.com"], "maxSenders": 5,
        })

    def do_POST(self):
        if self.path == "/api/native/email-forwarding":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if (body.get("action") != "enable" or body.get("sender") != "user@example.com"
                    or datetime.now(timezone.utc) >= self.server.end):
                return self.send_error(403)
            self.server.approved = True
            return self.forwarding()
        # A simulator can retain an expired sample session between runs.
        if self.path != "/api/native/session":
            return self.send_error(404)
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply(session)

    def do_GET(self):
        if self.path == "/api/native/email-forwarding":
            return self.forwarding()
        if self.path == "/api/native/workspace":
            data = snapshot(self.server.end, self.server.used)
        elif self.path == "/__fixture/limit":
            self.server.end = datetime.now(timezone.utc) - timedelta(hours=1)
            self.server.used = 7
            data = session
        elif self.path == "/__fixture/trial":
            self.server.approved = False
            self.server.used = 0
            self.server.end = datetime.now(timezone.utc) + timedelta(days=6, hours=12)
            data = session
        elif self.path == "/__fixture/expire":
            self.server.used = 0
            self.server.end = datetime.now(timezone.utc) + timedelta(seconds=12)
            data = session
        else:
            self.send_error(404)
            return
        self.reply(data)

    def reply(self, data):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 4571), Handler) as server:
        server.end = datetime.now(timezone.utc) + timedelta(days=6, hours=12)
        server.used = 0
        server.serve_forever()
