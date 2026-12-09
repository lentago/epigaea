#!/usr/bin/env bats
#
# Tests for scripts/lab-status-ci-checks.py, the collector behind
# `sensor.ci_checks_feed` on Lens 2 of the Lentago Lab Status dashboard (#699).
# Each test starts a fake GitHub (tests/fixtures/ci_checks/fake_github.py) on
# a free local port, polls it with a fixed clock, and checks the JSON printed.
# The counting must match drosera's failed-checks panels: a check is a job,
# failed is `failure` or `timed_out`, every attempt counts, by completion time,
# over the last 7 days, and `agent-pr-gate` approval holds are left out (#717).

NOW_ISO=2026-12-09T12:00:00Z

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/lab-status-ci-checks.py"
  PACKAGE="${BATS_TEST_DIRNAME}/../packages/lab_status_ci_checks.yaml"
  W="$BATS_TEST_TMPDIR"
  SCEN="$W/scenario.json"
  REQLOG="$W/requests.log"
  : > "$REQLOG"
  base_scenario > "$SCEN"
  python3 "${BATS_TEST_DIRNAME}/fixtures/ci_checks/fake_github.py" "$SCEN" "$REQLOG" "$W/port" 3>&- &
  FAKE_PID=$!
  for _ in $(seq 50); do [ -f "$W/port" ] && break; sleep 0.1; done
  export LAB_CI_API_ROOT="http://127.0.0.1:$(cat "$W/port")"
  export LAB_CI_STATE="$W/state/ci-checks.json"
  export LAB_CI_SECRETS="$W/secrets.yaml"
  export LAB_CI_AUTH="Bearer test-token-xyz"
  export LAB_CI_FRESH_S=0
  at "$NOW_ISO"
}

teardown() {
  kill "$FAKE_PID" 2>/dev/null || true
}

at() {
  LAB_CI_NOW=$(date -u -d "$1" +%s)
  export LAB_CI_NOW
}

poll() {
  python3 "$SCRIPT"
}

# Two live repos and one archived. alpha's run 101 has one job of every
# conclusion; run 102 is on its second attempt and `filter=all` returns both
# attempts' jobs; run 103 was created before the window. beta has one failure.
base_scenario() {
  cat <<'EOF'
{
  "repos": [
    {"full_name": "lentago/alpha", "archived": false},
    {"full_name": "lentago/beta", "archived": false},
    {"full_name": "lentago/old", "archived": true}
  ],
  "runs": {
    "lentago/alpha": [
      {"id": 101, "run_attempt": 1, "created_at": "2026-12-09T10:00:00Z", "updated_at": "2026-12-09T10:20:00Z"},
      {"id": 102, "run_attempt": 2, "created_at": "2026-12-08T09:00:00Z", "updated_at": "2026-12-08T11:00:00Z"},
      {"id": 103, "run_attempt": 1, "created_at": "2026-12-01T09:00:00Z", "updated_at": "2026-12-01T09:20:00Z"}
    ],
    "lentago/beta": [
      {"id": 201, "run_attempt": 1, "created_at": "2026-12-09T10:05:00Z", "updated_at": "2026-12-09T10:25:00Z"}
    ],
    "lentago/old": [
      {"id": 301, "run_attempt": 1, "created_at": "2026-12-09T10:00:00Z", "updated_at": "2026-12-09T10:20:00Z"}
    ]
  },
  "jobs": {
    "101": [
      {"name": "lint", "conclusion": "failure", "completed_at": "2026-12-09T10:10:00Z", "html_url": "https://example.invalid/101/lint"},
      {"name": "test", "conclusion": "timed_out", "completed_at": "2026-12-09T10:15:00Z", "html_url": "https://example.invalid/101/test"},
      {"name": "build", "conclusion": "cancelled", "completed_at": "2026-12-09T10:15:00Z"},
      {"name": "docs", "conclusion": "skipped", "completed_at": "2026-12-09T10:15:00Z"},
      {"name": "deploy", "conclusion": "success", "completed_at": "2026-12-09T10:15:00Z"},
      {"name": "check", "conclusion": "neutral", "completed_at": "2026-12-09T10:15:00Z"},
      {"name": "gate", "conclusion": "action_required", "completed_at": "2026-12-09T10:15:00Z"}
    ],
    "102": [
      {"name": "lint", "conclusion": "failure", "completed_at": "2026-12-08T09:30:00Z", "html_url": "https://example.invalid/102/lint/1"},
      {"name": "lint", "conclusion": "failure", "completed_at": "2026-12-08T10:50:00Z", "html_url": "https://example.invalid/102/lint/2"},
      {"name": "test", "conclusion": "success", "completed_at": "2026-12-08T10:55:00Z"}
    ],
    "103": [
      {"name": "lint", "conclusion": "failure", "completed_at": "2026-12-01T09:10:00Z"}
    ],
    "201": [
      {"name": "docs-check / docs-check", "conclusion": "failure", "completed_at": "2026-12-09T10:20:00Z", "html_url": "https://example.invalid/201/docs"}
    ],
    "301": [
      {"name": "lint", "conclusion": "failure", "completed_at": "2026-12-09T10:10:00Z"}
    ]
  }
}
EOF
}

# Apply a jq filter to the scenario in place.
scenario() {
  jq "$1" "$SCEN" > "$SCEN.new" && mv "$SCEN.new" "$SCEN"
}

jobs_reads() {
  grep -c '/jobs?' "$REQLOG" || true
}

@test "counts failure and timed_out jobs only, every attempt, in the last 7 days" {
  run poll
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.schema == 1 and .total == 5' >/dev/null
  echo "$output" | jq -e '.by_repo == {"lentago/alpha": 4, "lentago/beta": 1}' >/dev/null
  echo "$output" | jq -e '(.by_repo | keys_unsorted) == ["lentago/alpha", "lentago/beta"]' >/dev/null
  echo "$output" | jq -e '.generated_at == "2026-12-09T12:00:00Z" and .window_start == "2026-12-02T12:00:00Z"' >/dev/null
  echo "$output" | jq -e '.repos == 2 and .runs == 3 and .pending_runs == 0 and .error == null' >/dev/null
}

@test "agent-pr-gate approval holds are neither counted nor stored" {
  scenario '.jobs["201"] += [
    {"name": "agent-pr-gate / agent-pr-gate", "conclusion": "failure", "completed_at": "2026-12-09T10:21:00Z"},
    {"name": "agent-pr-gate", "conclusion": "failure", "completed_at": "2026-12-09T10:22:00Z"}]'
  run poll
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.total == 5 and .by_repo["lentago/beta"] == 1' >/dev/null
  echo "$output" | jq -e '[.top[].job | select(startswith("agent-pr-gate"))] == []' >/dev/null
  jq -e '[.runs[].f[][0] | select(startswith("agent-pr-gate"))] == []' "$LAB_CI_STATE" >/dev/null
}

@test "agent-pr-gate failures cached before #717 stop counting at the next poll" {
  run poll
  [ "$status" -eq 0 ]
  # A state file written before the change still holds a gate failure.
  local ts
  ts=$(date -u -d 2026-12-09T10:21:00Z +%s)
  jq --argjson ts "$ts" '.runs["lentago/beta#201"].f += [["agent-pr-gate / agent-pr-gate", $ts, "failure", null]]' \
    "$LAB_CI_STATE" > "$LAB_CI_STATE.new" && mv "$LAB_CI_STATE.new" "$LAB_CI_STATE"
  run poll
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.total == 5 and .by_repo["lentago/beta"] == 1 and .pending_runs == 0' >/dev/null
  [ "$(jobs_reads)" -eq 3 ]
}

@test "the top checks rank by count, then by name, with the newest failure's link" {
  run poll
  echo "$output" | jq -e '[.top[] | .check] == ["lentago/alpha / lint", "lentago/alpha / test", "lentago/beta / docs-check / docs-check"]' >/dev/null
  echo "$output" | jq -e '.top[0] | .count == 3 and .repo == "lentago/alpha" and .job == "lint"' >/dev/null
  echo "$output" | jq -e '.top[0] | .last_failed_at == "2026-12-09T10:10:00Z" and .last_url == "https://example.invalid/101/lint"' >/dev/null
}

@test "hourly buckets are per repo and sit at the middle of each UTC hour" {
  run poll
  local h0930 h1030 h0910
  h0930=$(( $(date -u -d 2026-12-08T09:30:00Z +%s) * 1000 ))
  h1030=$(( $(date -u -d 2026-12-08T10:30:00Z +%s) * 1000 ))
  h0910=$(( $(date -u -d 2026-12-09T10:30:00Z +%s) * 1000 ))
  echo "$output" | jq -e --argjson a "$h0930" --argjson b "$h1030" --argjson c "$h0910" \
    '.hourly["lentago/alpha"] == [[$a, 1], [$b, 1], [$c, 2]] and .hourly["lentago/beta"] == [[$c, 1]]' >/dev/null
}

@test "an archived repo and a run created before the window are never read" {
  run poll
  [ "$status" -eq 0 ]
  # `run` + status, not a bare `!`: errexit ignores a negated command.
  run grep -q 'lentago/old' "$REQLOG"
  [ "$status" -eq 1 ]
  run grep -q '/runs/103/jobs' "$REQLOG"
  [ "$status" -eq 1 ]
  grep -q 'filter=all' "$REQLOG"
}

@test "a run is read once, and a re-run of a recent run is read at the next poll" {
  poll >/dev/null
  [ "$(jobs_reads)" -eq 3 ]
  : > "$REQLOG"
  run poll
  [ "$(jobs_reads)" -eq 0 ]
  echo "$output" | jq -e '.total == 5' >/dev/null

  scenario '.runs["lentago/alpha"][0].run_attempt = 2
    | .jobs["101"] += [{"name": "lint", "conclusion": "timed_out", "completed_at": "2026-12-09T11:00:00Z"}]'
  : > "$REQLOG"
  run poll
  [ "$(jobs_reads)" -eq 1 ]
  grep -q '/runs/101/jobs' "$REQLOG"
  echo "$output" | jq -e '.total == 6 and .by_repo["lentago/alpha"] == 5' >/dev/null
}

@test "a re-run of an older run waits for the daily full listing" {
  poll >/dev/null
  # Run 102 was created 27 hours before; re-run it and fail again.
  scenario '.runs["lentago/alpha"][1].run_attempt = 3
    | .jobs["102"] += [{"name": "lint", "conclusion": "failure", "completed_at": "2026-12-09T13:00:00Z"}]'
  at 2026-12-09T14:00:00Z
  run poll
  echo "$output" | jq -e '.listing == "recent" and .total == 5' >/dev/null
  at 2026-12-10T12:00:00Z
  run poll
  echo "$output" | jq -e '.listing == "full" and .full_listing_at == "2026-12-10T12:00:00Z"' >/dev/null
  echo "$output" | jq -e '.by_repo["lentago/alpha"] == 5' >/dev/null
}

@test "between full listings a poll lists only the last 6 hours and merges them in" {
  run poll
  echo "$output" | jq -e '.listing == "full" and .full_listing_at == "2026-12-09T12:00:00Z"' >/dev/null
  grep -q 'created=2026-12-02T12:00:00Z..2026-12-09T12:00:00Z' "$REQLOG"
  scenario '.runs["lentago/beta"] += [{"id": 202, "run_attempt": 1, "created_at": "2026-12-09T15:00:00Z", "updated_at": "2026-12-09T15:10:00Z"}]
    | .jobs["202"] = [{"name": "lint", "conclusion": "failure", "completed_at": "2026-12-09T15:05:00Z"}]'
  : > "$REQLOG"
  at 2026-12-09T16:00:00Z
  local out
  out=$(poll)
  echo "$out" | jq -e '.listing == "recent" and .full_listing_at == "2026-12-09T12:00:00Z"' >/dev/null
  echo "$out" | jq -e '.runs == 4 and .total == 6 and .by_repo["lentago/beta"] == 2' >/dev/null
  grep -q 'created=2026-12-09T10:00:00Z..2026-12-09T16:00:00Z' "$REQLOG"
  run grep -q 'created=2026-12-02' "$REQLOG"
  [ "$status" -eq 1 ]
}

@test "a run list over GitHub's cap is split until each part fits" {
  export LAB_CI_LIST_CAP=1 LAB_CI_PER_PAGE=1
  run poll
  echo "$output" | jq -e '.runs == 3 and .total == 5 and .error == null' >/dev/null
  [ "$(grep -c 'lentago/alpha/actions/runs?' "$REQLOG")" -gt 2 ]
}

@test "a long run list's pages after the first are fetched by number" {
  export LAB_CI_PER_PAGE=1
  run poll
  echo "$output" | jq -e '.runs == 3 and .total == 5' >/dev/null
  grep -q 'lentago/alpha/actions/runs?.*page=2' "$REQLOG"
  run grep -q 'lentago/alpha/actions/runs?.*page=3' "$REQLOG"
  [ "$status" -eq 1 ]
}

@test "the read cap leaves runs pending, newest first, and later polls finish them" {
  export LAB_CI_MAX_READS=1
  run poll
  echo "$output" | jq -e '.pending_runs == 2 and .by_repo == {"lentago/beta": 1}' >/dev/null
  run poll
  echo "$output" | jq -e '.pending_runs == 1 and .total == 3' >/dev/null
  run poll
  echo "$output" | jq -e '.pending_runs == 0 and .total == 5' >/dev/null
}

@test "failures age out of the window and runs created before it are dropped" {
  poll >/dev/null
  at 2026-12-15T10:00:00Z
  run poll
  echo "$output" | jq -e '.runs == 2 and .total == 3 and .by_repo["lentago/alpha"] == 2' >/dev/null
  run jq -e '.runs | keys | any(test("#102$"))' "$LAB_CI_STATE"
  [ "$output" = false ]
}

@test "the token comes from secrets.yaml and never reaches the output" {
  unset LAB_CI_AUTH
  printf 'ha_token: "x"\ngithub_lab_status_auth: "Bearer from-the-file"\n' > "$LAB_CI_SECRETS"
  run poll
  echo "$output" | jq -e '.total == 5' >/dev/null
  grep -q ' Bearer from-the-file$' "$REQLOG"
  [[ "$output" != *from-the-file* ]]
  run grep -q 'from-the-file' "$LAB_CI_STATE"
  [ "$status" -eq 1 ]
}

@test "with no token it makes no request and reports no data" {
  unset LAB_CI_AUTH
  run poll
  [ "$status" -eq 0 ]
  [ ! -s "$REQLOG" ]
  echo "$output" | jq -e '.generated_at == null and (.error | test("github_lab_status_auth"))' >/dev/null
}

@test "a GitHub failure before any listing reads as no data, never as zero" {
  scenario '.fail = {"/orgs": 401}'
  run poll
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.generated_at == null and .error == "GitHub HTTP 401 on the repos list"' >/dev/null
  [[ "$output" != *test-token-xyz* ]]
}

@test "a later failure keeps the last listing and its counts, with the error" {
  poll >/dev/null
  scenario '.fail = {"/repos/lentago/beta/actions/runs": 502}'
  at 2026-12-09T13:00:00Z
  run poll
  echo "$output" | jq -e '.generated_at == "2026-12-09T12:00:00Z" and .total == 5' >/dev/null
  echo "$output" | jq -e '.error == "GitHub HTTP 502 on lentago/beta runs"' >/dev/null
}

@test "a rate below the floor stops reading jobs until the next poll" {
  scenario '.remaining = 500'
  run poll
  echo "$output" | jq -e '.pending_runs == 3 and .total == 0 and .rate_remaining == 500' >/dev/null
  echo "$output" | jq -e '.error | test("rate below 1000")' >/dev/null
  [ "$(jobs_reads)" -eq 0 ]
}

@test "a run whose jobs keep failing is skipped, then set aside after three polls" {
  scenario '.fail = {"/repos/lentago/alpha/actions/runs/101/jobs": 500}'
  run poll
  echo "$output" | jq -e '.pending_runs == 1 and .unreadable_runs == 0 and .total == 3' >/dev/null
  echo "$output" | jq -e '.error == "GitHub HTTP 500 on lentago/alpha run jobs"' >/dev/null
  grep -q '/runs/201/jobs' "$REQLOG"
  poll >/dev/null
  run poll
  echo "$output" | jq -e '.pending_runs == 0 and .unreadable_runs == 1 and .total == 3' >/dev/null
  : > "$REQLOG"
  run poll
  [ "$(jobs_reads)" -eq 0 ]
}

@test "a 401 on jobs stops reading for the poll and keeps the runs pending" {
  scenario '.fail = {"/repos/lentago/alpha/actions/runs/": 401}'
  export LAB_CI_WORKERS=1
  run poll
  echo "$output" | jq -e '.unreadable_runs == 0 and .pending_runs >= 2' >/dev/null
  echo "$output" | jq -e '.error | test("^GitHub HTTP 401")' >/dev/null
  [ "$(jobs_reads)" -le 2 ]
  jq -e '.failures == {}' "$LAB_CI_STATE" >/dev/null
}

@test "what a poll read survives the poll being killed mid-read" {
  # Home Assistant kills a command that outlives command_timeout. One worker
  # reads one run a batch, newest first: 201, 101, then 102, which hangs.
  export LAB_CI_WORKERS=1
  scenario '.slow = {"/repos/lentago/alpha/actions/runs/102/jobs": 30}'
  run timeout 3 python3 "$SCRIPT"
  [ "$status" -eq 124 ]
  jq -e '.runs | has("lentago/beta#201") and has("lentago/alpha#101") and (has("lentago/alpha#102") | not)' "$LAB_CI_STATE" >/dev/null
}

@test "a poll soon after a complete listing reads the cache only" {
  export LAB_CI_FRESH_S=300
  poll >/dev/null
  : > "$REQLOG"
  at 2026-12-09T12:04:00Z
  run poll
  [ ! -s "$REQLOG" ]
  echo "$output" | jq -e '.total == 5 and .requests == 0 and .generated_at == "2026-12-09T12:00:00Z"' >/dev/null
}

@test "the package reads every field the script prints and runs the script by path" {
  run poll
  local printed wanted
  printed=$(echo "$output" | jq -r 'keys - ["schema", "generated_at"] | sort | join(" ")')
  wanted=$(python3 -c 'import sys, yaml
pkg = yaml.safe_load(open(sys.argv[1]))
print(" ".join(sorted(pkg["command_line"][0]["sensor"]["json_attributes"])))' "$PACKAGE")
  [ "$printed" = "$wanted" ]
  grep -q 'command: "python3 /config/scripts/lab-status-ci-checks.py"' "$PACKAGE"
  grep -q '^      - sensor.ci_checks_feed$' "${BATS_TEST_DIRNAME}/../configuration.yaml"
  grep -qx '\.lab-status/' "${BATS_TEST_DIRNAME}/../.gitignore"
}
