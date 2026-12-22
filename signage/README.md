# signage/

Signage is what this house posts for the people in it: printed pieces, read at
the point of use, by someone who doesn't have the app and may not have a phone.
Each piece is the human-readable half of an automation. The package under
`packages/` says what the hardware does. The piece of signage tells the person
standing in front of it, in their words, on paper.

Signage is the half that still works when the Wi-Fi is down. The screen is
brasenia's: a sheet may tell the reader to look at the wall display, but
nothing here renders to one. The work is tracked in
[#548](https://github.com/lentago/epigaea/issues/548).

## Why signage is a feature here

People operate buildings, not YAML. A physical control that an automation
repurposes, such as a dial that used to dim lights and now sets speaker volume
or a wall button that arms an alarm, carries a contract the household has to
remember. So does a signal: a light that means "don't come in" only works if
the person in the hallway knows that. Writing the contract down where the
control or signal is, and versioning it with the code that implements it, keeps
the two from drifting apart.

The same shape scales past one house. A nonprofit running its own facility has
the same need with higher stakes: volunteers and new staff who need the
thermostat override, the door schedule, or the AV rack explained at the point
of use, by someone who will not be there. Signage is the staff-facing surface
of that facilities practice, and this repo is where the pattern is proven
first. The kit itself is tracked in
[lentago/.github#129](https://github.com/lentago/.github/issues/129).

## The types

| Type | Answers | Posted | Form | Directory |
|---|---|---|---|---|
| **Card** | "What does this control do?" | next to the control | 7 by 5 in, cut from Letter | [`cards/`](cards/) |
| **Sheet** | "What does this signal mean, and what do I do?" | by the thing that signals, the panel or the door | one Letter page | [`sheets/`](sheets/) |
| **Label** | "What is this, and where is its card?" | on the device, and beside it | a label-maker strip, and a 3.5 by 1.5 in sheet label with a QR code | [`labels/`](labels/) |

## The contract

Every piece of signage follows the same rules, so a reader who has seen one
can read the next, and a check can verify them mechanically.

### Every piece

| Rule | Why |
|---|---|
| Declares the repo-relative path of the file that implements it, a package or an automations file, in `<meta name="epigaea-card-package" content="packages/<file>.yaml">`, repeated in plain text in the footer. A piece that also prints behaviour defined in a second file (a shared scene list, say) carries one meta tag per file. The tag name says "card" because cards came first; every type uses it | The piece is part of the behaviour's deliverable; the meta tag makes the link checkable |
| Changes in the same PR as the behaviour it describes | A printed piece that disagrees with the automation is worse than none |
| Has its meta tags checked in CI by `scripts/check-signage-packages.py`: each named file must exist and mention the piece's path, and a PR that changes a named file must also change a piece that names it. A PR that leaves the signage correct as it is says so with a line `Signage-unaffected: <reason>` in its body | A stale piece or a dead link fails the PR instead of reaching the wall |
| Standalone HTML, one file, no build step, nothing required to read it but a browser | Anyone can open, print or copy it; nothing to install, nothing to break |
| Refers to controls and signals by their physical markings (the dots on the Tap Dial's buttons, an engraved label, a red light), never by entity id, and never assumes an orientation the hardware does not print | The reader has the device in front of them, not the registry |
| Plain words for the people who live or work there; no HA vocabulary | "Dining room joins" beats `media_player.join` |
| Reads correctly in greyscale: one accent colour, and structure carries the meaning. A sheet may draw a signal in its own colour (the red of the meeting light) as long as the words name the colour too | Most office printers are black and white |
| Fonts from Google Fonts with real fallback stacks | Looks the same on screen and paper, still prints offline |
| Carries [`signage.css`](signage.css), the shared look (colour tokens, fonts, type scale, the card, sheet and label layouts, the QR code's place, cut lines and print rules), as a verbatim copy in its first style block, `<style data-signage-css>`; its own rules go in a second `<style>` block after it. `scripts/sync-signage-css.py` writes the copies and CI fails when one differs | One source for the look, and each piece still one standalone file that prints without a link to anything |
| Footer carries provenance: repo, the implementing file, the date of the behaviour it reflects | A reader can tell a stale piece from a current one |
| Fits its type's printed size; `scripts/check-signage-size.sh` measures every piece in headless Chrome and CI runs it | A piece that spills past its size is cut off, or prints a second page |
| Carries a QR code that opens its own page on pub.lan, `http://pub.lan/signage/<type>/<slug>/`, written into the HTML as inline SVG by `scripts/signage-qr.py`; CI fails when a code is missing or points anywhere else. A label's code opens the device's card instead. On a card it sits at the right of the header, on a sheet at the right of the footer, on a sheet label at its right, and it is hidden on a phone screen | The paper goes stale the day the behaviour changes; the code lets whoever is standing there check it against the current version, with nothing to install |

### Cards

One card documents one physical control. It prints as a 7 by 5 inch card on US
Letter with a dashed cut line (`@page { size: letter; margin: 0.5in }`,
`.card { width: 7in; min-height: 5in }`). `min-height` only pads a short card,
so the content itself must fit in 5 inches. It fits a fridge or a wall plate,
on any Letter printer, with no special stock.

The first card, [`cards/kitchen-speaker-dial.html`](cards/kitchen-speaker-dial.html),
is the reference for layout, type scale and tone. Copy it rather than starting
from a blank page.

### Sheets

One sheet explains one signal: what it means, and what the reader should do
about it. It prints as one US Letter page in portrait
(`@page { size: letter; margin: 0.5in }`, `.sheet { width: 7.5in; min-height: 10in }`),
so the content must fit in 10 inches. There is no cut line; the page is the
sheet. It is read from a few steps away, so on paper the headline is 40 pt or larger
and the text that explains the signal is 16 pt or larger. (The on-screen
layout for a phone may scale both down; the print sizes are the contract.)

The first sheet, [`sheets/meeting-light.html`](sheets/meeting-light.html), is
the reference. It uses the cards' fonts, colour tokens and footer, so the two
types read as one system.

### Labels

One label names one device and says where its card is. It comes in two forms,
in one file (Chris, 2026-11-04):

- **The strip** goes on the device. It is typed into a label maker, not
  printed from the page: at most two lines of at most 24 characters each, on
  12 mm (½ in) tape. The first line is the device's name as the household says
  it, and the second says where its card is ("Card on the fridge"). The page
  shows the lines to type, in a `<ul class="type-this">`, and a preview of the
  strip at tape size.
- **The sheet label** goes beside the device. It prints as a 3.5 by 1.5 inch
  label with a dashed cut line (`.label { width: 3.5in; min-height: 1.5in }`)
  on full-sheet Letter label stock, or on plain paper taped up, from any
  printer. It carries the device's name, one line, the provenance footer, and
  a QR code that opens the device's **card**, named in
  `<meta name="epigaea-label-card" content="cards/<slug>">`. Only the sheet
  label prints; the strip section is screen-only.

A label takes the slug of the card it points at. The first label,
[`labels/kitchen-speaker-dial.html`](labels/kitchen-speaker-dial.html), is the
reference.

## Making a piece

1. Copy the reference for the type to `signage/<type>/<slug>.html`. The slug
   is lowercase words joined by hyphens, and it names the control or signal,
   not the room alone.
2. Leave the copied `<style data-signage-css>` block alone; put anything the
   piece needs that the shared look doesn't have in its second `<style>`
   block, scoped like the shared rules (`.card td.part`, `.sheet td.state`). A
   change that every piece of the type should get belongs in
   `signage/signage.css` instead: edit it, run
   `scripts/sync-signage-css.py`, and commit the pieces it rewrites. A label
   page's `<body>` carries `class="label-page"`.
3. Set the `epigaea-card-package` meta tag (one per file the piece reflects)
   and the footer to the file it documents. Rewrite the title, the table and
   the text for that control or signal.
4. Write its QR code: `scripts/signage-qr.py <type>/<slug>` fills the
   `<!-- signage-qr --><!-- /signage-qr -->` slot the reference already has
   with a code for the piece's own address. It needs the `segno` library
   (`pip install segno`, or run it as
   `uvx --with segno python scripts/signage-qr.py <type>/<slug>`). Rerun it if
   the piece is renamed or moved.
5. Open the file in a browser. Check it in the print preview. Run
   `scripts/check-signage-size.sh <type>/<slug>` to confirm it fits its size;
   in print preview, a too-tall card just shows a taller dashed outline, which
   is easy to miss.
6. Link the piece from the header comment of each file it names, and from that
   directory's README (`packages/README.md` or `automations/README.md`).
7. Add a row to the index below.
8. Publish the piece, then rebuild the index page (next section).

## Publishing

`scripts/publish-signage.sh <type> <slug>` copies a piece to the LAN web drop so
it serves at `http://pub.lan/signage/<type>/<slug>/`, for example
`scripts/publish-signage.sh sheets meeting-light`. The script takes the web
root as an optional third argument (or `SIGNAGE_WEB_ROOT`). It defaults to the
NAS share as mounted on the workstation, `/mnt/lentago/web`, and it refuses a
web root that is not on a network share, so an unmounted NAS cannot take the
copy onto local disk.

`scripts/publish-signage.sh index [web-root]` builds the index page and writes
it to `<web-root>/signage/index.html`, so it serves at `http://pub.lan/signage/`.
The page lists every piece by room, with its type, its control or signal, where
it is posted, and a link. It is generated from the Cards, Sheets and Labels
tables below by `scripts/build-signage-index.py`, so the index tables are the
source: a piece that is not in a table is not on the page. The links are
relative (`cards/<slug>/`), so the page works on any host name. It is not
committed. Run the `index` form after you publish a piece or change a row. The
build fails if a row names a piece file that does not exist.

Each piece is published with its PDF. The script renders the piece with
`scripts/render-signage-pdf.sh` and writes the PDF beside the page, at
`http://pub.lan/signage/<type>/<slug>/<slug>.pdf`, and prints that URL on a
second line. A facility with no browser on the printer PC can print the PDF.
`SIGNAGE_PDF=0` skips it. If this machine cannot render (no Chrome or
`poppler-utils`, or the fonts did not load) the script warns and publishes the
page only, and takes down any PDF from an earlier publish so the old layout is
not printed from the new page's address. A piece that renders to more than one
Letter page fails the publish.

CI also renders every piece on each pull request and attaches the PDFs to the
run as the `signage-pdfs` artifact, so a reviewer can open the printed output.

A piece can also be published as a claude.ai artifact for sharing off the LAN.
The artifact viewer supplies its own document skeleton, so paste the contents
of `<head>` after the meta tags and the contents of `<body>` into a body-only
file for that publish. The file in this directory stays the canonical
standalone copy.

Cards published before the move to `signage/` served at
`http://pub.lan/cards/<slug>/`. Those addresses now redirect to the new ones.

## Index

### Cards

| Card | Room | Control | Files | Posted |
|---|---|---|---|---|
| [`kitchen-speaker-dial.html`](cards/kitchen-speaker-dial.html) | Kitchen | Hue Tap Dial (RDM002) | [`packages/hue_tap_dial_kitchen_sonos.yaml`](../packages/hue_tap_dial_kitchen_sonos.yaml) | Fridge, next to the dial; publishes to `http://pub.lan/signage/cards/kitchen-speaker-dial/` |
| [`office-wall-switch.html`](cards/office-wall-switch.html) | Office | Zooz ZEN77 paddle on the wall | [`packages/office_zen77.yaml`](../packages/office_zen77.yaml); scene list from [`packages/sonoff_button_office.yaml`](../packages/sonoff_button_office.yaml) | Office wall, beside the switch; publishes to `http://pub.lan/signage/cards/office-wall-switch/` |
| [`office-scene-button.html`](cards/office-scene-button.html) | Office | Sonoff wireless button (SNZB-01P, "Button 2") | [`packages/sonoff_button_office.yaml`](../packages/sonoff_button_office.yaml) | Office, next to the button; publishes to `http://pub.lan/signage/cards/office-scene-button/` |
| [`office-twinkly-button.html`](cards/office-twinkly-button.html) | Office | Sonoff wireless button (SNZB-01P, "Button 3") for the Twinkly wall | [`packages/office_twinkly_button.yaml`](../packages/office_twinkly_button.yaml) | Office, next to the button; publishes to `http://pub.lan/signage/cards/office-twinkly-button/` |
| [`downstairs-lights-button.html`](cards/downstairs-lights-button.html) | Kitchen and family room | Sonoff wireless button (SNZB-01P, "Button 1") for the downstairs and hallway lights | [`automations/sonoff_button_kitchen_family.yaml`](../automations/sonoff_button_kitchen_family.yaml) | Kitchen and family room (the main first-floor open space), next to the button; publishes to `http://pub.lan/signage/cards/downstairs-lights-button/` |
| [`meeting-button.html`](cards/meeting-button.html) | Office | Meeting button (ESP32, ESPHome) | [`packages/meeting_indicator.yaml`](../packages/meeting_indicator.yaml) | Office, next to the button; publishes to `http://pub.lan/signage/cards/meeting-button/` |

### Labels

| Label | Room | Device | Files | Posted |
|---|---|---|---|---|
| [`kitchen-speaker-dial.html`](labels/kitchen-speaker-dial.html) | Kitchen | Hue Tap Dial (RDM002); its code opens [the card](cards/kitchen-speaker-dial.html) | [`packages/hue_tap_dial_kitchen_sonos.yaml`](../packages/hue_tap_dial_kitchen_sonos.yaml) | Strip on the dial; sheet label on the fridge beside it; publishes to `http://pub.lan/signage/labels/kitchen-speaker-dial/` |

### Sheets

| Sheet | Room | Signal | Files | Posted |
|---|---|---|---|---|
| [`meeting-light.html`](sheets/meeting-light.html) | Hallway | The meeting light (red while a meeting is on in the office) | [`packages/meeting_indicator.yaml`](../packages/meeting_indicator.yaml) | Hallway, beside the meeting light; publishes to `http://pub.lan/signage/sheets/meeting-light/` |

## Not yet

What remains of [#548](https://github.com/lentago/epigaea/issues/548) is the
facilities-kit extraction decision on
[lentago/.github#129](https://github.com/lentago/.github/issues/129), and
printing and posting a label and a sheet beside the cards.
