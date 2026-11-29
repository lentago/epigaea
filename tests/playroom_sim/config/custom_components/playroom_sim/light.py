"""The four simulated Play Room bulbs.

Each bulb keeps two states, as a Zigbee bulb and Home Assistant do:

  lit     what the bulb is doing. A command changes it when it reaches the
          bulb: an OFF at once, an ON after Sim.land_ms.
  is_on   what Home Assistant believes. It changes only when the command is
          acknowledged (Sim.on_ack / Sim.off_ack later), and not at all if
          the caller was stopped first.

An ON write that has been sent still reaches the bulb if its caller is stopped,
which is how a stopped loop can re-light a bulb.
"""

import asyncio

from homeassistant.components.light import ColorMode, LightEntity, LightEntityFeature
from homeassistant.core import callback

from . import DOMAIN


async def async_setup_platform(hass, config, async_add_entities, discovery_info=None):
    sim = hass.data[DOMAIN]
    sim.bulbs = {n: SimBulb(sim, n) for n in range(1, 5)}
    async_add_entities(sim.bulbs.values())


class SimBulb(LightEntity):
    _attr_should_poll = False
    _attr_color_mode = ColorMode.HS
    _attr_supported_color_modes = {ColorMode.HS}
    _attr_supported_features = LightEntityFeature.EFFECT | LightEntityFeature.TRANSITION
    _attr_effect_list = ["off", "colorloop"]

    def __init__(self, sim, n: int) -> None:
        self.sim = sim
        self.n = n
        self.entity_id = f"light.playroom_{n}"
        self._attr_name = f"Playroom {n}"
        self._attr_is_on = False
        self.lit = False

    def _log(self, op: str) -> None:
        self.sim.log("call", bulb=self.n, op=op, ctx=self._context.id if self._context else None)

    @callback
    def _land(self) -> None:
        self.lit = True

    @callback
    def land_late(self, report_ms: int | None) -> None:
        """A late write arrives; optionally the bulb reports that it is on."""
        self.lit = True
        self.sim.log("late", bulb=self.n)
        if report_ms is not None:
            self.hass.loop.call_later(report_ms / 1000, self._report_on)

    @callback
    def _report_on(self) -> None:
        if not self._attr_is_on:
            self._attr_is_on = True
            self.async_write_ha_state()

    async def async_turn_on(self, **kwargs) -> None:
        self._log("on")
        if self.sim.land_ms:
            self.hass.loop.call_later(self.sim.land_ms / 1000, self._land)
        else:
            self._land()
        await asyncio.sleep(self.sim.on_ack / 1000)
        self._attr_is_on = True
        self._attr_brightness = kwargs.get("brightness", self._attr_brightness or 255)
        self._attr_hs_color = kwargs.get("hs_color", self._attr_hs_color or (0.0, 0.0))
        self.async_write_ha_state()

    async def async_turn_off(self, **kwargs) -> None:
        self._log("off")
        self.lit = False
        await asyncio.sleep(self.sim.off_ack[self.n - 1] / 1000)
        self._attr_is_on = False
        self.async_write_ha_state()
