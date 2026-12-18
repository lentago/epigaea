#!/usr/bin/env bats
#
# Unit tests for the deploy reporting in scripts/gitops-sync.sh (#746):
# gh_api, gh_deployment_create, gh_deployment_status, deploy_begin,
# deploy_report and finalize.
#
# The script is sourced (its BASH_SOURCE guard keeps main() from running).
# `curl` is stubbed for the GitHub API: it records each call and answers with
# $MOCK_GH_CODE / $MOCK_GH_BODY. ha_fire_event and ha_notify are stubbed to
# record what HA would receive. Nothing reaches GitHub or HA.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/gitops-sync.sh"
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

  log()           { :; }
  ha_notify()     { printf 'NOTIFY %s\n' "$1" >> "$CALLS_FILE"; }
  ha_fire_event() { printf 'EVENT %s %s\n' "$1" "$(jq -c . <<<"$2")" >> "$CALLS_FILE"; }

  # GitHub API stub: record "GH <method> <url> <body>", write the mock body to
  # the -o file, print the mock status code.
  curl() {
    local out="" method="" url="" body="" prev=""
    for a in "$@"; do
      case "$prev" in
        -o) out="$a" ;;
        -X) method="$a" ;;
        -d) body="$a" ;;
      esac
      [[ "$a" == https://* ]] && url="$a"
      prev="$a"
    done
    printf 'GH %s %s %s\n' "$method" "$url" "$(jq -c . <<<"$body")" >> "$CALLS_FILE"
    [[ -n "$out" ]] && printf '%s' "$MOCK_GH_BODY" > "$out"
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

@test "deploy_begin records the pending deploy and prints only the id" {
  run deploy_begin abc123 "Some change"
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  [ "$(jq -r .sha "$PENDING_FILE")" = "abc123" ]
  [ "$(jq -r .deployment_id "$PENDING_FILE")" = "4242" ]
  grep -q 'deployments/4242/statuses .*"state":"in_progress"' "$CALLS_FILE"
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
  jq -n '{sha: "abc123", subject: "Some change", deployment_id: "4242"}' > "$PENDING_FILE"
  run finalize
  [ "$status" -eq 0 ]
  grep -q 'deployments/4242/statuses .*"state":"success"' "$CALLS_FILE"
  grep -q '"result":"loaded".*"reload":"restart"' "$CALLS_FILE"
  [ ! -e "$PENDING_FILE" ]
}

@test "finalize removes an unreadable pending record without reporting" {
  echo 'not json' > "$PENDING_FILE"
  run finalize
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS_FILE" ]
  [ ! -e "$PENDING_FILE" ]
}
