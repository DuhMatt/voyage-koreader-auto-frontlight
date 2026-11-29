-- Three-band ambient-light controller for Kindle Voyage.

local Device = require("device")

if not (Device:isKindle() and Device:hasFrontlight() and Device:hasLightSensor()) then
    return { disabled = true, }
end

local InfoMessage = require("ui/widget/infomessage")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Notification = require("ui/widget/notification")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Powerd = Device:getPowerDevice()

local SERVICE = "com.lab126.powerd"
local ENABLED_KEY = "voyage_ambient_curve_enabled"
local SAVED_AUTO_KEY = "voyage_ambient_curve_saved_native_auto"
local AUTO_NIGHT_MODE_KEY = "voyage_ambient_curve_auto_night_mode"
local SAVED_NIGHT_MODE_KEY = "voyage_ambient_curve_saved_night_mode"
local OUTDOOR_LEVEL_KEY = "voyage_ambient_curve_outdoor_level"
local INDOOR_LEVEL_KEY = "voyage_ambient_curve_indoor_level"
local NIGHT_LEVEL_KEY = "voyage_ambient_curve_night_level"
local DARK_ENTER_KEY = "voyage_ambient_curve_dark_enter"
local DARK_EXIT_KEY = "voyage_ambient_curve_dark_exit"
local INDOOR_EXIT_KEY = "voyage_ambient_curve_indoor_exit"
local BRIGHT_ENTER_KEY = "voyage_ambient_curve_bright_enter"
local HYSTERESIS_KEY = "voyage_ambient_curve_hysteresis"
local INTERVAL_KEY = "voyage_ambient_curve_interval"
local CONFIG_VERSION_KEY = "voyage_ambient_curve_config_version"
local CONFIG_VERSION = 4

-- The Voyage alsLux value is a raw sensor reading, not lux.
-- Stable bands are separated by two hysteresis regions: 2-10 and 50-80.
local DEFAULT_DARK_ENTER = 2
local DEFAULT_DARK_EXIT = 10
local DEFAULT_INDOOR_EXIT = 50
local DEFAULT_BRIGHT_ENTER = 80
local BOUNDARY_MAX = 255
local POLL_INTERVAL = 0.5
local RAMP_STEP_INTERVAL = 0.08

local MODE_NIGHT = "night"
local MODE_INDOOR = "indoor"
local MODE_OUTDOOR = "outdoor"
local manual_override_for_session = false
local last_stable_mode_for_session = nil

local function validBoundaries(dark_enter, dark_exit, indoor_exit, bright_enter)
    return dark_enter < dark_exit and dark_exit < indoor_exit and indoor_exit < bright_enter
end

local function clamp(value, min_value, max_value)
    return math.max(min_value, math.min(max_value, value))
end

local function readPowerdInt(property)
    local has_lipc, lipc = pcall(require, "liblipclua")
    if not has_lipc or not lipc then return nil end

    local init_ok, handle = pcall(lipc.init, "com.github.koreader.voyageambientcurve")
    if not init_ok or not handle then return nil end

    local read_ok, value = pcall(function()
        return handle:get_int_property(SERVICE, property)
    end)
    pcall(function() handle:close() end)

    if read_ok and type(value) == "number" then
        return value
    end
    return nil
end

local function writePowerdInt(property, value)
    local has_lipc, lipc = pcall(require, "liblipclua")
    if not has_lipc or not lipc then return false end

    local init_ok, handle = pcall(lipc.init, "com.github.koreader.voyageambientcurve")
    if not init_ok or not handle then return false end

    local write_ok = pcall(function()
        handle:set_int_property(SERVICE, property, value)
    end)
    pcall(function() handle:close() end)

    return write_ok and readPowerdInt(property) == value
end

local AmbientCurve = WidgetContainer:extend{
    name = "voyageambientcurve",
}

function AmbientCurve:init()
    self.enabled = G_reader_settings:isTrue(ENABLED_KEY)
    self.auto_night_mode = G_reader_settings:readSetting(AUTO_NIGHT_MODE_KEY)
    if self.auto_night_mode == nil then self.auto_night_mode = true end
    self.manual_override = manual_override_for_session
    self.saved_native_auto = G_reader_settings:readSetting(SAVED_AUTO_KEY)
    self.saved_night_mode = G_reader_settings:readSetting(SAVED_NIGHT_MODE_KEY)

    local config_version = G_reader_settings:readSetting(CONFIG_VERSION_KEY) or 0
    if config_version < CONFIG_VERSION then
        local old_indoor_level = G_reader_settings:readSetting(INDOOR_LEVEL_KEY)
        local old_night_level = G_reader_settings:readSetting(NIGHT_LEVEL_KEY)
        if old_indoor_level == nil or old_indoor_level == 5 then
            G_reader_settings:saveSetting(INDOOR_LEVEL_KEY, 12)
        end
        if old_night_level == nil or old_night_level == 2 then
            G_reader_settings:saveSetting(NIGHT_LEVEL_KEY, 6)
        end
        if G_reader_settings:readSetting(DARK_ENTER_KEY) == nil then
            G_reader_settings:saveSetting(DARK_ENTER_KEY, DEFAULT_DARK_ENTER)
        end
        if G_reader_settings:readSetting(DARK_EXIT_KEY) == nil then
            G_reader_settings:saveSetting(DARK_EXIT_KEY, DEFAULT_DARK_EXIT)
        end
        if G_reader_settings:readSetting(INDOOR_EXIT_KEY) == nil then
            G_reader_settings:saveSetting(INDOOR_EXIT_KEY, DEFAULT_INDOOR_EXIT)
        end
        if G_reader_settings:readSetting(BRIGHT_ENTER_KEY) == nil then
            G_reader_settings:saveSetting(BRIGHT_ENTER_KEY, DEFAULT_BRIGHT_ENTER)
        end
        G_reader_settings:delSetting(HYSTERESIS_KEY)
        G_reader_settings:delSetting(INTERVAL_KEY)
        G_reader_settings:saveSetting(CONFIG_VERSION_KEY, CONFIG_VERSION)
        G_reader_settings:flush()
    end

    local max_level = Powerd.fl_max or 24
    self.outdoor_level = clamp(G_reader_settings:readSetting(OUTDOOR_LEVEL_KEY, 0), 0, max_level)
    self.indoor_level = clamp(G_reader_settings:readSetting(INDOOR_LEVEL_KEY, 12), 0, max_level)
    self.night_level = clamp(G_reader_settings:readSetting(NIGHT_LEVEL_KEY, 6), 0, max_level)

    self.dark_enter = clamp(G_reader_settings:readSetting(DARK_ENTER_KEY, DEFAULT_DARK_ENTER), 0, BOUNDARY_MAX)
    self.dark_exit = clamp(G_reader_settings:readSetting(DARK_EXIT_KEY, DEFAULT_DARK_EXIT), 0, BOUNDARY_MAX)
    self.indoor_exit = clamp(G_reader_settings:readSetting(INDOOR_EXIT_KEY, DEFAULT_INDOOR_EXIT), 0, BOUNDARY_MAX)
    self.bright_enter = clamp(G_reader_settings:readSetting(BRIGHT_ENTER_KEY, DEFAULT_BRIGHT_ENTER), 0, BOUNDARY_MAX)
    if not validBoundaries(self.dark_enter, self.dark_exit, self.indoor_exit, self.bright_enter) then
        self.dark_enter = DEFAULT_DARK_ENTER
        self.dark_exit = DEFAULT_DARK_EXIT
        self.indoor_exit = DEFAULT_INDOOR_EXIT
        self.bright_enter = DEFAULT_BRIGHT_ENTER
        G_reader_settings:saveSetting(DARK_ENTER_KEY, self.dark_enter)
        G_reader_settings:saveSetting(DARK_EXIT_KEY, self.dark_exit)
        G_reader_settings:saveSetting(INDOOR_EXIT_KEY, self.indoor_exit)
        G_reader_settings:saveSetting(BRIGHT_ENTER_KEY, self.bright_enter)
        G_reader_settings:flush()
    end

    self.mode = last_stable_mode_for_session
    self.pending_mode = nil
    self.pending_count = 0
    self.last_lux = nil
    self.hold_level = nil
    self.ramp_target = nil
    self.ramp_callback = nil
    self.override_bypass_depth = 0
    self.override_hooks_active = false
    self.intensity_overrides_installed = false
    self.night_mode_warning_logged = false
    self.powerd_originals = nil
    self.powerd_raw_originals = nil
    self.powerd_hooks = nil
    self.device_listener = nil
    self.device_listener_originals = nil
    self.device_listener_raw_originals = nil
    self.device_listener_hooks = nil

    self.ui.menu:registerToMainMenu(self)

    -- Recover a saved night-mode state if automation was disabled or interrupted.
    if (not self.enabled or not self.auto_night_mode) and self.saved_night_mode ~= nil then
        self:_restoreSavedNightMode()
    end

    if self.enabled then
        self:_resumeSavedMode()
    elseif self.saved_native_auto ~= nil then
        -- Recover a native setting left behind by an interrupted disable.
        if writePowerdInt("flAuto", self.saved_native_auto) then
            self:_clearSavedNativeAuto()
            self:_persist()
        end
    end
end

function AmbientCurve:_persist()
    G_reader_settings:flush()
end

function AmbientCurve:_saveSavedNativeAuto(value)
    self.saved_native_auto = value
    G_reader_settings:saveSetting(SAVED_AUTO_KEY, value)
end

function AmbientCurve:_clearSavedNativeAuto()
    self.saved_native_auto = nil
    G_reader_settings:delSetting(SAVED_AUTO_KEY)
end

function AmbientCurve:_saveSavedNightMode(value)
    self.saved_night_mode = value
    G_reader_settings:saveSetting(SAVED_NIGHT_MODE_KEY, value)
end

function AmbientCurve:_captureNightModeBaseline()
    if type(self.saved_night_mode) == "boolean" then return end
    self:_saveSavedNightMode(G_reader_settings:isTrue("night_mode"))
    G_reader_settings:flush()
end

function AmbientCurve:_setNightMode(enabled)
    enabled = enabled == true
    if G_reader_settings:isTrue("night_mode") == enabled then
        self.night_mode_warning_logged = false
        return true
    end

    local event_ok = pcall(function()
        UIManager:broadcastEvent(Event:new("SetNightMode", enabled))
    end)
    local applied = event_ok and G_reader_settings:isTrue("night_mode") == enabled
    if applied then self.night_mode_warning_logged = false end
    return applied
end

function AmbientCurve:_warnNightModeFailure(message)
    if self.night_mode_warning_logged then return end
    self.night_mode_warning_logged = true
    logger.warn(message)
end

function AmbientCurve:_restoreSavedNightMode()
    if type(self.saved_night_mode) ~= "boolean" then return true end

    local restored = self:_setNightMode(self.saved_night_mode)
    if restored then
        self.saved_night_mode = nil
        G_reader_settings:delSetting(SAVED_NIGHT_MODE_KEY)
        G_reader_settings:flush()
    else
        self:_warnNightModeFailure("Voyage ambient controller: could not restore KOReader night mode")
    end
    return restored
end

function AmbientCurve:_applyNightModeForMode(mode)
    if not self.enabled or not self.auto_night_mode or mode == nil then return true end

    self:_captureNightModeBaseline()
    local desired = mode == MODE_NIGHT
    if self:_setNightMode(desired) then return true end

    self:_warnNightModeFailure("Voyage ambient controller: could not set KOReader night mode")
    return false
end

function AmbientCurve:_setAutoNightMode(enabled, touchmenu_instance)
    enabled = enabled == true
    if self.auto_night_mode == enabled then return end

    self.auto_night_mode = enabled
    G_reader_settings:saveSetting(AUTO_NIGHT_MODE_KEY, enabled)
    G_reader_settings:flush()

    if enabled then
        if self.enabled then
            self:_captureNightModeBaseline()
            if self.mode ~= nil then
                self:_applyNightModeForMode(self.mode)
            end
        end
    elseif not self:_restoreSavedNightMode() then
        self:_notify(_("Auto night mode is off, but KOReader night mode could not be restored yet."))
    end

    if touchmenu_instance then touchmenu_instance:updateItems() end
end

function AmbientCurve:_notify(text)
    Notification:notify(text)
end

function AmbientCurve:_withOverrideBypass(callback, ...)
    local previous_depth = self.override_bypass_depth or 0
    self.override_bypass_depth = previous_depth + 1
    local ok, result = pcall(callback, ...)
    self.override_bypass_depth = previous_depth
    if not ok then error(result) end
    return result
end

function AmbientCurve:_shouldEnforceIntensity()
    return self.enabled and not self.manual_override and self.override_hooks_active
        and (self.mode ~= nil or self.hold_level ~= nil)
        and (self.override_bypass_depth or 0) == 0
end

function AmbientCurve:_isZenOSBrightnessSliderCall()
    if type(debug) ~= "table" or type(debug.getinfo) ~= "function" then return false end
    -- ZenOS calls PowerD directly from this module, so identify that user control by its caller.
    for level = 2, 14 do
        local info = debug.getinfo(level, "S")
        if not info then break end
        local source = (info.source or ""):gsub("\\", "/")
        if source:match("modules/menu/patches/brightness_slider%.lua$") then
            return true
        end
    end
    return false
end

function AmbientCurve:_pauseForManualBrightness()
    if not self.enabled or self.manual_override then return end
    self.manual_override = true
    manual_override_for_session = true
    UIManager:unschedule(self.poll)
    self:_stopRamp()
end

function AmbientCurve:_levelForMode(mode)
    if mode == MODE_OUTDOOR then
        return self.outdoor_level
    elseif mode == MODE_INDOOR then
        return self.indoor_level
    end
    return self.night_level
end

function AmbientCurve:_targetLevel()
    if self.mode ~= nil then
        return self:_levelForMode(self.mode)
    end
    return self.hold_level
end

function AmbientCurve:_installIntensityOverrides()
    if self.intensity_overrides_installed then return end

    local controller = self
    self.powerd_originals = {
        setIntensity = Powerd.setIntensity,
        turnOnFrontlight = Powerd.turnOnFrontlight,
        turnOffFrontlight = Powerd.turnOffFrontlight,
    }
    self.powerd_raw_originals = {
        setIntensity = rawget(Powerd, "setIntensity"),
        turnOnFrontlight = rawget(Powerd, "turnOnFrontlight"),
        turnOffFrontlight = rawget(Powerd, "turnOffFrontlight"),
    }
    self.powerd_hooks = {}
    local original_set_intensity = self.powerd_originals.setIntensity
    local original_turn_on = self.powerd_originals.turnOnFrontlight
    local original_turn_off = self.powerd_originals.turnOffFrontlight

    local function enforceMode(powerd)
        if controller:_shouldEnforceIntensity() then
            local target = controller:_targetLevel()
            if target ~= nil then
                controller:_startRamp(target)
                return true
            end
        end
        return false
    end

    self.powerd_hooks.setIntensity = function(powerd, intensity, ...)
        if controller.enabled and not controller.manual_override and controller.override_hooks_active
                and (controller.override_bypass_depth or 0) == 0
                and controller:_isZenOSBrightnessSliderCall() then
            controller:_pauseForManualBrightness()
            return original_set_intensity(powerd, intensity, ...)
        end
        if enforceMode(powerd) then return true end
        return original_set_intensity(powerd, intensity, ...)
    end
    self.powerd_hooks.turnOnFrontlight = function(powerd, done_callback)
        if controller.enabled and not controller.manual_override and controller.override_hooks_active
                and (controller.override_bypass_depth or 0) == 0
                and controller:_isZenOSBrightnessSliderCall() then
            controller:_pauseForManualBrightness()
            return original_turn_on(powerd, done_callback)
        end
        if controller:_shouldEnforceIntensity() then
            controller:_startRamp(controller:_levelForMode(controller.mode), done_callback)
            return true
        end
        return original_turn_on(powerd, done_callback)
    end
    self.powerd_hooks.turnOffFrontlight = function(powerd, done_callback)
        if controller.enabled and not controller.manual_override and controller.override_hooks_active
                and (controller.override_bypass_depth or 0) == 0
                and controller:_isZenOSBrightnessSliderCall() then
            controller:_pauseForManualBrightness()
            return original_turn_off(powerd, done_callback)
        end
        if controller:_shouldEnforceIntensity() then
            controller:_startRamp(controller:_levelForMode(controller.mode), done_callback)
            return true
        end
        return original_turn_off(powerd, done_callback)
    end

    Powerd.setIntensity = self.powerd_hooks.setIntensity
    Powerd.turnOnFrontlight = self.powerd_hooks.turnOnFrontlight
    Powerd.turnOffFrontlight = self.powerd_hooks.turnOffFrontlight

    local has_listener, DeviceListener = pcall(require, "device/devicelistener")
    if has_listener and DeviceListener then
        self.device_listener = DeviceListener
        self.device_listener_originals = {
            onToggleFrontlight = DeviceListener.onToggleFrontlight,
            onSetFlIntensity = DeviceListener.onSetFlIntensity,
        }
        self.device_listener_raw_originals = {
            onToggleFrontlight = rawget(DeviceListener, "onToggleFrontlight"),
            onSetFlIntensity = rawget(DeviceListener, "onSetFlIntensity"),
        }
        self.device_listener_hooks = {}

        local original_toggle = self.device_listener_originals.onToggleFrontlight
        if original_toggle then
            self.device_listener_hooks.onToggleFrontlight = function(listener, ...)
                controller:_pauseForManualBrightness()
                return controller:_withOverrideBypass(original_toggle, listener, ...)
            end
            DeviceListener.onToggleFrontlight = self.device_listener_hooks.onToggleFrontlight
        end

        local original_set_fl_intensity = self.device_listener_originals.onSetFlIntensity
        if original_set_fl_intensity then
            self.device_listener_hooks.onSetFlIntensity = function(listener, intensity, ...)
                controller:_pauseForManualBrightness()
                return controller:_withOverrideBypass(original_set_fl_intensity, listener, intensity, ...)
            end
            DeviceListener.onSetFlIntensity = self.device_listener_hooks.onSetFlIntensity
        end
    else
        logger.warn("Voyage ambient controller: could not hook DeviceListener frontlight toggle gestures")
    end

    self.override_hooks_active = true
    self.intensity_overrides_installed = true
end

function AmbientCurve:_removeIntensityOverrides()
    if not self.intensity_overrides_installed then return end
    self.override_hooks_active = false

    if self.powerd_originals and self.powerd_hooks then
        for method, hook in pairs(self.powerd_hooks) do
            if Powerd[method] == hook then
                Powerd[method] = self.powerd_raw_originals[method]
            end
        end
    end

    if self.device_listener and self.device_listener_originals and self.device_listener_hooks then
        for method, hook in pairs(self.device_listener_hooks) do
            if self.device_listener[method] == hook then
                self.device_listener[method] = self.device_listener_raw_originals[method]
            end
        end
    end

    self.powerd_originals = nil
    self.powerd_raw_originals = nil
    self.powerd_hooks = nil
    self.device_listener = nil
    self.device_listener_originals = nil
    self.device_listener_raw_originals = nil
    self.device_listener_hooks = nil
    self.intensity_overrides_installed = false
end

function AmbientCurve:_resumeSavedMode()
    if type(self.saved_native_auto) ~= "number" then
        self.saved_native_auto = readPowerdInt("flAuto")
        if self.saved_native_auto == nil then
            self.enabled = false
            G_reader_settings:saveSetting(ENABLED_KEY, false)
            self:_persist()
            self:_notify(_("Voyage ambient control could not read Kindle auto-brightness state."))
            return
        end
        self:_saveSavedNativeAuto(self.saved_native_auto)
        G_reader_settings:saveSetting(ENABLED_KEY, true)
        self:_persist()
    end

    if not writePowerdInt("flAuto", 0) then
        self:_deactivateAfterFailure()
        return
    end

    if self.auto_night_mode then
        self:_captureNightModeBaseline()
    end

    if self.manual_override then
        return
    end

    if self.mode == nil and self.hold_level == nil then
        self.hold_level = self:_currentFrontlightLevel()
    end
    self:_installIntensityOverrides()
    local lux = readPowerdInt("alsLux")
    if lux ~= nil then self:_primePoll(lux) end
    self:_schedulePoll(POLL_INTERVAL)
end

function AmbientCurve:_deactivateAfterFailure()
    UIManager:unschedule(self.poll)
    self:_stopRamp()
    self:_removeIntensityOverrides()
    self.manual_override = false
    manual_override_for_session = false
    last_stable_mode_for_session = nil
    self.hold_level = nil
    local restored = true
    if type(self.saved_native_auto) == "number" then
        restored = writePowerdInt("flAuto", self.saved_native_auto)
    end
    self.enabled = false
    G_reader_settings:saveSetting(ENABLED_KEY, false)
    self:_restoreSavedNightMode()
    if restored then
        self:_clearSavedNativeAuto()
    end
    self:_persist()
    self:_notify(_("Voyage ambient control stopped because Kindle auto brightness could not be changed."))
end

function AmbientCurve:enable()
    if self.enabled then return true end

    local lux = readPowerdInt("alsLux")
    if lux == nil then
        self:_notify(_("Could not read the Voyage ambient-light sensor."))
        return false
    end

    local original_auto = readPowerdInt("flAuto")
    if original_auto == nil then
        self:_notify(_("Could not read Kindle native auto-brightness state; controller was not enabled."))
        return false
    end

    if self.auto_night_mode then
        self:_captureNightModeBaseline()
    end

    -- Save and flush before changing powerd so a KOReader crash can recover the old state.
    self:_saveSavedNativeAuto(original_auto)
    self.enabled = true
    G_reader_settings:saveSetting(ENABLED_KEY, true)
    self:_persist()

    if not writePowerdInt("flAuto", 0) then
        self.enabled = false
        G_reader_settings:saveSetting(ENABLED_KEY, false)
        if writePowerdInt("flAuto", original_auto) then
            self:_clearSavedNativeAuto()
        end
        self:_restoreSavedNightMode()
        self:_persist()
        self:_notify(_("Kindle native auto brightness could not be disabled; controller was not enabled."))
        return false
    end

    self:_installIntensityOverrides()
    self.mode = nil
    last_stable_mode_for_session = nil
    self.hold_level = self:_currentFrontlightLevel()
    self:_primePoll(lux)
    self:_schedulePoll(POLL_INTERVAL)
    self:_notify(_("Voyage ambient control enabled; Kindle native auto brightness is off."))
    return true
end

function AmbientCurve:disable()
    if not self.enabled and self.saved_native_auto == nil and self.saved_night_mode == nil then return true end

    UIManager:unschedule(self.poll)
    self:_stopRamp()
    self:_removeIntensityOverrides()
    self.manual_override = false
    manual_override_for_session = false
    last_stable_mode_for_session = nil
    self.hold_level = nil
    local restored = true
    if type(self.saved_native_auto) == "number" then
        restored = writePowerdInt("flAuto", self.saved_native_auto)
    end

    self.enabled = false
    G_reader_settings:saveSetting(ENABLED_KEY, false)
    local night_restored = self:_restoreSavedNightMode()
    if restored then
        self:_clearSavedNativeAuto()
    end
    self:_persist()

    if restored and night_restored then
        self:_notify(_("Voyage ambient control disabled; saved Kindle auto-brightness and KOReader night-mode states restored."))
    elseif restored then
        self:_notify(_("Kindle auto brightness was restored, but KOReader night mode could not be restored yet."))
    else
        self:_notify(_("Controller is off, but Kindle native auto brightness could not be restored. It will be retried on the next KOReader start."))
    end
    return restored and night_restored
end

function AmbientCurve:toggle()
    if self.enabled then
        self:disable()
    else
        self:enable()
    end
end

function AmbientCurve:_schedulePoll(seconds)
    UIManager:unschedule(self.poll)
    if self.enabled then
        UIManager:scheduleIn(seconds or POLL_INTERVAL, self.poll, self)
    end
end

function AmbientCurve:_classify(lux, current_mode)
    if (lux >= self.dark_enter and lux <= self.dark_exit)
            or (lux >= self.indoor_exit and lux <= self.bright_enter) then
        return current_mode
    end

    -- Buffer readings always preserve the current mode, even when crossing
    -- directly from dark to bright or vice versa.
    if lux < self.dark_enter then return MODE_NIGHT end
    if lux > self.bright_enter then return MODE_OUTDOOR end
    return MODE_INDOOR
end

function AmbientCurve:_currentFrontlightLevel()
    local ok, current = pcall(function()
        if Powerd:isFrontlightOff() then return 0 end
        return Powerd:frontlightIntensity()
    end)
    if ok and type(current) == "number" then
        return clamp(current, 0, Powerd.fl_max or 24)
    end
    return nil
end

function AmbientCurve:_primePoll(lux)
    local candidate = self:_classify(lux, self.mode)
    self.last_lux = lux
    self.pending_mode = candidate
    self.pending_count = candidate and 1 or 0
    if self.mode == nil and self.hold_level == nil then
        self.hold_level = self:_currentFrontlightLevel()
    end
end

function AmbientCurve:_stopRamp()
    UIManager:unschedule(self.ramp)
    self.ramp_target = nil
    self.ramp_callback = nil
end

function AmbientCurve:_finishRamp()
    self.ramp_target = nil
    local callback = self.ramp_callback
    self.ramp_callback = nil
    if callback then
        local callback_ok = pcall(callback)
        if not callback_ok then
            logger.warn("Voyage ambient controller: ramp completion callback failed")
        end
    end
end

function AmbientCurve:_startRamp(target, done_callback)
    UIManager:unschedule(self.ramp)
    self.ramp_target = target
    if done_callback then
        self.ramp_callback = done_callback
    end
    self:ramp()
end

function AmbientCurve:ramp()
    if not self.enabled or self.ramp_target == nil then return end

    local target = self.ramp_target
    local read_ok, current = pcall(function()
        if Powerd:isFrontlightOff() then return 0 end
        return Powerd:frontlightIntensity()
    end)
    if not read_ok or type(current) ~= "number" then
        logger.warn("Voyage ambient controller: failed to read frontlight intensity during ramp")
        self:_finishRamp()
        return
    end

    if current == target then
        self:_finishRamp()
        return
    end

    local next_level = current + (target > current and 1 or -1)
    local set_ok = pcall(function()
        self:_withOverrideBypass(Powerd.setIntensity, Powerd, next_level)
    end)
    if not set_ok then
        logger.warn("Voyage ambient controller: failed to set frontlight intensity during ramp")
        self:_finishRamp()
        return
    end

    if next_level == target then
        self:_finishRamp()
    else
        UIManager:scheduleIn(RAMP_STEP_INTERVAL, self.ramp, self)
    end
end

function AmbientCurve:_applyMode(mode)
    self:_applyNightModeForMode(mode)
    self:_startRamp(self:_levelForMode(mode))
end

function AmbientCurve:poll()
    if not self.enabled then return end

    local lux = readPowerdInt("alsLux")
    if lux ~= nil then
        self.last_lux = lux
        local candidate = self:_classify(lux, self.mode)
        if candidate == nil then
            self.pending_mode = nil
            self.pending_count = 0
            if self.mode == nil and self.hold_level == nil then
                self.hold_level = self:_currentFrontlightLevel()
            end
        else
            if candidate == self.pending_mode then
                self.pending_count = self.pending_count + 1
            else
                self.pending_mode = candidate
                self.pending_count = 1
            end

            -- Require two consecutive readings in a new stable band before changing brightness.
            if self.pending_count >= 2 and candidate ~= self.mode then
                self.mode = candidate
                self.hold_level = nil
                last_stable_mode_for_session = candidate
                self:_applyMode(candidate)
            end
        end
    end

    -- Keep KOReader night mode aligned with the current stable ambient band.
    -- Hysteresis buffers retain self.mode, so they retain the corresponding night mode too.
    if not self.auto_night_mode and self.saved_night_mode ~= nil then
        self:_restoreSavedNightMode()
    elseif self.mode ~= nil then
        self:_applyNightModeForMode(self.mode)
    end

    self:_schedulePoll(POLL_INTERVAL)
end

function AmbientCurve:onSuspend()
    UIManager:unschedule(self.poll)
    self:_stopRamp()
    self:_removeIntensityOverrides()
end

function AmbientCurve:onResume()
    if self.enabled then
        if not writePowerdInt("flAuto", 0) then
            self:_deactivateAfterFailure()
            return
        end
        self.manual_override = false
        manual_override_for_session = false
        self:_installIntensityOverrides()
        self.pending_mode = nil
        self.pending_count = 0
        self.mode = nil
        last_stable_mode_for_session = nil
        self.hold_level = self:_currentFrontlightLevel()
        local lux = readPowerdInt("alsLux")
        if lux ~= nil then self:_primePoll(lux) end
        self:_schedulePoll(POLL_INTERVAL)
    end
end

function AmbientCurve:onExit()
    UIManager:unschedule(self.poll)
    self:_stopRamp()
    self:_removeIntensityOverrides()
    -- Restore while KOReader exits; keep the saved value so an autostarted KOReader
    -- can disable native auto brightness again as soon as it starts.
    if self.enabled and type(self.saved_native_auto) == "number" then
        if not writePowerdInt("flAuto", self.saved_native_auto) then
            logger.warn("Voyage ambient controller: failed to restore native auto brightness on exit")
        end
    end
end

function AmbientCurve:onCloseWidget()
    UIManager:unschedule(self.poll)
    self:_stopRamp()
    self:_removeIntensityOverrides()
    -- KOReader finalizes and reloads plugins when switching between FileManager
    -- and ReaderUI. Keep native auto brightness disabled across that transition;
    -- restore it only when the controller is disabled or KOReader actually exits.
end

function AmbientCurve:stopPlugin()
    -- Plugin management calls this when the plugin is disabled at runtime.
    self:disable()
    return true
end

function AmbientCurve:_showSpin(title, info, value, min_value, max_value, callback)
    UIManager:show(SpinWidget:new{
        title_text = title,
        info_text = info,
        value = value,
        default_value = value,
        value_min = min_value,
        value_max = max_value,
        value_step = 1,
        value_hold_step = 10,
        precision = "%1d",
        ok_always_enabled = true,
        callback = function(spin)
            if spin then callback(spin.value) end
        end,
    })
end

function AmbientCurve:_setLevel(mode, level, touchmenu_instance)
    level = clamp(level, 0, Powerd.fl_max or 24)
    if mode == MODE_OUTDOOR then
        self.outdoor_level = level
        G_reader_settings:saveSetting(OUTDOOR_LEVEL_KEY, level)
    elseif mode == MODE_INDOOR then
        self.indoor_level = level
        G_reader_settings:saveSetting(INDOOR_LEVEL_KEY, level)
    else
        self.night_level = level
        G_reader_settings:saveSetting(NIGHT_LEVEL_KEY, level)
    end
    self:_persist()
    if self.enabled and self.mode == mode then
        self:_applyMode(mode)
    end
    if touchmenu_instance then touchmenu_instance:updateItems() end
end

function AmbientCurve:_setBoundary(name, value, touchmenu_instance)
    local values = {
        dark_enter = self.dark_enter,
        dark_exit = self.dark_exit,
        indoor_exit = self.indoor_exit,
        bright_enter = self.bright_enter,
    }
    values[name] = math.floor(clamp(value, 0, BOUNDARY_MAX))
    if not validBoundaries(values.dark_enter, values.dark_exit, values.indoor_exit, values.bright_enter) then
        self:_notify(_("Keep boundaries ordered: dark entry < dark exit < indoor upper boundary < bright entry."))
        return false
    end

    local settings_keys = {
        dark_enter = DARK_ENTER_KEY,
        dark_exit = DARK_EXIT_KEY,
        indoor_exit = INDOOR_EXIT_KEY,
        bright_enter = BRIGHT_ENTER_KEY,
    }
    self[name] = values[name]
    G_reader_settings:saveSetting(settings_keys[name], values[name])
    G_reader_settings:flush()
    self.pending_mode = nil
    self.pending_count = 0
    if touchmenu_instance then touchmenu_instance:updateItems() end
    return true
end

function AmbientCurve:_showSensorInfo()
    local lux = readPowerdInt("alsLux")
    local native_auto = readPowerdInt("flAuto")
    local text
    if lux == nil then
        text = _("Ambient-light sensor reading is unavailable.")
    else
        local mode = self:_classify(lux, self.mode)
        local labels = {
            [MODE_NIGHT] = _("near-dark"),
            [MODE_INDOOR] = _("indoor"),
            [MODE_OUTDOOR] = _("bright outdoors"),
        }
        local in_buffer = (lux >= self.dark_enter and lux <= self.dark_exit)
            or (lux >= self.indoor_exit and lux <= self.bright_enter)
        local environment
        if mode == nil then
            environment = _("transition buffer; keeping current brightness")
        elseif in_buffer then
            environment = T(_("transition buffer; holding %1"), labels[mode])
        else
            environment = labels[mode]
        end
        text = T(_("Sensor reading: %1 (raw) | Environment: %2 | Dark: enter < %3, leave > %4 | Bright: enter > %5, leave < %6 | Native auto: %7"),
            lux, environment, self.dark_enter, self.dark_exit, self.bright_enter, self.indoor_exit,
            native_auto == nil and _("unavailable") or tostring(native_auto))
    end
    UIManager:show(InfoMessage:new{ text = text })
end

function AmbientCurve:addToMainMenu(menu_items)
    menu_items.voyageambientcurve = {
        text = _("Voyage KOReader Auto Frontlight"),
        sorting_hint = "setting",
        checked_func = function() return self.enabled end,
        sub_item_table = {
            {
                text_func = function()
                    return self.enabled and _("Disable controller") or _("Enable controller")
                end,
                checked_func = function() return self.enabled end,
                callback = function(touchmenu_instance)
                    self:toggle()
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Automatic KOReader night mode: %1"),
                        self.auto_night_mode and _("on") or _("off"))
                end,
                checked_func = function() return self.auto_night_mode end,
                help_text = _("Turn KOReader night mode on in near-dark conditions and off in indoor or bright outdoor conditions. The previous night-mode state is restored when this option or the controller is disabled."),
                callback = function(touchmenu_instance)
                    self:_setAutoNightMode(not self.auto_night_mode, touchmenu_instance)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Bright outdoors frontlight: %1"), self.outdoor_level)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Bright outdoors frontlight"), _("Choose the frontlight level for bright outdoor conditions."),
                        self.outdoor_level, 0, Powerd.fl_max or 24,
                        function(value) self:_setLevel(MODE_OUTDOOR, value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Indoor frontlight: %1"), self.indoor_level)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Indoor frontlight"), _("Choose the frontlight level for normal indoor lighting."),
                        self.indoor_level, 0, Powerd.fl_max or 24,
                        function(value) self:_setLevel(MODE_INDOOR, value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Near-dark frontlight: %1"), self.night_level)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Near-dark frontlight"), _("Choose the frontlight level for a nearly dark room."),
                        self.night_level, 0, Powerd.fl_max or 24,
                        function(value) self:_setLevel(MODE_NIGHT, value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Near-dark entry boundary: < %1"), self.dark_enter)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Near-dark entry boundary"),
                        _("Enter near-dark below this raw Voyage sensor reading. Keep it lower than the dark-exit boundary."),
                        self.dark_enter, 0, BOUNDARY_MAX,
                        function(value) self:_setBoundary("dark_enter", value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Near-dark exit boundary: > %1"), self.dark_exit)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Near-dark exit boundary"),
                        _("Leave near-dark above this raw Voyage sensor reading. Values between the dark-entry and dark-exit boundaries hold the current mode."),
                        self.dark_exit, 0, BOUNDARY_MAX,
                        function(value) self:_setBoundary("dark_exit", value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Indoor upper boundary: < %1"), self.indoor_exit)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Indoor upper boundary"),
                        _("When coming from bright outdoors, return to indoor below this raw reading. The interval up to the bright-entry boundary holds the current mode."),
                        self.indoor_exit, 0, BOUNDARY_MAX,
                        function(value) self:_setBoundary("indoor_exit", value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return T(_("Bright outdoor entry boundary: > %1"), self.bright_enter)
                end,
                callback = function(touchmenu_instance)
                    self:_showSpin(_("Bright outdoor entry boundary"),
                        _("Enter bright outdoors above this raw Voyage sensor reading. Keep it higher than the indoor upper boundary."),
                        self.bright_enter, 0, BOUNDARY_MAX,
                        function(value) self:_setBoundary("bright_enter", value, touchmenu_instance) end)
                end,
                keep_menu_open = true,
            },
            {
                text = _("Check current environment"),
                callback = function() self:_showSensorInfo() end,
                keep_menu_open = true,
            },
        },
    }
end

return AmbientCurve
