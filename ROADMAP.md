# Roadmap

Aspirational work for this HA instance. Items here are not commitments —
they're prompts for the next conversation. Promote to a GitHub issue when
work actually starts.

## Integrations

- **Firewalla HA integration** — Kept for the Kids-TVs internet and
  YouTube blocks (rules 767 and 752; 767 replaced 758 from #666). The old kids' TV switches and the Screen Break script
  were retired (#647); tablet screen time is in Google Family Link. Rachel's
  presence now comes from the Companion app (#650), so the integration's
  presence trackers feed nothing.
- **`firewalla-network-guardian`** — Anomaly detection module (planned
  Lentago Labs repo).
- **Roku integration** — The Upstairs and Basement Roku TVs are integrated
  (2026-12-16). The office Roku Streaming Stick is unreachable (entry in
  `setup_retry` against .21; the stick was last seen on .197); possible
  Firewalla Smart Protect interference. Diagnose, then repoint or drop.

## Presence

- **Firewalla `consider_home` tuning** — Default window flaps Android
  device_trackers to `not_home` during routine doze (observed on
  Rachel-s-S23; see #365). Person aggregation now papers over it for
  Rachel via the laptop tracker, but bumping the Firewalla integration's
  `consider_home` to ~900s would also debounce single-source phone
  trackers (`device_tracker.galaxy_s22_presence`,
  `device_tracker.chris_phone_presence`).

## Dashboards

- **Roblox activity detector** — Query Loki for Zeek DNS logs matching
  `roblox.com` / `rbxcdn.com`, surface as a conditional tile on the
  dashboard showing which child's device is playing.
- **Home dashboard polish** — Ongoing iteration on layout, colors, card sizing.

## Signage

Signage is the paper half of an automation: printed, posted at the point of
use, and read by someone who doesn't have the app. It changes in the same PR
as the behaviour it describes. The screen is brasenia's; nothing here renders
to a display. The work is tracked in
[#548](https://github.com/lentago/epigaea/issues/548).

- **Card**: what this control does, posted next to the control. Shipped in
  [`signage/cards/`](signage/cards/).
- **Sheet**: what this signal means and what to do about it, one Letter page
  posted by the thing that signals. Shipped in
  [`signage/sheets/`](signage/sheets/), starting with the hallway meeting light.
- **Label**: what this device is and where its card is, a label-maker strip on
  the device and a Letter sheet label with a QR code beside it.
