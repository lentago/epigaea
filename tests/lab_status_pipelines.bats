#!/usr/bin/env bats
#
# Tests for scripts/lab-status-pipelines.sh, the read-only health probe behind
# the `GitOps sync` sensor on Lens 5 of the Lentago Lab Status dashboard. Each
# test builds a throwaway /config stand-in (a git repo plus the two logs) and
# checks the JSON the script prints.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/lab-status-pipelines.sh"
  CFG="${BATS_TEST_TMPDIR}/config"
  mkdir -p "$CFG/context"
  git -C "$CFG" init -q -b main
  git -C "$CFG" config user.email test@example.invalid
  git -C "$CFG" config user.name test
  echo '[]' > "$CFG/context/entities.json"
  echo '2026.12.0' > "$CFG/.ha-version"
  git -C "$CFG" add -A
  git -C "$CFG" commit -q -m init
  export LAB_CONFIG_DIR="$CFG"
}

probe() {
  bash "$SCRIPT"
}

field() {
  probe | jq -r ".$1"
}

@test "a quiet poll reads noop, with the heartbeat from the newest line" {
  cat > "$CFG/gitops-sync.log" <<'EOF'
[2026-12-09T04:00:00Z] [INFO] Reset to abc1234, running Supervisor config check
[2026-12-09T04:00:05Z] [INFO] Config validated.
[2026-12-09T04:00:06Z] [INFO] Routing: dashboards → lovelace.reload_resources + frontend.reload_themes
[2026-12-09T04:05:00Z] [INFO] no-op, up to date at abc1234
EOF
  [ "$(field gitops_outcome)" = noop ]
  [ "$(field gitops_last_run)" = 2026-12-09T04:05:00Z ]
  [ "$(field gitops_last_deploy)" = 2026-12-09T04:00:05Z ]
  [ "$(field gitops_last_failure)" = null ]
}

@test "a failed config check reads rolled_back and records the failure time" {
  cat > "$CFG/gitops-sync.log" <<'EOF'
[2026-12-09T04:05:00Z] [INFO] no-op, up to date at abc1234
[2026-12-09T04:10:01Z] [INFO] Reset to def5678, running Supervisor config check
[2026-12-09T04:10:03Z] [ERROR] Config check failed (HTTP 400): bad
[2026-12-09T04:10:03Z] [INFO] Rolling back to abc1234
[2026-12-09T04:10:04Z] [INFO] Rollback complete
EOF
  [ "$(field gitops_outcome)" = rolled_back ]
  [ "$(field gitops_last_failure)" = 2026-12-09T04:10:03Z ]
}

@test "a fetch failure reads error" {
  cat > "$CFG/gitops-sync.log" <<'EOF'
[2026-12-09T04:05:00Z] [INFO] no-op, up to date at abc1234
[2026-12-09T04:10:00Z] [ERROR] git fetch failed — check network or SSH access
EOF
  [ "$(field gitops_outcome)" = error ]
}

@test "the rotated log is read before the live one" {
  echo '[2026-12-09T03:00:00Z] [INFO] Config validated.' > "$CFG/gitops-sync.log.1"
  echo '[2026-12-09T04:00:00Z] [INFO] no-op, up to date at abc1234' > "$CFG/gitops-sync.log"
  [ "$(field gitops_last_deploy)" = 2026-12-09T03:00:00Z ]
  [ "$(field gitops_last_run)" = 2026-12-09T04:00:00Z ]
}

@test "missing logs give unknown outcomes and null times, not a failure" {
  run probe
  [ "$status" -eq 0 ]
  [ "$(field gitops_outcome)" = unknown ]
  [ "$(field gitops_last_run)" = null ]
  [ "$(field context_dump_outcome)" = unknown ]
}

@test "context dump outcomes: pushed, unchanged, error" {
  printf '%s\n' '[2026-12-09T00:00:00Z] [INFO] Starting HA context dump' \
    '[2026-12-09T00:00:09Z] [INFO] Pushed branch context-sync/20261209-000000' > "$CFG/ha-context-dump.log"
  [ "$(field context_dump_outcome)" = pushed ]
  [ "$(field context_dump_last_run)" = 2026-12-09T00:00:00Z ]
  printf '%s\n' '[2026-12-09T06:00:00Z] [INFO] Starting HA context dump' \
    '[2026-12-09T06:00:08Z] [INFO] No changes since last snapshot; nothing to push' >> "$CFG/ha-context-dump.log"
  [ "$(field context_dump_outcome)" = unchanged ]
  printf '%s\n' '[2026-12-09T12:00:00Z] [INFO] Starting HA context dump' \
    '[2026-12-09T12:00:02Z] [ERROR] Failed at line 200 (exit 1): jq' >> "$CFG/ha-context-dump.log"
  [ "$(field context_dump_outcome)" = error ]
  [ "$(field context_dump_last_failure)" = 2026-12-09T12:00:02Z ]
}

@test "git facts and the version pin" {
  [ "$(field deployed_sha)" = "$(git -C "$CFG" rev-parse --short=7 HEAD)" ]
  [ "$(field context_snapshot_at)" != null ]
  [ "$(field pinned_ha_version)" = 2026.12.0 ]
}

@test "saved copies count the last 7 days only, and the newest is dated" {
  recent=$(date -u +%Y%m%dT%H%M%SZ)
  mkdir -p "$CFG/.gitops-sync-saved/20200101T000000Z" "$CFG/.gitops-sync-saved/$recent" \
    "$CFG/.gitops-sync-saved/not-a-stamp"
  [ "$(field saved_copies_7d)" = 1 ]
  [ "$(field last_saved_copy)" = "$(date -u -d "$(echo "$recent" | sed -E 's/(....)(..)(..)T(..)(..)(..)Z/\1-\2-\3 \4:\5:\6/')" +%Y-%m-%dT%H:%M:%SZ)" ]
}

@test "no saved copies read 0 and null" {
  [ "$(field saved_copies_7d)" = 0 ]
  [ "$(field last_saved_copy)" = null ]
}

@test "output is a single line of JSON" {
  run probe
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  echo "$output" | jq -e 'type == "object"' >/dev/null
}
