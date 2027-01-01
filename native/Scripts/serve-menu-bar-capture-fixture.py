#!/usr/bin/env python3
# Created by Cory McCabe
"""Disposable loopback workspace for the macOS menu bar capture regressions."""
import argparse
import copy
import hashlib
import json
import runpy
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event
from pathlib import Path
from zoneinfo import ZoneInfo


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=4527)
    parser.add_argument("--membership", action="store_true", help="Enable the plan and email settings for sheet tests.")
    args = parser.parse_args()
    base = runpy.run_path(str(Path(__file__).with_name("serve-navigation-fixture.py")))
    session = {**base["SESSION"], "ownerId": "menu-bar-capture-test"}
    initial = copy.deepcopy(base["WORKSPACE"])
    initial["settings"]["timeZone"] = "America/Los_Angeles"
    initial["settings"]["workDays"] = list(range(7))
    now = datetime.now(timezone.utc)
    task = {
        "id": "menu-bar-original", "title": "Original menu bar task",
        "projectId": "navigation-project", "notes": "", "source": "Fictional fixture",
        "steps": [], "estimateMinutes": 30, "remainingMinutes": 30,
        "priority": "medium", "status": "ready", "blockers": [], "splittable": True,
        "createdAt": now.isoformat(), "updatedAt": now.isoformat(),
    }
    if args.membership:
        initial["membership"] = {"status": "paid", "hasPro": True, "plan": "lifetime",
                                 "features": {"emailForwarding": True, "lockScreenWidgets": True, "controlCenterWidgets": True}}
    initial["tasks"] = [task]
    initial["blocks"] = [{
        "id": "menu-bar-block", "taskId": task["id"], "start": now.isoformat(),
        "end": (now + timedelta(hours=1)).isoformat(),
    }]
    state = {"workspace": copy.deepcopy(initial), "attempts": [], "workspaceReads": 0, "mode": "online"}

    release_rejection = Event()

    class Handler(BaseHTTPRequestHandler):
        def respond(self, status, payload):
            data = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == "/api/native/workspace":
                state["workspaceReads"] += 1
                self.respond(200, state["workspace"])
            elif self.path == "/__fixture/state":
                self.respond(200, state)
            else:
                self.respond(404, {"error": "Unavailable in fixture"})

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            workspace = state["workspace"]
            if self.path == "/__fixture/reset":
                state.update(workspace=copy.deepcopy(initial), attempts=[], workspaceReads=0, mode=body.get("mode", "online"))
                if state["mode"] == "late-night":
                    # Replay the reported gap without changing the Mac's clock.
                    start = datetime.now(timezone.utc) + timedelta(hours=6, minutes=43)
                    workspace = state["workspace"]
                    workspace["currentDate"] = datetime.now().date().isoformat()
                    workspace["settings"].update(timeZone=body["timeZone"],
                                                 workStart=start.astimezone().strftime("%H:00"), workEnd="23:59")
                    workspace["blocks"][0].update(start=start.isoformat(), end=(start + timedelta(minutes=30)).isoformat())
                self.respond(200, {})
            elif self.path == "/__fixture/mode":
                state["mode"] = body["mode"]
                if state["mode"] == "hold-rejection":
                    release_rejection.clear()
                else:
                    release_rejection.set()
                self.respond(200, {})
            elif self.path == "/api/native/session":
                # A previous run can leave an expired loopback-only Keychain session.
                self.respond(200, session)
            elif self.path == "/api/native/inbox":
                state["attempts"].append(body)
                if state["mode"] == "hold-rejection":
                    # Let the test open a second editor before the first response arrives.
                    release_rejection.wait(timeout=30)
                    self.respond(400, {"error": "Fictional capture needs editing"})
                    return
                if state["mode"] != "online":
                    self.respond(400 if state["mode"] == "rejected" else 503,
                                 {"error": "Fictional capture needs editing" if state["mode"] == "rejected"
                                  else "Fictional connection unavailable"})
                    return
                group = "capture_" + hashlib.sha256(
                    (session["ownerId"] + ":" + body["requestId"]).encode()
                ).hexdigest()
                captured = [item for item in workspace["tasks"] if item.get("captureGroupId") == group]
                if not captured:
                    captured = [{**task, "id": group, "title": body["source"],
                                 "source": body["source"], "captureGroupId": group, "captureIndex": 0}]
                    if body["source"].startswith("Prepare the studio for Friday"):
                        # The app can sync a new device time zone after the fixture starts.
                        today = datetime.now(ZoneInfo(workspace["settings"]["timeZone"])).date()
                        captured[0].update(
                            title="Prepare the studio", priority="high", notBefore=today.isoformat(),
                            dueDate=(today + timedelta(days=1)).isoformat(),
                            notes="Use the upstairs studio.",
                            steps=[{"id": str(index), "title": title, "done": False}
                                   for index, title in enumerate(["Charge camera batteries", "Set up the lights", "Check audio"])],
                        )
                    elif body["source"].startswith("Pick up coffee"):
                        captured[0]["projectId"] = None
                    workspace["tasks"] += captured
                    workspace["revision"] += 1
                self.respond(200, {"state": workspace, "result": {"tasks": captured}})
            elif self.path == "/api/native/workspace":
                if body.get("action") == "update_task":
                    for item in workspace["tasks"]:
                        if item["id"] == body["id"]:
                            item.update({key: value for key, value in body["task"].items()
                                         if key != "expectedUpdatedAt"})
                            item["updatedAt"] = datetime.now(timezone.utc).isoformat()
                elif body.get("action") == "update_settings":
                    workspace["settings"].update(body["settings"])
                else:
                    self.respond(400, {"error": "Unsupported fixture mutation"})
                    return
                workspace["revision"] += 1
                self.respond(200, {"state": workspace})
            else:
                self.respond(404, {"error": "Unavailable in fixture"})

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    directory = Path("/tmp/ft-menu-bar-capture")
    directory.mkdir(exist_ok=True)
    (directory / "fixture.json").write_text(json.dumps({
        "server": f"http://127.0.0.1:{args.port}", "session": session,
    }))
    print(f"Fictional menu bar capture fixture: http://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
