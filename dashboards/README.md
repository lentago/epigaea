# dashboards/

YAML-managed Lovelace dashboards. The git-tracked dashboards — `main.yaml` and `lentago-lab-status.yaml` — are registered in `configuration.yaml` under `lovelace.dashboards` in `mode: yaml` and deploy automatically via the GitOps pipeline. Git is their source of truth; no UI editor involvement.

To change a dashboard, edit its YAML and open a PR. There is no preview copy
or UI-editable clone: the Home (Co-design) mirror and the Home (UI Edit)
storage dashboard were retired on 2026-12-16 because neither was in use.

The Home dashboard (`home.yaml`, `/dashboard-home/`) was retired on 2026-12-17 (#756), when the Portrait dashboard was renamed Main and became the one household dashboard. Home's git history keeps its last layout.

## `main.yaml` — Main (`/dashboard-portrait/home`)

Co-authored with Claude: Chris directs and reviews this dashboard; Claude wrote the YAML and this section.

The household dashboard: one view, sized for the Fire Max 11 tablet held in portrait (1200×2000 at 213 dpi) in the kitchen and family area, and used on phones too. Named Portrait until #756. Its URL still carries the old name, `/dashboard-portrait/`, because Rachel's default dashboard and the tablet's pinned app point at it; moving it to `/dashboard-main/` is #757. Design language: Home Polish theme, `clock-weather-card`, `mushroom-*` cards, `mini-media-player`, native `thermostat` dials.

### kiosk-mode (third-party HACS card)

The `kiosk_mode` block at the top of `main.yaml` hides header and sidebar for the `Kiosk` user and for **Rachel's account** (`Rachel Morse`), through `user_settings`. Since 2026-12-16 Rachel is locked to this dashboard: it is her default dashboard, and with no sidebar there she can't reach another dashboard or panel. The trade-off is that her phone can't reach the Companion app settings while the lock holds; to change one, remove her from the list for a moment. Every other account, admin or not, sees the sidebar and header as usual.

Don't add a `non_admin_settings` block. It applies to every non-admin account, not just the ones you mean to lock; name each account in `user_settings` instead.

### Layout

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
| [Mushroom](https://github.com/piitaya/lovelace-mushroom) | Main: alarm, people, openings, lights and the Kids TVs buttons; Lentago Lab Status tiles |
| [mini-media-player](https://github.com/kalkih/mini-media-player) | Main: Media section |
| [layout-card](https://github.com/thomasloven/lovelace-layout-card) | No dashboard uses it since Home was retired (#756); still installed |
| [card-mod](https://github.com/thomasloven/lovelace-card-mod) | Theme-level CSS (`card-mod-root`) in the Noctis Home and Home Polish themes |
| [button-card](https://github.com/custom-cards/button-card) | No dashboard uses it since Home was retired (#756); still installed |
| [better-thermostat-ui-card](https://github.com/KartoffelToby/better-thermostat-ui-card) | No dashboard uses it (native `thermostat` dial since #354); still installed |
| [kiosk-mode](https://github.com/NemesisRE/kiosk-mode) | Sidebar/header hiding on Main for the Kiosk user and Rachel's account |
| [clock-weather-card](https://github.com/pkissling/clock-weather-card) | Main: clock, current conditions and forecast |
