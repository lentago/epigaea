#!/usr/bin/env bats
#
# Unit tests for the deploy reporting in scripts/gitops-sync.sh (#746):
# gh_api, gh_deployment_create, gh_deployment_status, deploy_begin,
# set_pending_phase, ha_call_service / ha_core_restart refusals,
# deploy_report, deploy_conclude (the wiring main() runs after apply_reload)
# and finalize.
#
# The script is sourced (its BASH_SOURCE guard keeps main() from running).
# `curl` is stubbed: GitHub calls are recorded and answered with
# $MOCK_GH_CODE / $MOCK_GH_BODY, Supervisor calls with $MOCK_SUP_CODE.
# ha_fire_event and ha_notify record what HA would receive. Nothing reaches
# GitHub or HA.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/gitops-sync.sh"
  export GITOPS_LOCK_FILE="${BATS_TEST_TMPDIR}/lock"
  # shellcheck source=../scripts/gitops-sync.sh
  source "$SCRIPT"
  set +e

  CALLS_FILE="${BATS_TEST_TMPDIR}/calls"
  : > "$CALLS_FILE"
  PENDING_FILE="${BATS_TEST_TMPDIR}/pending.json"
  SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.yaml"
  printf 'github_pat: "Bearer github_pat_TEST"\n' > "$SECRETS_FILE"
  MOCK_GH_CODE=201
  MOCK_GH_BODY='{"id": 4242}'
  MOCK_SUP_CODE=200
  DEPLOY_RELOAD="none"
  DEPLOY_LOAD_FAILED=""

  log()           { :; }
  ha_notify()     { printf 'NOTIFY %s\n' "$1" >> "$CALLS_FILE"; }
  ha_fire_event() { printf 'EVENT %s %s\n' "$1" "$(jq -c . <<<"$2")" >> "$CALLS_FILE"; }

  # GitHub API stub: record "GH <method> <url> <body>", write the mock body to
  # the -o file, print the mock status code.
  curl() {
    local out="" method="" url="" body="" prev="" auth="" cfg
    # The token arrives as a curl config file on stdin (-K -); it must never be
    # an argument.
    if [[ " $* " == *" -K - "* ]]; then
      cfg=$(cat)
      auth=$(sed -n 's/^header = "Authorization: \(.*\)"$/\1/p' <<<"$cfg")
    fi
    for a in "$@"; do
      [[ "$a" == *TEST* || "$a" == *sup_* ]] && echo "TOKEN ON COMMAND LINE: $a" >> "$CALLS_FILE"
      case "$prev" in
        -o) out="$a" ;;
        -X) method="$a" ;;
        -d) body="$a" ;;
      esac
      [[ "$a" == http://* || "$a" == https://* ]] && url="$a"
      prev="$a"
    done
    if [[ "$url" == http://supervisor/* ]]; then
      printf 'SUP %s %s\n' "${url#http://supervisor}" "$auth" >> "$CALLS_FILE"
      printf '%s' "$MOCK_SUP_CODE"
      return 0
    fi
    if [[ "$url" == http://127.0.0.1:8123/api/* ]]; then
      printf 'CORE %s %s\n' "${url#http://127.0.0.1:8123/api}" "$auth" >> "$CALLS_FILE"
      printf '%s' "$MOCK_SUP_CODE"
      return 0
    fi
    printf 'GH %s %s %s\n' "$method" "$url" "$(jq -c . <<<"$body")" >> "$CALLS_FILE"
    [[ -n "$out" && "$out" != /dev/null ]] && printf '%s' "$MOCK_GH_BODY" > "$out"
    printf '%s' "$MOCK_GH_CODE"
  }
}

@test "gh_api without a usable github_pat fails and prints nothing" {
  printf 'other: "x"\n' > "$SECRETS_FILE"
  run gh_api POST /deployments '{}'
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ ! -s "$CALLS_FILE" ]
}

@test "gh_api on a non-2xx fails and prints nothing" {
  MOCK_GH_CODE=403
  MOCK_GH_BODY='{"message": "Resource not accessible by personal access token"}'
  run gh_api POST /deployments '{}'
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "gh_deployment_create posts the sha to environment haos and prints the id" {
  run gh_deployment_create abc123 "Some change (#1)"
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  grep -q '^GH POST https://api.github.com/repos/lentago/epigaea/deployments ' "$CALLS_FILE"
  grep -q '"ref":"abc123"' "$CALLS_FILE"
  grep -q '"environment":"haos"' "$CALLS_FILE"
  grep -q '"required_contexts":\[\]' "$CALLS_FILE"
}

@test "gh_deployment_create prints nothing when GitHub refuses" {
  MOCK_GH_CODE=403
  run gh_deployment_create abc123 "Some change"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "gh_deployment_status with no id makes no call" {
  run gh_deployment_status "" success "x"
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS_FILE" ]
}

@test "deploy_begin makes one GitHub call, records the deploy, prints only the id" {
  run deploy_begin abc123 "Some change"
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  [ "$(jq -r .sha "$PENDING_FILE")" = "abc123" ]
  [ "$(jq -r .deployment_id "$PENDING_FILE")" = "4242" ]
  [ "$(jq -r .phase "$PENDING_FILE")" = "validating" ]
  [ "$(grep -c '^GH ' "$CALLS_FILE")" -eq 1 ]
}

@test "set_pending_phase updates the phase and leaves no record when there is none" {
  jq -n '{sha: "abc123", phase: "validating"}' > "$PENDING_FILE"
  set_pending_phase reloading
  [ "$(jq -r .phase "$PENDING_FILE")" = "reloading" ]
  rm -f "$PENDING_FILE"
  set_pending_phase restart
  [ ! -e "$PENDING_FILE" ]
}

@test "a refused reload service is recorded as a load failure" {
  MOCK_SUP_CODE=500
  ha_call_service automation reload
  [ "$DEPLOY_LOAD_FAILED" = "automation.reload returned HTTP 500" ]
}

@test "an accepted reload service records no failure" {
  ha_call_service automation reload
  [ -z "$DEPLOY_LOAD_FAILED" ]
}

@test "ha_core_restart marks the record restart; only a refusal is a failure" {
  jq -n '{sha: "abc123", phase: "validating"}' > "$PENDING_FILE"
  MOCK_SUP_CODE=000
  ha_core_restart
  [ "$DEPLOY_RELOAD" = "restart" ]
  [ "$(jq -r .phase "$PENDING_FILE")" = "restart" ]
  [ -z "$DEPLOY_LOAD_FAILED" ]
  MOCK_SUP_CODE=503
  ha_core_restart
  [ "$DEPLOY_LOAD_FAILED" = "core restart returned HTTP 503" ]
}

@test "deploy_conclude after a reload reports loaded now" {
  DEPLOY_RELOAD=reload
  echo '{}' > "$PENDING_FILE"
  deploy_conclude abc123 "Some change" 4242
  grep -q '"result":"loaded".*"reload":"reload"' "$CALLS_FILE"
  grep -q 'statuses .*"state":"success"' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "deploy_conclude after a restart leaves the deploy pending for finalize" {
  DEPLOY_RELOAD=restart
  echo '{}' > "$PENDING_FILE"
  deploy_conclude abc123 "Some change" 4242
  [ ! -s "$CALLS_FILE" ]
  [ -e "$PENDING_FILE" ]
}

@test "deploy_conclude after a refused call reports load_failed, not loaded" {
  DEPLOY_RELOAD=restart
  DEPLOY_LOAD_FAILED="core restart returned HTTP 503"
  echo '{}' > "$PENDING_FILE"
  deploy_conclude abc123 "Some change" 4242
  grep -q '"result":"load_failed".*"detail":"core restart returned HTTP 503"' "$CALLS_FILE"
  grep -q 'statuses .*"state":"failure"' "$CALLS_FILE"
  grep -q '^NOTIFY ⚠️ HA config abc123 validated but not loaded' "$CALLS_FILE"
  ! grep -q '"state":"success"' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "deploy_begin still records the pending deploy when GitHub refuses" {
  MOCK_GH_CODE=403
  run deploy_begin abc123 "Some change"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(jq -r .sha "$PENDING_FILE")" = "abc123" ]
  [ "$(jq -r .deployment_id "$PENDING_FILE")" = "" ]
}

@test "deploy_report loaded: success status, event, push, pending cleared" {
  echo '{}' > "$PENDING_FILE"
  run deploy_report loaded abc123 abc123 "Some change" reload 4242
  [ "$status" -eq 0 ]
  grep -q 'deployments/4242/statuses .*"state":"success"' "$CALLS_FILE"
  grep -q '^EVENT gitops_deployed .*"result":"loaded".*"running_sha":"abc123"' "$CALLS_FILE"
  grep -q '"reload":"reload"' "$CALLS_FILE"
  grep -q '^NOTIFY HA config loaded (reload): abc123 Some change' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "deploy_report rolled_back: failure status, event, no push" {
  echo '{}' > "$PENDING_FILE"
  run deploy_report rolled_back old999 new111 "Bad change" none 4242
  [ "$status" -eq 0 ]
  grep -q 'deployments/4242/statuses .*"state":"failure"' "$CALLS_FILE"
  grep -q '"result":"rolled_back".*"running_sha":"old999".*"attempted_sha":"new111"' "$CALLS_FILE"
  ! grep -q '^NOTIFY' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "finalize with nothing pending does nothing" {
  run finalize
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS_FILE" ]
}

@test "finalize reports a pending deploy as loaded by restart" {
  jq -n '{sha: "abc123", subject: "Some change", deployment_id: "4242", phase: "restart"}' > "$PENDING_FILE"
  run finalize
  [ "$status" -eq 0 ]
  grep -q 'deployments/4242/statuses .*"state":"success"' "$CALLS_FILE"
  grep -q '"result":"loaded".*"reload":"restart"' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "finalize reports a deploy that stopped before restart as unknown, never loaded" {
  for phase in validating reloading; do
    : > "$CALLS_FILE"
    jq -n --arg p "$phase" '{sha: "abc123", subject: "Some change", deployment_id: "4242", phase: $p}' > "$PENDING_FILE"
    run finalize
    [ "$status" -eq 0 ]
    grep -q '"result":"unknown"' "$CALLS_FILE"
    grep -q "\"detail\":\"stopped while ${phase}\"" "$CALLS_FILE"
    grep -q 'statuses .*"state":"error"' "$CALLS_FILE"
    ! grep -q '"state":"success"' "$CALLS_FILE"
    [ ! -e "$PENDING_FILE" ]
  done
}

@test "finalize removes an unreadable pending record without reporting" {
  echo 'not json' > "$PENDING_FILE"
  run finalize
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS_FILE" ]
  [ ! -e "$PENDING_FILE" ]
}

# HA's container ships BusyBox flock, which has no -w. This stub behaves like
# it: -w is an error, -n takes the lock unless $MOCK_LOCK_BUSY says otherwise.
busybox_flock() {
  flock() {
    if [[ "$1" == "-w" ]]; then
      echo "flock: unrecognized option: w" >&2
      return 1
    fi
    if [[ "$1" == "-n" && "${MOCK_LOCK_BUSY:-0}" -gt 0 ]]; then
      MOCK_LOCK_BUSY=$((MOCK_LOCK_BUSY - 1))
      return 1
    fi
    return 0
  }
  sleep() { :; }
  SUPERVISOR_TOKEN=test
  finalize() { printf 'FINALIZE\n' >> "$CALLS_FILE"; }
  cd() { :; }
}

@test "finalize_locked takes the lock with BusyBox flock (no -w)" {
  busybox_flock
  run finalize_locked
  [ "$status" -eq 0 ]
  grep -q '^FINALIZE' "$CALLS_FILE"
}

@test "finalize_locked waits for a busy lock, then finalizes" {
  busybox_flock
  MOCK_LOCK_BUSY=5
  run finalize_locked
  [ "$status" -eq 0 ]
  grep -q '^FINALIZE' "$CALLS_FILE"
}

@test "finalize_locked gives up after 20 s of a busy lock without finalizing" {
  busybox_flock
  MOCK_LOCK_BUSY=100
  run finalize_locked
  [ "$status" -eq 0 ]
  ! grep -q '^FINALIZE' "$CALLS_FILE"
}

@test "ha_api_post uses the ha_token secret against Core, adding the Bearer prefix" {
  printf 'github_pat: "Bearer github_pat_TEST"\nha_token: "core_token_TEST"\n' > "$SECRETS_FILE"
  SUPERVISOR_TOKEN=sup_TEST
  run ha_api_post /services/automation/reload '{}'
  [ "$output" = "200" ]
  grep -q '^CORE /services/automation/reload Bearer core_token_TEST$' "$CALLS_FILE"
  ! grep -q '^SUP ' "$CALLS_FILE"
}

@test "ha_api_post accepts an ha_token stored with its Bearer prefix" {
  printf 'ha_token: "Bearer core_token_TEST"\n' > "$SECRETS_FILE"
  run ha_api_post /events/gitops_deployed '{}'
  grep -q '^CORE /events/gitops_deployed Bearer core_token_TEST$' "$CALLS_FILE"
}

@test "ha_api_post falls back to the Supervisor proxy when there is no ha_token" {
  SUPERVISOR_TOKEN=sup_TEST
  run ha_api_post /services/automation/reload '{}'
  grep -q '^SUP /core/api/services/automation/reload Bearer sup_TEST$' "$CALLS_FILE"
}

@test "ha_api_post reports 000 when Core does not answer" {
  printf 'ha_token: "core_token_TEST"\n' > "$SECRETS_FILE"
  curl() { printf '000'; return 7; }
  run ha_api_post /services/automation/reload '{}'
  [ "$output" = "000" ]
}

@test "a refused event or push is logged, never fatal" {
  printf 'ha_token: "core_token_TEST"\n' > "$SECRETS_FILE"
  MOCK_SUP_CODE=401
  log() { printf 'LOG %s\n' "$*" >> "$CALLS_FILE"; }
  source <(declare -f ha_api_post)
  unset -f ha_fire_event ha_notify
  eval "$(sed -n '/^ha_notify() {/,/^}/p;/^ha_fire_event() {/,/^}/p' "$SCRIPT")"
  run ha_fire_event gitops_deployed '{}'
  [ "$status" -eq 0 ]
  run ha_notify "hello"
  [ "$status" -eq 0 ]
  grep -q '^LOG WARN event gitops_deployed returned HTTP 401' "$CALLS_FILE"
  grep -q "^LOG WARN notify.mobile_app_sm_s926u1 returned HTTP 401" "$CALLS_FILE"
}

@test "read_secret accepts double-quoted, single-quoted and bare values" {
  printf '%s\n' 'a: "Bearer one"' "b: 'two'" 'c: three   # note' 'd: "four" # note' > "$SECRETS_FILE"
  [ "$(read_secret a)" = "one" ]
  [ "$(read_secret b)" = "two" ]
  [ "$(read_secret c)" = "three" ]
  [ "$(read_secret d)" = "four" ]
  [ -z "$(read_secret missing)" ]
}

@test "ha_api_post reads a single-quoted or bare ha_token" {
  printf "ha_token: 'core_token_TEST'\n" > "$SECRETS_FILE"
  run ha_api_post /events/x '{}'
  grep -q '^CORE /events/x Bearer core_token_TEST$' "$CALLS_FILE"
  : > "$CALLS_FILE"
  printf 'ha_token: core_token_TEST\n' > "$SECRETS_FILE"
  run ha_api_post /events/x '{}'
  grep -q '^CORE /events/x Bearer core_token_TEST$' "$CALLS_FILE"
}

@test "no token ever appears on curl's command line" {
  printf 'github_pat: "Bearer github_pat_TEST"\nha_token: "core_token_TEST"\n' > "$SECRETS_FILE"
  SUPERVISOR_TOKEN=sup_TEST
  run ha_api_post /events/x '{}'
  run gh_deployment_create abc123 "Some change"
  : > "$SECRETS_FILE"
  run ha_api_post /events/x '{}'
  ! grep -q '^TOKEN ON COMMAND LINE' "$CALLS_FILE"
  grep -q 'Bearer github_pat_TEST' "$CALLS_FILE" || grep -q '^GH POST' "$CALLS_FILE"
}
