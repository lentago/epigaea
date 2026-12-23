#!/usr/bin/env bats
#
# Guards the office Twinkly wall's place in the office scene system (#767):
# the scenes set its colour, always through the group light.office_twinkly_wall
# and once per scene change, never per frame; every light.turn_on to it carries
# continue_on_error; the wall script leaves the wall alone while the music
# dongle has it; it switches with light.office_lights but stays out of the
# office lights-on sensors; and #763's music handoff is gone.
#
# Read-only static checks on the YAML, so the file is safe to run in parallel
# with every other file (CI: bats --jobs 4 --no-parallelize-within-files).

setup() {
  ROOT="${BATS_TEST_DIRNAME}/.."
  BUTTON="$ROOT/packages/sonoff_button_office.yaml"
  ZEN77="$ROOT/packages/office_zen77.yaml"
  CONFIG="$ROOT/configuration.yaml"
}

# Print the lines of one YAML block, comments dropped: from the line matching
# the start regex to the line before the next line at the same or a lower
# indent that isn't blank or a comment.
yaml_block() {
  awk -v start="$1" '
    /^[[:space:]]*#/ { next }
    !inblk && $0 ~ start {
      inblk = 1; match($0, /^ */); ind = RLENGTH; print; next
    }
    inblk {
      if ($0 ~ /^[[:space:]]*$/) next
      match($0, /^ */)
      if (RLENGTH <= ind) exit
      print
    }
  ' "$2"
}

@test "no package line (comments aside) targets a single light.twinkly_* string" {
  for f in "$ROOT"/packages/*.yaml; do
    run grep -nE '^[^#]*light\.twinkly_' "$f"
    if [ "$status" -eq 0 ]; then
      echo "$f: $output"
      return 1
    fi
  done
}

@test "the wall is never in the flicker tick or the candle loop" {
  for s in office_lamp_tick office_sonoff_candle_loop; do
    block="$(yaml_block "^  ${s}:\$" "$BUTTON")"
    [ -n "$block" ]
    ! grep -qiE 'twinkly' <<<"$block" || false
  done
}

@test "the wall is never in the ZEN77 hold-ramp automations" {
  for id in zen77_office_up_hold_brighten zen77_office_down_hold_dim; do
    block="$(yaml_block "^  - id: ${id}\$" "$ZEN77")"
    [ -n "$block" ]
    ! grep -qiE 'twinkly' <<<"$block" || false
  done
}

@test "the apply script fires the wall only on a scene change, not on the hold ramp" {
  block="$(yaml_block '^  office_sonoff_apply_scene:$' "$BUTTON")"
  [ "$(grep -c 'script.office_twinkly_wall_scene' <<<"$block")" -eq 1 ]
  # The last condition template before the call is reset_brightness, and the
  # call is script.turn_on (fire-and-forget), not a blocking call.
  run awk '
    /value_template:/ { last = $0 }
    /action:/ { act = $NF }
    /script\.office_twinkly_wall_scene/ {
      ok = (last ~ /\{\{ reset_brightness \}\}/ && act == "script.turn_on")
      exit !ok
    }
  ' <<<"$block"
  [ "$status" -eq 0 ]
}

@test "every light.turn_on of the wall has continue_on_error: true" {
  # Walk each `- action:` item; an item ends at the next line at its own or a
  # lower indent. A light.turn_on item naming the wall must carry
  # continue_on_error: true.
  for f in "$BUTTON" "$ZEN77"; do
    run awk '
      function finish() {
        if (act == "light.turn_on" && wall && !coe) {
          print FILENAME ":" start ": light.turn_on of the wall without continue_on_error"
          bad = 1
        }
        act = ""; wall = 0; coe = 0
      }
      /^[[:space:]]*#/ { next }
      /^[[:space:]]*$/ { next }
      {
        match($0, /^ */); ind = RLENGTH
        if (act != "" && ind <= aind) finish()
        if ($0 ~ /^ *- action: /) {
          act = $NF; aind = ind; start = FNR
        } else if (act != "") {
          if ($0 ~ /light\.office_twinkly_wall/) wall = 1
          if ($0 ~ /continue_on_error: true/) coe = 1
        }
      }
      END { finish(); exit bad }
    ' "$f"
    echo "$output"
    [ "$status" -eq 0 ]
  done
  # And one such call per scene kind (static, rainbow, candle movie, candle colour).
  block="$(yaml_block '^  office_twinkly_wall_scene:$' "$BUTTON")"
  [ "$(grep -c 'action: light.turn_on' <<<"$block")" -eq 4 ]
  # Four of these, plus the mode refresh.
  [ "$(grep -c 'continue_on_error: true' <<<"$block")" -eq 5 ]
}

@test "candles start a stored movie by name, and every colour also sends effect off" {
  block="$(yaml_block '^  office_twinkly_wall_scene:$' "$BUTTON")"
  [ "$(grep -c "effect: 'off'" <<<"$block")" -eq 3 ]
  [ "$(grep -c 'effect: "{{ candle_effect }}"' <<<"$block")" -eq 1 ]
  # The names the scenes look up are the ones the loader stores.
  wanted="$(grep -oE "Candle [a-z]+" <<<"$(grep 'set movie = ' <<<"$block")" | sort -u)"
  stored="$(sed -nE 's/^    "(Candle [a-z]+)": .*/\1/p' "${BATS_TEST_DIRNAME}/../scripts/office-wall-candles.py" | sort -u)"
  [ -n "$wanted" ]
  [ "$wanted" = "$stored" ]
}

@test "the candle scenes run the wall at 10%, the others at the lamps' brightness" {
  block="$(yaml_block '^  office_twinkly_wall_scene:$' "$BUTTON")"
  line="$(grep 'wall_brightness: ' <<<"$block")"
  [ "$(wc -l <<<"$line")" -eq 1 ]
  grep -qF "10 if scene in [4, 5, 6, 7] else states('input_number.office_brightness')" <<<"$line"
  # Every light.turn_on of the wall takes that value, and nothing else sets one.
  [ "$(grep -c 'brightness_pct: "{{ wall_brightness }}"' <<<"$block")" -eq 4 ]
  [ "$(grep -cE 'brightness[a-z_]*:' <<<"$block")" -eq 5 ]
}

@test "the wall script refreshes the modes, then stops for music, before any light.turn_on" {
  block="$(yaml_block '^  office_twinkly_wall_scene:$' "$BUTTON")"
  # The refresh names all three strings' mode selects, and there are as many
  # selects as strings in the wall group.
  strings="$(sed -n '/unique_id: office_twinkly_wall$/,/^$/p' "$CONFIG" \
    | grep -oE 'light\.twinkly_[0-9a-f]+' | sed 's/^light\.//' | sort)"
  [ -n "$strings" ]
  selects="$(grep -oE 'select\.twinkly_[0-9a-f]+_mode' <<<"$block" \
    | sed -e 's/^select\.//' -e 's/_mode$//' | sort)"
  [ "$strings" = "$selects" ]
  # In order: refresh, every-string condition (unavailable allowed),
  # any-string condition (unavailable not enough), stop, first light.turn_on.
  run awk '
    /action: homeassistant\.update_entity/ { if (step == 0) step = 1 }
    /state: \[unknown, musicreactive, unavailable\]/ { if (step == 1) step = 2 }
    /match: any/ { if (step == 2) step = 3 }
    /state: \[unknown, musicreactive\]$/ { if (step == 3) step = 4 }
    /- stop: / { if (step == 4) step = 5 }
    /action: light\.turn_on/ { exit }
    END { exit step != 5 }
  ' <<<"$block"
  [ "$status" -eq 0 ]
}

@test "every office-off path turns the wall off and stops a pending wall run" {
  for spec in "sonoff_button_2_office_off:$BUTTON" \
              "office_flicker_external_off_guard:$BUTTON" \
              "zen77_office_down_off:$ZEN77"; do
    block="$(yaml_block "^  - id: ${spec%%:*}\$" "${spec#*:}")"
    [ -n "$block" ]
    grep -q 'entity_id: script.office_twinkly_wall_scene' <<<"$block"
    grep -q 'entity_id: light.office_twinkly_wall' <<<"$block"
  done
}

@test "the wall is not a trigger of the external-off guard" {
  triggers="$(yaml_block '^    triggers:$' <(yaml_block '^  - id: office_flicker_external_off_guard$' "$BUTTON"))"
  [ -n "$triggers" ]
  ! grep -qi 'twinkly' <<<"$triggers" || false
}

@test "the wall is in light.office_lights and out of the two office sensors" {
  run sed -n '/name: Office Lights$/,/^$/p' "$CONFIG"
  grep -qE '^ +- light\.office_twinkly_wall$' <<<"$output"
  ! grep -q 'twinkly' <(sed -n '/unique_id: office_lights_on/,/^$/p' "$CONFIG") || false
  ! grep -q 'twinkly' <(sed -n '/unique_id: lights_on_office_count/,/^$/p' "$CONFIG") || false
}

@test "the music handoff is gone: no office_twinkly_music anywhere" {
  ! grep -q 'office_twinkly_music' "$ROOT/shell_commands.yaml" || false
  ! grep -rq 'office_twinkly_music' "$ROOT/packages" || false
  [ ! -e "$ROOT/scripts/office-twinkly-music.sh" ]
}
