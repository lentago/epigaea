"""Play Room lights simulation: simulated bulbs, an event log and the scenarios.

Loaded only by the throwaway Home Assistant that tests/playroom_sim/run.sh
starts. It never runs on the house. See tests/README.md.
"""

import asyncio

from homeassistant.const import EVENT_HOMEASSISTANT_STARTED
from homeassistant.core import Event, HomeAssistant, callback
from homeassistant.helpers.event import async_track_state_change_event

DOMAIN = "playroom_sim"
BULBS = [f"light.playroom_{n}" for n in range(1, 5)]


class Sim:
    """Timing knobs for the bulbs, and the log the scenarios assert on."""

    def __init__(self, hass: HomeAssistant) -> None:
        self.hass = hass
        self.bulbs: dict[int, object] = {}
        self.events: list[dict] = []
        self.stopping: asyncio.Task | None = None
        self.configure()

    def configure(self, *, on_ack=120, off_ack=(120, 120, 120, 120), land_ms=0):
        """Set the delays, in ms.

        on_ack / off_ack: how long after a command Home Assistant hears the
        bulb's answer and changes the light's state. off_ack is per bulb, so
        the four reports of one off can be spread out.
        land_ms: how long after it is sent an ON write reaches the bulb.
        """
        self.on_ack = on_ack
        self.off_ack = tuple(off_ack)
        self.land_ms = land_ms

    def log(self, kind: str, **fields) -> None:
        self.events.append({"kind": kind, "t": self.hass.loop.time(), **fields})

    def inject(self, bulb: int, land_ms: int, report_ms: int | None) -> None:
        """A write already on its way: it lights the bulb land_ms from now.

        Stopping the script that sent it changes nothing. With report_ms the
        bulb then reports "on", and Home Assistant shows it on.
        """
        self.hass.loop.call_later(land_ms / 1000, self.bulbs[bulb].land_late, report_ms)


async def async_setup(hass: HomeAssistant, config: dict) -> bool:
    sim = hass.data[DOMAIN] = Sim(hass)

    @callback
    def bulb_changed(event: Event) -> None:
        old, new = event.data["old_state"], event.data["new_state"]
        if old is not None and new is not None and old.state != new.state:
            sim.log("state", bulb=int(new.entity_id[-1]), old=old.state, new=new.state)

    @callback
    def automation_ran(event: Event) -> None:
        # Fired when an automation's actions start, so after its conditions passed.
        sim.log("automation", entity_id=event.data["entity_id"], ctx=event.context.id)

    async_track_state_change_event(hass, BULBS, bulb_changed)
    hass.bus.async_listen("automation_triggered", automation_ran)

    async def started(_event: Event) -> None:
        from .scenarios import run_all

        try:
            failed = await run_all(hass, sim)
        except Exception as err:  # a broken scenario must not leave HA running
            print(f"ERROR the scenarios stopped: {err!r}", flush=True)
            failed = 1
        # Not a tracked task: async_stop waits for those.
        sim.stopping = asyncio.create_task(hass.async_stop(1 if failed else 0))

    hass.bus.async_listen_once(EVENT_HOMEASSISTANT_STARTED, started)
    return True
