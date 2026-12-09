#!/usr/bin/env python3
"""A stand-in for the three GitHub endpoints scripts/lab-status-ci-checks.py
calls, for tests/lab_status_ci_checks.bats.

Usage: fake_github.py SCENARIO.json REQUEST_LOG PORT_FILE

The scenario is re-read on every request, so a test can change it between
polls. Keys:
  repos      [{"full_name", "archived"}]
  runs       {repo: [{"id", "run_attempt", "created_at", "updated_at"}]}
  jobs       {"<run id>": [{"name", "conclusion", "completed_at", "html_url"}]}
  remaining  X-RateLimit-Remaining to send (default 4999)
  page_size  runs per page (default 100; the script always asks for 100)
  fail       {"<path prefix>": status}: answer that status instead
  slow       {"<path prefix>": seconds}: wait that long before answering
Run lists honour `created=A..B` and paginate with a Link header. Every
request is logged as "<path>?<query> <Authorization>".
"""
import json
import os
import sys
import time
import urllib.parse
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCENARIO, LOG, PORT_FILE = sys.argv[1:4]


def ts(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_json(self, status, body, link=None):
        scenario = self.scenario
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("X-RateLimit-Remaining", str(scenario.get("remaining", 4999)))
        if link:
            self.send_header("Link", f'<{link}>; rel="next"')
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        with open(SCENARIO) as f:
            self.scenario = json.load(f)
        with open(LOG, "a") as f:
            f.write(f"{self.path} {self.headers.get('Authorization')}\n")
        url = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        parts = url.path.strip("/").split("/")
        for prefix, seconds in self.scenario.get("slow", {}).items():
            if url.path.startswith(prefix):
                time.sleep(seconds)
        for prefix, status in self.scenario.get("fail", {}).items():
            if url.path.startswith(prefix):
                return self.send_json(status, {"message": "fake failure"})

        if parts[:1] == ["orgs"] and parts[2:] == ["repos"]:
            return self.send_json(200, self.scenario.get("repos", []))

        if parts[:1] == ["repos"] and parts[3:5] == ["actions", "runs"] and len(parts) == 5:
            repo = "/".join(parts[1:3])
            runs = self.scenario.get("runs", {}).get(repo, [])
            lo, hi = query["created"].split("..")
            runs = [r for r in runs if ts(lo) <= ts(r["created_at"]) <= ts(hi)]
            per, page = self.scenario.get("page_size", 100), int(query.get("page", 1))
            chunk = runs[(page - 1) * per:page * per]
            link = None
            if page * per < len(runs):
                query["page"] = str(page + 1)
                link = (f"http://{self.headers['Host']}{url.path}?"
                        + urllib.parse.urlencode(query))
            return self.send_json(200, {"total_count": len(runs), "workflow_runs": chunk}, link)

        if parts[:1] == ["repos"] and len(parts) == 7 and parts[6] == "jobs":
            jobs = self.scenario.get("jobs", {}).get(parts[5], [])
            return self.send_json(200, {"total_count": len(jobs), "jobs": jobs})

        return self.send_json(404, {"message": "Not Found"})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE + ".tmp", "w") as f:
    f.write(str(server.server_address[1]))
os.replace(PORT_FILE + ".tmp", PORT_FILE)
server.serve_forever()
