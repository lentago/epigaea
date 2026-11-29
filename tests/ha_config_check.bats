#!/usr/bin/env bats
#
# Tests for scripts/check-ha-config.sh, the check behind the required
# `check-config` job (lentago/epigaea#614).
#
# check_config exits 0 for an automation, script or template entity that Home
# Assistant refuses to load, and for a scene it reports as "Incorrect config".
# The script has to fail on all of them and still pass the repo's own config.
#
# Two groups of tests:
#   - "stub": docker is replaced by a stub that prints canned check_config
#     output, so the script's verdicts are tested with no container. The
#     canned lines are the ones Home Assistant 2026.11.2 printed.
#   - "image": the fixtures in tests/fixtures/ha_config_check/ and a copy of
#     the repo's own config go through the real image for the version in
#     .ha-version. These prove the pinned version still prints what the
#     script reads. Without docker the script exits 3. On a workstation these
#     tests then skip; in CI (where GitHub sets CI=true and the runner has
#     docker) they fail, so the check is never skipped where it is enforced.

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
  SCRIPT="${REPO}/scripts/check-ha-config.sh"
  FIXTURES="${REPO}/tests/fixtures/ha_config_check"
  # What check_config prints for a config it accepts, colour codes included.
  CLEAN=$'\e[1mTesting configuration at /config\e[0m'
  # The annotations are tested on their own; keep them out of the rest.
  unset GITHUB_ACTIONS
}

# Replace docker with a stub. `docker run` prints $1 and exits $2 (default 0);
# every other docker command succeeds. Each call is recorded in $STUB_CALLS.
stub_docker() {
  export STUB_OUTPUT="${BATS_TEST_TMPDIR}/check-config-output"
  export STUB_STATUS="${2:-0}"
  export STUB_CALLS="${BATS_TEST_TMPDIR}/docker-calls"
  export DOCKER="${BATS_TEST_TMPDIR}/docker"
  printf '%s\n' "$1" > "$STUB_OUTPUT"
  cat > "$DOCKER" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
if [[ "$1" == "run" ]]; then
  cat "$STUB_OUTPUT"
  exit "$STUB_STATUS"
fi
STUB
  chmod +x "$DOCKER"
}

# Skip on "cannot run" locally; let the assertion fail in CI.
skip_unless_checked() {
  if [ "$status" -eq 3 ] && [ -z "${CI:-}" ]; then
    skip "cannot run the Home Assistant image here: $output"
  fi
}

# --- stub: the script's verdicts on canned check_config output --------------

@test "stub: output with no error logged passes" {
  stub_docker "$CLEAN"
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Home Assistant accepts this config"* ]]
}

@test "stub: every wording Home Assistant uses for a refused item fails, and the line is shown" {
  local line
  while IFS= read -r line; do
    stub_docker "${CLEAN}"$'\n'"${line}"
    run "$SCRIPT" "$FIXTURES/valid"
    [ "$status" -eq 1 ] || { echo "should fail on: $line"; return 1; }
    [[ "$output" == *"is not loaded:"*"  ${line}"* ]] || { echo "should show: $line"; return 1; }
  done <<'LINES'
ERROR:homeassistant.components.automation:Automation with alias 'Fixture: automation' could not be validated and has been disabled: not a valid option at 'conditions[0].state_typo'. Got 'on'
ERROR:homeassistant.components.automation:Automation with ID 'fixture_id_1' could not be validated and has been disabled: not a valid option, did you mean 'actions'? at 'actionz'. Got [{'action': 'persistent_notification.create'}]
ERROR:homeassistant.components.automation:Automation with alias 'Fixture: bad trigger' failed to setup triggers and has been disabled: not a valid option at 'to_typo'. Got None
ERROR:homeassistant.components.automation:Automation with alias 'Fixture: bad nested trigger in action' failed to setup actions and has been disabled: not a valid option at 'to_typo'. Got None
ERROR:homeassistant.components.automation:Failed to generate automation from blueprint: Failed to load blueprint: Unable to find nobody/missing.yaml
ERROR:homeassistant.components.script:Script with alias 'Fixture: script' could not be validated and has been disabled: value must be one of ['parallel', 'queued', 'restart', 'single'], did you mean 'parallel'? at 'mode'. Got 'paralel'
ERROR:homeassistant.components.script:Script with alias 'Fixture: bad sequence' failed to setup sequence and has been disabled: not a valid option at 'to_typo'. Got None
ERROR:homeassistant.components.script:Script with object id 'Bad-Name' has invalid object id and has been disabled: invalid slug Bad-Name (try bad_name). Got 'Bad-Name'
ERROR:homeassistant.components.script:Failed to generate script from blueprint: Failed to load blueprint: Unable to find nobody/missing.yaml
ERROR:homeassistant.config:Invalid config for 'template' at configuration.yaml, line 12: required key 'state' not provided
LINES
}

@test "stub: every refused item is listed, not just the first" {
  stub_docker "${CLEAN}"$'\n'"ERROR:homeassistant.components.automation:Automation with alias 'One' could not be validated and has been disabled: x"$'\n'"ERROR:homeassistant.components.script:Script with alias 'Two' could not be validated and has been disabled: y"
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not loaded:"*"  ERROR:homeassistant.components.automation:Automation with alias 'One'"*"  ERROR:homeassistant.components.script:Script with alias 'Two'"* ]]
}

@test "stub: a warning or info log line does not fail the check" {
  stub_docker "${CLEAN}"$'\n'"WARNING:homeassistant.components.sensor:An option is deprecated and still loaded"$'\n'"INFO:homeassistant.util.package:Attempting install"
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 0 ]
}

@test "stub: check_config exiting 1 fails the check" {
  stub_docker "${CLEAN}"$'\n'$'\e[1;37mFailed config\e[0m' 1
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 1 ]
  [[ "$output" == *"check_config exited 1"* ]]
}

@test "stub: a docker failure is reported as unable to run, not as a verdict" {
  stub_docker "docker: Error response from daemon" 125
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 3 ]
  [[ "$output" == *"could not run check_config"* ]]
}

@test "stub: check_config runs with --fail-on-warnings in the pinned image, on a read-only mount" {
  stub_docker "$CLEAN"
  run "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 0 ]
  local call
  call="$(grep '^run ' "$STUB_CALLS")"
  [[ "$call" == *"source=${FIXTURES}/valid,target=/config,readonly"* ]]
  [[ "$call" == *"ghcr.io/home-assistant/home-assistant:$(cat "${REPO}/.ha-version") "* ]]
  [[ "$call" == *"--script check_config --fail-on-warnings" ]]
}

@test "stub: under GitHub Actions each refused item gets an error annotation" {
  stub_docker "${CLEAN}"$'\n'"ERROR:homeassistant.components.script:Script with alias '100% broken' could not be validated and has been disabled: x"
  run env GITHUB_ACTIONS=true "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error title=Home Assistant config check::ERROR:homeassistant.components.script:Script with alias '100%25 broken'"* ]]
  run "$SCRIPT" "$FIXTURES/valid"
  [[ "$output" != *"::error"* ]]
}

@test "error_log_lines: only error-level records in the first column match, colour codes or not" {
  # shellcheck source=../scripts/check-ha-config.sh
  source "$SCRIPT"
  local input="${BATS_TEST_TMPDIR}/input"
  {
    printf '%s\n' "$CLEAN"
    printf '%s\n' "ERROR:homeassistant.components.automation:first"
    printf '%s\n' "second line of the same message"
    printf '%s\n' $'\e[0mCRITICAL:homeassistant.core:after a colour reset'
    printf '%s\n' "WARNING:homeassistant.components.script:not an error"
    printf '%s\n' "      alias: ERROR:homeassistant.fake:echoed config is indented"
    printf '%s\n' "ERROR: no logger name, so not a log record"
  } > "$input"
  local found
  found="$(error_log_lines < "$input")"
  [ "$found" = "ERROR:homeassistant.components.automation:first
CRITICAL:homeassistant.core:after a colour reset" ]
}

@test "a directory with no configuration.yaml cannot be checked" {
  run "$SCRIPT" "$BATS_TEST_TMPDIR"
  [ "$status" -eq 3 ]
  [[ "$output" == *"no configuration.yaml"* ]]
}

@test "a missing docker binary cannot run the check" {
  run env DOCKER=no-such-docker-binary "$SCRIPT" "$FIXTURES/valid"
  [ "$status" -eq 3 ]
  [[ "$output" == *"no-such-docker-binary not found"* ]]
}

@test "more than one argument is a usage error" {
  run "$SCRIPT" "$FIXTURES/valid" "$FIXTURES/valid"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage:"* ]]
}

# --- image: the pinned Home Assistant version, for real ----------------------

@test "image: the repo's own config passes" {
  # A copy with the fake secrets in place, as CI checks it, so the working
  # tree is not written to. The fixtures are inside the copy: this also shows
  # that Home Assistant never reads them.
  local copy="${BATS_TEST_TMPDIR}/config"
  mkdir "$copy"
  tar -C "$REPO" --exclude=./.git -cf - . | tar -C "$copy" -xf -
  cp "$copy/secrets.fake.yaml" "$copy/secrets.yaml"
  run "$SCRIPT" "$copy"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "image: the valid fixture passes" {
  run "$SCRIPT" "$FIXTURES/valid"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "image: an automation Home Assistant disables fails the check and is named" {
  run "$SCRIPT" "$FIXTURES/invalid_automation"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not loaded:"*"  ERROR:"*"Fixture: automation"* ]]
}

@test "image: a script Home Assistant disables fails the check and is named" {
  run "$SCRIPT" "$FIXTURES/invalid_script"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not loaded:"*"  ERROR:"*"Fixture: script"* ]]
}

@test "image: a template entity Home Assistant drops fails the check" {
  run "$SCRIPT" "$FIXTURES/invalid_template"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not loaded:"*"  ERROR:"*"template"* ]]
}

@test "image: a scene reported as incorrect config fails the check" {
  run "$SCRIPT" "$FIXTURES/invalid_scene"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Fixture: scene"* ]]
  [[ "$output" == *"check_config exited 1"* ]]
}

@test "image: config that check_config rejects outright still fails the check" {
  run "$SCRIPT" "$FIXTURES/rejected"
  skip_unless_checked
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no_such_file.yaml"* ]]
  [[ "$output" == *"check_config exited 1"* ]]
}
