# scripts/

Shell scripts executed by Home Assistant's `shell_command` integration.

## `gitops-sync.sh`

GitOps auto-deploy script. Called every 5 minutes by the `gitops_sync_poll` automation via `shell_command.gitops_sync`. Requires the `SUPERVISOR_TOKEN` environment variable (injected automatically by the HA shell_command integration).

### What it does

1. **Lock acquisition** — creates `.gitops-sync.lock` to prevent concurrent runs from overlapping polls. `ha-context-dump.sh` holds the same lock around its own fetch and checkout, because its `/config/.context-mirror` worktree shares this repo's refs and two fetches at once can fail on a ref lock (#683). A poll that finds the dump's fetch running skips; the dump waits up to 20 s for a running deploy, then skips with a WARN until its next trigger.
2. **Branch guard** — verifies the working tree is on `main` before touching anything; aborts if not
3. **Fetch** — runs `git fetch origin main`
4. **Drift check** — compares `HEAD` to `origin/main`; exits silently if already up to date (no-op polls produce no log entries)
5. **Reset** — `git reset --hard origin/main` applies the new commits
6. **Validate** — `POST /core/check` via Supervisor API; evaluates the HTTP response code
7. **On success** — routes to the lightest applicable reload:
   - Dashboard YAML changes only → `lovelace.reload_resources` + `frontend.reload_themes`
   - Automation changes → `automation.reload`
   - Script changes → `script.reload`
   - Scene changes → `scene.reload`
   - Any other config change → `core.restart`
   - Sends a success notification via the HA notify service
8. **On failure** — rolls back to the pre-sync SHA (`git reset --hard <pre-sync-sha>`), sends a failure notification; HA Core is never restarted on a failed check

### Operational details

- **Upper-bound deploy time:** 5 minutes from merge to running config
- **Log:** `/config/gitops-sync.log` — timestamped, leveled entries; rotates at 1 MB to `gitops-sync.log.1`
- **Disable:** toggle the `GitOps: Poll and deploy` automation off in Developer Tools
- **Force sync:** call `shell_command.gitops_sync` from Developer Tools → Services

### Why this approach

Polling from inside HA (rather than pushing from a GitHub Actions webhook) avoids exposing the HA instance to inbound internet traffic and sidesteps NAT traversal entirely. The tradeoff is a maximum 5-minute latency on deploys — acceptable for a home automation context. The Supervisor API validation step (`/core/check`) runs the same config validator as a normal HA startup, so a bad merge is caught before the service is disrupted.

## `sync-home-codesign.sh`

Regenerates `dashboards/home-codesign.yaml` as a one-way mirror of
`dashboards/home.yaml`. The co-design dashboard
(`/dashboard-home-codesign/home`) is a preview twin of the production home
dashboard used for live design iteration; making production the single source
of truth stops it drifting behind (fixes used to land in `home.yaml` and never
get back-ported). The dashboard-family scheme it serves is documented in
[`dashboards/README.md`](../dashboards/README.md#the-home-dashboard-family--one-master-two-clones).

The script copies `home.yaml` verbatim and prepends a `DO NOT EDIT BY HAND`
banner, swapping only three cosmetic lines on the first view: tab title
`Home`→`Co-design`, icon `mdi:monitor-dashboard`→`mdi:monitor-edit`, and theme
`Home Polish`→`Home Codesign` (so the sandbox renders the
`themes/home_codesign.yaml` instrument-panel study without forking any cards).
Every card, template, and entity reference stays identical to production.

```bash
scripts/sync-home-codesign.sh           # regenerate in place (default)
scripts/sync-home-codesign.sh --check   # exit non-zero if drifted; no writes (CI)
scripts/sync-home-codesign.sh --help
```

Pure shell (`sed` + `diff`) — runs anywhere the repo is checked out, no HA
access needed. `--check` is wired into CI as `Tests › Codesign Sync`, so a
`home.yaml` change that skips the regen fails the build. `HOME_SRC` / `HOME_DST`
override the paths for testing. **Workflow:** edit `home.yaml`, run the script,
commit both files in the same PR.

## `import-dashboard-to-storage.sh`

Ad-hoc helper that copies a git-managed YAML dashboard into a storage-mode
(UI-managed) Lovelace dashboard, so you can hand-tweak it in the HA UI while
still starting from the repo's "official" dashboard paradigm. After it runs,
the next `ha-context-dump.sh` snapshot picks the dashboard up in
`context/dashboards-storage.json`, which makes it visible to assistants
working against `context/`.

The import is a structurally lossless round-trip — `yaml.safe_load` →
`lovelace/config/save` persists the exact parsed config — so the UI copy
matches the source view-for-view. (Only holds for self-contained dashboards;
HA custom tags like `!include`/`!secret` would break `safe_load`.)

Must run inside the HA Core container (Python 3, `aiohttp`, and `PyYAML` are
part of Core's runtime; the SSH add-on's Alpine shell has none of them):

```bash
# default: seed dashboards/home.yaml -> "Home (UI Edit)" at /home-ui-edit
docker exec homeassistant /config/scripts/import-dashboard-to-storage.sh

# any dashboard, by name (resolved to /config/dashboards/<name>.yaml)
docker exec homeassistant /config/scripts/import-dashboard-to-storage.sh kiosk

# full control over the storage dashboard's url_path / title / icon
docker exec homeassistant /config/scripts/import-dashboard-to-storage.sh \
    home home-ui-edit "Home (UI Edit)" mdi:home-edit
```

From the workstation in one shot (the HAOS host has `docker`, the SSH add-on
does not — note port 22 + `docker exec`, not `ha`):

```bash
ssh -p 22 root@homeassistant.local \
  "docker exec homeassistant /config/scripts/import-dashboard-to-storage.sh <name>"
```

### Positional arguments

Each falls back to its env var, then to a value derived from the source name:

| # | Arg | Env | Default |
|---|-----|-----|---------|
| 1 | `<source>` | `SOURCE_YAML` | `home` — a bare **name** resolves to `/config/dashboards/<name>.yaml`; an explicit path passes through |
| 2 | `<url_path>` | `URL_PATH` | `<name>-ui-edit` |
| 3 | `<title>` | `TITLE` | `"<Name> (UI Edit)"` |
| 4 | `<icon>` | `ICON` | `mdi:view-dashboard-edit` |

### Authentication

Core's websocket auth does NOT accept `SUPERVISOR_TOKEN` in current HA
versions (that token is for outbound Core-to-Supervisor calls, not inbound
Core API). A long-lived access token is required:

1. In the HA UI: profile avatar (bottom-left) → **Security** tab →
   **Long-Lived Access Tokens** → **Create Token** → copy the value (shown
   only once).
2. Add it to `/config/secrets.yaml` so future runs need no env flag:
   ```yaml
   ha_token: "Bearer <paste-the-token-here>"
   ```
   The `Bearer ` prefix matches the project convention for stored
   Authorization header values (see *Script auth conventions* below).
   The script strips the prefix before sending to the websocket.

The script resolves the token in this order: `HA_TOKEN` env var → `ha_token`
in `secrets.yaml` → `SUPERVISOR_TOKEN` (last-resort fallback that will
almost certainly fail). For a one-shot run without modifying `secrets.yaml`:

```bash
docker exec -e HA_TOKEN='<paste-token-here>' homeassistant /config/scripts/import-dashboard-to-storage.sh
```

### Overrides and behavior

Beyond the positional args above, `HA_WS_URL` and `SECRETS_YAML` are
env-overridable. **Idempotent** — re-running overwrites the saved config but
does not duplicate the registry entry; this is a **reseed-from-source**
operation, so any hand-edits made in the UI copy are clobbered on the next
import. That's the intended flow: edit the official YAML, reseed, hand-tweak;
or hand-tweak, then port the changes back into the YAML as the durable
source-of-truth.

The git-managed source dashboard and its `lovelace.dashboards` registration
in `configuration.yaml` are left in place — the YAML and storage copies
coexist (e.g. `/dashboard-home/home` from YAML, `/home-ui-edit` from
storage). The storage copy is gitignored `.storage/` runtime state and will
**drift** from the YAML once you edit it; git remains the source of truth.

## `validate-ha-version.sh` / `validate-context-branch.sh`

Tiny input validators used by the sync workflows, factored out of inline
workflow YAML so the regexes have a single source of truth that CI can test.

- `validate-ha-version.sh <version>` — accepts a stable (`YYYY.MM.N`) or beta
  (`YYYY.MM.NbN`) HA version, rejects everything else; echoes the validated
  version on success. Called by `ha-version-sync.yml` before it commits
  `.ha-version`.
- `validate-context-branch.sh <branch>` — accepts only
  `context-sync/YYYYMMDD-HHMMSS`. The branch is an externally-supplied
  `repository_dispatch` payload that `ha-context-sync.yml` turns into a PR, so
  this is a trust boundary. Echoes the branch on success.

Both expose a sourceable function (`validate_ha_version` /
`validate_context_branch`) guarded by `BASH_SOURCE == $0`, exercised by
`tests/validate_inputs.bats`. Because the workflows now call these scripts, they
checkout the repo *before* validating the payload (an early checkout for an
invalid payload is the only behavioral change; the payload isn't used in
checkout, so there's no security impact).

## `check-ha-config.sh`

The check behind the required `check-config` job
(`.github/workflows/ha-config-check.yml`). It runs
`check_config --fail-on-warnings` in the `home-assistant` image for the version
in `.ha-version`, with the config directory mounted read-only, and fails when
Home Assistant would refuse any part of the config.

The exit code of plain `check_config` does not say that (#614). It is 1 only
for config that stops Home Assistant starting. It is 0 in two other cases:

- An automation, a script or a template entity fails validation. Home Assistant
  drops the item, logs one `ERROR` line for it (`... could not be validated and
  has been disabled: ...`, `... failed to setup triggers ...`,
  `Invalid config for 'template' at ...`) and loads the rest.
- YAML for most other integrations fails its schema: a scene, a light group, a
  sensor platform. `check_config` lists it under `Incorrect config`, as a
  warning.

`--fail-on-warnings` makes the second case exit 1. For the first, the script
fails on any `ERROR` or `CRITICAL` log line in the output and lists those
lines again at the end. Under GitHub Actions each one is also an error
annotation. A config that loads whole prints no such line. `WARNING` lines do
not fail the check, because Home Assistant logs deprecations there and still
loads the config.

```bash
cp secrets.fake.yaml secrets.yaml      # gitignored; CI does the same
scripts/check-ha-config.sh             # the repo root
scripts/check-ha-config.sh <dir>       # any directory with a configuration.yaml
```

`HA_VERSION` overrides the image tag and `DOCKER` names the docker binary. Exit
0 means Home Assistant accepts the whole config, 1 that it refuses some or all
of it, 2 a usage error, 3 that the check could not run (no
`configuration.yaml`, no docker, or the image could not be pulled or started).
The first run pulls the image, about 3.6 GB on disk; a check then takes about 6
seconds. The `Bats` suite covers it (`tests/ha_config_check.bats`) with canned
output and with deliberately invalid configs in `tests/fixtures/ha_config_check/`.

`gitops-sync.sh` does not use this script. Its `POST /core/check` runs on the
Home Assistant box through the Supervisor.

## `force-sync.sh`

Collapses the cross-layer latency windows on demand: fires an immediate
`shell_command.gitops_sync` (deploy now, rather than waiting for the 5-minute
poll) and presses `input_button.ha_context_dump_now` (snapshot now, rather than
the 6-hour dump). Use it after a coordinated LIVE + INTENT change so the layers
reconcile in seconds — see `docs/cross-layer-changes.md` (rename recipe,
steps 3–4). Runs inside the HA Core container; uses `SUPERVISOR_TOKEN` like
`gitops-sync.sh`.

## `sms-inbox-export.sh`

Mirrors `sensor.sms_inbox`'s `messages` to `sms_inbox.json` on the NAS job
share, so the agent fleet reads Chris's texts from a copy and no worker holds an
HA token. Called by the `sms_inbox_export` automation in
`packages/sms_inbox.yaml` (via `shell_command.sms_inbox_export`) on every change
to the sensor, every 15 minutes and at HA start, with one argument: the export
directory, `/share/claude_jobs/sources`. Runs inside the HA Core container and reads the sensor from Core's own API (`http://127.0.0.1:8123/api`) with a long-lived access token: `HA_TOKEN`, else `ha_token` in `/config/secrets.yaml` (see *Authentication* above; the `Bearer ` prefix is optional). Core's `SUPERVISOR_TOKEN` does not work here: it is for calls out to the Supervisor, and Core's API rejects it. The token goes to `curl` on stdin, never on a command line.

It reads the entity from the Core API and pipes it into `jq`, which writes
`{ exported_at, messages }` to `.sms_inbox.json.partial`. On success it renames
that over `sms_inbox.json`, so message text never passes through a shell string
or a command line. It never deletes a file, because the share's Samba recycle
bin keeps deleted files; a rename over the target is not captured (checked on the
live share). It refuses an export directory that is missing or not on a network
share (`SMS_EXPORT_ALLOW_LOCAL=1` lifts that for tests). A sensor with no
`messages` list, or a failed read, leaves the last file alone until that
export is 72 hours old. Then every text in it has expired, so the run empties
`messages` and keeps `exported_at`. Every call that touches the share has a
15-second timeout, so a hung mount ends the run with a log line before HA's
60-second `shell_command` limit. Nothing it prints or logs carries
text: `jq`'s stderr is discarded, and `/config/sms-inbox-export.log` (rotates at
256 KB) gets counts, paths and exit codes only. Exit 0 written, 1 read or write
failed, 2 usage error or directory refused. Tests:
`tests/sms_inbox_export.bats`. Setup and runbook:
[`docs/sms-inbox-nas-export.md`](../docs/sms-inbox-nas-export.md).

## `publish-signage.sh`

Copies a piece of signage from `signage/<type>/<slug>.html` to the LAN web drop
as `<web-root>/signage/<type>/<slug>/index.html`, so Caddy on `pub.lan` serves
it at `http://pub.lan/signage/<type>/<slug>/` with no deploy step. `<type>` is
the signage directory: `cards`, `sheets` or `labels`. Write-then-rename, so a
reader never sees a half-copied page. Refuses a type that is not one of those,
a slug that is not lowercase-hyphenated, a piece that does not exist, a web
root that does not exist, and a web root that is not on a network filesystem
(`smb2`, `cifs`, `nfs`), which is what an unmounted NAS looks like from the
workstation; `SIGNAGE_ALLOW_LOCAL=1` publishes to a local directory on purpose
(the tests use it). It also renders the piece's PDF with
`render-signage-pdf.sh` and writes it beside the page as `<slug>.pdf`, printing
its URL on a second line. `SIGNAGE_PDF=0` skips the PDF. If the PDF cannot be
rendered here (exit 3) it warns on stderr, publishes the page and exits 0; a
render that runs and fails (exit 1) fails the publish before anything is
written. The web root is the third argument or `SIGNAGE_WEB_ROOT`,
defaulting to `/mnt/lentago/web` (the NAS share as the workstation mounts it;
fleet hosts see it at `/mnt/neptune-lentago/web`). Runs on the workstation, not
on HAOS. Signage contract and index: `signage/README.md`. It was
`publish-card.sh` until signage gained a second type (#548).

`publish-signage.sh index [web-root]` publishes the index page instead of a
piece. It runs `build-signage-index.py` and writes the result to
`<web-root>/signage/index.html` (served at `http://pub.lan/signage/`), with the
same write-then-rename, the same web root rules and the same network-share
guard. A failed build leaves the live page alone.

## `build-signage-index.py`

Builds the signage index page: every piece, grouped by room, so a phone can
find a piece by where it is or what it controls. Python 3, stdlib only. It
reads the `### Cards`, `### Sheets` and `### Labels` tables in
`signage/README.md` (Piece | Room | Control or Signal | Files | Posted), takes
each piece's name from its file's `<title>`, and writes one standalone HTML page
with the pieces' fonts, colour tokens and dark-mode surround. Each entry shows
the name, the type, the control or signal, and the Posted cell up to the first
`;`. Links are relative (`cards/<slug>/`), never a host name. The footer says
which file it was generated from and on what date.

```
build-signage-index.py [--readme FILE] [--out FILE]
```

The page goes to stdout unless `--out` is given. `--readme` points at another
README (the tests use a fixture); piece paths resolve relative to it. Exit 1
means a table is malformed or a row's piece file is missing or has no
`<title>`. Exit 2 is a usage error. The page is not committed: use
`publish-signage.sh index` to build and publish it (#548).

## `check-signage-size.sh`

Checks that each piece of signage fits its type's printed size: a card's
`.card` element no taller than 5 inches (the 7 by 5 inch card), a sheet's
`.sheet` element no taller than 10 inches (one Letter page inside half-inch
margins), a label's `.label` element (its sheet form) no taller than 1.5 inches.
A label's strip is typed into a label maker, not printed, so
`tests/signage_labels.bats` checks its text instead. It opens `signage/<type>/<slug>.html` in headless Chrome, waits for
the Google Fonts, and reads the root element's height. That height is the
printed height, because a piece is the same width on screen and on paper and
the print stylesheet's `min-height` only pads a short piece. It prints
`<type>/<slug>: <height>in, fits (limit …)` or `too tall` per piece and exits 1
if any piece is over its limit; `SIGNAGE_MAX_IN` overrides the limit for every
piece checked. No arguments checks every card, sheet and label; `<type>/<slug>`
arguments check just those. Exit 3 means it could not measure: no Chrome or
Chromium on `PATH` (`CHROME` names the binary), or the web fonts did not load,
which would change the line breaks. The `Bats` suite runs it in CI
(`tests/signage_size.bats`). Added for #560 as `check-card-size.sh`; covers
every type since #548.

## `check-signage-packages.py`

Checks each piece of signage's `epigaea-card-package` meta tags against the
files they name. Python 3, standard library only. Three checks:

1. Every named file exists.
2. Every named file mentions the piece's repo path (`signage/<type>/<slug>.html`).
   Today that is the header comment.
3. With `--base <ref>`: every file changed in `<ref>...HEAD` that a piece names
   has at least one piece naming it changed in the same diff. It prints the
   changed file and the pieces to review.

It prints one line per finding. Exit 0 is clean, 1 is findings, 2 is a usage
error. `--skip-changed-together "<reason>"` prints the reason and passes check 3;
checks 1 and 2 still run. `--root <dir>` checks another tree (the tests use it).
The `Signage Packages` job in `.github/workflows/tests.yml` runs it: checks 1
and 2 on every push and PR, and check 3 against `origin/<base branch>` on a PR.
A PR body line `Signage-unaffected: <reason>` makes the job pass the reason as
`--skip-changed-together`. Tests: `tests/signage_packages.bats`. Contract:
`signage/README.md` (#548).

## `render-signage-pdf.sh`

Renders each piece of signage to a PDF, so a facility with no browser on the
printer PC gets the same output. Usage:
`render-signage-pdf.sh [--out <dir>] [<type>/<slug>...]`. With no pieces it
renders every piece in `signage/cards`, `signage/sheets` and `signage/labels`.
It prints `signage/<type>/<slug>.html` in headless Chrome (`--print-to-pdf`,
`--no-pdf-header-footer`, with virtual time for the Google Fonts) to
`<out>/<type>/<slug>.pdf`, then checks each PDF with `pdfinfo`: exactly one
page, 612 by 792 pts (US Letter). A piece that spills onto a second page fails
and is named. `--out` defaults to `./signage-pdf`.

Exit codes follow `check-signage-size.sh`: 0 every piece is one Letter page; 1 a
piece has the wrong page count or size; 2 usage error or unknown piece; 3 cannot
render here. Exit 3 means no Chrome or Chromium on `PATH` (`CHROME` names the
binary), no `pdfinfo` or `pdffonts` (install `poppler-utils`), no PDF produced,
or the web fonts did not load, which `pdffonts` shows by the Atkinson and
Bricolage fonts missing from the PDF.

Two callers use it. The `Signage PDFs` job in `.github/workflows/tests.yml` runs
it on every pull request and push to main, and uploads `signage-pdf/` as the
`signage-pdfs` artifact. `publish-signage.sh` runs it for one piece and writes
the PDF beside the published page. Tests: `tests/signage_pdf.bats`. Added for
#548.

## `signage-qr.py`

Writes each piece of signage's QR code. A piece marks the spot with a slot,
`<!-- signage-qr --><!-- /signage-qr -->`; the script fills it with a link to
the piece's own page, `http://pub.lan/signage/<type>/<slug>/` (the address
`publish-signage.sh` serves it at), around the QR code for that address as
inline SVG. So the printed copy always points at the current one, and the HTML
still needs nothing but a browser. Error correction M, quiet zone inside the
SVG. A label's code opens the device's card instead, the one its
`<meta name="epigaea-label-card" content="cards/<slug>">` names. `--check` changes nothing and exits 1 when a slot is missing or its code
is for any other address, which is how CI catches a renamed piece. No arguments
covers every card, sheet and label; `<type>/<slug>` arguments cover just those.
`SIGNAGE_URL_BASE` overrides the address prefix. Needs the `segno` library;
without it the script exits 3 (`uvx --with segno python scripts/signage-qr.py`
runs it without installing anything). The `Bats` suite runs the check in CI
(`tests/signage_qr.bats`). Added for #548.

## `sync-signage-css.py`

Copies `signage/signage.css`, the look every piece of signage shares, into each
piece's first style block, `<style data-signage-css>`. A piece is one standalone
HTML file, so the shared stylesheet can't be a link: a card opened from disk,
printed, or pasted into an artifact would lose it. The copy travels inside the
file instead, and the piece's own rules sit in a second `<style>` block after
it. `--check` changes nothing and exits 1 when a piece's copy differs or the
block is missing; the `Bats` suite runs it in CI (`tests/signage_css.bats`). No
arguments covers every card, sheet and label; `<type>/<slug>` arguments cover
just those. Python standard library only. Added for #548.

## Script auth conventions

Three conventions learned the hard way during context-sync work. Future scripts
that talk to GitHub or the HA Supervisor from inside the HA Core container
should follow these without re-deriving them.

### `secrets.yaml` stores complete Authorization header values

The `github_pat` secret in `/config/secrets.yaml` is stored as the **full
Authorization header value**, including the auth scheme prefix:

    github_pat: "Bearer github_pat_xxxxxxxxxx..."

This is the HA `rest_command` integration convention — it allows direct use as
`headers: { authorization: !secret github_pat }` in rest_command definitions
(see `packages/ha_version_sync.yaml` for the canonical example).

Bash scripts consuming this secret should extract the quoted value cleanly:

    GITHUB_AUTH=$(awk -F'"' '/^github_pat:/ {print $2}' /config/secrets.yaml)

The naive `awk '{print $2}'` (whitespace-split, no quote awareness) returns
`"Bearer` — the opening quote plus the scheme word. It's non-empty (passes
naive checks) but unusable. Always use `-F'"'`.

When a bare token is needed (e.g., for git URL-embedded auth), strip the prefix:

    GITHUB_TOKEN="${GITHUB_AUTH#Bearer }"

### Git HTTPS push needs URL-embedded credentials, not extraheader

For `git push` over HTTPS from inside the Core container, use URL-embedded auth:

    git -C "$WORKTREE" push \
        "https://x-access-token:${GITHUB_TOKEN}@github.com/${OWNER}/${REPO}.git" \
        "$branch"

**Do not use** the `git -c http.extraheader=...` or
`git -c http.<url>.extraheader=...` patterns for push. They work for fetch and
`ls-remote` but git 2.52 drops the extraheader on the auth challenge during the
receive-pack handshake, falling back to credential helper or interactive prompt
— which has no terminal in shell_command context, so it hangs.

The URL-embedded form is what GitHub Actions uses internally for its own git
operations. It puts the bare token briefly in `ps` output, but on a single-user
HAOS VM this is acceptable. The push is one-shot — the URL is constructed inline,
not persisted to git config; `git remote -v` continues to show only the bare
HTTPS origin URL afterward.

### GitHub REST API uses Bearer auth (the stored format works as-is)

For curl calls to `api.github.com` endpoints (firing `repository_dispatch`,
checking PR state, etc.), use the full stored value directly as the
Authorization header:

    curl -H "Authorization: ${GITHUB_AUTH}" \
        https://api.github.com/repos/${OWNER}/${REPO}/dispatches \
        ...

No prefix manipulation — the `Bearer ` is already in the value. Adding
`token ` or `Bearer ` prefixes in the script produces malformed headers.

### Public-repo `ls-remote` is not a valid auth test

`git ls-remote https://github.com/<owner>/<public-repo>.git HEAD` succeeds
anonymously — GitHub serves refs for public repos without authentication. If
you're testing whether a PAT works for git operations, the only valid test is
an authenticated operation that the public-anonymous path can't satisfy:

- A push (`git push ...`)
- A REST API call requiring auth (e.g., `GET /user`, `GET /repos/.../dispatches`
  with a body)
- A clone of a private repo

Don't conclude auth works just because `ls-remote` returns a SHA.

## `lab-status-pipelines.sh`

Co-authored with Claude: Chris directs and reviews; Claude wrote the script and its tests.

Read-only health probe behind `sensor.gitops_sync` (`packages/lab_status_automations.yaml`, Lens 5 of the Lentago Lab Status dashboard, #674). It reads `/config/gitops-sync.log` and `/config/ha-context-dump.log` (and their `.1` rotations) once per run, counts the directories under `/config/.gitops-sync-saved/` stamped in the last 7 days and dates the newest, asks git for the deployed SHA and the last `context/` commit, and reads `/config/.ha-version`. It prints one JSON object, documented in the script header. It writes nothing and needs no token. Tests: `tests/lab_status_pipelines.bats`.

## `lab-status-ci-checks.py`

Co-authored with Claude: Chris directs and reviews; Claude wrote the script and its tests.

Collector behind `sensor.ci_checks_feed` (`packages/lab_status_ci_checks.yaml`, Lens 2 of the Lentago Lab Status dashboard, #699). Once a day it lists the public, non-archived `lentago` repos and each repo's completed workflow runs created in the last 7 days; every other poll lists only the runs created in the last 6 hours and merges them into its cached listing, because a page of 100 runs is about 1.25 MB (#702). A range holding more than the 1,000 runs GitHub will list is split in two, and a long list's pages are fetched at once. It then reads the jobs of each run it has not seen, every attempt in one call (`filter=all`), and keeps the failed ones (`failure`, `timed_out`) in `/config/.lab-status/ci-checks.json`, except `agent-pr-gate` jobs, whose failures are approval holds (#717); gate failures cached before that change are left out of the counts too. A run whose attempt number goes up is read again. Runs are listed by creation time, once completed, so a run that completes more than 6 hours after its creation (a long queue, a long job, a re-run) waits for the daily full listing, and a re-run of a run created more than 7 days ago is never read. A poll reads at most 200 runs, newest first, one per worker a batch, within a 35-second budget that includes the listing, saves its state after every batch, and stops on 401, 403 or 429 or when the token's remaining rate falls below 1,000. Any other error on one run skips that run; after three polls of errors it is set aside and counted as `unreadable_runs`. It prints one JSON object, documented in the script header: per-hour counts by repo, totals, the top 15 checks, and the poll's own health. The token is `github_lab_status_auth` from `secrets.yaml` (read-only, public repos) and is never printed. Stdlib Python only, so it runs in the Home Assistant container. Tests: `tests/lab_status_ci_checks.bats`, against a fake GitHub in `tests/fixtures/ci_checks/`.
