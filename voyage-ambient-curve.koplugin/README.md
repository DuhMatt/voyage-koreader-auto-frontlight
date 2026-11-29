# Voyage KOReader Auto Frontlight

A KOReader user plugin for Kindle Voyage. It assigns three configurable frontlight levels to:

- bright outdoors (default level 0/off)
- indoor lighting (default level 12)
- near-dark conditions (default level 6)

Automatic KOReader night mode is enabled by default: it turns on in near-dark conditions and turns off indoors or outdoors. You can change this under **Settings → Voyage KOReader Auto Frontlight → Automatic KOReader night mode**. The hysteresis buffers keep the current night-mode state, and the previous state is restored when the option or controller is disabled.

## Install

1. Exit KOReader and connect the Kindle over USB.
2. Copy the whole `voyage-ambient-curve.koplugin` folder into `koreader/plugins/` on the Kindle.
3. Safely eject the Kindle, start KOReader, and open a book.
4. Open a book, tap the top menu's **Settings** tab, then choose **Voyage KOReader Auto Frontlight**. Set the three levels and choose **Enable controller**.

The controller reads the Voyage `alsLux` sensor value. It is a raw device reading, not a lux value. Default boundaries are: enter near-dark below 2 and leave it above 10; enter bright outdoors above 80 and return to indoor below 50. The 2–10 and 50–80 intervals are hysteresis buffers: the current mode and frontlight level stay unchanged inside them. If KOReader starts while the sensor is in a buffer and there is no previous mode, it holds the current frontlight level until the sensor enters a stable band. All four boundaries can be changed in the plugin menu; they must stay ordered as dark entry < dark exit < indoor upper boundary < bright entry. It checks the sensor twice per second and waits for two consecutive readings in a new stable band before switching. **Check current environment** shows the reading, active mode, and boundaries.

When a band changes, the frontlight moves one level every 0.08 seconds instead of jumping directly to the configured level. This aims to make ordinary changes settle in about two seconds, depending on the brightness difference.

While automatic control is active, KOReader and plugin requests to change the frontlight are brought back to the selected environment level. ZenOS's Controls brightness slider and KOReader frontlight brightness gestures are treated as manual input: their chosen value is left alone, and automatic control pauses until the device suspends and resumes. The frontlight toggle gesture also remains available and pauses automatic control for the same period. Automatic control resumes after wake. The override is removed when the controller is disabled, KOReader suspends, or the reader closes.

When enabled, the plugin saves the current Kindle `flAuto` value and sets it to 0. It keeps native auto brightness disabled while KOReader switches between the file browser and reader, and restores the saved value only when **Disable controller** is selected or KOReader exits. If KOReader is interrupted, the saved state is kept for recovery on the next start.

The plugin refuses to enable if it cannot read the sensor or the native auto-brightness property. The buffer transitions and manual-override-until-wake behavior should be confirmed on the Kindle after updating.
