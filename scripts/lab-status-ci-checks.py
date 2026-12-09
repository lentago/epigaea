#!/usr/bin/env python3
"""Failed CI checks across the public lentago repos, for Lens 2 of the Lentago
Lab Status dashboard (#699). Behind `sensor.ci_checks_feed`
(packages/lab_status_ci_checks.yaml), polled every 15 minutes.

The counting matches drosera's "Failed checks" panels on the GitHub — Actions
dashboard (drosera#349), so the two can be compared:

- a check is a GitHub Actions job;
- it failed when its conclusion is `failure` or `timed_out` (not cancelled,
  skipped, neutral or action_required);
- every attempt counts, so a re-run that fails again counts again;
- a job whose name starts with `agent-pr-gate` is left out. That gate fails
  on every runner-App pull request event until a person approves the head, so
  its failures are approval holds, not broken builds (#717; drosera#358 drops
  them from its panels too). Failures already cached are dropped as well;
- a job is dated by its `completed_at` and counted when that falls in the last
  7 days.

How it gets the jobs
--------------------
Once a day a full listing reads the public, non-archived repos of the
`lentago` org and each repo's completed workflow runs created in the last 7
days. Every other poll lists only the runs created in the last 6 hours
(LAB_CI_RECENT_S) and merges them into the cached listing, dropping runs
created before the window. A page of 100 runs is about 1.25 MB, so listing the
whole week every poll would download about 25 MB each time (#702). GitHub
returns at most 1,000 runs for a filtered list, so a range holding more is
split in two until each part fits, and a long list's pages are fetched at once.

A run is listed by when it was created, and only once it has completed. A
run that completes within 6 hours of its creation shows up at the next poll.
One that takes longer, from a long queue, a long job or a re-run, waits for
the next daily full listing (LAB_CI_FULL_EVERY_S), so its failures can show up
to a day late. GitHub-hosted jobs stop at 6 hours, so in this fleet that is
mostly re-runs. A re-run of a run created more than 7 days ago is never read,
even when it fails inside the window. betula's feed, behind drosera's panels,
lists runs created in the last 24 hours, so it never sees a run that completes
or is re-run more than a day after its creation.

For every run attempt it has not seen, it reads the run's jobs with
`filter=all` (every attempt's jobs, one call per run) and keeps only the
failed ones. What it has read is cached in the state file, so a run costs one
jobs call once. A run whose attempt number goes up is read again.

A poll reads at most LAB_CI_MAX_READS (200) runs, newest first, and stops
early when its time budget (LAB_CI_BUDGET_S, 35 s from the start of the poll)
runs out, GitHub's remaining rate
drops below LAB_CI_MIN_REMAINING (1,000), or GitHub answers 401, 403 or 429;
the next poll carries on. The state is saved after the listing and after
every batch, so a poll that Home Assistant's command_timeout kills keeps what
it read. A batch is one run per worker, so the batch in flight when the budget
runs out ends within one 10-second request timeout: a poll that starts reading
finishes in about 45 s, inside the package's 60 s command_timeout. The listing
itself is bounded only by those request timeouts; it takes about 4 s, or 17 s
for the daily full listing. Any other error on one run skips that run; after three polls of
errors it is set aside as unreadable (`unreadable_runs`), so one bad run
cannot keep the first fill from finishing. The first fill after the package
deploys has about 2,000 runs to read, so it takes ten or more polls, about
three hours. Until then `pending_runs` is above 0 and the lens says it is
filling in. A poll within LAB_CI_FRESH_S (300 s) of the last good listing,
with nothing pending, reads the cache only, so a Home Assistant restart does
not wait on GitHub.

Budget, at the 7 days to 2026-12-09 (25 repos, about 2,000 runs a week): a
6-hour poll makes about 27 calls (the repos list and one runs call per repo,
two for a busy one) and about 1 MB; the daily full listing about 45 calls and
25 MB; and each new run costs one small jobs call, about 12 an hour. At four
polls an hour that is about 120 requests an hour, under 3% of the token's
5,000, and about 120 MB a day. The first fill adds about 2,000 jobs calls over
its polls.

Token: LAB_CI_AUTH in the environment (the full header value, for tests), else
`github_lab_status_auth` in /config/secrets.yaml, the read-only, public-repos
token packages/github_activity.yaml already uses. It is never printed.

Output: one JSON object (schema 1) on stdout.
  generated_at   when the last complete listing ran (the data's "as of"),
                 null until one has
  full_listing_at  when the last full 7-day listing ran
  listing        "full" or "recent": the kind of the last listing
  checked_at     this poll
  window_start   now minus 7 days
  total          failed checks in the window
  by_repo        {repo: count}, repos with failures only, most first
  hourly         {repo: [[ms, count], ...]}: per UTC hour, stamped at the
                 middle of the hour so a bar sits over its hour
  top            the 15 checks that failed most: check ("repo / job"), repo,
                 job, count, last_failed_at, last_url (the newest failure)
  repos, runs    repos listed and runs in the window at the last listing
  pending_runs   runs listed but not read yet
  unreadable_runs  runs set aside after three polls of errors (left out)
  requests       GitHub calls this poll; rate_remaining after them
  error          null, or what stopped this poll (no token value in it)
Job names and repo names are public; no actor, commit or log text is kept.

State: LAB_CI_STATE (default /config/.lab-status/ci-checks.json, gitignored).
Environment for tests: LAB_CI_API_ROOT, LAB_CI_NOW (epoch seconds),
LAB_CI_SECRETS, LAB_CI_BUDGET_S, LAB_CI_FRESH_S, LAB_CI_MIN_REMAINING,
LAB_CI_MAX_READS, LAB_CI_WORKERS, LAB_CI_LIST_CAP, LAB_CI_PER_PAGE,
LAB_CI_RECENT_S, LAB_CI_FULL_EVERY_S, LAB_CI_REPOS (a comma list: only these
repos, for a cheap check by hand). Stdlib only, so it runs in the Home
Assistant container.
Exit 0 whenever it printed JSON; 1 only if it could not.
"""
import fcntl
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

OWNER = "lentago"
WINDOW_S = 7 * 86400
FAILED = ("failure", "timed_out")
HOLD_PREFIX = "agent-pr-gate"  # approval holds, not failed checks (#717)
TOP_N = 15
SECRET_KEY = "github_lab_status_auth"

API_ROOT = os.environ.get("LAB_CI_API_ROOT", "https://api.github.com").rstrip("/")
STATE_PATH = Path(os.environ.get("LAB_CI_STATE", "/config/.lab-status/ci-checks.json"))
SECRETS_PATH = Path(os.environ.get("LAB_CI_SECRETS", "/config/secrets.yaml"))
BUDGET_S = float(os.environ.get("LAB_CI_BUDGET_S", "35"))
FRESH_S = float(os.environ.get("LAB_CI_FRESH_S", "300"))
MIN_REMAINING = int(os.environ.get("LAB_CI_MIN_REMAINING", "1000"))
LIST_CAP = int(os.environ.get("LAB_CI_LIST_CAP", "1000"))  # GitHub's cap on a filtered run list
PER_PAGE = int(os.environ.get("LAB_CI_PER_PAGE", "100"))
RECENT_S = int(os.environ.get("LAB_CI_RECENT_S", str(6 * 3600)))
FULL_EVERY_S = int(os.environ.get("LAB_CI_FULL_EVERY_S", str(24 * 3600)))
MAX_READS = int(os.environ.get("LAB_CI_MAX_READS", "200"))
WORKERS = int(os.environ.get("LAB_CI_WORKERS", "4"))
ONLY_REPOS = set(filter(None, os.environ.get("LAB_CI_REPOS", "").split(",")))
STOP_STATUSES = (401, 403, 429)  # bad token or rate limited: stop reading this poll
UNREADABLE_AFTER = 3  # polls a run's jobs may fail before it is set aside
LINK_NEXT_RE = re.compile(r'<([^>]+)>;\s*rel="next"')


class GitHubError(Exception):
    def __init__(self, status, what):
        super().__init__(f"GitHub HTTP {status} on {what}")
        self.status = status


def iso(epoch):
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_ts(value):
    if not value:
        return None
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def read_token():
    token = os.environ.get("LAB_CI_AUTH", "")
    if token:
        return token
    try:
        text = SECRETS_PATH.read_text()
    except OSError:
        return ""
    for line in text.splitlines():
        if line.startswith(SECRET_KEY + ":"):
            value = line[len(SECRET_KEY) + 1:].strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            return value
    return ""


class GitHub:
    def __init__(self, auth):
        self.headers = {
            "Authorization": auth,
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "epigaea-home-assistant",
        }
        self.requests = 0
        self.remaining = None
        self._lock = threading.Lock()

    def get(self, url, what):
        """GET a URL; return (json, next_url). Raises GitHubError."""
        with self._lock:
            self.requests += 1
        req = urllib.request.Request(url, headers=self.headers)
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                body = resp.read()
                headers = resp.headers
        except urllib.error.HTTPError as exc:
            self._note_rate(exc.headers)
            raise GitHubError(exc.code, what) from None
        except (urllib.error.URLError, OSError) as exc:
            raise GitHubError(type(exc).__name__, what) from None
        self._note_rate(headers)
        try:
            data = json.loads(body)
        except ValueError:
            raise GitHubError("bad JSON", what) from None
        match = LINK_NEXT_RE.search(headers.get("Link") or "")
        return data, (match.group(1) if match else None)

    def _note_rate(self, headers):
        value = (headers or {}).get("X-RateLimit-Remaining")
        if value is not None and value.isdigit():
            with self._lock:
                self.remaining = int(value) if self.remaining is None else min(self.remaining, int(value))

    def url(self, path, params):
        return f"{API_ROOT}{path}?" + urllib.parse.urlencode({"per_page": PER_PAGE, **params}, safe=":.")

    def public_repos(self):
        out = []
        url = self.url(f"/orgs/{OWNER}/repos", {"type": "public"})
        while url:
            data, url = self.get(url, "the repos list")
            out.extend(r["full_name"] for r in data if not r.get("archived"))
        if ONLY_REPOS:
            out = [r for r in out if r in ONLY_REPOS]
        return sorted(out)

    def completed_runs(self, repo, start, end, pages):
        """Completed runs created in [start, end]; splits ranges over the cap.

        Page 1 gives the total, and the remaining pages are fetched at once on
        the `pages` pool. The `created` range is fixed, so runs created while
        it is read cannot shift the pages.
        """
        path = f"/repos/{repo}/actions/runs"
        params = {"status": "completed", "exclude_pull_requests": "true",
                  "created": f"{iso(start)}..{iso(end)}"}
        data, _ = self.get(self.url(path, params), f"{repo} runs")
        total = data.get("total_count", 0)
        if total > LIST_CAP and end - start > 60:
            mid = start + (end - start) // 2
            return (self.completed_runs(repo, start, mid, pages)
                    + self.completed_runs(repo, mid + 1, end, pages))
        runs = list(data.get("workflow_runs", []))
        last = min(-(-total // PER_PAGE), max(LIST_CAP // PER_PAGE, 1))
        urls = [self.url(path, {**params, "page": n}) for n in range(2, last + 1)]
        for data, _ in pages.map(lambda u: self.get(u, f"{repo} runs"), urls):
            runs.extend(data.get("workflow_runs", []))
        return runs

    def run_jobs(self, repo, run_id):
        jobs = []
        url = self.url(f"/repos/{repo}/actions/runs/{run_id}/jobs", {"filter": "all"})
        while url:
            data, url = self.get(url, f"{repo} run jobs")
            jobs.extend(data.get("jobs", []))
        return jobs


def load_state():
    try:
        state = json.loads(STATE_PATH.read_text())
        if state.get("version") == 2:
            return state
    except (OSError, ValueError):
        pass
    # listed: {"repo#run_id": [attempt, updated_at, created_at]} (epoch seconds)
    return {"version": 2, "listed_at": None, "full_at": None, "repos": 0,
            "listed": {}, "runs": {}, "failures": {}}


def save_state(state):
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE_PATH.with_name(STATE_PATH.name + ".tmp")
    tmp.write_text(json.dumps(state, separators=(",", ":")))
    os.replace(tmp, STATE_PATH)


def counted(name):
    """False for an agent-pr-gate job: its failure is an approval hold."""
    return not name.startswith(HOLD_PREFIX)


def failed_jobs(jobs, run_updated):
    out = []
    for job in jobs:
        name = job.get("name") or "?"
        if job.get("conclusion") not in FAILED or not counted(name):
            continue
        ts = parse_ts(job.get("completed_at")) or run_updated
        out.append([name, int(ts), job["conclusion"], job.get("html_url")])
    return out


def refresh(state, gh, now, started):
    """List runs and read new ones into state. Returns an error string or None.

    A full listing covers the 7-day window and replaces the cached one; it runs
    once every FULL_EVERY_S. Other polls list only runs created in the last
    RECENT_S and merge them in, which catches new runs and re-runs of recent
    ones at a fraction of the bytes (a page of 100 runs is about 1.25 MB).
    """
    start = int(now - WINDOW_S)
    full = not state["full_at"] or now - state["full_at"] >= FULL_EVERY_S
    since = start if full else max(start, int(now - RECENT_S))
    try:
        repos = gh.public_repos()
        found = {}
        with ThreadPoolExecutor(WORKERS) as pool, ThreadPoolExecutor(WORKERS) as pages:
            for repo, runs in zip(repos, pool.map(
                    lambda r: gh.completed_runs(r, since, int(now), pages), repos)):
                for run in runs:
                    found[f"{repo}#{run['id']}"] = [
                        run.get("run_attempt", 1),
                        int(parse_ts(run.get("updated_at")) or now),
                        int(parse_ts(run.get("created_at")) or now)]
    except GitHubError as exc:
        return str(exc)
    if full:
        listed = found
        state["full_at"] = int(now)
    else:
        listed = {k: v for k, v in {**state["listed"], **found}.items() if v[2] >= start}
    state["listed"], state["repos"], state["listed_at"] = listed, len(repos), int(now)
    state["listing"] = "full" if full else "recent"
    # A run no longer listed was created before the window (or deleted).
    state["runs"] = {k: v for k, v in state["runs"].items() if k in listed}
    state["failures"] = {k: v for k, v in state["failures"].items() if k in listed}
    save_state(state)

    todo = sorted((k for k, v in listed.items()
                   if state["runs"].get(k, {}).get("a") != v[0]),
                  key=lambda k: listed[k][1], reverse=True)[:MAX_READS]
    error, stop = None, False

    def read(key):
        repo, run_id = key.split("#")
        try:
            return key, gh.run_jobs(repo, run_id), None
        except GitHubError as exc:
            return key, None, exc

    with ThreadPoolExecutor(WORKERS) as pool:
        for i in range(0, len(todo), WORKERS):
            if time.monotonic() - started > BUDGET_S:
                if i == 0:
                    error = f"listing took over {BUDGET_S:.0f} s; reading resumes next poll"
                break
            if gh.remaining is not None and gh.remaining < MIN_REMAINING:
                error = f"GitHub rate below {MIN_REMAINING}; reading resumes next poll"
                break
            for key, jobs, exc in pool.map(read, todo[i:i + WORKERS]):
                attempt, updated = listed[key][:2]
                if exc is None:
                    state["runs"][key] = {"a": attempt, "f": failed_jobs(jobs, updated)}
                    state["failures"].pop(key, None)
                    continue
                if exc.status == 404:  # a deleted run drops out of the next listing
                    continue
                error = error or str(exc)
                if exc.status in STOP_STATUSES:
                    stop = True
                    continue
                # Anything else is this run's trouble: skip it and read the rest.
                # After UNREADABLE_AFTER polls it is set aside as unreadable, so
                # one bad run cannot hold the lens in "filling in" for good.
                state["failures"][key] = state["failures"].get(key, 0) + 1
                if state["failures"][key] >= UNREADABLE_AFTER:
                    state["runs"][key] = {"a": attempt, "f": [], "x": 1}
            # Saved after every batch: if Home Assistant's command_timeout kills
            # a slow poll, what it read is kept.
            save_state(state)
            if stop:
                break
    return error


def summarise(state, gh, now, error):
    start = now - WINDOW_S
    by_repo, hourly, checks = {}, {}, {}
    for key, run in state["runs"].items():
        repo = key.split("#")[0]
        for name, ts, _conclusion, url in run["f"]:
            # counted() here too: runs read before #717 still hold gate failures.
            if not start < ts <= now or not counted(name):
                continue
            by_repo[repo] = by_repo.get(repo, 0) + 1
            hour = int(ts // 3600 * 3600 + 1800) * 1000
            buckets = hourly.setdefault(repo, {})
            buckets[hour] = buckets.get(hour, 0) + 1
            check = checks.setdefault((repo, name), {"count": 0, "last": 0, "url": None})
            check["count"] += 1
            if ts >= check["last"]:
                check["last"], check["url"] = ts, url
    order = sorted(by_repo, key=lambda r: (-by_repo[r], r))
    top = sorted(checks.items(), key=lambda kv: (-kv[1]["count"], f"{kv[0][0]} / {kv[0][1]}"))
    pending = sum(1 for k, v in state["listed"].items()
                  if state["runs"].get(k, {}).get("a") != v[0])
    return {
        "schema": 1,
        "generated_at": iso(state["listed_at"]) if state["listed_at"] else None,
        "full_listing_at": iso(state["full_at"]) if state["full_at"] else None,
        "listing": state.get("listing"),
        "checked_at": iso(now),
        "window_start": iso(start),
        "total": sum(by_repo.values()),
        "by_repo": {r: by_repo[r] for r in order},
        "hourly": {r: sorted([h, n] for h, n in hourly[r].items()) for r in order},
        "top": [{"check": f"{repo} / {name}", "repo": repo, "job": name,
                 "count": c["count"], "last_failed_at": iso(c["last"]), "last_url": c["url"]}
                for (repo, name), c in top[:TOP_N]],
        "repos": state["repos"],
        "runs": len(state["listed"]),
        "pending_runs": pending,
        "unreadable_runs": sum(1 for k in state["listed"] if state["runs"].get(k, {}).get("x")),
        "requests": gh.requests if gh else 0,
        "rate_remaining": gh.remaining if gh else None,
        "error": error,
    }


def main():
    started = time.monotonic()
    now = float(os.environ.get("LAB_CI_NOW") or time.time())
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    lock = open(STATE_PATH.with_name(STATE_PATH.name + ".lock"), "w")
    state = load_state()
    gh, error = None, None
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        error = "another poll is running; showing the cache"
    else:
        pending = any(state["runs"].get(k, {}).get("a") != v[0]
                      for k, v in state["listed"].items())
        fresh = state["listed_at"] and now - state["listed_at"] < FRESH_S and not pending
        if not fresh:
            token = read_token()
            if not token:
                error = f"no {SECRET_KEY} value in {SECRETS_PATH}"
            else:
                gh = GitHub(token)
                error = refresh(state, gh, now, started)
                save_state(state)
    print(json.dumps(summarise(state, gh, now, error), separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
