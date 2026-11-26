# Voyage KOReader Auto Frontlight

A configurable three-level ambient-light controller for Kindle Voyage running KOReader.

## Features

- Separate frontlight levels for bright outdoors, indoor lighting, and near-dark conditions.
- User-configurable sensor boundaries with hysteresis buffers to avoid mode changes from readings near a boundary.
- Gradual level changes instead of abrupt jumps.
- Manual frontlight changes from KOReader gestures and the ZenOS Controls slider pause automatic adjustment until wake.
- Disables Voyage native auto-brightness while enabled and restores its prior state when disabled or KOReader exits.

## Default settings

| Setting | Default | Meaning |
| --- | ---: | --- |
| Outdoor frontlight | 0 | Off in bright outdoor conditions |
| Indoor frontlight | 12 | Normal indoor lighting |
| Near-dark frontlight | 6 | Nearly dark conditions |
| Dark entry / exit | 2 / 10 | Enter below 2; leave above 10 |
| Indoor upper / outdoor entry | 50 / 80 | Return indoors below 50; enter outdoors above 80 |

The Voyage `alsLux` reading is a raw sensor value, not a lux measurement. Values in the 2–10 and 50–80 intervals retain the current mode. If KOReader starts while the sensor is in a buffer and there is no prior mode, the current frontlight level is held until a stable band is reached.

## Install

1. Copy `voyage-ambient-curve.koplugin` into the `koreader/plugins/` directory on the Kindle.
2. Safely eject the Kindle and restart KOReader.
3. Open KOReader's **Settings → Voyage KOReader Auto Frontlight** menu to configure levels and boundaries, then enable the controller.

The four boundaries must remain ordered: dark entry < dark exit < indoor upper boundary < outdoor entry. The plugin menu validates this order.

See [`voyage-ambient-curve.koplugin/README.md`](voyage-ambient-curve.koplugin/README.md) for the full behavior and notes.
