-- Behaviour tests for the grouped grid and lamp popovers in main.lua (stubbed KOReader, recording API).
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
        { label = "Desk lamp", group = "Office", target = "light.desk", brightness_levels = { 10 } },
        { label = "Play Jazz", action = "media_player.play_media", target = "media_player.sonos",
          data = { media_content_type = "music", media_content_id = "x" } },
    },
}
]]

local function load_with(config_text)
    H.write_config(config_text)
    return H.load(dir)
end

-- 1. Grid: groups become sections, ungrouped entries trail, rows are equal length --------------
do
    local plugin, rec = load_with(GROUPED)
    check("grouped: config is grouped", plugin.grouped == true)
    check("grouped: columns is 2", plugin.grid_columns == 2)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    check("grid: a dialog is shown", grid ~= nil)
    check("grid: width_factor is 0.9", grid.width_factor == 0.9)

    -- Living room header first, then tiles
    check("grid: first row is the Living room header", grid.buttons[1][1].text == "Living room"
        and grid.buttons[1][1].font_bold == true)
    check("grid: header has a callback (ButtonTable needs one)", type(grid.buttons[1][1].callback) == "function")
    -- Two Living room entries fill one row of 2
    check("grid: Living room tiles in one row", #grid.buttons[2] == 2)
    check("grid: tile ids are set for anchoring", grid.buttons[2][1].id ~= nil and grid.buttons[2][1].text == "Ceiling")

    -- Office has one entry, so one row of 2 with a disabled filler
    check("grid: Office header", grid.buttons[3][1].text == "Office")
    check("grid: Office row padded with a disabled filler",
        grid.buttons[4][1].text == "Desk lamp" and grid.buttons[4][2].text == "" and grid.buttons[4][2].enabled == false)

    -- Trailing ungrouped section has no header
    check("grid: trailing section has no header row", grid.buttons[5][1].text == "Play Jazz")
    check("grid: trailing row is padded", grid.buttons[5][2].text == "" and grid.buttons[5][2].enabled == false)

    -- Every row has the same length
    local same = true
    for _, row in ipairs(grid.buttons) do
        if #row ~= 2 and #row ~= 1 then same = false end
    end
    -- Header rows have one cell (full width); tile rows have 2
    check("grid: rows are one header cell or two tile cells", same)
end

-- 2. Lamp tile opens popover, grid stays open, anchor is fresh and points at the tile -------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    local ceiling = H.find_button(grid, "Ceiling")
    rec.closed = {}
    ceiling.callback()

    local popover = H.last_dialog(rec)
    check("popover: opened as a new dialog", popover ~= grid)
    check("popover: title is the lamp label", popover.title == "Ceiling")
    check("popover: width_factor 0.6", popover.width_factor == 0.6)
    check("popover: grid was not closed", #rec.closed == 0)
    check("popover: first row has Off, 25 %, 50 %",
        popover.buttons[1][1].text == "Off" and popover.buttons[1][2].text == "25 %"
        and popover.buttons[1][3].text == "50 %")
    check("popover: second row has 100 %", popover.buttons[2][1].text == "100 %" and #popover.buttons == 2)
    check("popover: anchored via a function", type(popover.anchor) == "function")

    local a1, a2 = popover.anchor(), popover.anchor()
    check("popover: anchor returns the tile rectangle", a1.x == 100 and a1.y == 200 and a1.w == 300 and a1.h == 60)
    check("popover: anchor returns a fresh table each call", a1 ~= a2)
end

-- 3. Choosing a level: exactly one light.turn_on with brightness_pct; popover closes; success is quiet ----
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    H.find_button(grid, "Ceiling").callback()
    local popover = H.last_dialog(rec)
    rec.closed = {}
    rec.api_result = true
    rec.api_error = nil
    H.find_button(popover, "50 %").callback()

    check("choice: popover closed", rec.closed[1] == popover)
    check("choice: exactly one API call", #rec.api_calls == 1, tostring(#rec.api_calls))
    local call = rec.api_calls[1]
    check("choice: services call", call and call.kind == "services")
    check("choice: action is light.turn_on", call.entity.action == "light.turn_on")
    check("choice: target is the lamp", call.entity.target == "light.ceiling")
    check("choice: brightness_pct is 50", call.entity.data and call.entity.data.brightness_pct == 50)
    check("choice: no 0-255 brightness key", call.entity.data.brightness == nil)
    check("choice: success is silent (no InfoMessage)", #rec.infos == 0, tostring(#rec.infos))
end

-- 4. Off: light.turn_off, silent on success ------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    H.find_button(H.last_dialog(rec), "Ceiling").callback()
    local popover = H.last_dialog(rec)
    rec.api_result = true
    H.find_button(popover, "Off").callback()
    check("off: light.turn_off on the lamp",
        #rec.api_calls == 1 and rec.api_calls[1].entity.action == "light.turn_off"
        and rec.api_calls[1].entity.target == "light.ceiling")
    check("off: no data sent", rec.api_calls[1].entity.data == nil)
    check("off: silent on success", #rec.infos == 0)
end

-- 5. Errors are still shown (quiet only hides success) -----------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    H.find_button(H.last_dialog(rec), "Ceiling").callback()
    local popover = H.last_dialog(rec)
    rec.api_result = nil
    rec.api_error = "connection refused"
    H.find_button(popover, "25 %").callback()
    check("error: one InfoMessage", #rec.infos == 1)
    check("error: text carries the error", rec.infos[1] and rec.infos[1].text:find("connection refused", 1, true) ~= nil)
    check("error: text names the lamp", rec.infos[1] and rec.infos[1].text:find("Ceiling: 25 %", 1, true) ~= nil)
end

-- 6. Offline: no call, one queued re-run that performs the call once ----------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    H.find_button(H.last_dialog(rec), "Ceiling").callback()
    local popover = H.last_dialog(rec)
    rec.offline = true
    rec.api_result = true
    H.find_button(popover, "100 %").callback()
    check("offline: no HTTP call made", #rec.api_calls == 0)
    check("offline: a re-run is queued", type(rec.rerun) == "function")
    rec.offline = false
    rec.rerun()
    check("offline: re-run makes exactly one call", #rec.api_calls == 1)
    check("offline: re-run carries brightness 100", rec.api_calls[1].entity.data.brightness_pct == 100)
end

-- 7. Grid action tile: closes the grid, then runs the entity's action as before ---------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    rec.closed = {}
    rec.api_result = true
    H.find_button(grid, "Bright living room").callback()
    check("action tile: grid closed first", rec.closed[1] == grid)
    check("action tile: runs the scene action",
        #rec.api_calls == 1 and rec.api_calls[1].entity.action == "scene.turn_on")
end

-- 8. Header callback is a harmless no-op -------------------------------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local header = H.find_button(H.last_dialog(rec), "Living room")
    local ok = pcall(header.callback)
    check("header: tapping does not error", ok)
    check("header: tapping makes no call", #rec.api_calls == 0)
end

-- 9. Config errors: bad levels or missing target show an error on tap, make no call -------------------
do
    local bad = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {
        { label = "Zero", target = "light.a", brightness_levels = { 0 } },
        { label = "NoTarget", brightness_levels = { 50 } },
        { label = "Strings", target = "light.c", brightness_levels = { "50" } },
    },
}
]]
    local plugin, rec = load_with(bad)
    for _, entity in ipairs(plugin.config.entities) do
        rec.infos = {}
        plugin:onActivateHAEvent(entity)
        check("config error: " .. entity.label .. " shows an error", #rec.infos == 1 and rec.infos[1].text ~= nil)
        check("config error: " .. entity.label .. " makes no call", #rec.api_calls == 0)
    end
end

-- 10. Non-string group is ignored and warned; with nothing else grouped the flat list is used -----------
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = { { label = "X", group = 42, action = "light.toggle", target = "light.x" } },
}
]]
    local plugin, rec = load_with(cfg)
    check("bad group: plugin is flat", plugin.grouped == false)
    check("bad group: group cleared", plugin.config.entities[1].group == nil)
    check("bad group: warning logged", #rec.warnings >= 1)
end

-- 11. columns out of range is clamped and warned -----------------------------------------------------------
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

-- 12. Gesture / Tools path opens the popover centred (no anchor) ---------------------------------------
do
    local plugin, rec = load_with(GROUPED)
    plugin:onActivateHAEvent(plugin.config.entities[1])
    local popover = H.last_dialog(rec)
    check("gesture: popover opened", popover ~= nil and popover.title == "Ceiling")
    check("gesture: no anchor, so it is centred", popover.anchor == nil)
end

-- 13. Flat list dialog is unchanged when there are no groups ----------------------------------------------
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

-- 14. Entity listed under two groups: each tile has its own id, so each popover anchors to its own tile
do
    local cfg = [[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {
        { label = "Lamp", group = "A", target = "light.l", brightness_levels = { 50 } },
        { label = "Lamp again", group = "B", target = "light.l", brightness_levels = { 50 } },
        { label = "Lamp", group = "A", target = "light.l", brightness_levels = { 50 } },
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

-- 15. Tiles are regular weight; headers are bold
do
    local plugin, rec = load_with(GROUPED)
    plugin:onShowHAButtonDialog()
    local grid = H.last_dialog(rec)
    check("weight: tiles are not bold", H.find_button(grid, "Ceiling").font_bold == false)
    check("weight: headers are bold", H.find_button(grid, "Living room").font_bold == true)
end

-- 16. group = "" is ignored with a warning, and with nothing else grouped the flat list is used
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

print(string.format("main_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
