-- Behaviour tests for the grouped grid and lamp control popover in main.lua (stubbed KOReader, recording API).
-- Run from the repository root: lua5.1 tests/main_test.lua
local H = dofile("tests/harness.lua")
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

-- Opens the Ceiling lamp from the grid, with the given state returned by Home Assistant
local function open_ceiling(rec, plugin, state)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.state_value = state or CEILING_ON
    rec.api_calls = {}
    H.find_button(grid, "Ceiling").callback()
    return grid, H.last_dialog(rec)
end

-- 1. Grid: groups become sections, ungrouped entries trail, rows are equal length ------------------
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

-- 2. Lamp tile: reads the state, opens the popover with two sliders, keeps the grid open -----------
do
    local plugin, rec = load_with(GROUPED)
    local grid, popover = open_ceiling(rec, plugin)
    check("lamp: state is read for the lamp", #rec.api_calls == 1 and rec.api_calls[1].kind == "getState"
        and rec.api_calls[1].entity_id == "light.ceiling")
    check("lamp: state read runs in the background with a message",
        rec.trap_texts[1] ~= nil and rec.trap_texts[1]:find("Ceiling", 1, true) ~= nil)
    check("lamp: popover is a new dialog", popover ~= grid)
    check("lamp: title shows the label and status", popover.title == "Ceiling\nOn · 100 % · 6535 K", popover.title)
    check("lamp: popover width_factor 0.6", popover.width_factor == 0.6)
    check("lamp: grid was not closed", #rec.closed == 0)
    check("lamp: two sliders (brightness and colour temperature)", #popover.added_widgets == 2)
    check("lamp: brightness slider starts at full", popover.added_widgets[1].position == 10)
    check("lamp: colour slider starts at the coolest end", popover.added_widgets[2].position == 10)
    check("lamp: sliders have 10 segments and -/+ buttons",
        popover.added_widgets[1].num_buttons == 10 and popover.added_widgets[1].fine_tune == true)
    check("lamp: Off button is present", H.find_button(popover, "Off") ~= nil)
    check("lamp: anchored to the tile", type(popover.anchor) == "function")
    local a1, a2 = popover.anchor(), popover.anchor()
    check("lamp: anchor returns the tile rectangle", a1.x == 100 and a1.y == 200 and a1.w == 300 and a1.h == 60)
    check("lamp: anchor is a fresh table each call", a1 ~= a2)
end

-- 3. Brightness slider: one light.turn_on with brightness_pct, popover redrawn, grid kept -----------
do
    local plugin, rec = load_with(GROUPED)
    local _, popover = open_ceiling(rec, plugin)
    rec.api_calls = {}
    rec.api_result = true
    rec.api_error = nil
    rec.closed = {}
    popover.added_widgets[1].callback(5)
    check("brightness: one service call", #rec.api_calls == 1, tostring(#rec.api_calls))
    local call = rec.api_calls[1]
    check("brightness: action is light.turn_on", call.entity.action == "light.turn_on")
    check("brightness: target is the lamp", call.entity.target == "light.ceiling")
    check("brightness: data is brightness_pct 50", call.entity.data.brightness_pct == 50 and call.entity.data.brightness == nil)
    check("brightness: popover closed and redrawn", rec.closed[1] == popover and #rec.closed == 1)
    local redrawn = H.last_dialog(rec)
    check("brightness: redrawn popover shows 50 %", redrawn.title == "Ceiling\nOn · 50 % · 6535 K", redrawn.title)
    check("brightness: redrawn slider sits at 5", redrawn.added_widgets[1].position == 5)
    check("brightness: success is silent", #rec.infos == 0)
end

-- 4. Colour temperature slider: sends color_temp_kelvin, within the lamp's range -------------------
do
    local plugin, rec = load_with(GROUPED)
    local _, popover = open_ceiling(rec, plugin)
    rec.api_calls = {}
    rec.api_result = true
    popover.added_widgets[2].callback(2)
    check("colour: one service call", #rec.api_calls == 1)
    local data = rec.api_calls[1] and rec.api_calls[1].entity.data
    check("colour: sends color_temp_kelvin", data ~= nil and type(data.color_temp_kelvin) == "number")
    check("colour: kelvin stays inside the lamp range",
        data.color_temp_kelvin >= 2702 and data.color_temp_kelvin <= 6535, tostring(data.color_temp_kelvin))
    check("colour: sends no brightness", data.brightness_pct == nil)
end

-- 5. -/+ buttons step one segment and send it --------------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    local _, popover = open_ceiling(rec, plugin)
    rec.api_calls = {}
    popover.added_widgets[1].callback("-")
    check("minus: one step down sends 90 %", #rec.api_calls == 1 and rec.api_calls[1].entity.data.brightness_pct == 90)
end

-- 6. Off: light.turn_off on the lamp, silent on success ---------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    local _, popover = open_ceiling(rec, plugin)
    rec.api_calls = {}
    rec.api_result = true
    H.find_button(popover, "Off").callback()
    check("off: light.turn_off on the lamp",
        #rec.api_calls == 1 and rec.api_calls[1].entity.action == "light.turn_off"
        and rec.api_calls[1].entity.target == "light.ceiling")
    check("off: no data sent", rec.api_calls[1].entity.data == nil)
    check("off: silent on success", #rec.infos == 0)
end

-- 7. Errors: a failed state read shows an error and no popover; a failed slider call shows its error --
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.api_error = "connection refused"
    rec.state_value = nil
    local dialogs_before = #rec.dialogs
    H.find_button(grid, "Ceiling").callback()
    check("state error: an error message is shown", #rec.infos == 1
        and rec.infos[1].text:find("connection refused", 1, true) ~= nil)
    check("state error: no popover opened", #rec.dialogs == dialogs_before)
    rec.api_error = nil
end
do
    local plugin, rec = load_with(GROUPED)
    local _, popover = open_ceiling(rec, plugin)
    rec.api_result = nil
    rec.api_error = "server said no"
    popover.added_widgets[1].callback("-")   -- full brightness minus one step: a real change, so it sends
    rec.api_error = nil
    check("slider error: one error message", #rec.infos == 1)
    check("slider error: text carries the error", rec.infos[1] and rec.infos[1].text:find("server said no", 1, true) ~= nil)
    check("slider error: names the lamp", rec.infos[1] and rec.infos[1].text:find("Ceiling", 1, true) ~= nil)
end

-- 8. Offline: no request; the popover opens once when Wi-Fi is back ------------------------------------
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

-- 9. Brightness-only lamp: one slider, no colour bar; an off lamp starts at 0 ----------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin.config.entities[3].target = "light.desk"
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.state_value = BRIGHTNESS_ONLY_OFF
    H.find_button(grid, "Desk lamp").callback()
    local popover = H.last_dialog(rec)
    check("brightness-only: one slider", #popover.added_widgets == 1)
    check("brightness-only: off lamp title", popover.title == "Desk lamp\nOff", popover.title)
    check("brightness-only: off lamp slider at 0", popover.added_widgets[1].position == 0)
    rec.api_calls = {}
    rec.api_result = true
    popover.added_widgets[1].callback("+")
    check("brightness-only: plus on an off lamp turns it on at 10 %",
        #rec.api_calls == 1 and rec.api_calls[1].entity.data.brightness_pct == 10)
end

-- 10. A stopped wait (user dismissed) shows nothing and makes no change ----------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.dismiss = true
    rec.state_value = CEILING_ON
    local shown_before = #rec.shown
    H.find_button(grid, "Ceiling").callback()
    check("dismissed: no popover", #rec.shown == shown_before)
    check("dismissed: no messages", #rec.infos == 0)
    rec.dismiss = false
end

-- 11. Action tile: closes the grid, runs its action in the background, as before -------------------------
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

-- 12. Header callback is a harmless no-op -----------------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local header = H.find_button(H.last_dialog(rec), "Living room")
    local ok = pcall(header.callback)
    check("header: tapping does not error", ok)
    check("header: tapping makes no call", #rec.api_calls == 0)
end

-- 13. Lamp with a bad target is reported on tap and makes no request -------------------------------------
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

-- 14. Gesture or Tools-menu path opens the popover centred (no anchor) -------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    rec.state_value = CEILING_ON
    plugin:onActivateHAEvent(plugin.config.entities[1])
    local popover = H.last_dialog(rec)
    check("gesture: popover opened", popover ~= nil and popover.title ~= nil and popover.title:find("Ceiling", 1, true) == 1)
    check("gesture: no anchor, so it is centred", popover.anchor == nil)
end

-- 15. Entity listed under two groups: each tile has its own id ----------------------------------------------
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

-- 16. Tiles are regular weight; headers are bold -----------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    check("weight: tiles are not bold", H.find_button(grid, "Ceiling").font_bold == false)
    check("weight: headers are bold", H.find_button(grid, "Living room").font_bold == true)
end

-- 17. group = "" is ignored with a warning; with nothing else grouped the flat list is used -----------------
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

-- 18. columns out of range is clamped and warned -----------------------------------------------------------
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

-- 19. Flat list dialog is unchanged when there are no groups ----------------------------------------------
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

print(string.format("main_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
