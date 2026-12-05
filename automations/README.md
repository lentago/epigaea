# automations/

Git-managed automations. This directory is the pipeline's exclusive domain — the HA UI editor never writes here. HA merges all `.yaml` files in this directory at startup via `!include_dir_merge_list automations/` in `configuration.yaml`.

## Governance model

Automations in this project are split by authority:

| Location | Authority | Edit surface |
|----------|-----------|-------------|
| `automations.yaml` | HA UI editor | Settings → Automations (UI drift is expected and reconciled manually) |
| `automations/` | Git / PR | This directory only — never touched via the HA UI |

This partition does **not** protect UI edits from the GitOps pipeline. `automations.yaml` is git-tracked, so the `git reset --hard origin/main` in the deploy script overwrites any UI change to it whenever `main` moves. Before resetting, `scripts/gitops-sync.sh` saves a copy of any tracked file that differs from `HEAD` under `/config/.gitops-sync-saved/<timestamp>/` and logs a warning; the 6-hourly `context/automations-ui.yaml` snapshot is the other record. Anything that should last belongs in `automations/` via a PR. The separation makes the authority explicit.

## Files

### `sonoff_button_kitchen_family.yaml` — Sonoff Button 1

Three automations: single press → Downstairs + Hallways on; double press → off; long press → all lights to 25%. The printed card posted by the button is [`signage/cards/downstairs-lights-button.html`](../signage/cards/downstairs-lights-button.html), published with `scripts/publish-signage.sh cards downstairs-lights-button`; it changes in the same PR as the presses ([`signage/README.md`](../signage/README.md)).

### `ups_power_events.yaml` and `ups_monitoring_down.yaml` — UPS alerts

Chris directs and reviews these automations; Claude writes the code.

`ups_power_events.yaml` notifies on CyberPower status transitions (Online / On Battery / Low Battery). It only fires when `sensor.cyberpower_status` changes to one of those, so it is silent if the NUT integration loses the NAS. `ups_monitoring_down.yaml` is the watchdog for that case: it polls every 10 minutes and notifies the phone (and posts a persistent notification) when the status sensor has been `unavailable` or `unknown` for more than an hour, saying UPS monitoring is down and power events will not be reported. It repeats once per 24 hours while the sensor stays down, paced off the automation's own `last_triggered`. A restart resets the sensor's `last_changed`, so a restart alone never notifies before the sensor has been down for a fresh hour.

### `alexa_shopping_list.yaml` — Alexa shopping list

Chris directs and reviews this automation; Claude writes the code. Moves what's said to Alexa onto the HA shopping list. The core Alexa Devices integration surfaces the Alexa shopping list as `todo.alexa_shopping_list`; whenever it has open items, the automation adds each to `todo.shopping_list` (skipping ones already open there or repeated in the same batch, case-insensitive) and then removes it from the Alexa list. Removal only follows a successful add, so a failed run leaves items on the Alexa list for the next one. It's a one-way move: the HA list is the only list. It lives here rather than in `packages/` because it is a lone automation, so a deploy reloads automations instead of restarting HA Core. Adding the integration and renaming its entity are UI steps: see [`docs/alexa-shopping-list.md`](../docs/alexa-shopping-list.md).

The **meeting indicator** used to live here as `meeting.yaml`. It moved to `packages/meeting_indicator.yaml` once it grew helper scripts and cross-cutting logic with the office scene controller — packages are the home for automations bundled with scripts or helpers.

## Adding automations

Create a new `.yaml` file in this directory. HA will pick it up on the next restart or reload. No changes to `configuration.yaml` are needed.

Name files by functional domain (e.g., `lighting.yaml`, `climate.yaml`) rather than creating one file per automation.
