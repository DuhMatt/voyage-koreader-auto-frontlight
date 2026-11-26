local _ = require("gettext")

return {
    fullname = _("Voyage ambient light controller"),
    description = _([[Set three frontlight levels for bright outdoors, indoor light, and near-dark conditions. Configure sensor boundaries and hysteresis buffers. Override automatic KOReader brightness changes while enabled. ZenOS brightness controls and user brightness gestures enter a manual hold until wake. Restore Kindle native auto brightness when the controller is turned off.]]),
}
