#!/usr/bin/env bash
# Pipeline health for the Lentago Lab Status dashboard (Lens 5 · Automations, #674).
#
# Read-only. Reads the gitops-sync and context-dump logs, counts the copies
# gitops-sync saved before resetting UI edits, and asks git about the /config
# checkout. Prints one JSON object for the `GitOps sync` command_line sensor in
# packages/lab_status_automations.yaml. It changes nothing and needs no secret.
#
# Fields (an empty value is printed as null):
#   gitops_outcome         noop | deployed | rolled_back | error | unknown
#                          (the last outcome line gitops-sync.sh logged)
#   gitops_last_run        time of the newest gitops-sync log line (every poll
#                          logs one, so this is the poll's heartbeat)
#   gitops_last_deploy     time of the last "Config validated." line
#   gitops_last_failure    time of the last ERROR line
#   deployed_sha           short SHA checked out in /config
#   deployed_at            commit time of that SHA
#   saved_copies_7d        deploys in the last 7 days that saved UI edits
#                          before resetting them (#619). The saved copies are
#                          never pruned, so an all-time count would never clear.
#   last_saved_copy        time of the newest saved copy
#   context_snapshot_at    commit time of the newest context/ change deployed
#   context_dump_outcome   pushed | unchanged | error | unknown
#   context_dump_last_run  time the last context dump started
#   context_dump_last_failure  time of the last ERROR line in the dump log
#   pinned_ha_version      contents of /config/.ha-version
#
# Paths can be overridden for tests (tests/lab_status_pipelines.bats).

set -uo pipefail

CONFIG_DIR="${LAB_CONFIG_DIR:-/config}"
GITOPS_LOG="${LAB_GITOPS_LOG:-${CONFIG_DIR}/gitops-sync.log}"
DUMP_LOG="${LAB_DUMP_LOG:-${CONFIG_DIR}/ha-context-dump.log}"
SAVE_ROOT="${LAB_SAVE_ROOT:-${CONFIG_DIR}/.gitops-sync-saved}"

readonly TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'

# Both logs rotate to <name>.1 at 1 MB. Print the rotated file, then the live
# one, so the newest line is last. main() reads each log once and the helpers
# below take its lines on stdin.
log_lines() {
  local f="$1"
  if [[ -f "${f}.1" ]]; then cat "${f}.1"; fi
  if [[ -f "$f" ]]; then cat "$f"; fi
  return 0
}

# The timestamp of a log line: "[2026-12-09T05:00:00Z] [INFO] ..." -> the
# part inside the first brackets, or nothing if the line has another shape.
line_ts() {
  local ts
  ts=$(printf '%s' "$1" | cut -c2-21)
  if [[ "$ts" =~ $TS_RE ]]; then printf '%s' "$ts"; fi
}

# The timestamp of the newest line on stdin that matches an extended regex.
last_ts() {
  local pattern="$1" line
  line=$(grep -E -- "$pattern" | tail -n 1)
  line_ts "$line"
}

gitops_outcome() {
  local line
  line=$(grep -E '\] \[(INFO|ERROR)\] (no-op, up to date|Config validated\.|Rollback complete|Config check failed|Expected branch|git fetch failed|origin/main not found|SUPERVISOR_TOKEN is not set)' \
    | tail -n 1)
  case "$line" in
    "") echo unknown ;;
    *"no-op, up to date"*) echo noop ;;
    *"Config validated."*) echo deployed ;;
    *"Rollback complete"* | *"Config check failed"*) echo rolled_back ;;
    *) echo error ;;
  esac
}

context_dump_outcome() {
  local line
  line=$(grep -E '\] \[(INFO|ERROR)\] (Pushed branch|No changes since last snapshot)|\] \[ERROR\] ' \
    | tail -n 1)
  case "$line" in
    "") echo unknown ;;
    *"Pushed branch"*) echo pushed ;;
    *"No changes since last snapshot"*) echo unchanged ;;
    *) echo error ;;
  esac
}

# gitops-sync.sh names each saved copy by its UTC stamp, e.g.
# 20261209T050000Z. Print the names as a JSON array; jq in main() dates them.
saved_stamps() {
  local d
  if [[ -d "$SAVE_ROOT" ]]; then
    find "$SAVE_ROOT" -mindepth 1 -maxdepth 1 -type d | while IFS= read -r d; do
      printf '%s\n' "${d##*/}"
    done
  fi | jq -Rn '[inputs]'
}

git_cfg() {
  git -C "$CONFIG_DIR" "$@" 2>/dev/null
}

main() {
  local gitops dump newest_line pinned=""
  gitops=$(log_lines "$GITOPS_LOG")
  dump=$(log_lines "$DUMP_LOG")
  newest_line=$(tail -n 1 <<<"$gitops")
  if [[ -f "${CONFIG_DIR}/.ha-version" ]]; then
    pinned=$(tr -d '[:space:]' < "${CONFIG_DIR}/.ha-version")
  fi

  jq -cn \
    --arg gitops_outcome "$(gitops_outcome <<<"$gitops")" \
    --arg gitops_last_run "$(line_ts "$newest_line")" \
    --arg gitops_last_deploy "$(last_ts '\] \[INFO\] Config validated\.' <<<"$gitops")" \
    --arg gitops_last_failure "$(last_ts '\] \[ERROR\] ' <<<"$gitops")" \
    --arg deployed_sha "$(git_cfg rev-parse --short=7 HEAD)" \
    --arg deployed_at "$(git_cfg log -1 --format=%cI)" \
    --argjson saved "$(saved_stamps)" \
    --arg context_snapshot_at "$(git_cfg log -1 --format=%cI -- context/)" \
    --arg context_dump_outcome "$(context_dump_outcome <<<"$dump")" \
    --arg context_dump_last_run "$(last_ts '\] \[INFO\] Starting HA context dump' <<<"$dump")" \
    --arg context_dump_last_failure "$(last_ts '\] \[ERROR\] ' <<<"$dump")" \
    --arg pinned_ha_version "$pinned" \
    '($saved | map(select(test("^[0-9]{8}T[0-9]{6}Z$")) | strptime("%Y%m%dT%H%M%SZ") | mktime)) as $t
     | $ARGS.named
     | del(.saved)
     | with_entries(if .value == "" then .value = null else . end)
     | .saved_copies_7d = ($t | map(select(. >= now - 7 * 86400)) | length)
     | .last_saved_copy = ($t | max | if . == null then null else todate end)'
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main
fi
