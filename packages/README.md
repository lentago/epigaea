# packages/

HA [packages](https://www.home-assistant.io/docs/configuration/packages/) — self-contained YAML units that bundle related entities, automations, and services. Loaded via `!include_dir_named packages` in `configuration.yaml`, which merges each file's keys into the top-level config namespace.

## `ha_version_sync.yaml` — HA Version Sync

Automatically tracks the running HA version and opens a PR to update `.ha-version` when it drifts from the pinned CI value.

### Components

**`sensor.ha_core_version`** — `command_line` sensor reading `/config/.HA_VERSION` (HA's own runtime version file, distinct from the git-tracked `.ha-version` pin). Updated hourly. Provides a queryable entity for the running version; the startup dispatch is event-driven, not polled from this sensor.

**`rest_command.github_dispatch_version`** — POSTs a `ha-version-report` repository dispatch event to the GitHub API with `client_payload.version` set to the current HA version. Uses `!secret github_pat` (a PAT with `Contents: Write` on this repo).

**`automation.ha_version_sync_on_start`** — Fires on `homeassistant_started`, calls `rest_command.github_dispatch_version`. `mode: single` prevents duplicate dispatches on rapid-reboot bursts.

### How the full loop works

```
homeassistant_started
  → rest_command POSTs dispatch to GitHub API
  → ha-version-sync.yml workflow validates version format
  → compares incoming version to .ha-version on main
  → if equal: exits 0 (no-op)
  → if drift: creates ha-version-bump/<version> branch
               bumps .ha-version
               opens PR via HA_SYNC_PAT
  → PR triggers ha-config-check against the new version
  → auto-merge fires on check pass
```

### Why `HA_SYNC_PAT` instead of `GITHUB_TOKEN`

Two constraints force a PAT:

1. `GITHUB_TOKEN`-created PRs do not trigger other GitHub Actions workflows (intentional anti-loop guard). The version-bump PR needs to fire `ha-config-check` and the Claude review — both run on `pull_request` events. A PAT-opened PR bypasses this.
2. `actions/checkout` uses its `token:` input for all `git push` calls in the job. `github-actions[bot]` lacks write access to this repo under branch protection, so the push to the bump branch fails with 403 unless the PAT is substituted.

The same PAT lives in two places: `secrets.yaml` on the HA instance as `github_pat` (for the dispatch POST) and in repo Actions secrets as `HA_SYNC_PAT` (for checkout and PR creation).

## `meeting_indicator.yaml` — Meeting Indicator

A physical "in a meeting" signal for Rachel's office. An ESP32 button (`switch.meeting_button_in_meeting`) drives two lights red while a meeting is on:

- **`light.meeting_light`** — a dedicated hallway indicator. Simply red (on) or off.
- **`light.corner_lamp`** — one of the seven office lamps. Turned red as an in-room indicator while a meeting is active, then handed back to the office scene controller when the meeting ends.

### corner_lamp ownership

`corner_lamp` is normally driven by the office scene controller (`office_zen77.yaml` + `sonoff_button_office.yaml`). While a meeting is active the meeting indicator owns it exclusively — the office controller drops `corner_lamp` from every scene-apply and office-off action, so cycling the office scene mid-meeting cannot disturb the red.

`light.meeting_light` being on is the shared "a meeting is active" signal: nothing else ever turns it on, and both this package and the office controller read it via `is_state('light.meeting_light', ...)`.

### Components

**`script.meeting_indicator_show`** — turns the hallway light and `corner_lamp` red. If the office is mid-flicker it waits ~1 s for the candle loop's `corner_lamp` branch to bow out before claiming the lamp, and skips `corner_lamp` if the meeting ended during that wait.

**`script.meeting_indicator_clear`** — turns the hallway light off, then hands `corner_lamp` back: off if the rest of the office is off, otherwise re-renders the current office scene via `script.office_sonoff_apply_scene` so `corner_lamp` rejoins it.

**Four automations** — `meeting_status_on` / `meeting_status_off` (button on/off), `meeting_button_offline` (unavailable 10 s — fail-safe clear), `meeting_button_reconnect` (re-sync after a WiFi blip). Each just calls one of the two scripts.

The button toggles `switch.meeting_button_in_meeting` on the device: one press starts a meeting, the next ends it. Its ESPHome config is not in git yet (#551). The printed card posted by the button is [`signage/cards/meeting-button.html`](../signage/cards/meeting-button.html), published with `scripts/publish-signage.sh cards meeting-button`; it changes in the same PR as the press behaviour or the lights it drives. The hallway light has a sheet beside it, [`signage/sheets/meeting-light.html`](../signage/sheets/meeting-light.html) (`scripts/publish-signage.sh sheets meeting-light`), telling a visitor that red means a meeting is on; it changes in the same PR as what the light shows ([`signage/README.md`](../signage/README.md)).

## `hue_tap_dial_kitchen_sonos.yaml` — Hue Tap Dial → Kitchen Sonos

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the automations and this section.

The Hue Tap Dial (RDM002, ZHA, `device_ieee 00:17:88:01:0d:35:c4:85`) is the physical volume knob for `media_player.kitchen`, and it moves only the Kitchen. Since 2026-12-07 the Kitchen speaker is the Sonos Move, moved in from the dining room; the Play:5 that was the Kitchen is now `media_player.desk` on the office desk, on line-in from the monitor. The entity ids were swapped to match, so the package still targets `media_player.kitchen`. Turning it steps the volume 2% per event, up to 6% on a fast spin, clamped to 0-100%; turning up while muted unmutes first. Button 1 is the music and buttons 2-4 are volume: a single tap acts on the Kitchen speaker, a double tap on everyone sharing its music on the first floor. Single taps: 1 play/pause; 2, 3 and 4 set the Kitchen's volume to 20%, 30% and 40% (unmuting first). Double 1 skips to the next track; double 2, 3 and 4 apply the same preset to every first-floor room (Kitchen, Office) in the Kitchen's group; the Desk, which plays the office computer's audio, keeps its own level. Long presses are join/leave toggles that move only the Kitchen, always joining the chosen room's group coordinator as a member, so the stream is never interrupted. Long 1 picks the room: grouped, the Kitchen leaves; on its own, it joins the Office's group if it is playing. Long 3 names the Office: the Kitchen joins its playing group, moving out of any group it was following, or leaves when it is already there. A room that is not playing is never joined. Long 2 (which did the same for the Dining Room until it lost its speaker on 2026-12-07) and long 4 are unassigned, and there are no triple presses. The dial no longer pulls other rooms into the Kitchen's group (the long 2/3 toggles that did so and the double/triple 1 group presets were retired 2026-10-31): those rooms have their own controls, and the Basement, bedroom and Roam are grouped from the Sonos app. The file header documents the ZHA event shapes (including the 300 ms multi-press queue), the speed-tuning knobs, and the inverted `media_player.office` / `media_player.office_office` ids tracked in #544. The printed fridge card for this mapping is [`signage/cards/kitchen-speaker-dial.html`](../signage/cards/kitchen-speaker-dial.html), published with `scripts/publish-signage.sh cards kitchen-speaker-dial`, and the dial's label ([`signage/labels/kitchen-speaker-dial.html`](../signage/labels/kitchen-speaker-dial.html): a label-maker strip on the dial and a sheet label beside it whose code opens the card) names the device; the card changes in the same PR as the mapping ([`signage/README.md`](../signage/README.md)).

Until 2026-10-30 the dial drove the Play Room lights. Those automations were retired; what the playroom still uses lives in `playroom_lights.yaml`.

## `office_zen77.yaml` — Office wall switch

The Zooz ZEN77 in-wall paddle (Z-Wave, Central Scene) is the office's wall control for the seven office lamps (six lamps plus the Govee string lights); it replaced the Signify RDM001. Up tap turns the lamps on at scene 1 (Bright) or, when they are already on, steps to the next scene, and sets the office Twinkly wall to that scene unless the music dongle has it (see `sonoff_button_office.yaml` below); down tap turns the lamps and the Twinkly wall off; holding up or down ramps the current scene's brightness on the lamps until the paddle is released (floored at 10%), leaving the Twinkly wall at the brightness the scene gave it. It shares the scene counter and the apply script with `sonoff_button_office.yaml`, so the two controls cycle from the same scene. An automation in the file re-applies the two Z-Wave parameters (Scene Control, Smart Switch Mode) the paddle needs on every start. The printed card posted by the switch is [`signage/cards/office-wall-switch.html`](../signage/cards/office-wall-switch.html), published with `scripts/publish-signage.sh cards office-wall-switch`; it changes in the same PR as the paddle mapping or the scene catalog ([`signage/README.md`](../signage/README.md)).

## `sonoff_button_office.yaml` — Office scene button and scene catalog

Sonoff Button 2 (SNZB-01P, ZHA, `device_ieee 18:69:0a:ff:fe:13:a1:01`) is the office's wireless scene button, and the file owns the office scene machinery both office controls use: the scene counter, the brightness helper, the apply script, the nine-scene catalog (three static, six flicker), the flicker driver loop, and the guard that lets an off command from outside the office controls stop the loop. Single press turns the lamps on at scene 1 (Bright) or, when they are already on, steps to the next scene; double press turns them off; long press is not a lamp action: it toggles the desk monitors between day and night through `desk_monitors.yaml` (it jumped back to Bright until 2026-12-02). The printed card posted by the button is [`signage/cards/office-scene-button.html`](../signage/cards/office-scene-button.html), published with `scripts/publish-signage.sh cards office-scene-button`; [`signage/cards/office-wall-switch.html`](../signage/cards/office-wall-switch.html) also prints the scene catalog. Both change in the same PR as the presses or the catalog ([`signage/README.md`](../signage/README.md)).

**The Govee string lights** (`light.h7039`) run dimmer than the other six lamps in all nine scenes, because the string sits bunched up in a see-through bucket. `input_number.office_govee_level` (30%) is their brightness as a percentage of the other lamps', so they still flicker and follow the paddle's hold-to-dim. To change the level for good, edit the helper's `initial:` in the package; the slider in HA is for trying a level out and goes back to `initial:` on a restart. Commands to the whole `light.office_lights` group from Alexa or the Main dashboard don't go through the scenes, so a brightness set there reaches the string unscaled.

**The office Twinkly wall** (`light.office_twinkly_wall`, a light group in `configuration.yaml` of three Twinkly nets on the bookcase, added 2026-12-21) is an ordinary member of the scene system: the scenes set its colour (#767). It is always commanded as the group, with identical parameters, never as a single `light.twinkly_*`; the strings are RGB only, and HA converts `color_temp_kelvin` to RGB for them. On a scene change (single press, paddle up tap, a meeting clearing; not the paddle's hold ramp), `script.office_sonoff_apply_scene` fires **`script.office_twinkly_wall_scene`** with `script.turn_on` after the lamps, so a slow or wedged Twinkly never holds up the lamps or the next press. That script reads the scene and `input_number.office_brightness` when it runs and sets the wall once, in a `light.turn_on` with `continue_on_error: true` (colours also send `effect: 'off'`, which ends a flicker or music even when the colour is the one last sent): Bright, Relax and Focus get the lamps' brightness and colour temperature; Amber, Red and Blue candle play a flicker animation stored on the strings (loaded by [`scripts/office-wall-candles.py`](../scripts/README.md)), and Blue + Red Desk the Blue one, each falling back to the steady "bright" colour of its pair if the animation is missing, and all four always at 10% on the wall whatever the lamps' brightness; the two rainbows get one static colour at the hue the rainbow is at when the scene starts. The wall is never in the flicker tick, the candle loop or the hold ramp: the Twinkly HTTP server is fragile, and HA's twinkly integration polls only about every 30 s. The script is `queued` (max 2), so the strings never get two runs at once. The double press, the paddle's down tap and the off sweep of `office_flicker_external_off_guard` stop that script and turn the wall off; the strings are not among the guard's triggers. **Music:** the scenes never put the wall in music mode; Sonoff Button 3 (`office_twinkly_button.yaml` below) or the Twinkly app does. From then on the button, the paddle and a meeting clearing change the lamps only. Before setting the wall, the script refreshes the three `select.twinkly_*_mode` entities and stops if the wall is in music mode, which HA shows as `unknown` (the strings report `musicreactive`, which the integration doesn't list). A string that is `unavailable` for a poll, common while the dongle runs, doesn't end music mode as long as another string still shows it. To give the wall back to the scenes, press Button 3, turn the office off and on again, or pick anything but music in the Twinkly app; office-off turns the wall off, music or not. The wall is in `light.office_lights`, so Alexa and the Main dashboard switch it with the room, in colour mode, and can still take it from the dongle; it is kept out of `binary_sensor.office_lights_on` and `sensor.lights_on_office_count`, where its polled state would skew the first-tap-is-Bright logic.

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the Twinkly wall wiring and this paragraph.

## `office_twinkly_button.yaml` — Office Twinkly wall button

Co-authored with Claude: Chris directs and reviews this package; Claude wrote it.

Sonoff Button 3 (SNZB-01P, ZHA, `device_ieee cc:36:bb:ff:fe:df:72:fa`) controls only the office Twinkly wall, never the lamps. A single press switches it between the Twinkly Music dongle and the current office scene; a double press turns it off, or back on with the scene. Both work with the lamps off. Music mode is set by [`scripts/office-wall-music.sh`](../scripts/README.md); if the dongle isn't feeding the strings, the wall goes to the scene instead. Going back to the scene is `script.office_twinkly_wall_scene` with `take_from_music: true`, the only call allowed to take the wall from the dongle. During a switch to music, which takes a few seconds, a scene press waits for the switch before touching the wall, and if the office is turned off meanwhile the wall ends off. The printed card is [`signage/cards/office-twinkly-button.html`](../signage/cards/office-twinkly-button.html), published with `scripts/publish-signage.sh cards office-twinkly-button`.

## `desk_monitors.yaml` — Desk monitors day/night

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the code and the laptop-side script.

`shell_command.desk_monitors` switches the office desk monitors between their day and night profiles. HA cannot reach the monitors itself (they take DDC/CI commands only from the laptop they are cabled to), so the command SSHes into that laptop and runs one script there, `desk-monitors`, with `mode` set to `day`, `night` or `toggle`. Sonoff Button 2's long press sends `toggle`.

The full ssh command is the `desk_monitors_ssh` secret (this repo is public; `secrets.yaml.example` shows its shape). It targets the laptop's mDNS name rather than an IP, because the laptop moves between two desks with different docks, and `known_hosts` pins its host key under the same fixed `HostKeyAlias` the secret passes. That needs an mDNS responder (avahi) on the laptop and `.local` resolution in HA core, which the Supervisor DNS plugin provides. The private key at `/config/.ssh/desk_monitors` and `known_hosts` are live-only and `.ssh/` is gitignored. On the laptop, the key is restricted in `authorized_keys` to that one script and to HA's address, and the script rejects anything but the three modes. When the laptop is asleep or away, the `.local` lookup fails (bounded by HA's resolver timeout, about 10 s) or the connect does (5 s `ConnectTimeout`); HA logs the failure and the press is lost. Once connected, the laptop script stops itself after 45 s and `shell_command` kills the ssh at 60 s, so a stuck run cannot hold the button's queue (at most 3 presses) for long.

## `playroom_lights.yaml` — Play Room lights helpers

`script.playroom_lights_power_on` (turns on the Wemo wall switch that feeds the four Hue bulbs and waits for them to rejoin), `script.playroom_color_loop` (software four-colour wash), `script.playroom_stop_loops` (stops every playroom lighting loop and holds the only list of them), and the `playroom_color_loop_external_off_guard` automation. Chris directs and reviews this package; Claude writes the code. No controller drives the color loop right now; it is kept so the playroom scenes can be rebuilt on another button without re-deriving the wiring.

A lighting loop is a script that keeps writing `light.turn_on`: the color loop here and the looping scenes in `playroom_scenes.yaml`. A plain `light.turn_off` from Alexa, the dashboard, the companion app or Assist stops nothing, so the loop's next write would re-light the bulbs. The guard closes that for every loop on the list. When a bulb goes off while a loop is running, it stops the loops and turns all four bulbs off again, at once and a second time 3 seconds later. What to expect from it:

- Turning off one bulb from outside stops the scene and turns the whole room off.
- HA only learns of an off when a bulb reports it. A write the loop sent in that gap can blink a bulb back on for a moment before the guard's first off lands. The second off is for a write that was lost on the Zigbee mesh and retried; a bulb it re-lights stays lit until then.
- A looping scene started within those 3 seconds keeps running. A plain turn-on or `playroom_deep_blue` in that window is turned off once by the second off.
- The guard takes any bulb going off while a loop runs as a request from outside, so a loop must never turn a bulb off itself. A dark frame is a low brightness.

The automation keeps its original id, from when the color loop was the only loop, so its entity registry entry (`automation.playroom_external_off_stops_the_color_loop` on the live instance) carries over.

`tests/playroom_sim/run.sh` replays these cases against simulated bulbs in a throwaway Home Assistant. Run it after a change to either playroom package ([`tests/README.md`](../tests/README.md)).

## `playroom_scenes.yaml` — Play Room lighting scenes

Seven scripts for the four Play Room bulbs: `script.playroom_rainbow_wave` (a rainbow ring at 2 percent brightness), `playroom_deep_blue` (solid, full brightness), `playroom_red_pulse` (all four pulsing between full and dim), `playroom_police` (red and blue alternating between the two halves of the room), `playroom_fire` (random red and orange flicker), `playroom_aurora` (slow greens, blues and violets at 35 percent), and `playroom_all_off` (stops every loop and turns the bulbs off without cutting the wall switch). Chris directs and reviews this package; Claude writes the code. The bulbs run in the physical order 1, 3, 2, 4 around the room, so every sweep walks that order with hues 90 degrees apart and wraps from the last bulb back to the first with no gap. 2 percent is the dimmest setting that still looks on; raw brightness 1 reads as off in a lit room.

Each scene calls `playroom_lights_power_on` first and then `playroom_stop_loops` (from `playroom_lights.yaml`), so starting one replaces whatever was running, `playroom_color_loop` included. The five looping scenes end when the lights are turned off: `playroom_all_off` stops them itself, and an off from anywhere else is caught by the external-off guard in `playroom_lights.yaml`. A new looping script needs an entry in the `loops` list of `playroom_stop_loops`, the same two opening steps as the others, and no step that turns a bulb off. `tests/playroom_sim/run.sh` reads that list, so it covers a new loop once the entry is there. No controller drives the scenes yet: they are meant to be mapped to the Sonoff SNZB-01M scene remote ordered for the room, which brings its own signage card.

## `office_roku_brasenia.yaml` — Office Roku brasenia watchdog

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the watchdog (#568), the logger filter (#688) and this section.

The office Roku Streaming Stick Plus (192.168.139.21, a static DHCP reservation) is the brasenia wall display, and it is only for the wall (Chris, 2026-11-04, lentago/brasenia#140). When the stick reboots or the channel exits, it lands on the Roku home screen, and nothing on the brasenia side brings it back. This package does, over ECP on port 8060. No HA integration is involved.

**`sensor.office_roku_active_app`** — `rest` sensor polling `query/active-app` every 30 s. Its state is the foreground app's name: `brasenia` (the sideloaded dev channel) when the wall is up, `Roku Dynamic Menu` on the home screen (`Roku` on older Roku OS), unavailable while the stick is off the network. Its history is the record of when the wall was not on brasenia.

**Logger filter** — drops rest.data's "Cannot connect to host" ERROR for `query/active-app` only, which the stick logs every 30 s while it is off the network (#688). The sensor's unavailable state already records the outage. Timeouts, bad replies, failed launches and other rest resources still log, so Lens 5's errors-today count stays meaningful.

**`rest_command.office_roku_launch_brasenia`** — POSTs `launch/dev`, which starts the sideloaded channel.

**`automation.office_roku_relaunch_brasenia_from_the_home_screen`** — fires once the sensor has read the home screen for 30 s, and on HA start if it already does. It launches the channel and refreshes the sensor to check. While the stick stays on the home screen it keeps trying, three times 15 s apart and then every 5 minutes, so a failing launch never leaves the wall dark for good. It never acts while another app is in the foreground. To pause it for work on the stick, turn the automation off in the HA UI. Changes to the brasenia channel itself belong in the brasenia repo, not here.

## `homework_checklist.yaml` — Homework list nightly clear

Chris directs and reviews this package; Claude writes the code.

The Local To-do list **`todo.homework`** ("Homework", made in the UI on 2026-12-05, so not in git) feeds brasenia's kid-facing homework pane on the office wall. A parent adds items in the HA app; the pane is ticked from the office Roku's remote, and brasenia's home producer applies each tick with `todo.update_item` (lentago/brasenia ADR-0025). It only marks items done or not done; it never adds, renames or removes them.

**`automation.homework_list_clear_finished_items_at_night`** — at 03:00 runs `todo.remove_completed_items` on the list, so each morning shows only what is still to do. Unfinished items carry over. If the list is ever recreated, keep the name `Homework`, since the entity id is what brasenia reads.

## `gitops_deploy.yaml` — GitOps deploy signal

Chris directs and reviews this package; Claude writes the code.

Reports when a merge is actually loaded into the runtime ([#746](https://github.com/lentago/epigaea/issues/746)). `scripts/gitops-sync.sh` fires the `gitops_deployed` event for every deploy it applies; the trigger-based **`sensor.gitops_deployed`** keeps the last one across restarts: state is the short SHA HA runs, attributes `result` (`loaded`, `rolled_back`, `load_failed` or `unknown`; see `scripts/README.md`), `detail`, `running_sha`, `attempted_sha`, `subject`, `reload` (`reload`, `restart` or `none`), `deployment_id` and `reported_at`. **`automation.gitops_deploy_report_on_start`** runs `shell_command.gitops_deploy_finalize` on HA start, which reports a deploy whose full restart killed the deploying script. The same report sets the GitHub Deployment on environment `haos` and sends the "HA config loaded" push; see `scripts/README.md`.

## `kids_tvs_internet.yaml` — Kids TVs internet block

Chris directs and reviews this package; Claude writes the code.

**`script.kids_tvs_internet_toggle`** syncs the integration, flips `switch.office_firewalla_block_internet_for_kids_tvs` (Firewalla rule 767, scope Kids-TVs, both directions) so the flip acts on the box's real state. The switch write waits for the box to accept the change and sets the switch from it, so there is no sync afterwards. A second sync used to follow within two seconds; the box sometimes reset it while still applying the rule, and the failed poll greyed out every `firewalla_local` entity until the next 2-minute poll. Any request that lands while the box applies a rule can still do this, such as the other tile's leading sync when both are tapped within a few seconds. `script.kids_tvs_youtube_toggle` does the same for the YouTube rule. `on` means the TVs have no internet; `off` means they do. LAN stays open. The Main dashboard's Kids TVs buttons call the scripts.

The switch is deliberately not exposed to Alexa or Assist, since voice is unauthenticated. That is live registry state, not in git. If the switch goes unavailable, the rule's pid has probably changed: re-select the rule in the `firewalla_local` options.

## `sms_inbox.yaml` — SMS inbox

A short-lived local log of incoming texts, so Claude can read them through the HA MCP server the way it already reads email, and the agent fleet can read a copy on the NAS. Chris directs and reviews this package; Claude writes the code.

The source is the Android companion app's **Last notification** sensor on the Galaxy S24+ (`sensor.sm_s926u1_last_notification`), with its allow list on the phone set to Google Messages only. The package checks the app again in the template, so a notification from any other app is never logged even if the allow list is widened later.

**`sensor.sms_inbox`** — state is the number of texts held; the `messages` attribute is the texts, oldest first, each with `received`, `posted`, `sender`, `text` and `hidden`. Only real texts are kept: Messages' own notices (pairing, setup, background work and empty group summaries) are skipped. When Android hides a text's content, it is still logged with `hidden: true`, so the reader knows a text came in but not what it said. The skip list and the hidden marker match the phone's English notification strings, so they need updating if the phone's language changes. A text is dropped 72 hours after it arrives, and the list never holds more than 50. Pruning runs on every new text and every 15 minutes, and the list survives a restart.

**`input_datetime.sms_inbox_read_through`** — the reader's watermark: after handling texts, the reader sets it to the newest `received` it saw, so the next read takes only what came after.

**Privacy boundary.** Message text stays in HA's state machine and in one file on the NAS (below). `configuration.yaml` excludes the companion app's notification sensors and `sensor.sms_inbox` from the recorder (so no history, logbook or statistics) and from `/api/prometheus` (so drosera's Alloy can't scrape them into Grafana Cloud), and drosera's `ha_trim` relabel drops them again. Two paths the YAML can't close: HA backups carry the last value of `sensor.sms_inbox` in `.storage/core.restore_state`, and off the home network the companion app sends sensor updates through the Nabu Casa cloudhook. Never turn on the companion app's **Active notification count** sensor: it has no allow list and carries the text of every app's notifications.

**NAS copy (`automation.sms_inbox_export`, `scripts/sms-inbox-export.sh`).** The agent fleet's daily briefings read the texts from `claude-jobs/sources/sms_inbox.json` on the NAS `lentago` share (`/srv/jobs/sources/sms_inbox.json` on a worker), so no worker holds an HA token. The automation rewrites it on every change to `sensor.sms_inbox`, every 15 minutes and at start, as `{ exported_at, messages }` with the sensor's list unchanged. It is a mirror, not an archive: it holds what the sensor holds, under the same retention. If reads fail for 72 hours the exporter empties the file, but while HA itself is down nothing rewrites it, so readers check `exported_at`. The script reads the sensor through the Core API and writes the file with `jq`, so message text never passes through a shell string. It writes a partial file and renames it over the old one, and it never deletes, because the share's recycle bin keeps deleted files. The automation stores no traces, since a trace would hold the whole list. Any LAN client with credentials for the share can read the file (Chris accepted this on 2026-11-17); it is never under `web/`, which pub.lan serves. Any claytonia job that reads it carries the texts into its transcript on the same share, and to Grafana Cloud or another vendor depending on how the job runs; the header of `sms_inbox.yaml` has the details. Mounting the share on HAOS is Supervisor config, not YAML: see [`docs/sms-inbox-nas-export.md`](../docs/sms-inbox-nas-export.md).

## `github_activity.yaml` — GitHub activity counts

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the dashboard lens and this section.

Twelve REST sensors against GitHub's search API, all `org:lentago`: open PRs, open issues, and over the last 7 days commits, merged PRs, opened issues and closed issues (Lens 2, Repos), plus open issues by type (bug, risk, feature, debt), untyped open issues and open issues untouched for 14 days (Lens 7, Issues), on the Lentago Lab Status dashboard (#674). HA's core `github` integration is set up alongside them from the UI; nothing in this repo reads its entities yet. Counts only, public repos only. Auth is a read-only fine-grained PAT for the `lentago` owner, kept as `github_lab_status_auth` in `secrets.yaml` (full `Bearer ...` header value; see `secrets.yaml.example`). Polled every 300 s, about 2.4 of the 30 requests a minute the search API allows. A response without a count (no or wrong token, rate limit) makes the sensor unavailable, not 0, and the card shows "no data".

## `lab_status_ci_checks.yaml` — Failed CI checks (Lens 2)

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the collector script, its tests, the dashboard cards and this section.

Failed CI checks across the public lentago repos for Lens 2 (Repos) of the Lentago Lab Status dashboard (#699), built in parallel with drosera's failed-checks panels on Grafana's GitHub — Actions dashboard (drosera#349) and counting the same way: a check is an Actions job, failed means `failure` or `timed_out`, every attempt counts, and a job falls in the last 7 days by its completion time. `agent-pr-gate` jobs are left out: the gate fails on every runner-App PR event until a person approves the head, so its failures are approval holds, not broken builds (#717; drosera#358 makes the same change). Runs are listed by creation time, once completed: a run that completes within 6 hours of its creation shows up at the next poll, one that takes longer (a long queue, a long job, a re-run) at the next daily full listing, and a re-run of a run created more than 7 days ago never. betula's feed, behind drosera's panels, never sees a run that completes or is re-run more than 24 hours after its creation.

- `sensor.ci_checks_feed` is a command_line sensor, polled every 15 minutes, that runs `scripts/lab-status-ci-checks.py`. Its state is when the last complete listing of runs ran. Its attributes hold the failed checks per hour by repo (`hourly`), the totals by repo, the 15 checks that failed most, and the poll's health (`listing`, `full_listing_at`, `pending_runs`, `unreadable_runs`, `requests`, `rate_remaining`, `error`). The attributes change every poll, so `configuration.yaml` excludes it from the recorder. It stays unavailable until a listing has succeeded, so a missing or wrong token never reads as 0.
- `sensor.ci_failed_checks_7d` is the total, with history. It is unavailable while the first fill is still reading runs.

The script reuses the read-only `github_lab_status_auth` token from `github_activity.yaml`, reading it from `secrets.yaml`. A page of 100 runs is about 1.25 MB, so only one poll a day lists the whole week; the others list the runs created in the last 6 hours and merge them in (#702). Budget: about 27 calls and 1 MB for a 6-hour poll, about 45 calls and 25 MB for the daily full listing, and one small jobs call per new run: about 120 requests an hour, under 3% of the token's 5,000, and about 120 MB a day. The first fill after deploy reads about 2,000 runs, at most 200 a poll within a 35-second budget, over about three hours. The script keeps its cache in `/config/.lab-status/` (gitignored) and stops reading when the token's remaining rate falls below 1,000.

## `lab_status_smart_home.yaml` — Smart Home lens sensors

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the dashboard lens and this section.

Furnace runtime for Lens 3 (Smart Home) of the Lentago Lab Status dashboard (#674). The Nest thermostats report heating only in the `hvac_action` attribute, so `binary_sensor.upstairs_heating` and `binary_sensor.downstairs_heating` turn that into a state, and two `history_stats` sensors (`sensor.upstairs_heating_today`, `sensor.downstairs_heating_today`) count hours of heating since midnight. The lens charts each day's maximum over 7 days from recorder history; the first day after deploy is partial.

## `lab_status_automations.yaml` — Automations lens sensors

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the probe script, its tests, the dashboard lens and this section.

Silent-failure signals for Lens 5 (Automations) of the Lentago Lab Status dashboard (#674).

- `sensor.gitops_sync` is a command_line sensor, polled every 2 minutes, that runs `scripts/lab-status-pipelines.sh`. Its state is the deploy loop's last outcome (`noop`, `deployed`, `rolled_back`, `error`). Its attributes carry the loop's heartbeat, the last deploy and the last failure, the deployed SHA, how many deploys in the last 7 days saved and reset UI edits and when the last did (#619; the saved copies are never pruned, so an all-time count would never clear), the context dump's last run and outcome, and the `.ha-version` pin. The script only reads logs and git.
- `sensor.epigaea_main_head` is a REST sensor for the SHA of `main` on GitHub. `binary_sensor.gitops_behind_main` turns on when live config has differed from it for 15 minutes.
- `sensor.epigaea_ci_failures_7d` is a REST sensor counting failed workflow runs on `main` over the last 7 days.
- `sensor.ha_errors_today` counts ERROR records in the HA log since midnight and keeps the logger names of the last ten. For that the package sets `system_log: fire_event: true`, and `configuration.yaml` excludes `system_log_event` from the recorder, because the events carry full log messages.

The REST sensors reuse the read-only `github_lab_status_auth` token from `github_activity.yaml`. A response without the expected field makes them unavailable.

## `lab_status_networks.yaml` — Networks lens sensors

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the dashboard lens and this section.

Sensors for Lens 4 (Networks) of the Lentago Lab Status dashboard (#674). The Firewalla, Zigbee and Z-Wave entities the lens also reads come from their integrations.

- `sensor.lan_devices_online`, `sensor.lan_1_devices_online`, `sensor.iot_devices_online` and `sensor.lan_devices_new_in_24_hours` are REST sensors that read betula's LAN inventory (`http://pub.lan/status/lan-inventory.json`, betula#167) every 10 minutes. The feed holds counts per Firewalla segment and no device names or addresses. `sensor.lan_devices_online` also carries the feed's `generated_at`, totals and segments as attributes, and the lens flags the feed when it is over two hours old. A response that is not schema 1 makes the sensors unavailable rather than 0.
- `sensor.devices_offline_over_a_day` counts devices whose every entity has been unavailable for more than 24 hours. It covers the integrations that reach hardware on the LAN or a mesh (ZHA, Z-Wave JS, ESPHome, TP-Link, Tuya, Hubspace, WeMo, Sonos, Roku, Nest, Blink, Rachio, IPP, NUT). It checks every 10 minutes. A restart resets every entity's `last_changed`, so the sensor keeps the time it first saw each device offline in its own `first_seen_offline` attribute, which HA restores at start. The list therefore fills 24 hours after the package first deploys. Phones, presence trackers, Alexa devices and Withings are left out on purpose: whether a person's device is reachable is presence, and the lens does not show presence.
- `sensor.wi_fi_mesh_aps_up` and `sensor.wi_fi_clients` read drosera's Wi-Fi mesh feed (`http://pub.lan/status/wifi-mesh.json`, drosera#348), polled every 5 minutes. The first carries the feed's `generated_at`, `summary` and `nodes` (per access point: name, up, backhaul, backhaul quality, client count) as attributes. The feed holds counts only, no client names or addresses. The lens flags it as stale after 30 minutes, because a partial scrape leaves the old file in place.

The 20 ZHA LQI sensors the lens reads were enabled in the entity registry for this lens on 2026-12-09. They are registry state, not YAML, and the RSSI sensors stay disabled.

## `lab_status_backups.yaml` — Backups lens sensors

Co-authored with Claude: Chris directs and reviews this package; Claude wrote the sensors, the dashboard lens and this section.

Sensors for Lens 6 (Backups) of the Lentago Lab Status dashboard (#674). They read kalmia's backup status feed (`http://pub.lan/status/backups.json`, kalmia#428, documented in kalmia's `docs/backup-status.md`), which pve4 writes every hour. The feed lists every guest by VMID with its newest vzdump archive on neptune and whether a job covers it, plus the cluster's jobs, task failures, orphaned archives and neptune's btrfs scrub state. It carries no guest names; the lens takes those from HA's own proxmoxve devices.

- `sensor.backup_status_feed` is a REST sensor polled every 10 minutes. Its state is the feed's `generated_at`, and its attributes hold the feed's `vzdump`, `nas` and `offsite` sections. At about 8 KB it is excluded from the recorder in `configuration.yaml`.
- `sensor.guests_in_no_backup_job`, `sensor.vzdump_failures_in_7_days` and `sensor.orphan_backup_archives` are REST counts from the same feed, recorded so the lens can chart them over 30 days.
- `sensor.guests_with_a_stale_backup` counts guests in a job whose newest archive is older than the job allows, and lists their VMIDs in `vmids`. The feed does not say which job covers which guest, so the limits follow kalmia's job schedules: 8 hours for the HAOS VM (100, `haos-4h`), 48 hours for the workstation (102, `workstation-daily`) and 8 days for the rest (`guests-weekly`). They are set once, in the package's `limit_hours` variable, and the lens reads them from the sensor's attributes. Change them when a job's schedule changes.

A response that is not schema 1 makes every sensor here unavailable rather than 0.

