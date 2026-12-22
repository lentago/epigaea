#!/usr/bin/env bats
#
# Tests for scripts/office-wall-candles.py, run against a fake Twinkly server
# on localhost (three strings on three ports, 6 LEDs each). Co-authored with
# Claude: Chris directs and reviews; Claude wrote the tests.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/office-wall-candles.py"
  LOG="${BATS_TEST_TMPDIR}/calls"
  : >"$LOG"
  cat >"${BATS_TEST_TMPDIR}/fake.py" <<'PY'
import json, sys, threading, time
from http.server import BaseHTTPRequestHandler, HTTPServer
log, state = sys.argv[1], json.loads(sys.argv[2])
def make(n, s):
    s = {"mode": "color", "current": 0, "movies": ["Rainbow"], "free": 5000, "drop": 0, "jump": False, "fail": False, **s}
    movies = [{"id": i, "name": m} for i, m in enumerate(s["movies"])]
    session = {"n": 0, "calls": 0}
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def out(self, o, status=200):
            b = json.dumps({"code": 1000, **o}).encode()
            self.send_response(status); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
        def note(self, t): open(log, "a").write(f"{n} {t}\n")
        def ok(self):
            session["calls"] += 1
            if s["drop"] and session["calls"] == s["drop"]: session["n"] += 1
            if self.headers["X-Auth-Token"] == f"T{session['n']}": return True
            self.out({}, 401); return False
        def do_POST(self):
            raw = self.rfile.read(int(self.headers["Content-Length"])); p = self.path[9:]
            if p == "login":
                session["n"] += 1; return self.out({"authentication_token": f"T{session['n']}", "challenge-response": "R"})
            if not self.ok(): return
            if p == "movies/new":
                self.server.new = json.loads(raw); self.note("new " + self.server.new["name"]); return self.out({})
            if p == "movies/full":
                if s["fail"]: s["broken"] = True; return self.out({"code": 1104})
                if s["jump"]: s["mode"] = "movie"
                m = self.server.new; frames = len(raw) // (3 * m["leds_per_frame"])
                s["current"] = len(movies); movies.append({"id": len(movies), "name": m["name"]})
                self.note(f"full {frames}"); return self.out({"frames_number": frames})
            if s.get("broken"): return self.out({"code": 1105})
            if p == "led/mode": s["mode"] = json.loads(raw)["mode"]; self.note("mode " + s["mode"])
            if p == "movies/current": s["current"] = json.loads(raw)["id"]; self.note(f"current {s['current']}")
            self.out({})
        def do_GET(self):
            if not self.ok(): return
            self.out({"movies": {"movies": movies, "available_frames": s["free"]}, "gestalt": {"number_of_led": 6},
              "led/mode": {"mode": s["mode"]}, "movies/current": {"id": s["current"]},
              "led/layout/full": {"coordinates": [{"x": i / 6, "y": i / 6} for i in range(6)]}}[self.path[9:]])
    server = HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"127.0.0.1:{server.server_port}"
hosts = " ".join(make(n, s) for n, s in enumerate(state))
open(log + ".hosts.tmp", "w").write(hosts + "\n")
import os; os.rename(log + ".hosts.tmp", log + ".hosts")
time.sleep(30)
PY
}

teardown() {
  if [[ -n "${FAKE:-}" ]]; then kill "$FAKE" 2>/dev/null || true; fi
}

# load STATE [ARGS]: start the fake strings, run the script against them.
load() {
  python3 "${BATS_TEST_TMPDIR}/fake.py" "$LOG" "$1" 3>&- &
  FAKE=$!
  shift
  for _ in $(seq 100); do [[ -f "$LOG.hosts" ]] && break; sleep 0.05; done
  read -r -a hosts <"$LOG.hosts"
  run python3 "$SCRIPT" "$@" --hosts "${hosts[@]}"
}

@test "adds the three movies, whole, one string at a time" {
  load '[{}, {}, {}]'
  [ "$status" -eq 0 ]
  [ "$(cat "$LOG")" = "$(for n in 0 1 2; do for c in amber red blue; do printf '%s new Candle %s\n%s full 360\n' $n $c $n; done; done)" ]
}

@test "leaves movies that are already there, and puts the playing one back" {
  load '[{"mode": "movie", "current": 1, "movies": ["Rainbow", "Candle amber", "Candle red"]}]'
  [ "$status" -eq 0 ]
  [ "$(cat "$LOG")" = "0 new Candle blue
0 full 360
0 current 1" ]
}

@test "a string that loading pushes into movie mode gets its own mode back" {
  load '[{"mode": "color", "jump": true}]'
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$LOG")" = "0 mode color" ]
}

@test "a failed load is reported as itself, even if putting back fails too" {
  load '[{"mode": "movie", "fail": true}]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not put back mode movie"* ]]
  [[ "$output" == *"movies/full answered code 1104"* ]]
}

@test "nothing missing: writes nothing" {
  load '[{"mode": "movie", "movies": ["Candle amber", "Candle red", "Candle blue"]}]'
  [ "$status" -eq 0 ]
  [ ! -s "$LOG" ]
}

@test "a dry run writes nothing" {
  load '[{"mode": "movie"}]' --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would load Candle amber"* ]]
  [ ! -s "$LOG" ]
}

@test "different ids across the strings fail" {
  load '[{}, {"movies": ["Rainbow", "Other"]}]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"different ids"* ]]
}

@test "too little room: stops before writing" {
  load '[{"free": 700}]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"700 frames free, 1080 needed"* ]]
  [ ! -s "$LOG" ]
}

@test "a session taken over by HA is renewed" {
  load '[{"drop": 4}]'
  [ "$status" -eq 0 ]
  [ "$(grep -c full "$LOG")" -eq 3 ]
}

@test "the loop joins up and stays in the scene's colours" {
  run python3 - "$SCRIPT" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("candles", sys.argv[1])
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
spots = [{"x": i / 60, "y": i / 60} for i in range(60)]
for name, (_, dim, bright) in c.MOVIES.items():
    m = c.render(dim, bright, spots, 1); size = 3 * len(spots)
    assert len(m) == c.FRAMES * size
    f = [m[i * size:(i + 1) * size] for i in range(c.FRAMES)]
    step = lambda a, b: sum(abs(x - y) for x, y in zip(a, b)) / size
    usual = sorted(step(f[i], f[i + 1]) for i in range(c.FRAMES - 1))
    assert step(f[-1], f[0]) <= usual[-1], name
    for ch in range(3): assert max(m[ch::3]) <= max(dim[ch], bright[ch]), name
PY
  echo "$output"
  [ "$status" -eq 0 ]
}
