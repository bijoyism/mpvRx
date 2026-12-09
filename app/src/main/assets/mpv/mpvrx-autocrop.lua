-- SPDX-License-Identifier: AGPL-3.0-or-later
-- mpvRx adaptation of mpv's official TOOLS/lua/autocrop.lua.
-- Detects black borders once per video, then applies mpv's native video-crop.
-- Detection is brief and the filter is removed immediately afterwards.

local options = {
    auto_delay = 4,
    detect_seconds = 1,
    detect_limit = "24/255",
    detect_round = 2,
    detect_min_ratio = 0.5,
}

local cropdetect_label = "mpvrx-autocrop-detect"
local timers = { auto_delay = nil, detect_crop = nil }
local hwdec_backup = nil
local enabled = mp.get_property_native("user-data/mpvrx/auto-crop-enabled") == true
local applied_crop_value = nil

local function remove_cropdetect()
    local filters = mp.get_property_native("vf") or {}
    for _, filter in pairs(filters) do
        if filter.label == cropdetect_label then
            mp.command("no-osd vf remove @" .. cropdetect_label)
            return
        end
    end
end

local function restore_hwdec()
    if hwdec_backup ~= nil then
        mp.set_property("hwdec", hwdec_backup)
        hwdec_backup = nil
    end
end

local function cancel_timers()
    for key, timer in pairs(timers) do
        if timer then
            timer:kill()
            timers[key] = nil
        end
    end
end

local function cleanup()
    cancel_timers()
    remove_cropdetect()
    restore_hwdec()
end

local function enough_time(seconds)
    local remaining = mp.get_property_native("playtime-remaining")
    -- Unknown duration is common for streams; still allow a short detection pass.
    return remaining == nil or remaining > seconds + 1
end

local function can_detect(seconds)
    if mp.get_property_native("current-tracks/video/image") ~= false then
        return false
    end
    if not enough_time(seconds) then
        return false
    end
    -- Respect an explicit crop already selected by the user.
    local current_crop = mp.get_property("video-crop", "")
    if current_crop ~= "" then
        mp.msg.verbose("Auto-crop skipped: a video crop is already configured")
        return false
    end
    return true
end

local function apply_detected_crop(metadata)
    if not metadata then
        mp.msg.warn("Auto-crop: cropdetect returned no metadata")
        return
    end

    local width = tonumber(mp.get_property("width"))
    local height = tonumber(mp.get_property("height"))
    local w = tonumber(metadata["lavfi.cropdetect.w"])
    local h = tonumber(metadata["lavfi.cropdetect.h"])
    local x = tonumber(metadata["lavfi.cropdetect.x"])
    local y = tonumber(metadata["lavfi.cropdetect.y"])

    if not width or not height or not w or not h or not x or not y then
        mp.msg.warn("Auto-crop: incomplete cropdetect metadata")
        return
    end

    local effective = x > 0 or y > 0 or w < width or h < height
    local safe_size = w >= width * options.detect_min_ratio
        and h >= height * options.detect_min_ratio
    if not effective or not safe_size then
        mp.msg.verbose("Auto-crop: no safe black-border crop detected")
        return
    end

    applied_crop_value = string.format("%dx%d+%d+%d", w, h, x, y)
    mp.commandv("no-osd", "set", "file-local-options/video-crop", applied_crop_value)
    mp.msg.info("Auto-crop applied: " .. applied_crop_value)
end

local function finish_detection()
    local metadata = mp.get_property_native("vf-metadata/" .. cropdetect_label)
    remove_cropdetect()
    timers.detect_crop = nil
    restore_hwdec()
    apply_detected_crop(metadata)
end

local function detect_crop()
    if not enabled or not can_detect(options.detect_seconds) then
        return
    end

    local hwdec_current = mp.get_property("hwdec-current", "no")
    if hwdec_current:find("-copy$") == nil and hwdec_current ~= "no"
        and hwdec_current ~= "crystalhd" and hwdec_current ~= "rkmpp" then
        hwdec_backup = mp.get_property("hwdec")
        mp.set_property("hwdec", "no")
    end

    local ok = mp.command(string.format(
        "no-osd vf pre @%s:cropdetect=limit=%s:round=%d:reset=0",
        cropdetect_label, options.detect_limit, options.detect_round))
    if not ok then
        restore_hwdec()
        mp.msg.warn("Auto-crop: cropdetect filter could not be added")
        return
    end

    timers.detect_crop = mp.add_timeout(options.detect_seconds, finish_detection)
end

local function on_file_loaded()
    cleanup()
    applied_crop_value = nil
    if not enabled then return end

    local delay = mp.get_property_number("playback-time", 0) < options.auto_delay
    if delay and not enough_time(options.auto_delay + options.detect_seconds) then
        return
    end

    if delay then
        timers.auto_delay = mp.add_timeout(options.auto_delay, function()
            timers.auto_delay = nil
            detect_crop()
        end)
    else
        detect_crop()
    end
end

local function on_enabled_changed(_, value)
    enabled = value == true
    if not enabled then
        cleanup()
        if applied_crop_value ~= nil
            and mp.get_property("video-crop", "") == applied_crop_value then
            mp.command("no-osd set file-local-options/video-crop ''")
        end
        applied_crop_value = nil
    elseif mp.get_property("path") ~= nil and mp.get_property("path") ~= "" then
        on_file_loaded()
    end
end

mp.observe_property("user-data/mpvrx/auto-crop-enabled", "bool", on_enabled_changed)
mp.register_event("file-loaded", on_file_loaded)
mp.register_event("end-file", cleanup)
