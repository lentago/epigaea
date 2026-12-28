# tests/

Fast, dependency-light tests for the repo's shell logic. They run on a stock
Ubuntu runner with `shellcheck` + `bats` — **no Home Assistant instance and no
secrets required** — via the `Tests` workflow (`.github/workflows/tests.yml`).

This complements, rather than replaces, the existing gates:

| Gate | Scope |
|---|---|
| `YAML Lint` (`lint.yml`) | yamllint syntax/style across all YAML |
| `check-config` (`ha-config-check.yml`) | Real HA validates the proposed config (`scripts/check-ha-config.sh`) |
| **`ShellCheck` (`tests.yml`)** | Static analysis of every `scripts/*.sh` |
| **`Bats` (`tests.yml`)** | Behavioral unit tests for shell logic |

## Running locally

```bash
sudo apt-get install -y shellcheck bats   # one-time
shellcheck scripts/*.sh
bats tests/
```

## What's covered

- **`deploy_report.bats`** — the deploy reporting in `scripts/gitops-sync.sh`
  (#746): the GitHub Deployment calls (`gh_api`, `gh_deployment_create`,
  `gh_deployment_status`), the pending record and its phase (`deploy_begin`,
  `set_pending_phase`), refused reloads and restarts (`ha_call_service`,
  `ha_core_restart`), the report main() makes after `apply_reload`
  (`deploy_conclude`: loaded now, pending for a restart, or load_failed) and
  the on-start `finalize`, which reports loaded only for phase `restart` and
  unknown otherwise. `curl` is stubbed for GitHub and the Supervisor, and
  `ha_fire_event` and `ha_notify` record what HA would receive. It checks that
  a GitHub refusal never leaks into a captured id or stops the pending record,
  and that `finalize_locked` works with HA's BusyBox `flock`, which has no
  `-w` (#750).
- **`apply_reload.bats`** — the smart-reload routing tree in
  `scripts/gitops-sync.sh` (`apply_reload`). This is the GitOps loop's decision
  about the lightest safe reload for a change set (dashboards → themes →
  automations → scripts → scenes → full restart, plus no-op and fallback cases).
  A bug here means a deploy silently doesn't take effect, or HA gets needlessly
  restarted. The function is pure path-matching with no HA dependency, so the
  suite sources the script and stubs its side-effecting helpers
  (`log` / `ha_call_service` / `ha_core_restart` / `ha_notify`) and `git diff`.

- **`publish_signage.bats`** — `scripts/publish-signage.sh`, the signage
  publisher. Publishes a card and a sheet into a temp web root and checks the
  copy, the printed URL, the in-place overwrite, and every refusal (bad type,
  bad slug, missing piece, missing web root, a web root that is not on a
  network share, CLI usage), since the refusals are what keep a typo off the
  live `pub.lan` share. It also covers `publish-signage.sh index`: the page is
  written and replaced in place, the same refusals apply, and the CLI form
  takes an optional web root.

- **`sms_inbox_export.bats`** — `scripts/sms-inbox-export.sh`, which mirrors
  `sensor.sms_inbox` to the NAS job share. Stubs `curl` with a canned entity
  state and checks the following. Hostile message text (quotes, `$(…)`,
  backticks, newlines, `%s`, emoji) reaches the file unchanged. The file is
  `{ exported_at, messages }` and replaces the old one by rename. An empty inbox
  is written as an empty list. An unavailable sensor or a failed read leaves a
  recent file alone and empties one whose last export is past the 72-hour
  retention. A share that doesn't answer ends the run within the timeout. The
  script's retention matches the package's `max_age_hours`. Nothing printed or logged carries text, on the error path
  too. A missing or local directory is refused. It also checks two things in
  the source. The script contains no `rm`, `unlink` or `shred`, because the
  share's recycle bin keeps deleted files. The package passes no template to the
  shell and sets `stored_traces: 0`, because a trace would hold the whole list.
- **`signage_index.bats`**: `scripts/build-signage-index.py`, the generator for
  the signage index page. Builds from a fixture README and checks that every
  table row is listed, that links are relative with no host, that each piece
  sits under its room, and that a missing piece file, a malformed row and a
  README with no tables each exit 1. One case builds the real README and checks
  that every file under `signage/cards/` and `signage/sheets/` is linked.

- **`signage_pdf.bats`**: runs `scripts/render-signage-pdf.sh` over every card
  and sheet and checks each PDF is one US Letter page (612 by 792 pts), by the
  script's report and by `pdfinfo` on the file. It also checks that an unknown
  piece, a piece named without its type, or a bad option is a usage error, and
  that a browser that writes no PDF is reported as exit 3. Rendering needs
  headless Chrome, `poppler-utils` and the pieces' Google Fonts; the Bats job
  installs `poppler-utils`. Without them the render tests skip on a
  workstation and fail in CI (`CI=true`), the same as `signage_size.bats`. `publish_signage.bats` also covers the PDF the
  publisher writes beside the page (#548).

- **`signage_labels.bats`**: the parts of the label contract a browser can't
  measure (#548). Each label's strip is one or two lines of at most 24
  characters (12 mm label-maker tape), its on-screen preview shows the same
  lines the reader is told to type, and it names exactly one card that exists
  for its QR code to open.

- **`signage_qr.bats`**: runs `scripts/signage-qr.py --check` over every
  piece and fails if a QR code is missing or points anywhere but the piece's
  own `pub.lan` page (#548). It also checks that `--check` writes nothing when
  a code is stale, and that a piece named without its type is a usage error.
  The script needs `segno`, which the Bats job installs. Without it the script
  exits 3, and the tests then skip on a workstation and fail in CI.

- **`signage_css.bats`**: runs `scripts/sync-signage-css.py --check` over every
  piece and fails if one's copy of `signage/signage.css` differs or is missing
  (#548). It also checks, on a throwaway copy of the tree, that a drifted copy
  is reported, that `--check` writes nothing, that a sync puts it right, and
  that a piece without the shared block is named.

- **`signage_size.bats`**: runs `scripts/check-signage-size.sh` over every
  card and sheet and fails if one prints taller than its type allows (5 inches
  for a card, 10 for a sheet; the contract in `signage/README.md`, #560,
  #548). It also checks that an over-limit piece is named and that an unknown
  piece, a piece named without its type, or a browser that returns nothing is
  reported as such.
  The measurement needs headless Chrome (preinstalled on the Ubuntu runner)
  and the pieces' Google Fonts. Without either, the script exits 3 rather than
  judge a height measured with fallback fonts. The size tests then skip on a
  workstation and fail in CI (`CI` is set), so the limit is never skipped
  silently where it is enforced.

- **`signage_packages.bats`**: runs `scripts/check-signage-packages.py` over
  the real repo, which must pass checks 1 and 2 (meta tags name files that
  exist, and those files mention the piece). The failure cases use fixture
  trees in a temp dir: a missing file, a missing link-back, a piece with no
  tag, a changed package with an unchanged piece (in a throwaway git repo), a
  package changed together with its piece, the skip reason, and usage errors.

- **`context_dump.bats`** — the snapshot transforms in
  `scripts/ha-context-dump.sh` (`build_entities`, `build_areas`,
  `build_devices`, `build_helpers`, `build_dashboards_storage`,
  `storage_items`). These are pure jq projections over HA's `.storage/` registry
  files; a bug silently produces a malformed or empty `context/` snapshot that
  everything downstream trusts. The suite feeds each transform JSON fixtures
  under `tests/fixtures/storage/` — covering the device↔config_entry integration
  join, `name`/`name_by_user` precedence, disabled-entity filtering, and the
  presence-stable empty-array behavior for absent `.storage` files.

- **`ha_config_check.bats`**: `scripts/check-ha-config.sh`, the check behind
  the required `check-config` job (#614). Plain `check_config` exits 0 for an
  automation, script or template entity that Home Assistant refuses to load,
  and for a scene it reports only as a warning, so the script has to fail on
  those itself. The `stub` tests replace docker with a stub that prints canned
  `check_config` output. Each wording Home Assistant 2026.11.2 uses for a
  refused item fails the check and is shown. A warning line passes.
  `check_config`'s own exit 1 fails. A docker failure is exit 3, not a verdict.
  The call carries `--fail-on-warnings`, the pinned image and a read-only
  mount. The `image` tests run the real image for the version in `.ha-version`
  over `tests/fixtures/ha_config_check/`: one invalid automation, script,
  template entity and scene, a config `check_config` rejects outright and a
  valid control. They also check a copy of the repo's own config, which must
  pass. These are what show that the pinned version still prints what the
  script reads. Home Assistant never loads the fixtures, because nothing in
  `configuration.yaml` includes `tests/`. The `image` tests need Docker and
  pull the image on first use; with the image present they take about 40
  seconds. Without Docker they skip on a workstation and fail in CI, the same
  as `signage_size.bats`.

- **`secrets_coverage.bats`** — asserts every `!secret` reference in the HA
  config resolves in `secrets.fake.yaml`, so a new reference can't pass locally
  yet break the `check-config` gate with an opaque error. (`esphome/` is
  excluded — it isn't part of HA's `check-config`.)

- **`dashboard_entities.bats`** — tests `scripts/check-dashboard-entities.py`,
  the dashboard entity-reference checker. HA does not validate dashboard entity
  IDs at config-check time, so a typo'd/renamed entity renders a silent
  blank/unavailable card. The script cross-references the IDs in
  `dashboards/*.yaml` against `context/entities.json` (which includes YAML
  template entities and light groups, since they carry a `unique_id`). The suite
  proves it catches a bad reference, resolves the `entity` / `entities` /
  `entity_id` forms, ignores templated values, honors `dashboards/entity-allowlist.txt`,
  and flags a stale allowlist entry once its entity enters the snapshot.

  The `Dashboard Entities` CI job runs the checker `--strict` against the real
  snapshot. The allowlist exempts entities that are valid-but-unregistered (a
  YAML entity with no `unique_id`) or pending an integration that isn't set up
  yet; prune it as the checker's "can be removed" note directs.

- **`validate_inputs.bats`** — tests `scripts/validate-ha-version.sh` and
  `scripts/validate-context-branch.sh`, the regex validators the sync workflows
  use to gate what gets auto-committed (`.ha-version`) and which externally-
  supplied `repository_dispatch` branch becomes a PR. Covers accept/reject cases
  (dev builds, prefixes, partials, wrong separators, path traversal, trailing
  whitespace, injection-shaped input) plus the CLI exit-code/stdout contract the
  workflows depend on.

- **`force_sync.bats`** — tests `scripts/force-sync.sh`, the helper that
  collapses the cross-layer latency windows. Sources the script, stubs
  `ha_call_service`, and asserts `force_sync` deploys (gitops) *before*
  reconciling the snapshot (dump button), plus that the CLI refuses to run
  without `SUPERVISOR_TOKEN`.

- **`lab_status_pipelines.bats`** (co-authored with Claude) — tests `scripts/lab-status-pipelines.sh`,
  the read-only probe behind `sensor.gitops_sync` on Lens 5 of the Lentago Lab
  Status dashboard. Builds a throwaway `/config` (a git repo plus the two logs)
  and checks the JSON: deploy outcomes (noop, rolled back, error), the rotated
  log read first, context-dump outcomes, the 7-day saved-copy window, version pin, and
  that missing logs give nulls rather than a failure.

- **`office_govee_level.bats`** (co-authored with Claude) — the Govee string
  lights run at `input_number.office_govee_level` percent of the other office
  lamps in every scene. Renders the brightness templates from
  `packages/sonoff_button_office.yaml` with Jinja2: the Govee is scaled, the
  other lamps are not, and no frame reaches 0%, which would turn it off.

- **`office_twinkly_wall.bats`** (co-authored with Claude) — the office Twinkly
  wall's place in the office scene system (#767), as static checks on the YAML:
  no package line targets a single `light.twinkly_*` string; the wall is never
  in `script.office_lamp_tick`, `script.office_sonoff_candle_loop` or the ZEN77
  hold-ramp automations, and the apply script fires
  `script.office_twinkly_wall_scene` only on a scene change; the candle scenes
  run the wall at 10% and the others at the lamps' brightness; every
  `light.turn_on` of the wall has `continue_on_error: true`; the wall script
  refreshes the three mode selects and stops for music mode before its first
  `light.turn_on`; every office-off
  path stops the wall script and turns the wall off, and the wall is not a
  trigger of the external-off guard; the wall is in `light.office_lights` but
  not in `binary_sensor.office_lights_on` or `sensor.lights_on_office_count`;
  and #763's `office_twinkly_music` handoff is gone.

- **`office_wall_candles.bats`** (co-authored with Claude) — runs
  `scripts/office-wall-candles.py` against a fake Twinkly server: only missing
  movies are added, the playing movie is put back, a dry run writes nothing,
  different ids fail, a lost session is renewed, and the loop joins up.

- **`office_wall_music.bats`** (co-authored with Claude) — tests
  `scripts/office-wall-music.sh` against a stubbed `curl`: the request sequence
  and bodies, the token kept off command lines and out of the log, timeouts, no
  retries, partial and total failure, the dongle feed check and its deadline,
  and the Button 3 wiring in `packages/office_twinkly_button.yaml`.

- **`lab_status_ci_checks.bats`** (co-authored with Claude) — tests
  `scripts/lab-status-ci-checks.py`, the collector behind `sensor.ci_checks_feed`
  on Lens 2 of the Lentago Lab Status dashboard (#699). Starts a fake GitHub
  (`fixtures/ci_checks/fake_github.py`) on a free local port and polls it with a
  fixed clock. Checks that only `failure` and `timed_out` jobs count, never
  `agent-pr-gate` approval holds (new or already cached), every
  attempt, by completion time, over 7 days; the ranking and the per-hour
  buckets; that archived repos and runs created before the window are never
  read; that a run is read once and again on a new attempt (at the next poll
  for a recent run, at the daily full listing for an older one); that polls
  between full listings ask only for the last 6 hours and merge them in; the
  split of a run list over GitHub's cap and its later pages fetched by number;
  the per-poll read cap; the token read from
  `secrets.yaml` and never printed; no data (not 0) before a listing succeeds;
  the cache kept through a later failure; the rate floor; a run whose jobs keep
  failing skipped and then set aside, while a 401 stops the poll; what a poll
  read surviving the poll being killed mid-read; and that the package reads
  every field the script prints.

## Play Room lights simulation (`playroom_sim/`)

Not part of the `Tests` workflow. It needs Docker and takes about 8 minutes, so
it is run by hand after a change to `packages/playroom_lights.yaml` or
`packages/playroom_scenes.yaml`:

```bash
tests/playroom_sim/run.sh
```

The script copies the two packages into a temp Home Assistant config, starts
the `home-assistant` image for the version in `.ha-version` with no network,
and runs the scenarios in
`playroom_sim/config/custom_components/playroom_sim/scenarios.py` inside it.
Nothing on the house is involved. Each scenario prints a `PASS` or `FAIL` line.
Exit 0 means every scenario passed, 1 that one failed, 3 that it could not run.
`PLAYROOM_SIM_ONLY=staggered,all_off` runs only the groups named.

The four bulbs are simulated (`light.py`). Each keeps what the bulb is doing
apart from what Home Assistant believes. A command reaches the bulb at once.
Home Assistant's state changes only when the command is acknowledged. A write
that has been sent still lands if the script that sent it is stopped. That gap
is what the external-off guard in `playroom_lights.yaml` exists for. Every
`light.turn_on` and `light.turn_off` call and every guard run is logged with
its context id, so a scenario can say which automation run made which call.

What the scenarios check:

- Every script in the two packages loaded. A script that fails validation is
  only disabled. Since #614 `check-config` fails on that too; the simulation
  still checks it for the copies it loads.
- Every script with a `repeat` is on the `loops` list of
  `script.playroom_stop_loops`. The loops under test are read from that list.
- An off from outside during each loop, with the four bulbs reporting it 0, 50,
  150 and 400 ms apart. The loop stops and the room ends dark. The guard's
  second off goes to all four bulbs 3 seconds after they answered the first,
  from the same run that made the first. The later bulbs' reports, which arrive
  while that run waits, do not restart it.
- A write in flight that re-lights a bulb before the guard's first off, and a
  retried write that re-lights one before the second off, seen or unseen by
  Home Assistant. The second off still comes and the room ends dark.
- One bulb turned off from outside. A scene replacing a scene, a scene
  restarted, `playroom_deep_blue`, and two scenes started together, none of
  which may start the guard. `playroom_all_off`. A looping scene started 1
  second after an outside off, which must keep running. Ordinary use with no
  loop running.

`NOTE` lines record the limits `packages/README.md` gives for the guard. They
never fail the run.

The simulation checks Home Assistant's logic against simulated timing. It says
nothing about the real Zigbee mesh.

## Making a script testable

Scripts that self-execute at the bottom should guard that call so the file can
be sourced without side effects:

```bash
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main_locked
fi
```

Sourcing then loads only the function definitions, letting a bats `setup()`
override the side-effecting helpers before calling the function under test.
