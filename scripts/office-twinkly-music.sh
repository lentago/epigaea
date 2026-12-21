#!/usr/bin/env bash
#
# Hand the office Twinkly wall back to the Twinkly Music dongle.
#
# Three Twinkly nets (TWN240RGB, fw 2.11.0) hang on the office bookcase, and the
# Twinkly Music dongle (TMD01USB) drives them in music mode. Any light.turn_on
# from Home Assistant puts a string in `color` mode, which takes it away from
# the dongle, and HA's twinkly integration has no way to put it back. This
# script does, over the Twinkly local API, for each string in turn:
#
#   1. POST /xled/v1/login  {"challenge": "<base64 of 32 random bytes>"}
#        -> {"authentication_token": ..., "challenge-response": ...}
#   2. POST /xled/v1/verify {"challenge-response": ...}   (X-Auth-Token)
#        -> {"code": 1000}
#   3. POST /xled/v1/led/mode {"mode": "musicreactive"}   (X-Auth-Token)
#        -> {"mode": "musicreactive", "code": 1000}
#   4. GET  /xled/v1/led/mode                              (X-Auth-Token)
#        -> {"mode": "musicreactive", ...}
#
# Step 4 reads the mode back, so a string that answers code 1000 without
# actually changing mode is logged and counted as failed.
#
# Verified live: step 3 on 192.168.139.45 (2026-12-20), and on 192.168.139.148
# from mode `off` (2026-12-21), where it turns the string on (off ->
# musicreactive, read back, music feed active). So the handoff also covers a
# wall that the office-off paths turned off.
#
# Caller: script.office_twinkly_music (packages/sonoff_button_office.yaml) via
# shell_command.office_twinkly_music, fired and forgotten whenever the office
# scene system turns the room on or applies a scene. Runs inside the HA Core
# container, so it uses only bash, curl, jq, base64 and head, which that image
# has (scripts/ha-context-dump.sh relies on curl and jq there too).
#
# The Twinkly HTTP server is fragile: a hung connection can wedge it until a
# power cycle. So the strings are done one at a time, one request at a time,
# each request bounded by TWINKLY_REQUEST_TIMEOUT seconds (default 4), with no
# retries. A string's four requests stop at the first failure, so one string
# takes at most 4 x the request timeout (16 s) and the run at most 48 s, inside
# HA's fixed 60 s shell_command limit.
#
# Strings: the DHCP-reserved addresses below, or OFFICE_TWINKLY_HOSTS (space
# separated) to override them.
#
#   192.168.139.45   light.twinkly_5af655
#   192.168.139.78   light.twinkly_56ac39
#   192.168.139.148  light.twinkly_004619
#
# Log: /config/office-twinkly-music.log (OFFICE_TWINKLY_LOG), rotated at
# 256 KB; each line also goes to stdout. The auth token is never logged.
#
# Exit codes: 0 when at least one string took music mode (the failed ones are
# logged as WARNING); 1 when every string failed.
set -uo pipefail

readonly DEFAULT_HOSTS="192.168.139.45 192.168.139.78 192.168.139.148"
readonly REQUEST_TIMEOUT="${TWINKLY_REQUEST_TIMEOUT:-4}"
readonly LOG_MAX_BYTES=262144
LOG_FILE="${OFFICE_TWINKLY_LOG:-/config/office-twinkly-music.log}"

log() {
  local level="$1"
  shift
  local line
  line="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] [$level] $*"
  printf '%s\n' "$line"
  printf '%s\n' "$line" >>"$LOG_FILE" 2>/dev/null || true
}

rotate_log() {
  if [[ -f "$LOG_FILE" ]] && (($(wc -c <"$LOG_FILE") >= LOG_MAX_BYTES)); then
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
  fi
}

# twinkly_post HOST PATH BODY [TOKEN]: one bounded POST, response on stdout.
# The token goes to curl on stdin (-K -), never on its command line.
twinkly_post() {
  local host="$1" path="$2" body="$3" token="${4:-}"
  # Login has no token yet: an empty config, so no X-Auth-Token header.
  if [[ -n "$token" ]]; then printf 'header = "X-Auth-Token: %s"\n' "$token"; fi |
    curl -fsS --connect-timeout "$REQUEST_TIMEOUT" --max-time "$REQUEST_TIMEOUT" \
      -K - -H 'Content-Type: application/json' -X POST \
      --data "$body" "http://${host}/xled/v1/${path}"
}

# twinkly_get HOST PATH TOKEN: one bounded GET, response on stdout. The token
# goes to curl on stdin (-K -), as in twinkly_post.
twinkly_get() {
  local host="$1" path="$2" token="$3"
  printf 'header = "X-Auth-Token: %s"\n' "$token" |
    curl -fsS --connect-timeout "$REQUEST_TIMEOUT" --max-time "$REQUEST_TIMEOUT" \
      -K - "http://${host}/xled/v1/${path}"
}

# musicreactive HOST: log in, verify, set the mode, read it back. Returns 0 on success, and
# logs the step that failed otherwise.
musicreactive() {
  local host="$1" challenge resp token answer code
  challenge="$(head -c 32 /dev/urandom | base64 | tr -d '\n')"

  if ! resp="$(twinkly_post "$host" login "$(jq -cn --arg c "$challenge" '{challenge: $c}')" 2>&1)"; then
    log WARNING "${host}: login failed: ${resp}"
    return 1
  fi
  token="$(jq -r '.authentication_token // empty' <<<"$resp" 2>/dev/null)"
  answer="$(jq -r '.["challenge-response"] // empty' <<<"$resp" 2>/dev/null)"
  if [[ -z "$token" || -z "$answer" ]]; then
    log WARNING "${host}: login answered without a token or challenge-response"
    return 1
  fi

  if ! resp="$(twinkly_post "$host" verify "$(jq -cn --arg r "$answer" '{"challenge-response": $r}')" "$token" 2>&1)"; then
    log WARNING "${host}: verify failed: ${resp}"
    return 1
  fi
  code="$(jq -r '.code // empty' <<<"$resp" 2>/dev/null)"
  if [[ "$code" != "1000" ]]; then
    log WARNING "${host}: verify answered code ${code:-none}"
    return 1
  fi

  if ! resp="$(twinkly_post "$host" led/mode '{"mode":"musicreactive"}' "$token" 2>&1)"; then
    log WARNING "${host}: led/mode failed: ${resp}"
    return 1
  fi
  code="$(jq -r '.code // empty' <<<"$resp" 2>/dev/null)"
  if [[ "$code" != "1000" ]]; then
    log WARNING "${host}: led/mode answered code ${code:-none}"
    return 1
  fi

  local mode
  if ! resp="$(twinkly_get "$host" led/mode "$token" 2>&1)"; then
    log WARNING "${host}: led/mode read-back failed: ${resp}"
    return 1
  fi
  mode="$(jq -r '.mode // empty' <<<"$resp" 2>/dev/null)"
  if [[ "$mode" != "musicreactive" ]]; then
    log WARNING "${host}: mode reads ${mode:-none} after the switch, not musicreactive"
    return 1
  fi
}

office_twinkly_music() {
  local -a hosts failed=()
  read -r -a hosts <<<"${OFFICE_TWINKLY_HOSTS:-$DEFAULT_HOSTS}"
  local host ok=0
  for host in "${hosts[@]}"; do
    if musicreactive "$host"; then
      ok=$((ok + 1))
    else
      failed+=("$host")
    fi
  done
  if ((ok == 0)); then
    log ERROR "no string took music mode (failed: ${failed[*]})"
    return 1
  fi
  if ((${#failed[@]} > 0)); then
    log WARNING "${ok} of ${#hosts[@]} strings in music mode; failed: ${failed[*]}"
  else
    log INFO "all ${ok} strings in music mode"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  rotate_log
  office_twinkly_music
fi
