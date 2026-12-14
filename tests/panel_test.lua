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

-- isGrouped ---------------------------------------------------------------
check("isGrouped: plain config is flat", Panel.isGrouped({ entities = { { label = "a" } } }) == false)
check("isGrouped: group key turns grouped on",
    Panel.isGrouped({ entities = { { label = "a", group = "G" } } }) == true)
check("isGrouped: columns key turns grouped on", Panel.isGrouped({ columns = 3, entities = {} }) == true)
check("isGrouped: no entities", Panel.isGrouped({}) == false)

-- columns -------------------------------------------------------------------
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

-- validateLevels -------------------------------------------------------------
check("levels: sorted and de-duplicated",
    eq(Panel.validateLevels({ 50, 25, 50 }), { 25, 50 }))
check("levels: 1 and 100 are accepted", eq(Panel.validateLevels({ 1, 100 }), { 1, 100 }))
local bad_inputs = { { 0 }, { 101 }, { "50" }, { 2.5 }, {}, "50", 50 }
for _, bad in ipairs(bad_inputs) do
    local levels, err = Panel.validateLevels(bad)
    check("levels: rejects " .. tostring(type(bad) == "table" and (bad[1] or "{}") or bad), levels == nil and err ~= nil)
end
check("levels: rejects nil", select(1, Panel.validateLevels(nil)) == nil)
-- A hole or sparse keys must not silently drop levels
check("levels: a nil hole is rejected, not silently truncated",
    select(1, Panel.validateLevels({ 25, nil, 50 })) == nil)
check("levels: keyed sparse table is rejected",
    select(1, Panel.validateLevels({ [1] = 25, [3] = 50, [5] = "bad" })) == nil)

-- buildSections ----------------------------------------------------------------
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

-- Every section is padded to a multiple of columns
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
-- Empty-string group counts as ungrouped, same as isGrouped
check("isGrouped: empty group string is not grouped",
    Panel.isGrouped({ entities = { { label = "a", group = "" } } }) == false)
local empties = Panel.buildSections({ { label = "e", group = "" } }, 2)
check("sections: empty group string is untitled trailing section", #empties == 1 and empties[1].title == nil)

-- rows -------------------------------------------------------------------------
local rows = Panel.rows({ 1, 2, 3, 4, 5 }, 2)
check("rows: splits into rows of 2", #rows == 3 and eq(rows[1], { 1, 2 }) and eq(rows[3], { 5 }))
check("rows: empty list gives no rows", #Panel.rows({}, 3) == 0)

-- percentLabel -------------------------------------------------------------------
check("percentLabel: 25 %", Panel.percentLabel(25) == "25 %")

-- popoverChoices -------------------------------------------------------------------
local lamp = { label = "Ceiling", target = "light.ceiling", levels = { 25, 100 } }
local choices = Panel.popoverChoices(lamp)
check("popover: Off comes first", choices[1].text == "Off")
check("popover: Off calls light.turn_off with the target",
    choices[1].action == "light.turn_off" and choices[1].target == "light.ceiling")
check("popover: Off sends no data", choices[1].data == nil)
check("popover: 3 choices total", #choices == 3, tostring(#choices))
check("popover: level calls light.turn_on with brightness_pct",
    choices[2].action == "light.turn_on" and eq(choices[2].data, { brightness_pct = 25 }))
check("popover: level has text and label", choices[3].text == "100 %" and choices[3].label == "Ceiling: 100 %")
check("popover: every choice is quiet", choices[1].quiet and choices[2].quiet and choices[3].quiet)
check("popover: no brightness (0-255) key is sent", choices[2].data.brightness == nil)

print(string.format("panel_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
