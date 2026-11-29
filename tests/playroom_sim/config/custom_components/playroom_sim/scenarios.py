"""Scenarios for the Play Room lights simulation.

Run by tests/playroom_sim/run.sh once the throwaway Home Assistant has started.
Each scenario prints one PASS or FAIL line. NOTE lines record limits the
packages document; they never fail the run.

The loops under test are read from the `loops` list of
script.playroom_stop_loops, so a new loop is covered without a change here.
"""

import asyncio
import os
from pathlib import Path

import yaml

from homeassistant.core import Context, HomeAssistant

from . import BULBS, Sim

GUARD_ID = "playroom_color_loop_external_off_guard"
SECOND_OFF_S = 3.0  # the delay before the guard's second off
ALL = [1, 2, 3, 4]
# How long a loop runs before the off arrives, so it lands at different points
# of a pass from one scenario to the next.
PHASES = (2.0, 2.37, 2.74, 3.11)


def short(script: str) -> str:
    return script.removeprefix("script.playroom_")


def has_repeat(node) -> bool:
    if isinstance(node, dict):
        return "repeat" in node or any(has_repeat(v) for v in node.values())
    if isinstance(node, list):
        return any(has_repeat(v) for v in node)
    return False


def load_packages(directory: Path) -> tuple[dict, dict]:
    return tuple(
        yaml.safe_load((directory / name).read_text())
        for name in ("playroom_lights.yaml", "playroom_scenes.yaml")
    )


class Runner:
    def __init__(self, hass: HomeAssistant, sim: Sim, lights: dict, scenes: dict) -> None:
        self.hass = hass
        self.sim = sim
        self.passed = 0
        self.failed = 0
        self.scripts = {**lights["script"], **scenes["script"]}
        self.loops = lights["script"]["playroom_stop_loops"]["variables"]["loops"]
        self.guard = next(
            (
                s.entity_id
                for s in hass.states.async_all("automation")
                if s.attributes.get("id") == GUARD_ID
            ),
            None,
        )

    # --- what the scenarios do and read ------------------------------------

    async def call(self, domain: str, service: str, data: dict | None = None) -> None:
        """A service call from outside the packages, each with its own context."""
        await self.hass.services.async_call(
            domain, service, data or {}, blocking=True, context=Context()
        )

    async def start(self, *scripts: str) -> None:
        """Start scripts without waiting for them, as a button automation would."""
        await self.call("script", "turn_on", {"entity_id": list(scripts)})

    def outside_off(self, targets=BULBS):
        """A plain light.turn_off, as Alexa or the dashboard sends it.

        Returns at once, with the place in the log where it started.
        """
        mark = len(self.sim.events)
        task = self.hass.async_create_task(
            self.call("light", "turn_off", {"entity_id": list(targets)})
        )
        return mark, task

    def ha(self) -> str:
        """The four bulbs as Home Assistant sees them."""
        return "".join("1" if self.hass.states.is_state(b, "on") else "0" for b in BULBS)

    def lit(self) -> str:
        """The four bulbs as they really are."""
        return "".join("1" if self.sim.bulbs[n].lit else "0" for n in ALL)

    def running(self) -> list[str]:
        return [short(s) for s in self.loops if self.hass.states.is_state(s, "on")]

    def dark(self) -> bool:
        return self.ha() == "0000" and self.lit() == "0000" and not self.running()

    def end(self) -> str:
        return f"lit={self.lit()} ha={self.ha()} running={self.running()}"

    def guard_runs(self, mark: int) -> list[dict]:
        """Guard runs whose actions started after `mark` (their conditions passed)."""
        return [
            e
            for e in self.sim.events[mark:]
            if e["kind"] == "automation" and e["entity_id"] == self.guard
        ]

    def guard_offs(self, mark: int) -> dict:
        """The light.turn_off calls made by the last guard run after `mark`.

        Calls are tied to a run by context id: every call an automation run
        makes carries the context the run was started with.
        """
        events = self.sim.events[mark:]
        runs = self.guard_runs(mark)
        if not runs:
            return {"runs": 0, "first": [], "second": [], "at": None, "reports": 0}
        run = runs[-1]
        offs = [
            e
            for e in events
            if e["kind"] == "call" and e["op"] == "off" and e["ctx"] == run["ctx"]
        ]
        late = [e for e in offs if e["t"] - run["t"] >= 1]
        until = late[0]["t"] if late else run["t"] + SECOND_OFF_S
        reports = [
            e
            for e in events
            if e["kind"] == "state"
            and (e["old"], e["new"]) == ("on", "off")
            and run["t"] < e["t"] < until
        ]
        return {
            "runs": len(runs),
            "first": sorted({e["bulb"] for e in offs if e["t"] - run["t"] < 1}),
            "second": sorted({e["bulb"] for e in late}),
            "at": round(late[0]["t"] - run["t"], 2) if late else None,
            "reports": len(reports),
        }

    async def reset(self) -> None:
        self.sim.configure()
        await self.call("script", "turn_off", {"entity_id": self.loops})
        await self.call("light", "turn_off", {"entity_id": BULBS})
        # A second off still pending in the guard would land in the next scenario.
        for _ in range(60):
            if not self.hass.states.get(self.guard).attributes.get("current"):
                break
            await asyncio.sleep(0.1)
        await self.call("light", "turn_off", {"entity_id": BULBS})

    def report(self, name: str, ok: bool, detail: str) -> None:
        if ok:
            self.passed += 1
        else:
            self.failed += 1
        print(f"{'PASS' if ok else 'FAIL'} {name} :: {detail}", flush=True)

    # --- scenarios ----------------------------------------------------------

    async def lists(self) -> None:
        # A script or automation that fails validation is only logged and
        # disabled, and check_config still exits 0, so look for them here.
        unloaded = [
            f"script.{k}"
            for k in self.scripts
            if self.hass.states.get(f"script.{k}") is None
            or self.hass.states.is_state(f"script.{k}", "unavailable")
        ]
        self.report(
            "every script in the two packages loaded, and so did the guard",
            not unloaded and self.guard is not None,
            f"scripts {len(self.scripts)}; not loaded {unloaded}; guard {self.guard}",
        )
        looping = sorted(f"script.{k}" for k, v in self.scripts.items() if has_repeat(v))
        missing = [s for s in looping if s not in self.loops]
        unknown = [s for s in self.loops if s.removeprefix("script.") not in self.scripts]
        self.report(
            "every script with a repeat is on the loops list of playroom_stop_loops",
            not missing and not unknown,
            f"looping scripts {len(looping)}; not on the list {missing}; listed but not defined {unknown}",
        )

    async def guard_trial(self, name: str, loop: str, phase: float, spread: int = 0, inject=None) -> None:
        """An outside off while `loop` runs; assert on the guard's second off.

        spread: ms between one bulb's report of the off and the next bulb's.
        inject: (bulb, land_ms, report_ms), a write already on its way that
        lights the bulb land_ms after the off (see Sim.inject).
        """
        await self.reset()
        acks = [120 + spread * i for i in range(4)]
        self.sim.configure(off_ack=acks)
        await self.start(loop)
        await asyncio.sleep(phase)
        was = self.running()
        mark, task = self.outside_off()
        if inject:
            self.sim.inject(*inject)
        # The guard starts when the first bulb reports, acks[0] after the off.
        # Its first off returns when the slowest bulb has answered, and the
        # delay before the second off counts from there.
        due = acks[-1] / 1000 + SECOND_OFF_S
        await asyncio.sleep(acks[0] / 1000 + due - 0.25)
        before = self.lit()
        await asyncio.sleep(0.25 + acks[-1] / 1000 + 0.5)
        await task
        g = self.guard_offs(mark)
        ok = (
            was == [short(loop)]
            and g["runs"] >= 1
            and g["first"] == ALL
            and g["second"] == ALL
            and g["at"] is not None
            and abs(g["at"] - due) < 0.3
            and self.dark()
        )
        if inject and inject[1] >= 500:
            # the late write must have re-lit the bulb, or the scenario proves nothing
            ok = ok and before[inject[0] - 1] == "1"
        self.report(
            name,
            ok,
            f"guard runs started {g['runs']}; on-to-off reports while the last one waited {g['reports']}; "
            f"that run's second off came {g['at']} s after it started (due {due:.2f}), to bulbs {g['second']}; "
            f"lit just before it {before}; end {self.end()}",
        )

    async def staggered(self) -> None:
        for i, loop in enumerate(self.loops):
            for j, spread in enumerate((0, 50, 150, 400)):
                await self.guard_trial(
                    f"outside off during {short(loop)}, bulb reports {spread} ms apart",
                    loop,
                    PHASES[(i + j) % len(PHASES)],
                    spread,
                )

    async def relit_before_first_off(self) -> None:
        # Bulb 1 goes off, a write already on its way re-lights it 60 ms later,
        # and its report reaches Home Assistant after the loops are stopped. The
        # guard's own first off then makes one more on-to-off change.
        for i, loop in enumerate(self.loops):
            for spread in (0, 150):
                await self.guard_trial(
                    f"write in flight re-lights bulb 1 during {short(loop)}, bulb reports {spread} ms apart",
                    loop,
                    PHASES[i % len(PHASES)],
                    spread,
                    inject=(1, 60, 100),
                )

    async def relit_before_second_off(self) -> None:
        for i, loop in enumerate(self.loops):
            await self.guard_trial(
                f"retried write re-lights bulb 2 one second after the off during {short(loop)}, and the bulb reports it",
                loop,
                PHASES[i % len(PHASES)],
                inject=(2, 1000, 60),
            )
            await self.guard_trial(
                f"retried write re-lights bulb 3 2.5 s after the off during {short(loop)}, unseen by Home Assistant",
                loop,
                PHASES[(i + 1) % len(PHASES)],
                spread=50,
                inject=(3, 2500, None),
            )

    async def one_bulb(self) -> None:
        for loop, bulb in zip(self.loops[-3:], (3, 1, 4)):
            await self.reset()
            await self.start(loop)
            await asyncio.sleep(3.0)
            mark, task = self.outside_off([f"light.playroom_{bulb}"])
            await asyncio.sleep(SECOND_OFF_S + 0.9)
            await task
            g = self.guard_offs(mark)
            self.report(
                f"one bulb ({bulb}) turned off from outside during {short(loop)}",
                g["first"] == ALL and g["second"] == ALL and self.dark(),
                f"second off to bulbs {g['second']}; end {self.end()}",
            )

    async def scenes_replace_scenes(self) -> None:
        loops = self.loops
        await self.reset()
        mark = len(self.sim.events)
        steps = [
            (f"{short(loops[-2])} replaced by {short(loops[-1])}", loops[-2], loops[-1], [short(loops[-1])]),
            (f"{short(loops[-1])} restarted", None, loops[-1], [short(loops[-1])]),
            (f"{short(loops[-1])} replaced by deep_blue", None, "script.playroom_deep_blue", []),
            (f"{short(loops[0])} replaced by {short(loops[2])}", loops[0], loops[2], [short(loops[2])]),
        ]
        for name, first, then, expect in steps:
            if first:
                await self.start(first)
                await asyncio.sleep(2.0)
            await self.start(then)
            await asyncio.sleep(2.5)
            self.report(
                f"starting a scene is not an outside off: {name}",
                self.running() == expect and self.ha() == "1111" and not self.guard_runs(mark),
                f"guard runs started {len(self.guard_runs(mark))}; end {self.end()}",
            )
        await self.reset()
        mark = len(self.sim.events)
        await self.start(loops[-2], loops[-3])
        await asyncio.sleep(3.0)
        self.report(
            "two scenes started together leave one running",
            len(self.running()) == 1 and self.ha() == "1111" and not self.guard_runs(mark),
            f"guard runs started {len(self.guard_runs(mark))}; end {self.end()}",
        )

    async def all_off(self) -> None:
        for loop in self.loops[1:4]:
            await self.reset()
            await self.start(loop)
            await asyncio.sleep(2.6)
            mark = len(self.sim.events)
            await self.start("script.playroom_all_off")
            await asyncio.sleep(1.5)
            self.report(
                f"playroom_all_off during {short(loop)} stops it without the guard",
                self.dark() and not self.guard_runs(mark),
                f"guard runs started {len(self.guard_runs(mark))}; end {self.end()}",
            )

    async def scene_after_off(self) -> None:
        for nxt in self.loops[-2:]:
            await self.reset()
            await self.start(self.loops[1])
            await asyncio.sleep(2.5)
            mark, task = self.outside_off()
            await asyncio.sleep(1.0)
            await self.start(nxt)
            await asyncio.sleep(SECOND_OFF_S + 0.6)
            await task
            g = self.guard_offs(mark)
            self.report(
                f"{short(nxt)} started 1 s after an outside off keeps running",
                self.running() == [short(nxt)] and self.ha() == "1111" and g["first"] == ALL and g["second"] == [],
                f"second off to bulbs {g['second']}; end {self.end()}",
            )

    async def no_loop(self) -> None:
        await self.reset()
        await self.call("light", "turn_on", {"entity_id": BULBS, "brightness_pct": 60})
        mark, task = self.outside_off(["light.playroom_2"])
        await asyncio.sleep(SECOND_OFF_S + 0.9)
        await task
        self.report(
            "no loop running: one bulb turned off leaves the others on",
            self.ha() == "1011" and self.lit() == "1011" and not self.guard_runs(mark),
            f"guard runs started {len(self.guard_runs(mark))}; end {self.end()}",
        )

    async def limits(self) -> None:
        """What the packages say the guard does not do. Recorded, never failed."""
        loop = self.loops[-2]
        await self.reset()
        await self.start(loop)
        await asyncio.sleep(2.5)
        _, task = self.outside_off()
        await asyncio.sleep(1.0)
        await self.start("script.playroom_deep_blue")
        await asyncio.sleep(1.0)
        at_2s = self.ha()
        await asyncio.sleep(SECOND_OFF_S)
        await task
        print(f"NOTE deep_blue started 1 s after an outside off that stopped {short(loop)} :: on at 2 s ha={at_2s}; turned off by the second off, end {self.end()}", flush=True)

        await self.reset()
        await self.start(loop)
        await asyncio.sleep(2.5)
        _, task = self.outside_off()
        self.sim.inject(2, 3600, None)
        await asyncio.sleep(SECOND_OFF_S + 1.5)
        await task
        print(f"NOTE retried write lands 3.6 s after an outside off, after the second off :: bulb 2 stays lit, end {self.end()}", flush=True)

        await self.reset()
        await self.start(loop)
        await asyncio.sleep(2.5)
        await self.start("script.playroom_all_off")
        self.sim.inject(2, 1000, None)
        await asyncio.sleep(SECOND_OFF_S + 1.5)
        print(f"NOTE retried write lands 1 s after playroom_all_off, which sends no second off :: bulb 2 stays lit, end {self.end()}", flush=True)
        await self.reset()


async def run_all(hass: HomeAssistant, sim: Sim) -> int:
    lights, scenes = await hass.async_add_executor_job(
        load_packages, Path(hass.config.path("packages"))
    )
    runner = Runner(hass, sim, lights, scenes)
    only = os.environ.get("PLAYROOM_SIM_ONLY", "")
    groups = (
        runner.lists,
        runner.staggered,
        runner.relit_before_first_off,
        runner.relit_before_second_off,
        runner.one_bulb,
        runner.scenes_replace_scenes,
        runner.all_off,
        runner.scene_after_off,
        runner.no_loop,
        runner.limits,
    )
    print(f"loops under test: {[short(s) for s in runner.loops]}", flush=True)
    for group in groups:
        if any(part in group.__name__ for part in only.split(",")):
            await group()
        if runner.guard is None:
            break  # nothing below can run without the guard
    if runner.guard is not None:
        await runner.reset()
    print(f"{runner.passed} passed, {runner.failed} failed", flush=True)
    return runner.failed
