# dashboards/

YAML-managed Lovelace dashboards. The git-tracked dashboards — `home.yaml`, `portrait.yaml`, and `lentago-lab-status.yaml` — are registered in `configuration.yaml` under `lovelace.dashboards` in `mode: yaml` and deploy automatically via the GitOps pipeline. Git is their source of truth; no UI editor involvement.

To change a dashboard, edit its YAML and open a PR. There is no preview copy
or UI-editable clone: the Home (Co-design) mirror and the Home (UI Edit)
storage dashboard were retired on 2026-12-16 because neither was in use.

## `home.yaml` — Home view (`/dashboard-home/home`)

Co-authored with Claude: Chris directs and reviews this dashboard; Claude wrote much of the YAML and this section.

Mobile-first control interface. Design principle: show only what's active.

- **Masonry layout** — standard scrollable column layout
- **Conditional lighting cards** — each light appears only when on; all-off rooms show an "All off" chip using template sensors from `configuration.yaml`
- **Sonos group-awareness** — 6 media player cards, each gated on a `binary_sensor.sonos_*_leader` template sensor; only the group coordinator shows when speakers are grouped
- **Alarm panel** — always visible at top, with a 3×2 sensor grid showing all door/motion contacts
- **Weather forecast** — daily summary from Met.no

- **Native `sections` view — no hard layout** — the view is `type: sections` (`max_columns: 3`). Cards size to their content, sections reflow responsively, and the page scrolls if content exceeds the screen. There is **no** `custom:grid-layout`, no `custom:mod-card` height-cascade wrapper, and no fixed-pixel "fit 2560x1440 without a scrollbar" math. The previous pixel-fit grid-layout design was retired 2026-06-11 — the size-fit requirement was deliberately abandoned.
- **Typed cards per section** — every tile is a typed Lovelace card (`button-card`, `mushroom-light-card`, `mushroom-chips-card`, `mini-media-player`, `clock-weather-card`, `thermostat` dial). Multi-tile rows use nested `type: grid` cards.
- **State-driven styling** — colors live in per-card `state` blocks (`button-card`) + theme tokens, not Jinja-templated HTML. The alarm hero pulses on triggered.
- **Interactive** — light tiles toggle on tap (hold = more-info); sensors, alarm, TVs, and the climate standby tiles open more-info dialogs; thermostat dials expose +/- and menu controls; mini-media-player tiles show transport + volume overlaid on artwork; the meeting indicator toggles `switch.meeting_button_in_meeting` on tap.
- **Unavailable handling** — declared inside each card's `state` list (e.g. a `value: unavailable` block on a button-card), not via wrapper conditionals.

**Sections** (reflow across `max_columns: 3`, each introduced by a native `heading` card):

| Section | Contents |
|------|----------|
| Weather | single `clock-weather-card` (clock + current conditions + 5-row forecast) |
| Security | `button-card` alarm hero for `alarm_control_panel.home_alarm` + arm/disarm row (3 buttons) + front-door camera (`picture-entity`, snapshot) |
| Openings | 8 `button-card` tiles in a 2-col grid (4 doors + 2 garage covers + 2 motion) |
| Presence | meeting-indicator `button-card` (taps `switch.meeting_button_in_meeting`) + Chris/Rachel presence tiles |
| Climate | 2 `thermostat` dials (Upstairs/Downstairs), each with a `mushroom-chips-card` strip (humidity, setpoint, HVAC action); standby mode swaps the dial for a large current-temp tile. Below them, a "Basement heater" `tile` for the basement supplemental heater (`climate.heatstorm_infrared_heater`, HeatStorm infrared): off/heat mode buttons and the target temperature |
| Lights | 18 `mushroom-light-card` tiles grouped into 5 room sub-grids (Family, Kitchen, Office, Hallways, Outdoor) under `heading` subtitles |
| Media | `mini-media-player` cards (album art via `artwork: full-cover-fit`) in a 2-col grid for the Sonos rooms and the Upstairs and Basement Roku TVs (`media_player.upstairs_tv`, `media_player.basement_tv`), each shown only while active. Off devices are grouped, not hidden: an `entity-filter` + `glance` "Speakers off" card lists the speakers that are idle, off or unavailable, and a "TVs off" card the TVs that are off, in standby or unavailable. Each group card hides when nothing in it is off |
| Kids TVs | Two `button-card` tiles side by side for the Kids-TVs blocks: Internet (Firewalla rule 767, `switch.office_firewalla_block_internet_for_kids_tvs`) and YouTube (rule 752, `switch.office_firewalla_block_category_youtube_for_kids_tvs`). Tap runs `script.kids_tvs_internet_toggle` or `script.kids_tvs_youtube_toggle` ([`packages/kids_tvs_internet.yaml`](../packages/kids_tvs_internet.yaml)), which syncs the integration and then flips the rule. Red "Blocked" means the block is on; green "Allowed" means it is off; hold opens more-info |
| Shopping | native `todo-list` card for `todo.alexa_shopping_list` (Alexa Devices integration; Amazon pushes list changes, so voice-added items appear at once). Completed items hidden; tap checks an item off. The built-in `todo.shopping_list` is deliberately not shown — the Alexa list is the one in use |

### kiosk-mode (third-party HACS card)

The `kiosk_mode` block at the top of `home.yaml` hides header and sidebar **only for the `Kiosk` non-admin user**, through `user_settings`. The pve2 wall display that used the Kiosk account was retired 2026-06-23; the block remains in place so it takes effect if a kiosk user is ever re-added. Every other account, admin or not, sees the sidebar and header as usual.

`portrait.yaml` lists the `Kiosk` user and **Rachel's account** (`Rachel Morse`). Since 2026-12-16 Rachel is locked to the Portrait dashboard: Portrait is her default dashboard, and with no sidebar there she can't reach another dashboard or panel. The trade-off is that her phone can't reach the Companion app settings while the lock holds; to change one, remove her from the list for a moment.

Don't add a `non_admin_settings` block. It applies to every non-admin account, not just the ones you mean to lock; name each account in `user_settings` instead.

## `portrait.yaml` — Portrait (`/dashboard-portrait/home`)

Co-authored with Claude: Chris directs and reviews this dashboard; Claude wrote the YAML and this section.

A one-view dashboard for the Fire Max 11 tablet held in portrait (1200×2000 at 213 dpi) in the kitchen and family area. It is a standalone file, not a clone of `home.yaml`. Same design language as Home: Home Polish theme, `clock-weather-card`, `mushroom-*` cards, `mini-media-player`, native `thermostat` dials.

- **Native `sections` view, `max_columns: 2`** — one scrolling page, no tabs. Two columns fill the tablet's width.
- **Items stay put, lit by status.** Every opening and light card is always on the page. Mushroom cards color their icon only while the entity is active (door open, motion seen, light on) and grey it out otherwise, so a control never disappears right after you switch it off. An earlier version hid inactive cards, and turning off the Entry lights made the Entry control vanish (2026-12-07).
- **Media is the exception.** It holds one full card per playing Sonos group or Roku TV that is on, each a `conditional`. What is off is grouped, not hidden: off speakers share one `entity-filter` "Speakers off" card and off TVs one "TVs off" card. Keep each player's off-state list in step with its group's.
- **No section headings.** The sections carry no `heading` cards (dropped 2026-12-07). The cards explain themselves, and on the tablet the headings cost vertical space. The section names in the table below are labels for this README only.
- **Card widths.** In a sections view a card takes its recommended width, which for several cards here (the weather card, the alarm card, nested `grid` cards) is half the section. `grid_options: columns: full` makes them fill it.

| Section | Span | Contents |
|------|------|----------|
| Weather | 1 | `clock-weather-card`: clock, current conditions, hourly and 5-day forecast |
| Status | 1 | Alarm (`mushroom-alarm-control-panel-card`, Konnected `home_alarm`) and Who's home (two `mushroom-person-card`s), beside Weather |
| Media | 2 | `mini-media-player` for the Arc, each Sonos group coordinator (`binary_sensor.sonos_*_leader`) and the Upstairs and Basement Roku TVs while on; a "Speakers off" and a "TVs off" `glance` card (via `entity-filter`) group whatever is off |
| Kids TVs | 2 | Two `mushroom-template-card`s: Kids TVs internet and Kids TVs YouTube. Tap runs the matching toggle script in [`packages/kids_tvs_internet.yaml`](../packages/kids_tvs_internet.yaml); red = blocked, green = allowed, hold opens more-info |
| Climate | 2 | Upstairs and Downstairs `thermostat` dials, each with a preset dropdown (`none`, `eco`, the two presets the thermostats offer), and a full-width "Basement heater" `tile` for `climate.heatstorm_infrared_heater` with off/heat buttons and the target temperature |
| Openings | 2 | Four doors, two garage covers (with open/stop/close buttons) and two motion sensors, always shown; a door lights red while open, motion amber while seen |
| Lights | 2 | One `mushroom-light-card` per room light group (Kitchen, Family Room, Office, Entry, Outdoor) plus a Back Porch card for `switch.back_porch`, always shown; colored while on, grey while off, tap to toggle |

Light coverage: the upstairs hallway is in `light.family_room`, every office lamp is in `light.office_lights`, and the back-porch switch has its own card. `light.meeting_light`, the meeting indicator, is a signal rather than a room light and is left out on purpose.

## `lentago-lab-status.yaml` — Lentago Lab Status (mental-map fleet view)

Multi-tab dashboard at `/dashboard-lentago-lab-status/`. Built as a **manifest of `!include`d view files** so each "lens" lives in its own file and can be evolved, added, or retired independently.

```
dashboards/
├── lentago-lab-status.yaml      ← manifest: just a list of !include lines
└── lentago-lab-views/
    ├── hardware.yaml            ← Lens 1: physical fleet
    ├── repos.yaml               ← Lens 2: lentago/* commit / PR / issue counts (packages/github_activity.yaml, #674); failed CI checks per hour by repo and the most-failed checks, 7 d (packages/lab_status_ci_checks.yaml, #699)
    ├── smart_home.yaml          ← Lens 3: alarm, needs-attention list, rooms; 24 h doors and lights; 7 d temperature, humidity, furnace runtime (packages/lab_status_smart_home.yaml, #674)
    ├── networks.yaml            ← Lens 4: internet link, Firewalla segments, LAN inventory, Zigbee and Z-Wave meshes, Wi-Fi access points, devices unreachable for a day (packages/lab_status_networks.yaml, #674)
    ├── automations.yaml         ← Lens 5: silent failures: deploy loop, context snapshot, CI on main, HA errors, automations off or broken, missing references (packages/lab_status_automations.yaml, #674)
    ├── backups.yaml             ← Lens 6: vzdump per guest, overdue and uncovered guests, HA backups, neptune pool, disks and scrub, off-site copy (packages/lab_status_backups.yaml, #674)
    ├── issues.yaml              ← Lens 7: queue (alarm + low batteries + GitHub issues by type, #674)
    └── details/
        ├── pve3.yaml … pve5.yaml ← (one per fleet member that has detail)
        ├── haos.yaml
        ├── grafana-stack.yaml
        └── ups.yaml
```

### Lens model

Each lens answers a single "what am I looking at?" question. The user can have many lenses without their content fighting for canvas — switching lenses is a tab click. Lenses can be added, refined, or obsoleted over time without dashboard-wide refactoring; each lens is one file.

### Drill-down pattern (subviews)

Files under `lentago-lab-views/details/` set `subview: true`, which hides them from the top tab strip and adds an automatic back-arrow. Tiles in a lens use `tap_action: navigate, navigation_path: /dashboard-lentago-lab-status/<view-path>` to drill in. `hold_action: more-info` keeps HA's built-in entity dialog one long-press away.

Add a drill-down by dropping a new file under `details/` with a unique `path:`, then add it to the include list in `lentago-lab-status.yaml`.

### Iteration workflow

Edit any `lentago-lab-views/**` file and push. The GitOps loop deploys within 5 minutes. Key flag to know: HA's yaml-mode cache is keyed off the manifest's mtime (not the `!include` child's), so changing only a child view won't bust the cache. Touch `lentago-lab-status.yaml` (or use `scripts/force-sync.sh`) to force a reload.

## HACS Dependencies

| Card | Used by |
|------|---------|
| [Mushroom](https://github.com/piitaya/lovelace-mushroom) | Home view light/entity/alarm cards; `mushroom-light-card` per light on home dashboard; portrait dashboard alarm, people, openings and lights |
| [mini-media-player](https://github.com/kalkih/mini-media-player) | Sonos cards on Home view; home dashboard media cells with `artwork: full-cover-fit`; portrait dashboard Media section |
| [layout-card](https://github.com/thomasloven/lovelace-layout-card) | No longer used by the home dashboard (it moved to native `type: sections` 2026-06-11); retained as a HACS dep for other views |
| [card-mod](https://github.com/thomasloven/lovelace-card-mod) | Theme-level CSS (`card-mod-root`) + per-card `card_mod` (e.g. the home media-tile group-dimming) |
| [button-card](https://github.com/custom-cards/button-card) | Sensor tiles, alarm hero, heater, TVs row in home view |
| [better-thermostat-ui-card](https://github.com/KartoffelToby/better-thermostat-ui-card) | No longer used by the home dashboard (native `thermostat` dial since #354); retained as a HACS dep |
| [kiosk-mode](https://github.com/NemesisRE/kiosk-mode) | Sidebar/header hiding for the Kiosk user, and for Rachel's account on Portrait |
| [clock-weather-card](https://github.com/pkissling/clock-weather-card) | Combined clock + 4-day forecast on home dashboard top strip and the portrait dashboard |
