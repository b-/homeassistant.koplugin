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

-- Colour temperature mapping ------------------------------------------------------------------------
check("kelvin: position 1 is the minimum of the range", Panel.kelvinForPosition(1, 2702, 6535) == 2702)
check("kelvin: never leaves the lamp range", Panel.kelvinForPosition(10, 2702, 6535) <= 6535)
check("kelvin: position 10 is the maximum", Panel.kelvinForPosition(10, 2702, 6535) == 6535)
check("kelvin: positions are whole multiples of 50 K",
    Panel.kelvinForPosition(5, 2702, 6535) % 50 == 0)
check("position: maximum maps to 10", Panel.positionForKelvin(6535, 2702, 6535) == 10)
check("position: minimum maps to 1", Panel.positionForKelvin(2702, 2702, 6535) == 1)
check("position: clamps above range", Panel.positionForKelvin(9000, 2702, 6535) == 10)
check("position: clamps below range", Panel.positionForKelvin(1000, 2702, 6535) == 1)
check("position: degenerate range gives 1", Panel.positionForKelvin(3000, 3000, 3000) == 1)

-- Tap handling ------------------------------------------------------------------------------------------
check("tap: minus steps down", Panel.applyTap(5, "-") == 4)
check("tap: minus stops at 1", Panel.applyTap(1, "-") == 1)
check("tap: minus from 0 stays at 1", Panel.applyTap(0, "-") == 1)
check("tap: plus steps up", Panel.applyTap(5, "+") == 6)
check("tap: plus stops at 10", Panel.applyTap(10, "+") == 10)
check("tap: a segment number is taken as is", Panel.applyTap(2, 7) == 7)
check("tap: other input is ignored", Panel.applyTap(4, "⋮") == 4)

-- Lamp capabilities from Home Assistant states ----------------------------------------------------------
local ceiling = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 255, color_temp_kelvin = 6535, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535,
    supported_color_modes = { "color_temp" } } })
check("caps: dimmable and colour-temp lamp", ceiling.on and ceiling.brightness and ceiling.color_temp)
check("caps: full brightness is segment 10", ceiling.brightness_pos == 10)
check("caps: warmest-to-coolest position for 6535 K", ceiling.temp_pos == 10)

local chandelier = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 219, color_temp_kelvin = 2832, min_color_temp_kelvin = 1801, max_color_temp_kelvin = 6535,
    supported_color_modes = { "color_temp", "hs", "xy" } } })
check("caps: 219/255 brightness rounds up to segment 9", chandelier.brightness_pos == 9)
check("caps: 2832 K lands on segment 3", chandelier.temp_pos == 3)

local industrial = Panel.lampCapabilities({ state = "on", attributes = {
    brightness = 255, supported_color_modes = { "brightness" } } })
check("caps: brightness-only lamp has no colour bar", industrial.brightness and not industrial.color_temp)
check("caps: brightness-only lamp has no temp position", industrial.temp_pos == nil)

local off = Panel.lampCapabilities({ state = "off", attributes = {
    supported_color_modes = { "color_temp" }, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535 } })
check("caps: off lamp is off", off.on == false)
check("caps: off lamp shows brightness 0 and temp 0", off.brightness_pos == 0 and off.temp_pos == 0)

local switch_like = Panel.lampCapabilities({ state = "on", attributes = { supported_color_modes = { "onoff" } } })
check("caps: on/off-only light has no brightness bar", switch_like.brightness == false)

local no_modes = Panel.lampCapabilities({ state = "on", attributes = {} })
check("caps: no reported modes means no sliders", no_modes.brightness == false and no_modes.color_temp == false)

check("caps: nil state is treated as off", Panel.lampCapabilities(nil).on == false)

-- Status text ------------------------------------------------------------------------------------------
check("status: off", Panel.statusText(off) == "Off")
check("status: brightness and kelvin", Panel.statusText(ceiling) == "On · 100 % · 6535 K",
    Panel.statusText(ceiling))
check("status: brightness only", Panel.statusText(industrial) == "On · 100 %", Panel.statusText(industrial))
check("status: on with nothing to show", Panel.statusText(switch_like) == "On")

print(string.format("panel_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
