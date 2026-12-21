#!/usr/bin/env bats
#
# Tests for scripts/office-twinkly-music.sh, which hands the office Twinkly
# wall back to the Twinkly Music dongle (musicreactive mode) over the Twinkly
# local API. The suite sources the script and stubs `curl` with a fake Twinkly
# that answers login, verify and led/mode per host.
#
# What it guards: the login/verify/mode/read-back sequence and its bodies; the token
# travels on curl's stdin, never on its command line, and is never logged;
# every request is bounded; strings are done one at a time; a failed string
# stops at its first failed request (no retries against a fragile server);
# a string that answers code 1000 but does not read back musicreactive counts
# as failed; the exit is non-zero only when every string fails; and the
# package wiring.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/office-twinkly-music.sh"
  # shellcheck source=../scripts/office-twinkly-music.sh
  source "$SCRIPT"

  export OFFICE_TWINKLY_LOG="${BATS_TEST_TMPDIR}/twinkly.log"
  LOG_FILE="$OFFICE_TWINKLY_LOG"
  CALLS="${BATS_TEST_TMPDIR}/calls.log"
  AUTH="${BATS_TEST_TMPDIR}/auth.log"
  export CALLS AUTH
  export FAIL_LOGIN="" BAD_VERIFY="" FAIL_MODE="" STUCK_MODE=""

  # Fake Twinkly. Records "<host> <path> <body>" per call and the -K config.
  # A call with no --data is the GET read-back of led/mode; its body column
  # is "-". STUCK_MODE hosts accept the POST but still read back `color`.
  curl() {
    local url="${*: -1}" body="-" prev=""
    for a in "$@"; do
      [[ "$prev" == "--data" ]] && body="$a"
      prev="$a"
    done
    local hostpath="${url#http://}"
    local host="${hostpath%%/*}" path="${hostpath#*/xled/v1/}"
    printf '%s %s %s :: %s\n' "$host" "$path" "$body" "$*" >>"$CALLS"
    printf '%s %s ' "$host" "$path" >>"$AUTH"
    cat >>"$AUTH"
    echo >>"$AUTH"
    case "$path" in
      login)
        if [[ " $FAIL_LOGIN " == *" $host "* ]]; then
          echo "curl: (28) Connection timed out after 5001 milliseconds" >&2
          return 28
        fi
        echo '{"authentication_token":"TOK-SECRET-'"$host"'","authentication_token_expires_in":14400,"challenge-response":"ANS-'"$host"'","code":1000}'
        ;;
      verify)
        if [[ " $BAD_VERIFY " == *" $host "* ]]; then echo '{"code":1104}'; else echo '{"code":1000}'; fi
        ;;
      led/mode)
        if [[ "$body" == "-" ]]; then
          if [[ " $STUCK_MODE " == *" $host "* ]]; then
            echo '{"mode":"color","code":1000}'
          else
            echo '{"mode":"musicreactive","detect_mode":0,"code":1000}'
          fi
          return 0
        fi
        if [[ " $FAIL_MODE " == *" $host "* ]]; then
          echo "curl: (52) Empty reply from server" >&2
          return 52
        fi
        echo '{"mode":"musicreactive","code":1000}'
        ;;
    esac
  }
  export -f curl
}

@test "logs in, verifies, sets musicreactive and reads it back on all three reserved IPs, in order" {
  run office_twinkly_music
  [ "$status" -eq 0 ]
  [[ "$output" == *"all 3 strings in music mode"* ]]
  run awk '{print $1, $2}' "$CALLS"
  run awk '{print $1, $2, ($3 == "-" ? "GET" : "POST")}' "$CALLS"
  [ "$output" = "192.168.139.45 login POST
192.168.139.45 verify POST
192.168.139.45 led/mode POST
192.168.139.45 led/mode GET
192.168.139.78 login POST
192.168.139.78 verify POST
192.168.139.78 led/mode POST
192.168.139.78 led/mode GET
192.168.139.148 login POST
192.168.139.148 verify POST
192.168.139.148 led/mode POST
192.168.139.148 led/mode GET" ]
}

@test "request bodies: a 32-byte base64 challenge, the challenge-response, musicreactive" {
  OFFICE_TWINKLY_HOSTS="10.0.0.1" run office_twinkly_music
  [ "$status" -eq 0 ]
  login_body="$(awk '$2 == "login" {print $3}' "$CALLS")"
  challenge="$(jq -r .challenge <<<"$login_body")"
  [ "$(printf '%s' "$challenge" | base64 -d | wc -c)" -eq 32 ]
  [ "$(awk '$2 == "verify" {print $3}' "$CALLS")" = '{"challenge-response":"ANS-10.0.0.1"}' ]
  [ "$(awk '$2 == "led/mode" && $3 != "-" {print $3}' "$CALLS")" = '{"mode":"musicreactive"}' ]
}

@test "the token goes on stdin only, after login, and never into the log or a command line" {
  OFFICE_TWINKLY_HOSTS="10.0.0.1" run office_twinkly_music
  [ "$status" -eq 0 ]
  grep -q '^10.0.0.1 login $' "$AUTH"
  grep -q '^10.0.0.1 verify header = "X-Auth-Token: TOK-SECRET-10.0.0.1"$' "$AUTH"
  [ "$(grep -c '^10.0.0.1 led/mode header = "X-Auth-Token: TOK-SECRET-10.0.0.1"$' "$AUTH")" -eq 2 ]
  ! grep -q TOK-SECRET "$CALLS" || false
  ! grep -q TOK-SECRET "$LOG_FILE" || false
  [[ "$output" != *TOK-SECRET* ]]
}

@test "every request carries a connect and total timeout of 4 s, so a run stays under 60 s" {
  run office_twinkly_music
  [ "$(wc -l <"$CALLS")" -eq 12 ]
  [ "$(grep -c -- '--connect-timeout 4 --max-time 4' "$CALLS")" -eq 12 ]
}

@test "a string that answers code 1000 but reads back another mode counts as failed" {
  STUCK_MODE="192.168.139.78" run office_twinkly_music
  [ "$status" -eq 0 ]
  [[ "$output" == *"192.168.139.78: mode reads color after the switch, not musicreactive"* ]]
  [[ "$output" == *"2 of 3 strings in music mode; failed: 192.168.139.78"* ]]
}

@test "one string down: the others still switch, the failure is logged, exit 0" {
  FAIL_LOGIN="192.168.139.78" run office_twinkly_music
  [ "$status" -eq 0 ]
  [[ "$output" == *"192.168.139.78: login failed"* ]]
  [[ "$output" == *"2 of 3 strings in music mode; failed: 192.168.139.78"* ]]
  grep -q WARNING "$LOG_FILE"
}

@test "a failed string stops at its first failed request, with no retry" {
  FAIL_LOGIN="192.168.139.78" run office_twinkly_music
  [ "$(grep -c '^192.168.139.78 ' "$CALLS")" -eq 1 ]
  : >"$CALLS"
  BAD_VERIFY="192.168.139.45" OFFICE_TWINKLY_HOSTS="192.168.139.45" run office_twinkly_music
  [ "$status" -eq 1 ]
  [[ "$output" == *"verify answered code 1104"* ]]
  ! grep -q '^192.168.139.45 led/mode' "$CALLS" || false
}

@test "all strings fail: ERROR and exit 1" {
  FAIL_MODE="192.168.139.45 192.168.139.78 192.168.139.148" run office_twinkly_music
  [ "$status" -eq 1 ]
  [[ "$output" == *"[ERROR] no string took music mode (failed: 192.168.139.45 192.168.139.78 192.168.139.148)"* ]]
}

@test "wiring: shell_command runs the script, script.office_twinkly_music wraps it" {
  root="${BATS_TEST_DIRNAME}/.."
  grep -q '^office_twinkly_music: "bash /config/scripts/office-twinkly-music.sh"$' "$root/shell_commands.yaml"
  grep -q 'action: shell_command.office_twinkly_music' "$root/packages/sonoff_button_office.yaml"
}

@test "the scene system never sends light.turn_on to the Twinkly strings" {
  root="${BATS_TEST_DIRNAME}/.."
  # The wall is only ever a light.turn_off target; turn_on would take it from
  # the dongle. No package line (comments aside) names a string directly, and
  # every action that names the wall group is light.turn_off.
  for f in "$root/packages/sonoff_button_office.yaml" "$root/packages/office_zen77.yaml"; do
    ! grep -v '^\s*#' "$f" | grep -q 'light\.twinkly_' || false
    run awk '/^[[:space:]]*#/ {next} /action:/ {act=$NF} /light\.office_twinkly_wall/ && act != "light.turn_off" {print FILENAME": "FNR": "act; bad=1} END {exit bad}' "$f"
    [ "$status" -eq 0 ]
  done
  ! grep -q 'twinkly' <(sed -n '/name: Office Lights$/,/^$/p' "$root/configuration.yaml") || false
  ! grep -q 'twinkly' <(sed -n '/unique_id: office_lights_on/,/^$/p' "$root/configuration.yaml") || false
  ! grep -q 'twinkly' <(sed -n '/unique_id: lights_on_office_count/,/^$/p' "$root/configuration.yaml") || false
}
