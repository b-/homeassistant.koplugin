-- Behaviour tests for the lamp popover (homeassistant_lamp_dialog.lua) and its slider
-- (homeassistant_zen_slider.lua), driven through main.lua's showLampDialog.
-- Stubbed KOReader and a recording API (tests/harness.lua).
-- Run from the repository root: lua5.1 tests/lamp_dialog_test.lua
package.path = "./?.lua;" .. package.path
local H = dofile("tests/harness.lua")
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

H.write_config([[
return {
    show_setup_hint = false, host = "h", port = 1, https = false, token = "T",
    entities = {},
}
]])

local CEILING = { label = "Ceiling", target = "light.ceiling", lamp = true }
local CEILING_ON = { state = "on", attributes = {
    brightness = 255, color_temp_kelvin = 6535, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535,
    supported_color_modes = { "color_temp" } } }
local BRIGHTNESS_OFF = { state = "off", attributes = { supported_color_modes = { "brightness" } } }

--- Opens the popover as a painted screen would show it. The frame is at (100,100) 400x500; the
-- brightness slider is at (150,200) and the colour slider at (150,300), so tests can aim taps and drags.
local function open(state, natural_light)
    local plugin, rec = H.load(".")
    rec.natural_light = natural_light == true
    plugin:showLampDialog(CEILING, Panel.lampCapabilities(state or CEILING_ON))
    local dialog = H.last_shown(rec)
    dialog._frame.dimen = H.geom(100, 100, 400, 500)
    for i, row in ipairs(dialog._rows) do
        row.slider.dimen = H.geom(150, 200 + (i - 1) * 100, row.slider.width, row.slider.height)
    end
    rec.api_calls = {}
    return plugin, rec, dialog
end

-- 1. Layout: [icon] [-] [slider] [+] [value], brightness row first, then colour -----------------------------
do
    local _, _, dialog = open(CEILING_ON)
    local lines = {}
    for _, group in ipairs(H.find_widgets(dialog, "HorizontalGroup")) do
        if group[1] and group[1].widget_name == "IconWidget" then table.insert(lines, group) end
    end
    check("layout: two slider lines", #lines == 2, tostring(#lines))
    check("layout: first line uses the brightness icon",
        lines[1] ~= nil and lines[1][1].file:match("brightness%.svg$") ~= nil)
    check("layout: second line uses the warmth icon",
        lines[2] ~= nil and lines[2][1].file:match("warmth%.svg$") ~= nil)
    check("layout: the icon is on the left", lines[1] ~= nil and lines[1][1].widget_name == "IconWidget")
    check("layout: the value is on the right", lines[1] ~= nil and lines[1][#lines[1]].widget_name == "RightContainer")
    check("layout: the slider sits between the -/+ buttons",
        lines[1] ~= nil and lines[1][5] == dialog._rows[1].slider and lines[1][3].widget_name == "Button"
        and lines[1][7].widget_name == "Button")
end

-- 2. Values: start values, and "Off" until the lamp is on or touched ---------------------------------------
do
    local _, _, dialog = open(CEILING_ON)
    check("values: brightness reads 100 %", dialog._rows[1].value_text.text == "100 %")
    check("values: colour reads 6535 K", dialog._rows[2].value_text.text == "6535 K")
    check("values: status On", dialog._status_text.text == "On")
end
do
    local _, _, dialog = open(BRIGHTNESS_OFF)
    check("off: status Off", dialog._status_text.text == "Off")
    check("off: value reads Off until touched", dialog._rows[1].value_text.text == "Off")
    check("off: slider starts at 100", dialog._rows[1].slider:getValue() == 100)
end

-- 3. A slider change sends one call; the same value again sends nothing --------------------------------------
do
    local _, rec, dialog = open(CEILING_ON)
    dialog._rows[1].slider:setValue(40)
    dialog._rows[1].slider.on_change(40)
    check("change: one brightness call", #rec.api_calls == 1, tostring(#rec.api_calls))
    check("change: brightness_pct 40", rec.api_calls[1] ~= nil and rec.api_calls[1].entity.data.brightness_pct == 40)
    check("change: value text reads 40 %", dialog._rows[1].value_text.text == "40 %")
    dialog._rows[1].slider.on_change(40)
    check("change: the same value sends nothing more", #rec.api_calls == 1)
end

-- 4. The colour slider sends color_temp_kelvin, and only that --------------------------------------------
do
    local _, rec, dialog = open(CEILING_ON)
    dialog._rows[2].slider:setValue(4000)
    dialog._rows[2].slider.on_change(4000)
    local data = rec.api_calls[1] and rec.api_calls[1].entity.data
    check("colour: sends color_temp_kelvin 4000", data ~= nil and data.color_temp_kelvin == 4000)
    check("colour: sends no brightness", data ~= nil and data.brightness_pct == nil)
end

-- 5. -/+ buttons move one unit and send it; + at the coolest end sends nothing --------------------------------
do
    local _, rec, dialog = open(CEILING_ON)
    dialog:step(dialog._rows[1], -1)
    check("minus: 99 %", #rec.api_calls == 1 and rec.api_calls[1].entity.data.brightness_pct == 99)
    dialog:step(dialog._rows[2], 1)
    check("plus at the coolest end: no call", #rec.api_calls == 1)
end

-- 6. An off lamp: the first touch turns it on and the values change ----------------------------------------
do
    local _, rec, dialog = open(BRIGHTNESS_OFF)
    dialog:step(dialog._rows[1], -1)
    check("off lamp: the first touch sends 99 %",
        #rec.api_calls == 1 and rec.api_calls[1].entity.data.brightness_pct == 99)
    check("off lamp: the value now reads 99 %", dialog._rows[1].value_text.text == "99 %")
    check("off lamp: status now On", dialog._status_text.text == "On")
end

-- 7. Dragging: nothing is sent while the finger moves; release sends the final value once ----------------
do
    local _, rec, dialog = open(CEILING_ON)
    local slider = dialog._rows[1].slider
    local w, y = slider.width, 210
    dialog:onSliderPan(nil, { pos = H.point(150 + w - 16, y), direction = "east" })
    check("drag: starting a drag at the knob sends nothing", #rec.api_calls == 0)
    dialog:onSliderPan(nil, { pos = H.point(150 + w - 60, y), direction = "west" })
    check("drag: moving sends nothing", #rec.api_calls == 0)
    dialog:onSliderPanRelease(nil, { pos = H.point(150 + w - 100, y) })
    check("drag: release sends once", #rec.api_calls == 1, tostring(#rec.api_calls))
    check("drag: sends the released value",
        rec.api_calls[1] ~= nil and rec.api_calls[1].entity.data.brightness_pct == slider:getValue())
    check("drag: the released value is below 100", slider:getValue() < 100, tostring(slider:getValue()))
end

-- 8. Taps: on the track moves the slider; outside the frame closes; inside but off the sliders stays open ---
do
    local _, rec, dialog = open(CEILING_ON)
    dialog:onTapClose(nil, { pos = H.point(150 + 20, 210) })
    check("tap on the track: the value jumps down", dialog._rows[1].slider:getValue() < 20,
        tostring(dialog._rows[1].slider:getValue()))
    check("tap on the track: one call", #rec.api_calls == 1)
    check("tap on the track: dialog stays open", #rec.closed == 0)
end
do
    local _, rec, dialog = open(CEILING_ON)
    dialog:onTapClose(nil, { pos = H.point(120, 120) })
    check("tap inside the frame: stays open", #rec.closed == 0)
    check("tap inside the frame: no change", #rec.api_calls == 0)
    dialog:onTapClose(nil, { pos = H.point(5, 5) })
    check("tap outside the frame: closes", rec.closed[1] == dialog)
end

-- 9. Off and Close buttons ------------------------------------------------------------------------------------
do
    local _, rec, dialog = open(CEILING_ON)
    H.find_button(H.find_widget(dialog, "ButtonTable"), "Off").callback()
    check("off: light.turn_off on the lamp", #rec.api_calls == 1 and rec.api_calls[1].entity.action == "light.turn_off"
        and rec.api_calls[1].entity.target == "light.ceiling")
    check("off: no data sent", #rec.api_calls == 1 and rec.api_calls[1].entity.data == nil)
    check("off: popover closed", rec.closed[1] == dialog)
    check("off: silent on success", #rec.infos == 0)
end
do
    local _, rec, dialog = open(CEILING_ON)
    H.find_button(H.find_widget(dialog, "ButtonTable"), "Close").callback()
    check("close: popover closed and nothing sent", rec.closed[1] == dialog and #rec.api_calls == 0)
end

-- 10. The slider on its own: clamping, direction for right-to-left, and on_change on a tap -------------------
do
    local _, _, _ = open(CEILING_ON)   -- loads the modules
    local ZenSlider = require("homeassistant_zen_slider")
    local s = ZenSlider:new { width = 200, value = 50, value_min = 0, value_max = 100 }
    check("slider: starts at 50", s:getValue() == 50)
    s:setValue(150)
    check("slider: setValue clamps to the maximum", s:getValue() == 100)
    s:setValue(-3)
    check("slider: setValue clamps to the minimum", s:getValue() == 0)

    local fired
    s.on_change = function(v) fired = v end
    s.dimen = H.geom(0, 0, 200, s.height)
    s:applyPosition(100)
    check("slider: a position in the middle reads about 50", fired ~= nil and fired >= 49 and fired <= 51,
        tostring(fired))

    local rtl = ZenSlider:new { width = 200, value = 0, value_min = 0, value_max = 100, is_rtl = true }
    check("slider: right-to-left puts the minimum at the right", rtl:_valueToX(0) > rtl:_valueToX(100))
end

print(string.format("lamp_dialog_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
