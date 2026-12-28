#!/usr/bin/env bats
#
# The Govee string lights (light.h7039) run at input_number.office_govee_level
# percent of the other office lamps in every office scene. Renders the
# brightness templates of packages/sonoff_button_office.yaml with Jinja2.
#
# Read-only, so the file is safe to run in parallel with every other file.

setup() {
  PACKAGE="${BATS_TEST_DIRNAME}/../packages/sonoff_button_office.yaml"
}

# Run the Python on stdin with these helpers in scope:
#   pkg                    the parsed package
#   render(tpl, **vars)    a template rendered with the given helper states
#   turn_ons(node)         every light.turn_on step under a node
run_py() {
  { cat <<'PY'
import sys
import jinja2
import yaml

pkg = yaml.safe_load(open(sys.argv[1]))
LAMP, GOVEE = "light.table_lamp", "light.h7039"


def render(tpl, room=100, level=30, scene=1, pick=None, **variables):
    states = {
        "input_number.office_brightness": str(float(room)),
        "input_number.office_govee_level": str(float(level)),
        "counter.office_sonoff_scene": str(scene),
    }
    env = jinja2.Environment()
    env.filters["random"] = pick or min
    env.filters["int"] = lambda v, default=0: int(float(v))
    env.globals.update(
        states=states.__getitem__,
        is_state=lambda entity, value: states.get(entity) == value,
    )
    return env.from_string(str(tpl)).render(**variables).strip()


def turn_ons(node):
    if isinstance(node, list):
        return [hit for item in node for hit in turn_ons(item)]
    if isinstance(node, dict):
        own = [node] if node.get("action") == "light.turn_on" else []
        return own + [hit for item in node.values() for hit in turn_ons(item)]
    return []


apply_scene = pkg["script"]["office_sonoff_apply_scene"]
tick = pkg["script"]["office_lamp_tick"]
PY
    cat
  } | python3 - "$PACKAGE"
}

@test "the level is a helper whose initial value git sets" {
  run_py <<'PY'
helper = pkg["input_number"]["office_govee_level"]
assert helper["min"] <= helper["initial"] < 100, helper
PY
}

@test "static scenes: the Govee has its own scaled call, the other lamps' calls leave it out" {
  run_py <<'PY'
assert GOVEE not in render(apply_scene["variables"]["office_lamps"])
calls = [c for c in turn_ons(apply_scene["sequence"]) if c["target"]["entity_id"] == GOVEE]
assert len(calls) == 1, calls
data = calls[0]["data"]
for scene, room, pct, kelvin in [(1, 100, 30, 2700), (2, 40, 12, 2200), (3, 100, 30, 5000)]:
    assert render(data["brightness_pct"], room=room, scene=scene) == str(pct)
    assert render(data["color_temp_kelvin"], scene=scene) == str(kelvin)
assert render(data["brightness_pct"], room=10, level=5) == "1"
PY
}

@test "flicker scenes: the tick scales the Govee and no other lamp" {
  run_py <<'PY'
scale = tick["variables"]["scale"]
for room in (10, 40, 100):
    assert abs(float(render(scale, room=room, target_entity=LAMP)) - room / 100) < 1e-9
    assert abs(float(render(scale, room=room, target_entity=GOVEE)) - room * 0.3 / 100) < 1e-9
PY
}

@test "flicker scenes: no frame reaches 0%, even at the lowest room brightness and level" {
  run_py <<'PY'
scale = render(tick["variables"]["scale"], room=10, level=5, target_entity=GOVEE)
frames = turn_ons(tick["sequence"])
assert len(frames) == 3, frames
for frame in frames:
    pct = render(frame["data"]["brightness_pct"], scale=scale, fire_target=30)
    assert int(pct) >= 1, (frame, pct)
PY
}
