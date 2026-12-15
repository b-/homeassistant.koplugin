-- Behaviour tests for main.lua: the grid, the lamp popover (opened through main), the screen warmth sync,
-- actions and config handling. Stubbed KOReader and a recording API (tests/harness.lua).
-- Run from the repository root: lua5.1 tests/main_test.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/harness.lua")
local Panel = require("homeassistant_panel")
local dir = "."

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. name .. (detail and (" -- " .. detail) or ""))
    end
end

local GROUPED = [[
return {
    show_setup_hint = false,
    host = "ha.example.invalid", port = 8123, https = false, token = "T",
    columns = 2,
    entities = {
        { label = "Ceiling", group = "Living room", target = "light.ceiling",
          brightness_levels = { 25, 50, 100 } },
        { label = "Bright living room", group = "Living room", action = "scene.turn_on",
          target = "scene.bright_living_room" },
        { label = "Desk lamp", group = "Office", target = "light.desk", lamp = true },
        { label = "Play Jazz", action = "media_player.play_media", target = "media_player.sonos",
          data = { media_content_type = "music", media_content_id = "x" } },
    },
}
]]

-- Ceiling lamp: dimmable and colour-temperature capable, currently at full brightness and 6535 K
local CEILING_ON = {
    state = "on",
    attributes = {
        brightness = 255, color_temp_kelvin = 6535, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535,
        supported_color_modes = { "color_temp" },
    },
}
-- Brightness-only lamp (the industrial lamp)
local BRIGHTNESS_ONLY_OFF = {
    state = "off",
    attributes = { supported_color_modes = { "brightness" } },
}

local function load_with(config_text)
    H.write_config(config_text)
    return H.load(dir)
end

local function last_info(rec)
    local last = rec.infos[#rec.infos]
    return last and last.text
end

local function write_file(path, text, mode)
    local f = assert(io.open(path, mode or "w"))
    f:write(text)
    f:close()
end

-- Opens the Ceiling lamp from the grid, with the given state returned by Home Assistant.
-- Returns the grid and the popover (the lamp dialog shown last).
local function open_ceiling(rec, plugin, state)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.state_value = state or CEILING_ON
    rec.api_calls = {}
    H.find_button(grid, "Ceiling").callback()
    return grid, H.last_shown(rec)
end

-- Ticks or unticks the warmth checkbox the way KOReader does: it flips `checked`, then calls back
local function tick(dialog, on)
    local box = H.find_widget(dialog, "CheckButton")
    box.checked = on
    box.callback()
end

-- The most recently queued function with this delay (the poll is 1 s, a reconnect is 5 s)
local function scheduled_with_delay(rec, delay)
    local found
    for _, s in ipairs(rec.scheduled) do
        if s.delay == delay then found = s end
    end
    return found
end

-- 1. Grid: groups become sections, ungrouped entries trail, rows are equal length ------------------------
do
    local plugin, rec = load_with(GROUPED)
    check("grouped: config is grouped", plugin.grouped == true)
    check("grouped: columns is 2", plugin.grid_columns == 2)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    check("grid: a dialog is shown", grid ~= nil)
    check("grid: width_factor is 0.9", grid.width_factor == 0.9)
    check("grid: first row is the Living room header", grid.buttons[1][1].text == "Living room"
        and grid.buttons[1][1].font_bold == true)
    check("grid: header has a callback (ButtonTable needs one)", type(grid.buttons[1][1].callback) == "function")
    check("grid: Living room tiles in one row", #grid.buttons[2] == 2)
    check("grid: tile ids are set for anchoring", grid.buttons[2][1].id ~= nil and grid.buttons[2][1].text == "Ceiling")
    check("grid: Office header", grid.buttons[3][1].text == "Office")
    check("grid: Office row padded with a disabled filler",
        grid.buttons[4][1].text == "Desk lamp" and grid.buttons[4][2].text == "" and grid.buttons[4][2].enabled == false)
    check("grid: trailing section has no header row", grid.buttons[5][1].text == "Play Jazz")
    check("grid: trailing row is padded", grid.buttons[5][2].text == "" and grid.buttons[5][2].enabled == false)
    local same = true
    for _, row in ipairs(grid.buttons) do
        if #row ~= 2 and #row ~= 1 then same = false end
    end
    check("grid: rows are one header cell or two tile cells", same)
end

-- 2. Lamp tile: reads the state in the background, opens the popover, keeps the grid open ----------------
do
    local plugin, rec = load_with(GROUPED)
    local grid, dialog = open_ceiling(rec, plugin)
    check("lamp: state is read for the lamp", #rec.api_calls == 1 and rec.api_calls[1].kind == "getState"
        and rec.api_calls[1].entity_id == "light.ceiling")
    check("lamp: state read runs in the background with a message",
        rec.trap_texts[1] ~= nil and rec.trap_texts[1]:find("Ceiling", 1, true) ~= nil)
    check("lamp: the popover is a lamp dialog, not a button list", dialog ~= grid and dialog._rows ~= nil)
    check("lamp: grid was not closed", #rec.closed == 0)
    check("lamp: status says On", dialog._status_text.text == "On")
    check("lamp: brightness row reads 100 %", dialog._rows[1].value_text.text == "100 %")
    check("lamp: colour row reads 6535 K", dialog._rows[2].value_text.text == "6535 K")
    check("lamp: Off button is present", H.find_button(H.find_widget(dialog, "ButtonTable"), "Off") ~= nil)
end

-- 3. The warmth checkbox only appears with natural light and a colour-temperature lamp -------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = false
    local _, dialog = open_ceiling(rec, plugin)
    check("checkbox: hidden without natural light", H.find_widget(dialog, "CheckButton") == nil)
end
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin, BRIGHTNESS_ONLY_OFF)
    check("checkbox: hidden for a lamp without colour temperature", H.find_widget(dialog, "CheckButton") == nil)
end

-- 4. Ticking the checkbox starts the sync: a child process, the current colour applied, a poll -----------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    local box = H.find_widget(dialog, "CheckButton")
    check("sync: checkbox shown with natural light and colour", box ~= nil)
    check("sync: checkbox starts unticked", box ~= nil and box.checked == false)
    tick(dialog, true)
    check("sync: one child process started", #rec.forks == 1 and type(rec.forks[1]) == "function")
    check("sync: the lamp's 6535 K is applied straight away as warmth 0",
        #rec.warmth == 1 and rec.warmth[1] == 0, table.concat(rec.warmth, ","))
    check("sync: poll scheduled 1 s ahead", scheduled_with_delay(rec, 1) ~= nil)
    check("sync: active for this lamp", plugin.warmth_sync ~= nil and plugin.warmth_sync.pid == 4242)
    check("sync: message names the lamp", last_info(rec) == "Screen warmth follows Ceiling", tostring(last_info(rec)))
    tick(dialog, false)
end

-- 5. A colour line from the child sets the screen warmth on the next poll --------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    tick(dialog, true)
    local path = plugin.warmth_sync.out_path
    write_file(path, "R\nK 3000 2702 6535\n")
    scheduled_with_delay(rec, 1).fn()
    check("sync: a colour line sets warmth 92", rec.warmth[#rec.warmth] == 92, tostring(rec.warmth[#rec.warmth]))
    check("sync: polling continues", #rec.scheduled >= 2)
    tick(dialog, false)
end

-- 6. Unticking stops the child, removes its output file, and says so -----------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    tick(dialog, true)
    local path = plugin.warmth_sync.out_path
    tick(dialog, false)
    check("untick: child terminated", rec.terminated[1] == 4242)
    check("untick: sync cleared", plugin.warmth_sync == nil)
    check("untick: output file removed", io.open(path, "r") == nil)
    check("untick: message", last_info(rec) == "Screen warmth no longer follows the lamp", tostring(last_info(rec)))
end

-- 7. The checkbox reflects the sync for this lamp; one lamp is followed at a time -------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    tick(dialog, true)
    local path = plugin.warmth_sync.out_path

    plugin:showLampDialog({ label = "Ceiling", target = "light.ceiling", lamp = true }, Panel.lampCapabilities(CEILING_ON))
    local reopened = H.last_shown(rec)
    check("reopen: checkbox is ticked while this lamp is followed",
        H.find_widget(reopened, "CheckButton").checked == true)

    plugin:showLampDialog({ label = "Desk lamp", target = "light.desk", lamp = true }, Panel.lampCapabilities(CEILING_ON))
    local desk = H.last_shown(rec)
    check("other lamp: checkbox is unticked", H.find_widget(desk, "CheckButton").checked == false)
    tick(desk, true)
    check("other lamp: the first lamp's child is stopped", rec.terminated[1] == 4242)
    check("other lamp: the sync now follows light.desk",
        plugin.warmth_sync ~= nil and plugin.warmth_sync.deps.entity_id == "light.desk")
    tick(desk, false)
    os.remove(path)
end

-- 8. The token is rejected: the sync stops and says why --------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    tick(dialog, true)
    local path = plugin.warmth_sync.out_path
    write_file(path, "E auth invalid_auth\n")
    rec.child_done = true
    scheduled_with_delay(rec, 1).fn()
    check("auth: sync stops", plugin.warmth_sync == nil)
    check("auth: message says the token was rejected",
        last_info(rec) == "Home Assistant rejected the access token", tostring(last_info(rec)))
    check("auth: output file removed", io.open(path, "r") == nil)
end

-- 9. The child drops: a new child is started after 5 s ----------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    tick(dialog, true)
    local path = plugin.warmth_sync.out_path
    write_file(path, "R\n")
    rec.child_done = true
    scheduled_with_delay(rec, 1).fn()
    check("reconnect: retry queued 5 s ahead", scheduled_with_delay(rec, 5) ~= nil)
    rec.child_done = false
    scheduled_with_delay(rec, 5).fn()
    check("reconnect: a new child is started", #rec.forks == 2)
    check("reconnect: the sync stays on", plugin.warmth_sync ~= nil and plugin.warmth_sync.pid == 4242)
    tick(dialog, false)
end

-- 10. A failed state read shows the error and opens no popover ---------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.api_error = "connection refused"
    rec.state_value = nil
    local shown_before = #rec.shown
    H.find_button(grid, "Ceiling").callback()
    check("state error: an error message is shown", #rec.infos == 1
        and rec.infos[1].text:find("connection refused", 1, true) ~= nil)
    check("state error: only the message was shown, no lamp popover",
        #rec.shown == shown_before + 1 and H.last_shown(rec)._rows == nil)
    rec.api_error = nil
end

-- 11. Offline: no request; the popover opens once when Wi-Fi is back -----------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.offline = true
    rec.state_value = CEILING_ON
    rec.api_calls = {}
    H.find_button(grid, "Ceiling").callback()
    check("offline: no state request made", #rec.api_calls == 0)
    check("offline: opening is queued", type(rec.rerun) == "function")
    rec.offline = false
    rec.rerun()
    check("offline: queued open reads the state once", #rec.api_calls == 1 and rec.api_calls[1].kind == "getState")
end

-- 12. A wait the user stopped: no popover, and the cancellation is said ----------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.dismiss = true
    rec.state_value = CEILING_ON
    local shown_before = #rec.shown
    H.find_button(grid, "Ceiling").callback()
    check("dismissed: only the cancellation was shown, no lamp popover",
        #rec.shown == shown_before + 1 and H.last_shown(rec)._rows == nil)
    check("dismissed: the cancellation is said", last_info(rec) == "Request cancelled, or it could not start",
        tostring(last_info(rec)))
    rec.dismiss = false
end

-- 13. Action tile: closes the grid, runs its action in the background, as before -------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.closed = {}
    rec.api_calls = {}
    rec.api_result = true
    H.find_button(grid, "Bright living room").callback()
    check("action tile: grid closed first", rec.closed[1] == grid)
    check("action tile: runs the scene action",
        #rec.api_calls == 1 and rec.api_calls[1].entity.action == "scene.turn_on")
    check("action tile: request runs with the contacting message",
        rec.trap_texts[#rec.trap_texts]:find("Contacting Home Assistant", 1, true) ~= nil)
end

-- 14. Header callback is a harmless no-op -----------------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local header = H.find_button(H.last_dialog(rec), "Living room")
    local ok = pcall(header.callback)
    check("header: tapping does not error", ok)
    check("header: tapping makes no call", #rec.api_calls == 0)
end

-- 15. Lamp with a bad target is reported on tap and makes no request ---------------------------------------
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {
        { label = "Group target", target = { label_id = "x" }, lamp = true },
        { label = "No target", lamp = true },
    },
}
]]
    local plugin, rec = load_with(cfg)
    for _, entity in ipairs(plugin.config.entities) do
        rec.infos = {}
        rec.api_calls = {}
        plugin:onActivateHAEvent(entity)
        check("bad target: " .. entity.label .. " shows an error", #rec.infos == 1)
        check("bad target: " .. entity.label .. " makes no request", #rec.api_calls == 0)
    end
end

-- 16. Tools-menu or gesture path opens the same popover -----------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.state_value = CEILING_ON
    plugin:onActivateHAEvent(plugin.config.entities[1])
    local dialog = H.last_shown(rec)
    check("gesture: lamp popover opened", dialog ~= nil and dialog._rows ~= nil)
    check("gesture: status says On", dialog ~= nil and dialog._status_text.text == "On")
    check("gesture: the popover is centred (no anchor)", dialog ~= nil and dialog.anchor == nil)
end

-- 17. Entity listed under two groups: each tile has its own id --------------------------------------------
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {
        { label = "Lamp", group = "A", target = "light.l", lamp = true },
        { label = "Lamp again", group = "B", target = "light.l", lamp = true },
        { label = "Lamp", group = "A", target = "light.l", lamp = true },
    },
}
]]
    local plugin, rec = load_with(cfg)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    local ids, seen, dup = {}, {}, false
    for _, row in ipairs(grid.buttons) do
        for _, btn in ipairs(row) do
            if btn.id then
                if seen[btn.id] then dup = true end
                seen[btn.id] = true
                table.insert(ids, btn.id)
            end
        end
    end
    check("unique ids: every tile id is distinct", not dup and #ids == 3, table.concat(ids, ","))
end

-- 18. Tiles are regular weight; headers are bold ----------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    check("weight: tiles are not bold", H.find_button(grid, "Ceiling").font_bold == false)
    check("weight: headers are bold", H.find_button(grid, "Living room").font_bold == true)
end

-- 19. group = "" is ignored with a warning; with nothing else grouped the flat list is used ---------------
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = { { label = "X", group = "", action = "light.toggle", target = "light.x" } },
}
]]
    local plugin, rec = load_with(cfg)
    check("empty group: plugin is flat", plugin.grouped == false)
    check("empty group: cleared and warned", plugin.config.entities[1].group == nil and #rec.warnings >= 1)
end

-- 20. columns out of range is clamped and warned ----------------------------------------------------------
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    columns = 9,
    entities = { { label = "X", action = "light.toggle", target = "light.x" } },
}
]]
    local plugin, rec = load_with(cfg)
    check("columns 9: clamped to 4", plugin.grid_columns == 4)
    check("columns 9: warned", #rec.warnings >= 1)
    check("columns 9: grouped because columns is set", plugin.grouped == true)
end

-- 21. Flat list dialog is unchanged when there are no groups ----------------------------------------------
do
    local flat = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {
        { label = "One", action = "light.toggle", target = "light.one" },
        { label = "Two", action = "light.toggle", target = "light.two" },
    },
}
]]
    local plugin, rec = load_with(flat)
    plugin:onShowHAButtonDialog()
    local dialog = H.last_dialog(rec)
    check("flat: width_factor 0.6", dialog.width_factor == 0.6)
    check("flat: one row per entity", #dialog.buttons == 2 and dialog.buttons[1][1].text == "One")
    check("flat: no headers", dialog.buttons[1][1].font_bold == nil)
end

-- 22. Popover with the warmth checkbox (the crash seen on the device), and a popover that fails to show -------
do
    local plugin, rec = load_with(GROUPED)
    rec.natural_light = true
    local _, dialog = open_ceiling(rec, plugin)
    check("show: popover with the checkbox opened without error", dialog ~= nil and dialog._rows ~= nil)
    local box = H.find_widget(dialog, "CheckButton")
    check("show: checkbox is measured against the popover (width and parent set)",
        box ~= nil and box.width ~= nil and box.parent == dialog)
    check("show: each slider takes events and consumes none",
        #dialog._rows == 2 and dialog._rows[1].slider:handleEvent({ handler = "onShow" }) == false
        and dialog._rows[2].slider:handleEvent({ handler = "onShow" }) == false)
end
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.state_value = CEILING_ON
    rec.show_error = "widget failed while showing"
    H.find_button(grid, "Ceiling").callback()
    local popover
    for _, w in ipairs(rec.shown) do
        if w._rows then popover = w end
    end
    check("show failure: the popover was attempted", popover ~= nil)
    check("show failure: the popover is taken off the stack again",
        popover ~= nil and rec.closed[#rec.closed] == popover)
    check("show failure: the user is told", last_info(rec) == "Could not open the lamp controls. See crash.log.",
        tostring(last_info(rec)))
    local logged = rec.warnings[#rec.warnings] or ""
    check("show failure: the error is logged", logged:find("could not show the lamp popover", 1, true) ~= nil, logged)
end

print(string.format("main_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
