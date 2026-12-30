#!/usr/bin/env python3
# Created by Cory McCabe
"""Isolated loopback workspace for the Mac membership review. No billing or external requests."""
import argparse
import base64
import hashlib
import json
import os
import plistlib
import runpy
import subprocess
import uuid
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

base = runpy.run_path(str(Path(__file__).with_name("serve-membership-fixture.py")))
session = {**base["session"], "ownerId": "mac-membership-" + str(uuid.uuid4())}
project = {"id": "video", "name": "Launch video", "description": "", "aliases": [], "color": "#245BDF"}
start = datetime.now(timezone.utc)
first = {
    "id": "editorial", "title": "Review the edit", "projectId": "video",
    "source": "Review the edit", "notes": "", "steps": [], "estimateMinutes": 30,
    "remainingMinutes": 30, "priority": "medium", "status": "ready", "blockers": [],
    "splittable": True, "createdAt": start.isoformat(), "updatedAt": start.isoformat(),
}
tasks = [first, {**first, "id": "shots", "title": "Update the shot list", "source": "Update the shot list"}]
blocks = [{"id": "next", "taskId": first["id"], "start": start.isoformat(),
           "end": (start + timedelta(hours=2)).isoformat()}]
plans = ("monthly", "annual", "lifetime")
FOUNDING_LIMIT = 100


class Review(HTTPServer):
    revision = 1
    last_plan = None

    def __init__(self, address, handler, lifetime_sold=0):
        super().__init__(address, handler)
        self.lifetime_owners = {f"sample-{i}" for i in range(lifetime_sold)}

    @property
    def lifetime_available(self):
        return len(self.lifetime_owners) < FOUNDING_LIMIT

    def claim_lifetime(self, owner):
        # The loopback server handles one request at a time. A retry uses the same spot.
        if owner not in self.lifetime_owners and not self.lifetime_available:
            return False
        self.lifetime_owners.add(owner)
        return True

    def switch(self, mode):
        now = datetime.now(timezone.utc)
        self.mode = mode
        self.end = now + (timedelta(days=2, hours=12) if mode == "ending" else -timedelta(hours=1))
        self.used = 7 if mode == "limit" else 0
        if mode in plans:
            self.last_plan = mode
        self.revision += 1

    def snapshot(self):
        data = base["snapshot"](self.end, self.used)
        data.update(projects=[project], tasks=tasks, blocks=blocks, revision=self.revision)
        data["settings"].update(workDays=list(range(7)), workStart="00:00", workEnd="23:59")
        membership = data["membership"]
        membership["foundingLifetimeAvailable"] = self.lifetime_available
        if self.mode in plans:
            duration = 365 if self.mode == "annual" else 30
            expiry = None if self.mode == "lifetime" else (start + timedelta(days=duration)).isoformat()
            membership.update(status="paid", plan=self.mode, paidThrough=expiry, freeUsage=None, hasPro=True,
                              features={name: True for name in membership["features"]})
        elif self.mode == "limit":
            membership["freeUsage"]["handoffsToday"]["used"] = 1
        return data


class Handler(BaseHTTPRequestHandler):
    def reply(self, obj, status=200):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.startswith("/__fixture/"):
            mode = self.path.removeprefix("/__fixture/")
            if mode == "restore":
                mode = self.server.last_plan
                if not mode:
                    return self.reply({"error": "No sample purchase to restore yet."}, 404)
            elif mode == "lifetime" and not self.server.claim_lifetime(session["ownerId"]):
                return self.reply({"error": "The last spot was just claimed. No purchase was made."}, 409)
            if mode in ("ending", "free", "limit", *plans):
                self.server.switch(mode)
                return self.reply(session)
        if self.path == "/api/native/workspace":
            return self.reply(self.server.snapshot())
        if self.path == "/api/native/suggestions":
            return self.reply({"suggestions": [], "status": {
                "available": False, "gmailEnabled": False, "googleConnected": False,
                "googleAccount": "", "checking": False, "queued": 0, "feedbackCount": 0}})
        self.reply({"error": "Unavailable in preview"}, 404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if self.path == "/api/native/inbox":
            group = "capture_" + hashlib.sha256((session["ownerId"] + ":" + body["requestId"]).encode()).hexdigest()
            captured = [task for task in tasks if task.get("captureGroupId") == group]
            if not captured:
                free = self.server.mode in ("free", "limit")
                basic = free and self.server.used >= 7
                if free and not basic:
                    self.server.used += 1
                source = body["source"]
                task = {**first, "id": group, "title": source[:180], "source": source,
                        "captureMode": "basic" if basic else "ai", "captureGroupId": group, "captureIndex": 0}
                tasks.append(task)
                captured = [task]
                self.server.revision += 1
            return self.reply({"state": self.server.snapshot(), "result": {"tasks": captured}})
        if self.path == "/api/native/handoff":
            if self.server.mode == "limit":
                return self.reply({"error": "You’ve used today’s Do This For Me handoff."}, 429)
            return self.reply({"error": "This preview keeps requests on your Mac. Choose 8th capture to test the limit."}, 400)
        if self.path == "/api/native/session":
            return self.reply(session)
        if self.path == "/api/native/workspace":
            if body.get("action") == "update_task":
                for task in tasks:
                    if task["id"] == body.get("id"):
                        task.update({key: value for key, value in body["task"].items() if key in task})
            self.server.revision += 1
            return self.reply({"state": self.server.snapshot()})
        self.do_GET()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=4578)
    parser.add_argument("--lifetime-sold", type=int, default=0, metavar="0–100",
                        help="Simulate existing founding Lifetime members.")
    parser.add_argument("--app", type=Path, help="Launch a local Mac Debug build and serve until it quits.")
    args = parser.parse_args()
    if not 0 <= args.lifetime_sold <= FOUNDING_LIMIT:
        parser.error("--lifetime-sold must be between 0 and 100")
    with Review(("127.0.0.1", args.port), Handler, args.lifetime_sold) as server:
        server.switch("limit")
        print(f"Sample membership workspace on port {server.server_port}", flush=True)
        if not args.app:
            server.serve_forever()
        else:
            contents = args.app.resolve() / "Contents"
            info = plistlib.loads((contents / "Info.plist").read_bytes())
            if info["CFBundleIdentifier"] not in {
                "dev.ethosapps.followthrough.local", "dev.ethosapps.followthrough.membershipreview",
            }:
                parser.error("Choose a local Followthrough Mac Debug build.")
            env = {
                **os.environ,
                "FOLLOWTHROUGH_SESSION": base64.b64encode(json.dumps(session).encode()).decode(),
                "FOLLOWTHROUGH_LOCAL_STORAGE": "membership-" + uuid.uuid4().hex,
                "FOLLOWTHROUGH_MEMBERSHIP_PREVIEW": "1",
            }
            child = subprocess.Popen([
                str(contents / "MacOS" / info["CFBundleExecutable"]),
                "-server", f"http://127.0.0.1:{server.server_port}",
                "-ApplePersistenceIgnoreState", "YES", "-followthrough.menuBar.visible", "YES",
            ], env=env, stdin=subprocess.DEVNULL, start_new_session=True)
            print(f"Mac preview process {child.pid}", flush=True)
            server.timeout = 0.5
            while child.poll() is None:
                server.handle_request()
            raise SystemExit(child.returncode)
