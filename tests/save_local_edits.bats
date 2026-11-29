#!/usr/bin/env bats
#
# Tests for save_local_edits() in scripts/gitops-sync.sh: before the deploy's
# `git reset --hard`, tracked files that differ from HEAD are copied outside the
# reset's reach and a warning is logged. It must never fail the deploy.

setup() {
  # shellcheck source=../scripts/gitops-sync.sh
  source "${BATS_TEST_DIRNAME}/../scripts/gitops-sync.sh"

  LOG_CALLS="${BATS_TEST_TMPDIR}/log"
  : > "$LOG_CALLS"
  log() { printf '%s %s\n' "$1" "$2" >> "$LOG_CALLS"; }

  SAVE_ROOT="${BATS_TEST_TMPDIR}/saved"
  REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "$REPO/automations"
  cd "$REPO"
  git init -q .
  git config user.email t@example.com
  git config user.name t
  printf '{}\n' > scripts.yaml
  printf '[]\n' > scenes.yaml
  printf '[]\n' > automations.yaml
  printf 'a: 1\n' > automations/a.yaml
  git add -A
  git commit -q -m init
}

@test "no local edits: nothing saved, nothing logged" {
  run save_local_edits
  [ "$status" -eq 0 ]
  [ ! -e "$SAVE_ROOT" ]
  [ ! -s "$LOG_CALLS" ]
}

@test "edited scripts/scenes/automations are copied and named in a warning" {
  printf 'playroom_on:\n  sequence: []\n' > scripts.yaml
  printf -- '- name: x\n' > scenes.yaml
  printf -- '- id: "1"\n' > automations.yaml
  run save_local_edits
  [ "$status" -eq 0 ]
  local d
  d=$(find "$SAVE_ROOT" -mindepth 1 -maxdepth 1 -type d)
  [ -n "$d" ]
  grep -q playroom_on "$d/scripts.yaml"
  grep -q 'name: x' "$d/scenes.yaml"
  grep -q 'id: "1"' "$d/automations.yaml"
  grep -q '^WARN .*scripts.yaml' "$LOG_CALLS"
  grep -q '^WARN .*scenes.yaml' "$LOG_CALLS"
  grep -q '^WARN .*automations.yaml' "$LOG_CALLS"
  grep -q "$d" "$LOG_CALLS"
}

@test "copies survive git reset --hard; unchanged files are not saved" {
  printf 'mine: 1\n' > scripts.yaml
  save_local_edits
  git reset -q --hard HEAD
  [ "$(cat scripts.yaml)" = "{}" ]
  [ "$(cat "$(find "$SAVE_ROOT" -name scripts.yaml)")" = "mine: 1" ]
  [ -z "$(find "$SAVE_ROOT" -name scenes.yaml)" ]
}

@test "nested tracked files keep their relative path" {
  printf 'a: 2\n' > automations/a.yaml
  save_local_edits
  [ -f "$(find "$SAVE_ROOT" -path '*/automations/a.yaml')" ]
}

@test "unwritable save dir still returns 0 and warns" {
  printf 'mine: 1\n' > scripts.yaml
  : > "${BATS_TEST_TMPDIR}/blocker"
  SAVE_ROOT="${BATS_TEST_TMPDIR}/blocker/sub"
  run save_local_edits
  [ "$status" -eq 0 ]
  grep -q '^WARN Could not save' "$LOG_CALLS"
}

@test "outside a git work tree returns 0" {
  cd "$BATS_TEST_TMPDIR"
  mkdir plain && cd plain
  run save_local_edits
  [ "$status" -eq 0 ]
}
