#!/usr/bin/env python3
"""Load the candle flicker animations onto the office Twinkly wall.

Co-authored with Claude: Chris directs and reviews; Claude wrote this script.

The candle scenes flicker the lamps by sending each one a stream of small
changes. The Twinkly strings' HTTP server is too fragile for that, so the wall
plays a stored animation ("movie") instead: one per colour, 30 s, looping
without a visible join, with every LED on its own walk. Colours and the
gutter / flare / calm-drift model follow script.office_lamp_tick, and
script.office_twinkly_wall_scene starts the movie by name
(packages/sonoff_button_office.yaml).

Run it by hand from the workstation, once, and again after a string is reset
or replaced:

    scripts/office-wall-candles.py             # load what is missing
    scripts/office-wall-candles.py --dry-run   # show what it would load

It only adds. A movie whose name is already on the string is left alone, and
nothing is deleted, so to change an animation delete it in the Twinkly app
first. The strings go one at a time because their HTTP server is fragile.
Loading a movie also makes it the string's current one, so if the wall is
playing a movie it shows for a few seconds; the script puts the old one back,
and the string's mode too if loading changed it. HA lists a new movie at its
next poll, up to 30 s later; until then a candle scene uses the steady colour.

Two things the scenes depend on:
  - HA names a movie "<id> <name>" and starts it by id on all three strings, so
    a movie needs the same id on each. The script fails if they differ.
  - The strings are linked as a group (leader .148): one string alone in movie
    mode drops back to the leader's mode within seconds (seen 2026-12-22). The
    wall must always be commanded as a whole.
"""

import argparse
import base64
import json
import math
import os
import random
import sys
import urllib.error
import urllib.request

HOSTS = ("192.168.139.45", "192.168.139.78", "192.168.139.148")
FPS, SECONDS = 12, 30
FRAMES = FPS * SECONDS
# name: (unique_id, dim RGB, bright RGB). The RGB pairs are office_lamp_tick's.
MOVIES = {
    "Candle amber": ("2B8CB0D4-8763-408A-8426-9B6C29F2EBB7", (255, 65, 0), (255, 150, 40)),
    "Candle red": ("6C1F0A52-3B0E-4E57-9C55-0D4B6B1D7A02", (180, 10, 0), (255, 50, 10)),
    "Candle blue": ("A94E7D10-52C6-4F0B-8E1D-7F3C2A9B5E03", (15, 40, 180), (70, 130, 255)),
}


class Twinkly:
    """Twinkly local API. HA's poll takes over the one session, so log in again on 401."""

    def __init__(self, host):
        self.base = f"http://{host}/xled/v1/"
        self.login()

    def login(self):
        self.token = None
        challenge = base64.b64encode(os.urandom(32)).decode()
        answer = self._send("login", {"challenge": challenge})
        self.token = answer["authentication_token"]
        self._send("verify", {"challenge-response": answer["challenge-response"]})

    def _send(self, path, body=None, raw=None, timeout=5):
        headers, data = {}, None
        if self.token:
            headers["X-Auth-Token"] = self.token
        if body is not None:
            data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
        if raw is not None:
            data, headers["Content-Type"] = raw, "application/octet-stream"
        request = urllib.request.Request(self.base + path, data=data, headers=headers)
        with urllib.request.urlopen(request, timeout=timeout) as response:
            answer = json.load(response)
        if answer.get("code") != 1000:
            raise RuntimeError(f"{path} answered code {answer.get('code')}")
        return answer

    def __call__(self, path, body=None, raw=None, timeout=5):
        try:
            return self._send(path, body, raw, timeout)
        except urllib.error.HTTPError as error:
            if error.code != 401:
                raise
            self.login()
            return self._send(path, body, raw, timeout)


def walk(rng):
    """One LED's brightness (percent) per frame, ending where it starts."""
    keys, at, level = [], 0.0, rng.uniform(65, 90)
    first = level
    while at < FRAMES - FPS * 0.8:
        keys.append((at, level))
        draw = rng.random()
        if draw < 0.05:  # gutter
            level, wait = rng.uniform(30, 50), rng.uniform(0.12, 0.25)
        elif draw < 0.13:  # flare
            level, wait = rng.uniform(88, 100), rng.uniform(0.15, 0.3)
        else:  # calm drift
            level, wait = min(92, max(60, level + rng.uniform(-9, 9))), rng.uniform(0.28, 0.7)
        at += wait * FPS
    keys.append((FRAMES, first))
    out, k = [], 0
    for frame in range(FRAMES):
        while keys[k + 1][0] <= frame:
            k += 1
        (a, x), (b, y) = keys[k], keys[k + 1]
        out.append(x + (y - x) * (frame - a) / (b - a))
    return out


def render(dim, bright, coordinates, seed):
    """The movie as raw RGB, frame by frame."""
    rng = random.Random(seed)
    walks = [walk(rng) for _ in coordinates]
    turn = 2 * math.pi / FRAMES  # whole cycles per loop, so the drift joins up too
    out = bytearray()
    for frame in range(FRAMES):
        for led, spot in enumerate(coordinates):
            drift = 7 * math.sin(5 * turn * frame + 3 * spot["x"]) * math.cos(3 * turn * frame + 4 * spot["y"])
            level = min(100, max(25, walks[led][frame] + drift))
            mix = min(1, max(0, (level - 30) / 70))
            gain = (level / 100) ** 1.6
            out += bytes(round((dim[c] + (bright[c] - dim[c]) * mix) * gain) for c in range(3))
    return bytes(out)


def load(host, index, dry_run):
    """Add the missing movies to one string. Returns {name: id}."""
    string = Twinkly(host)
    stored = string("movies")
    have = {movie["name"]: movie["id"] for movie in stored["movies"]}
    missing = [name for name in MOVIES if name not in have]
    if len(missing) * FRAMES > stored["available_frames"]:
        raise RuntimeError(f"{stored['available_frames']} frames free, {len(missing) * FRAMES} needed")
    mode = string("led/mode")["mode"]
    playing = string("movies/current").get("id") if mode == "movie" else None
    try:
        add(string, host, index, missing, dry_run)
    finally:
        if missing and not dry_run:
            restore(string, host, mode, playing)
    return {movie["name"]: movie["id"] for movie in string("movies")["movies"] if movie["name"] in MOVIES}


def restore(string, host, mode, playing):
    """Put back what the string was showing. Only warns, so as not to hide a failed load."""
    try:
        if playing is not None:
            string("movies/current", {"id": playing})
        if string("led/mode")["mode"] != mode:
            string("led/mode", {"mode": mode})
    except (OSError, RuntimeError, ValueError) as error:
        print(f"{host}: could not put back mode {mode}: {error!r}", file=sys.stderr)


def add(string, host, index, names, dry_run):
    """Render and upload the named movies."""
    if names and not dry_run:
        spots = string("led/layout/full", timeout=10)["coordinates"]
        leds = string("gestalt")["number_of_led"]
        if len(spots) != leds:
            raise RuntimeError(f"layout has {len(spots)} LEDs, the string {leds}")
    for name in names:
        print(f"{host}: {'would load' if dry_run else 'loading'} {name}", flush=True)
        if dry_run:
            continue
        unique_id, dim, bright = MOVIES[name]
        data = render(dim, bright, spots, 10 * list(MOVIES).index(name) + index + 1)
        string("gestalt")  # renew the session before the two-step upload
        string("movies/new", {
            "name": name, "unique_id": unique_id, "descriptor_type": "rgb_raw",
            "leds_per_frame": leds, "frames_number": FRAMES, "fps": FPS,
        })
        answer = string("movies/full", raw=data, timeout=30)
        if answer.get("frames_number") != FRAMES:
            raise RuntimeError(f"{name}: string stored {answer.get('frames_number')} frames")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--hosts", nargs="+", default=HOSTS)
    args = parser.parse_args()
    ids = []
    for index, host in enumerate(args.hosts):
        try:
            ids.append(load(host, index, args.dry_run))
        except (OSError, RuntimeError, KeyError, ValueError) as error:
            sys.exit(f"{host}: {error!r}; stopped")
        print(f"{host}: {ids[-1]}", flush=True)
    if any(found != ids[0] for found in ids):
        sys.exit("the strings hold these movies under different ids; the scenes need them equal")


if __name__ == "__main__":
    main()
