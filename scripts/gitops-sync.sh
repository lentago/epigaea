#!/usr/bin/env bash
set -euo pipefail

readonly LOCK_FILE="${GITOPS_LOCK_FILE:-/config/.gitops-sync.lock}"
readonly LOG_FILE="/config/gitops-sync.log"
readonly LOG_MAX_BYTES=1048576
readonly SUPERVISOR_BASE="http://supervisor"
# HA's own REST API, for services, events and notify (#752). Current HA rejects
# SUPERVISOR_TOKEN on the Supervisor's Core proxy (/core/api/...) with 401, so
# these calls use the ha_token secret (a long-lived access token) against Core
# directly. Supervisor endpoints (/core/check, /core/restart) keep
# SUPERVISOR_TOKEN.
HA_API_BASE="${GITOPS_HA_API_BASE:-http://127.0.0.1:8123/api}"
readonly NOTIFY_TARGET="mobile_app_sm_s926u1"
# Untracked (and gitignored), so `git reset --hard` cannot reach it.
SAVE_ROOT="${GITOPS_SAVE_ROOT:-/config/.gitops-sync-saved}"
# A deploy that is validated but not yet reported as loaded (#746). Written
# before the reload; removed once the deploy is reported. A full restart kills
# this script, so for that route the report comes from `gitops-sync.sh
# finalize`, which HA runs on start (packages/gitops_deploy.yaml), with the
# next poll as a fallback. Untracked and gitignored, so the reset keeps it.
PENDING_FILE="${GITOPS_PENDING_FILE:-/config/.gitops-deploy-pending.json}"
SECRETS_FILE="${GITOPS_SECRETS_FILE:-/config/secrets.yaml}"
readonly GH_REPO="lentago/epigaea"
readonly GH_ENVIRONMENT="haos"
# How apply_reload loaded the change: restart | reload | none.
DEPLOY_RELOAD="none"
# Set when a reload or restart call is refused (HTTP 4xx/5xx): what failed.
DEPLOY_LOAD_FAILED=""

log() {
  local level="$1"
  shift
  local ts line
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  line="[$ts] [$level] $*"
  printf '%s\n' "$line"
  printf '%s\n' "$line" >> "$LOG_FILE"
}

rotate_log() {
  if [[ -f "$LOG_FILE" ]]; then
    local size
    size=$(stat -c%s "$LOG_FILE")
    if (( size >= LOG_MAX_BYTES )); then
      mv "$LOG_FILE" "${LOG_FILE}.1"
    fi
  fi
}

# read_secret NAME: print a secrets.yaml value, bare: double-quoted,
# single-quoted or unquoted (a trailing comment dropped), with any "Bearer "
# prefix removed. Same parsing as sms-inbox-export.sh. Empty if absent.
read_secret() {
  local raw t
  raw=$(awk -v k="$1" '$0 ~ "^" k ":" {sub("^" k ":[[:space:]]*", ""); print; exit}' "$SECRETS_FILE" 2>/dev/null) || raw=""
  case "$raw" in
    \"*) t="${raw#\"}"; t="${t%%\"*}" ;;
    \'*) t="${raw#\'}"; t="${t%%\'*}" ;;
    *) t="${raw%%[[:space:]]#*}"; t="${t%"${t##*[![:space:]]}"}" ;;
  esac
  printf '%s' "${t#Bearer }"
}

# curl_with_token TOKEN ARGS...: run curl with "Authorization: Bearer TOKEN"
# passed as a config file on stdin (-K -), so the token never appears on a
# command line or in a process list (scripts/README.md, Authentication).
curl_with_token() {
  local token="$1"
  shift
  printf 'header = "Authorization: Bearer %s"\n' "$token" | curl -K - "$@"
}

# ha_api_post PATH BODY: POST to HA's REST API (PATH after /api, e.g.
# /services/automation/reload) and print the HTTP status ("000" if no answer).
# Uses the ha_token secret against Core directly; with no ha_token it falls back
# to the Supervisor's Core proxy with SUPERVISOR_TOKEN, which current HA
# refuses, so the refusal is at least logged by the caller.
ha_api_post() {
  local path="$1" body="$2" token url code
  token=$(read_secret ha_token)
  if [[ -n "$token" && "$token" != "CHANGE_ME" ]]; then
    url="${HA_API_BASE}${path}"
  else
    token="${SUPERVISOR_TOKEN:-}"
    url="${SUPERVISOR_BASE}/core/api${path}"
  fi
  code=$(curl_with_token "$token" -s -m 30 -o /dev/null -w "%{http_code}" -X POST \
    -H "Content-Type: application/json" \
    -d "$body" \
    "$url") || true
  printf '%s' "${code:-000}"
}

ha_notify() {
  local body code
  body=$(jq -n --arg msg "$1" '{"message": $msg}')
  code=$(ha_api_post "/services/notify/${NOTIFY_TARGET}" "$body")
  [[ "$code" == 2* ]] || log WARN "notify.${NOTIFY_TARGET} returned HTTP ${code}"
  return 0
}

# A refused call (HTTP 4xx/5xx) is recorded in DEPLOY_LOAD_FAILED, so the
# deploy is reported as load_failed instead of loaded (#746).
ha_call_service() {
  local domain="$1" service="$2" code
  code=$(ha_api_post "/services/${domain}/${service}" '{}')
  if [[ "$code" != 2* ]]; then
    log WARN "${domain}.${service} returned HTTP ${code}"
    DEPLOY_LOAD_FAILED="${domain}.${service} returned HTTP ${code}"
  fi
}

# The restart usually kills this script mid-call, so only an explicit refusal
# (4xx/5xx) counts as a failure. A 2xx, or no answer (000), leaves the pending
# record at phase "restart" for finalize to report once HA is back.
ha_core_restart() {
  local code
  DEPLOY_RELOAD="restart"
  set_pending_phase restart
  code=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
    -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
    -H "Content-Type: application/json" \
    "${SUPERVISOR_BASE}/core/restart") || code="000"
  if [[ "$code" == 4* || "$code" == 5* ]]; then
    log WARN "core restart returned HTTP ${code}"
    DEPLOY_LOAD_FAILED="core restart returned HTTP ${code}"
  fi
}

ha_fire_event() {
  local event_type="$1" data="$2" code
  code=$(ha_api_post "/events/${event_type}" "$data")
  [[ "$code" == 2* ]] || log WARN "event ${event_type} returned HTTP ${code}"
  return 0
}

# --- Deploy reporting (#746) -------------------------------------------------
# Every GitHub call is advisory, like save_local_edits: a failure is logged and
# returns non-zero, and callers ignore it, so reporting can never block or fail
# a deploy. The token is the github_pat secret ("Bearer github_pat_..."), which
# needs Deployments: write on lentago/epigaea.

# gh_api METHOD PATH BODY: print the response body on a 2xx, else log and fail.
# Its log lines go to stderr (and the log file): callers capture its stdout.
gh_api() {
  local method="$1" path="$2" body="$3" token resp code
  token=$(read_secret github_pat)
  if [[ -z "$token" || "$token" == "CHANGE_ME" ]]; then
    log WARN "GitHub ${method} ${path} skipped: no usable github_pat in ${SECRETS_FILE}" >&2
    return 1
  fi
  resp=$(mktemp)
  code=$(curl_with_token "$token" -s -m 10 -o "$resp" -w "%{http_code}" -X "$method" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -H "Content-Type: application/json" \
    -d "$body" \
    "https://api.github.com/repos/${GH_REPO}${path}") || code="000"
  if [[ "$code" == 2* ]]; then
    cat "$resp"
    rm -f "$resp"
    return 0
  fi
  log WARN "GitHub ${method} ${path} returned HTTP ${code}: $(head -c 200 "$resp" | tr -d '\n')" >&2
  rm -f "$resp"
  return 1
}

# gh_deployment_create SHA SUBJECT: print the new deployment's id, or nothing.
gh_deployment_create() {
  local sha="$1" subject="$2" body
  body=$(jq -n --arg ref "$sha" --arg env "$GH_ENVIRONMENT" --arg desc "${subject:0:140}" \
    '{ref: $ref, environment: $env, description: $desc, auto_merge: false,
      required_contexts: [], production_environment: true}')
  gh_api POST /deployments "$body" | jq -r '.id // empty' 2>/dev/null || true
}

# gh_deployment_status ID STATE DESCRIPTION: advisory; a missing id is a no-op.
gh_deployment_status() {
  local id="$1" state="$2" desc="$3" body
  [[ -n "$id" ]] || return 0
  body=$(jq -n --arg state "$state" --arg env "$GH_ENVIRONMENT" --arg desc "${desc:0:140}" \
    '{state: $state, environment: $env, description: $desc, auto_inactive: true}')
  gh_api POST "/deployments/${id}/statuses" "$body" > /dev/null || true
}

# set_pending_phase PHASE: record how far the deploy got (validating,
# reloading, restart), so finalize reports only what it has evidence for.
set_pending_phase() {
  local tmp="${PENDING_FILE}.tmp"
  [[ -f "$PENDING_FILE" ]] || return 0
  if jq --arg phase "$1" '.phase = $phase' "$PENDING_FILE" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$PENDING_FILE"
  else
    rm -f "$tmp"
  fi
  return 0
}

# deploy_begin SHA SUBJECT: open the GitHub deployment (one call, at most 10 s,
# GitHub's own "pending" state) and record the deploy as pending.
deploy_begin() {
  local sha="$1" subject="$2" id tmp
  id=$(gh_deployment_create "$sha" "$subject")
  tmp="${PENDING_FILE}.tmp"
  if jq -n --arg sha "$sha" --arg subject "$subject" --arg id "$id" \
      --arg at "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" \
      '{sha: $sha, subject: $subject, deployment_id: $id, started_at: $at, phase: "validating"}' \
      > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$PENDING_FILE"
  else
    rm -f "$tmp"
  fi
  printf '%s' "$id"
}

# deploy_report RESULT RUNNING_SHA ATTEMPTED_SHA SUBJECT RELOAD DEPLOYMENT_ID [DETAIL]
# RESULT is one of:
#   loaded       the change is running              GitHub success
#   rolled_back  the config check failed            GitHub failure
#   load_failed  validated, a reload/restart refused GitHub failure, push
#   unknown      the script stopped before it could tell; see the log
#                                                    GitHub error, push
# Sets the GitHub deployment's final status, fires gitops_deployed
# (sensor.gitops_deployed listens), sends the push, clears the pending record.
deploy_report() {
  local result="$1" running="$2" attempted="$3" subject="$4" reload="$5" id="$6"
  local detail="${7:-}" data
  data=$(jq -n --arg result "$result" --arg running "$running" --arg attempted "$attempted" \
    --arg subject "$subject" --arg reload "$reload" --arg id "$id" --arg detail "$detail" \
    --arg at "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" \
    '{result: $result, running_sha: $running, attempted_sha: $attempted, subject: $subject,
      reload: $reload, deployment_id: $id, detail: $detail, reported_at: $at}')
  ha_fire_event gitops_deployed "$data"
  case "$result" in
    loaded)
      gh_deployment_status "$id" success "Loaded into Home Assistant (${reload})"
      ha_notify "HA config loaded (${reload}): ${attempted:0:7} ${subject}"
      ;;
    rolled_back)
      gh_deployment_status "$id" failure "Config check failed; rolled back to ${running:0:7}"
      ;;
    load_failed)
      gh_deployment_status "$id" failure "Validated, but loading failed: ${detail}"
      ha_notify "⚠️ HA config ${attempted:0:7} validated but not loaded: ${detail}. See /config/gitops-sync.log"
      ;;
    *)
      gh_deployment_status "$id" error "Deploy stopped before it could report (${detail}); see gitops-sync.log"
      ha_notify "⚠️ HA deploy of ${attempted:0:7} stopped before it could report (${detail}). See /config/gitops-sync.log"
      ;;
  esac
  log INFO "Deploy reported: ${result} ${attempted:0:7} (${reload}), running ${running:0:7}"
  rm -f "$PENDING_FILE"
}

# deploy_conclude SHA SUBJECT DEPLOYMENT_ID: after apply_reload, report what
# it did. A refused call is load_failed. A restart is left pending for finalize
# (the restart normally kills this script first). A reload or no-op is loaded
# now: the reload service calls return once HA has reloaded.
deploy_conclude() {
  local sha="$1" subject="$2" id="$3"
  if [[ -n "$DEPLOY_LOAD_FAILED" ]]; then
    deploy_report load_failed "$sha" "$sha" "$subject" "$DEPLOY_RELOAD" "$id" "$DEPLOY_LOAD_FAILED"
  elif [[ "$DEPLOY_RELOAD" != "restart" ]]; then
    deploy_report loaded "$sha" "$sha" "$subject" "$DEPLOY_RELOAD" "$id"
  fi
}

# finalize: report a pending deploy. HA runs this on start, after the restart
# that killed the deploying script; main() also calls it when a pending record
# is older than four minutes. Only phase "restart" (the restart was requested
# and not refused) is evidence of a load. Any other phase means the script
# stopped mid-deploy, perhaps before a rollback, so it is reported as unknown.
# With no record it does nothing.
finalize() {
  [[ -f "$PENDING_FILE" ]] || return 0
  local sha subject id phase
  sha=$(jq -r '.sha // empty' "$PENDING_FILE" 2>/dev/null) || true
  subject=$(jq -r '.subject // empty' "$PENDING_FILE" 2>/dev/null) || true
  id=$(jq -r '.deployment_id // empty' "$PENDING_FILE" 2>/dev/null) || true
  phase=$(jq -r '.phase // empty' "$PENDING_FILE" 2>/dev/null) || true
  if [[ -z "$sha" ]]; then
    log WARN "Unreadable ${PENDING_FILE}; removing it"
    rm -f "$PENDING_FILE"
    return 0
  fi
  if [[ "$phase" == "restart" ]]; then
    deploy_report loaded "$sha" "$sha" "$subject" restart "$id"
  else
    deploy_report unknown "$(git rev-parse HEAD 2>/dev/null || echo "$sha")" "$sha" "$subject" \
      "${phase:-unknown}" "$id" "stopped while ${phase:-unknown}"
  fi
}

# Before `git reset --hard` discards them, copy every tracked file that differs
# from HEAD (UI- or MCP-made edits to scripts.yaml, scenes.yaml, automations.yaml
# are the expected cases) to $SAVE_ROOT/<UTC stamp>/<path>, and log a warning.
# Advisory only: every failure is swallowed and the function always returns 0,
# so it can never block a deploy. Must run with cwd inside the work tree.
save_local_edits() {
  local files stamp dest f copied=()
  files=$(git diff --name-only HEAD 2>/dev/null) || return 0
  [[ -n "$files" ]] || return 0

  stamp=$(date -u +"%Y%m%dT%H%M%SZ")
  dest="${SAVE_ROOT}/${stamp}"
  while IFS= read -r f; do
    [[ -n "$f" && -f "$f" ]] || continue
    if mkdir -p "${dest}/$(dirname "$f")" 2>/dev/null && cp -p "$f" "${dest}/${f}" 2>/dev/null; then
      copied+=("$f")
    else
      log WARN "Could not save local edit to ${f} before reset"
    fi
  done <<< "$files"

  if (( ${#copied[@]} > 0 )); then
    log WARN "Local edits to tracked files will be discarded by the reset: ${copied[*]}"
    log WARN "Copies saved under ${dest}/ — re-apply anything wanted via a PR"
  fi
  return 0
}

# Inspect changed files and call the lightest reload path safe for that change set.
# Falls back to full core restart if diff is unavailable or any file falls outside
# the lightweight set (dashboards, automations, scripts, scenes).
apply_reload() {
  local old_sha="$1" new_sha="$2"

  if [[ -z "$old_sha" ]]; then
    log INFO "Routing: OLD_SHA unavailable → full restart (safe fallback)"
    ha_core_restart
    return
  fi

  local changed_files
  changed_files=$(git diff --name-only "${old_sha}..${new_sha}") || true

  if [[ -z "$changed_files" ]]; then
    log INFO "Routing: empty diff → full restart (safe fallback)"
    ha_core_restart
    return
  fi

  local needs_restart=false
  local reload_dashboard=false
  local reload_themes=false
  local reload_automations=false
  local reload_scripts=false
  local reload_scenes=false

  while IFS= read -r f; do
    if [[ -z "$f" ]]; then
      continue
    fi
    # No-op: files that don't affect HA Core runtime. signage/ is printed signage
    # (cards/ is its old home, kept for the pointer README),
    # tests/ and assets/ are CI and README material, scripts/*.sh and
    # scripts/*.py are CI, workstation and shell_command tooling that HA Core
    # never loads as config, .claude/ is agent tooling,
    # and .ha-version, the two secrets templates and the dashboard entity
    # allowlist (read by check-dashboard-entities.py) are read only by CI.
    if   [[ "$f" =~ ^context/ ]] || \
         [[ "$f" =~ ^\.github/ ]] || \
         [[ "$f" =~ ^esphome/ ]] || \
         [[ "$f" =~ ^scripts/.*\.sh$ ]] || \
         [[ "$f" =~ ^scripts/.*\.py$ ]] || \
         [[ "$f" =~ ^signage/ ]] || \
         [[ "$f" =~ ^cards/ ]] || \
         [[ "$f" =~ ^tests/ ]] || \
         [[ "$f" =~ ^assets/ ]] || \
         [[ "$f" =~ ^\.claude/ ]] || \
         [[ "$f" =~ \.md$ ]] || \
         [[ "$f" == "dashboards/entity-allowlist.txt" ]] || \
         [[ "$f" == ".gitignore" || "$f" == ".yamllint.yml" || \
            "$f" == "LICENSE"    || "$f" == ".gitattributes" || \
            "$f" == ".ha-version" || "$f" == "secrets.fake.yaml" || \
            "$f" == "secrets.yaml.example" ]]; then
      continue
    elif [[ "$f" =~ ^dashboards/.*\.yaml$ ]]; then
      reload_dashboard=true
    elif [[ "$f" =~ ^themes/ ]]; then
      reload_themes=true
    elif [[ "$f" == "automations.yaml" || "$f" =~ ^automations/.*\.yaml$ ]]; then
      reload_automations=true
    elif [[ "$f" == "scripts.yaml"     || "$f" =~ ^scripts/.*\.yaml$ ]]; then
      reload_scripts=true
    elif [[ "$f" == "scenes.yaml"      || "$f" =~ ^scenes/.*\.yaml$ ]]; then
      reload_scenes=true
    else
      log INFO "Routing: ${f} outside lightweight set → full restart"
      needs_restart=true
    fi
  done <<< "$changed_files"

  if [[ "$needs_restart" == true ]]; then
    log INFO "Routing: changes outside lightweight set → full restart"
    ha_core_restart
    return
  fi

  if [[ "$reload_dashboard" == false && "$reload_themes" == false && \
        "$reload_automations" == false && "$reload_scripts" == false && \
        "$reload_scenes" == false ]]; then
    log INFO "Routing: all changes outside HA runtime scope → no reload needed"
    return
  fi

  DEPLOY_RELOAD="reload"
  set_pending_phase reloading

  if [[ "$reload_dashboard" == true ]]; then
    log INFO "Routing: dashboards → lovelace.reload_resources + frontend.reload_themes"
    ha_call_service lovelace reload_resources
    ha_call_service frontend reload_themes
  fi
  if [[ "$reload_themes" == true ]]; then
    log INFO "Routing: themes → frontend.reload_themes"
    ha_call_service frontend reload_themes
  fi
  if [[ "$reload_automations" == true ]]; then
    log INFO "Routing: automations.yaml → automation.reload"
    ha_call_service automation reload
  fi
  if [[ "$reload_scripts" == true ]]; then
    log INFO "Routing: scripts.yaml → script.reload"
    ha_call_service script reload
  fi
  if [[ "$reload_scenes" == true ]]; then
    log INFO "Routing: scenes.yaml → scene.reload"
    ha_call_service scene reload
  fi
}

main() {
  rotate_log

  if [[ -z "${SUPERVISOR_TOKEN:-}" ]]; then
    log ERROR "SUPERVISOR_TOKEN is not set. HA must expose it to shell_command context."
    log ERROR "See: https://www.home-assistant.io/integrations/shell_command/"
    exit 1
  fi

  cd /config

  local current_branch
  current_branch=$(git symbolic-ref --short HEAD 2>/dev/null || true)
  if [[ "$current_branch" != "main" ]]; then
    log ERROR "Expected branch 'main', got '${current_branch}'. Aborting to avoid deploying wrong branch."
    exit 1
  fi

  # Fallback for a restart whose on-start report never ran.
  if [[ -n "$(find "$PENDING_FILE" -mmin +4 2>/dev/null)" ]]; then
    log WARN "Pending deploy record is over 4 minutes old; reporting it now"
    finalize || true
  fi

  local rollback_sha
  rollback_sha=$(git rev-parse HEAD)

  if ! git fetch --quiet origin; then
    log ERROR "git fetch failed — check network or SSH access"
    ha_notify "⚠️ GitOps fetch failed. See /config/gitops-sync.log"
    exit 1
  fi

  if ! git rev-parse --verify "origin/main" > /dev/null 2>&1; then
    log ERROR "origin/main not found after fetch. Default branch may not be 'main'."
    exit 1
  fi

  local remote_sha
  remote_sha=$(git rev-parse origin/main)

  if [[ "$rollback_sha" == "$remote_sha" ]]; then
    log INFO "no-op, up to date at ${rollback_sha:0:7}"
    exit 0
  fi

  local commit_count delta
  commit_count=$(git rev-list --count HEAD..origin/main)
  delta=$(git log --oneline HEAD..origin/main)
  log INFO "Applying ${commit_count} commit(s):"
  log INFO "${delta}"

  save_local_edits || true

  git reset --hard origin/main

  local new_sha new_subject deployment_id
  new_sha=$(git rev-parse HEAD)
  new_subject=$(git log -1 --pretty=format:'%s')
  log INFO "Reset to ${new_sha:0:7}, running Supervisor config check"
  deployment_id=$(deploy_begin "$new_sha" "$new_subject")

  local tmp_resp http_code check_body
  tmp_resp=$(mktemp)
  http_code=$(curl -s -X POST \
    -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
    -H "Content-Type: application/json" \
    -o "$tmp_resp" \
    -w "%{http_code}" \
    "${SUPERVISOR_BASE}/core/check")
  check_body=$(cat "$tmp_resp")
  rm -f "$tmp_resp"

  if [[ "$http_code" == "200" ]]; then
    log INFO "Config validated."
    apply_reload "$rollback_sha" "$new_sha"
    deploy_conclude "$new_sha" "$new_subject" "$deployment_id"
    exit 0
  else
    local truncated
    truncated=$(printf '%s' "$check_body" | head -c 2048)
    log ERROR "Config check failed (HTTP ${http_code}): ${truncated}"
    log INFO "Rolling back to ${rollback_sha:0:7}"
    git reset --hard "$rollback_sha"
    log INFO "Rollback complete"
    ha_notify "⚠️ HA config validation FAILED — rolled back to ${rollback_sha:0:7}. See /config/gitops-sync.log"
    deploy_report rolled_back "$rollback_sha" "$new_sha" "$new_subject" none "$deployment_id"
    exit 1
  fi
}

# Acquire exclusive lock — exit silently if a previous run is still in progress,
# then run main. Wrapped in a function so the script can be sourced (e.g. by the
# bats suite in tests/) without acquiring the lock or deploying.
main_locked() {
  exec 9>"$LOCK_FILE"
  if ! flock -n 9; then
    exit 0
  fi
  main
}

# `gitops-sync.sh finalize`, run by HA on start. Waits up to 20 s for the lock
# instead of skipping, so it never races a poll. HA's BusyBox flock has no -w,
# so it retries `flock -n` once a second, as ha-context-dump.sh does.
finalize_locked() {
  local waited=0
  exec 9>"$LOCK_FILE"
  until flock -n 9; do
    if (( waited >= 20 )); then
      log WARN "finalize: deploy lock busy for 20 s; leaving the pending deploy to the next poll"
      exit 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  [[ -n "${SUPERVISOR_TOKEN:-}" ]] || { log ERROR "SUPERVISOR_TOKEN is not set."; exit 1; }
  cd /config || exit 0
  finalize
}

# Only self-execute when run directly, not when sourced for testing.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  if [[ "${1:-}" == "finalize" ]]; then
    finalize_locked
  else
    main_locked
  fi
fi
