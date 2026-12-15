-- Unit tests for homeassistant_panel.lua (plain Lua 5.1, no stubs needed).
-- Run from the repository root: lua5.1 tests/panel_test.lua
package.path = "./?.lua;" .. package.path
local Panel = require("homeassistant_panel")

local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. name .. (detail and (" -- " .. detail) or ""))
    end
end

local function eq(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not eq(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- Grid: isGrouped / columns / buildSections / rows -------------------------------------------
check("isGrouped: plain config is flat", Panel.isGrouped({ entities = { { label = "a" } } }) == false)
check("isGrouped: group key turns grouped on",
    Panel.isGrouped({ entities = { { label = "a", group = "G" } } }) == true)
check("isGrouped: columns key turns grouped on", Panel.isGrouped({ columns = 3, entities = {} }) == true)
check("isGrouped: no entities", Panel.isGrouped({}) == false)
check("isGrouped: empty group string is not grouped",
    Panel.isGrouped({ entities = { { label = "a", group = "" } } }) == false)
check("isGrouped: non-string group is not grouped",
    Panel.isGrouped({ entities = { { label = "a", group = 42 } } }) == false)

check("columns: default is 2", Panel.columns({}) == 2)
check("columns: 3 stays 3", Panel.columns({ columns = 3 }) == 3)
local c0, w0 = Panel.columns({ columns = 0 })
check("columns: 0 clamps to 1 with warning", c0 == 1 and w0 ~= nil)
local c9, w9 = Panel.columns({ columns = 9 })
check("columns: 9 clamps to 4 with warning", c9 == 4 and w9 ~= nil)
local cs, ws = Panel.columns({ columns = "3" })
check("columns: string falls back to 2 with warning", cs == 2 and ws ~= nil)
local cf, wf = Panel.columns({ columns = 2.5 })
check("columns: fraction falls back to 2 with warning", cf == 2 and wf ~= nil)

local A = { label = "A", group = "Living" }
local B = { label = "B", group = "Kitchen" }
local C = { label = "C", group = "Living" }        -- non-contiguous member of Living
local U1 = { label = "U1" }                          -- ungrouped
local U2 = { label = "U2", group = 42 }              -- non-string group => ungrouped
local sections = Panel.buildSections({ A, B, U1, C, U2 }, 2)

check("sections: count is 3 (Living, Kitchen, trailing)", #sections == 3, tostring(#sections))
check("sections: first appearance order", sections[1].title == "Living" and sections[2].title == "Kitchen")
check("sections: non-contiguous group merges", sections[1].cells[1] == A and sections[1].cells[2] == C)
check("sections: trailing section has no title", sections[3].title == nil)
check("sections: trailing keeps U1 and U2", sections[3].cells[1] == U1 and sections[3].cells[2] == U2)

for _, columns in ipairs({ 1, 2, 3, 4 }) do
    local secs = Panel.buildSections({ A, B, C, U1, U2 }, columns)
    local ok = true
    for _, s in ipairs(secs) do
        if #s.cells % columns ~= 0 then ok = false end
    end
    check("sections: padded to multiple of " .. columns, ok)
end

local padded = Panel.buildSections({ A, B, C }, 3)[1]   -- Living: A, C => 2 cells, pad to 3
check("sections: last row padded with FILLER", #padded.cells == 3 and padded.cells[3] == Panel.FILLER)
check("sections: no entities => no sections", #Panel.buildSections({}, 2) == 0)

local empties = Panel.buildSections({ { label = "e", group = "" } }, 2)
check("sections: empty group string is untitled trailing section", #empties == 1 and empties[1].title == nil)

local rows = Panel.rows({ 1, 2, 3, 4, 5 }, 2)
check("rows: splits into rows of 2", #rows == 3 and eq(rows[1], { 1, 2 }) and eq(rows[3], { 5 }))
check("rows: empty list gives no rows", #Panel.rows({}, 3) == 0)

-- Lamps: detection and validation --------------------------------------------------------------
check("isLamp: lamp = true", Panel.isLamp({ lamp = true }) == true)
check("isLamp: brightness_levels still marks a lamp", Panel.isLamp({ brightness_levels = { 50 } }) == true)
check("isLamp: plain action is not a lamp", Panel.isLamp({ action = "light.turn_on" }) == false)
check("validateLamp: light entity is fine", Panel.validateLamp({ target = "light.ceiling_combined" }) == nil)
check("validateLamp: missing target", Panel.validateLamp({}) ~= nil)
check("validateLamp: label target rejected", Panel.validateLamp({ target = { label_id = "x" } }) ~= nil)
check("validateLamp: non-light entity rejected", Panel.validateLamp({ target = "switch.fan" }) ~= nil)

-- Lamp capabilities from Home Assistant states ----------------------------------------------------
local ceiling = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 255, color_temp_kelvin = 6535, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535,
    supported_color_modes = { "color_temp" } } })
check("caps: on, dimmable, colour-temp lamp", ceiling.on and ceiling.brightness and ceiling.color_temp)
check("caps: full brightness is 100 %", ceiling.brightness_pct == 100, tostring(ceiling.brightness_pct))
check("caps: kelvin range and current kelvin",
    ceiling.kelvin_min == 2702 and ceiling.kelvin_max == 6535 and ceiling.kelvin == 6535)
check("start: brightness slider starts at 100", Panel.brightnessStart(ceiling) == 100)
check("start: colour slider starts at 6535", Panel.kelvinStart(ceiling) == 6535)

local chandelier = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 219, color_temp_kelvin = 2832, min_color_temp_kelvin = 1801, max_color_temp_kelvin = 6535,
    supported_color_modes = { "color_temp", "hs", "xy" } } })
check("caps: 219/255 brightness is 86 %", chandelier.brightness_pct == 86, tostring(chandelier.brightness_pct))
check("start: colour slider starts at 2832 K", Panel.kelvinStart(chandelier) == 2832)

local industrial = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 255, supported_color_modes = { "brightness" } } })
check("caps: brightness-only lamp has no colour slider", industrial.brightness and not industrial.color_temp)

local off = Panel.lampCapabilities({ state = "off", attributes = {
    supported_color_modes = { "color_temp" }, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535 } })
check("caps: off lamp is off, with no brightness reading", off.on == false and off.brightness_pct == nil)
check("start: off lamp brightness slider starts at 100", Panel.brightnessStart(off) == 100)
check("start: off lamp with no kelvin starts at the middle of the range", Panel.kelvinStart(off) == 4618)

local switch_like = Panel.lampCapabilities({ state = "on", attributes = { supported_color_modes = { "onoff" } } })
check("caps: on/off-only light has no brightness slider", switch_like.brightness == false)

local no_modes = Panel.lampCapabilities({ state = "on", attributes = {} })
check("caps: no reported modes means no sliders", no_modes.brightness == false and no_modes.color_temp == false)
check("caps: nil state is treated as off", Panel.lampCapabilities(nil).on == false)

local dim = Panel.lampCapabilities({ state = "on", attributes = { brightness = 1, supported_color_modes = { "brightness" } } })
check("caps: a very dim lamp reads 1 %, never 0", dim.brightness_pct == 1, tostring(dim.brightness_pct))
local half = Panel.lampCapabilities({ state = "on", attributes = { brightness = 128, supported_color_modes = { "brightness" } } })
check("caps: 128/255 is 50 %", half.brightness_pct == 50, tostring(half.brightness_pct))

local hot = Panel.lampCapabilities({ state = "on", attributes = { color_temp_kelvin = 9000,
    min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535, supported_color_modes = { "color_temp" } } })
check("start: kelvin above the range is clamped", Panel.kelvinStart(hot) == 6535)

-- Status text ------------------------------------------------------------------------------------
check("status: off", Panel.statusText(off) == "Off")
check("status: on", Panel.statusText(ceiling) == "On")
check("status: on with nothing to show", Panel.statusText(switch_like) == "On")

print(string.format("panel_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
