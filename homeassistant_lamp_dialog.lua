-- Lamp popover: brightness and colour-temperature sliders for one light.
-- Each row is [icon] [-] [slider] [+] [value]. The slider is homeassistant_zen_slider
-- (ported from ZenOS). A tap, a finished drag, or a -/+ press sends one light call;
-- while a drag is in progress only the value text moves, so Home Assistant is not flooded.
-- The row/-/+ layout follows the ZenOS brightness and warmth controls.

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local CheckButton = require("ui/widget/checkbutton")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local ZenSlider = require("homeassistant_zen_slider")
local _ = require("gettext")
local Screen = Device.screen

local LampDialog = InputContainer:extend {
    -- Options (set by the caller):
    --   title        light label shown at the top
    --   is_on        boolean; when false the values read "Off" until a slider is used
    --   icons_dir    folder with brightness.svg and warmth.svg
    --   brightness   { value = 1..100, min = 1, max = 100 } or nil (lamp cannot dim)
    --   colour       { value = K, min = K, max = K } or nil (lamp has no Kelvin range)
    --   sync         nil, or { checked = boolean, on_toggle(checked) }: shows the
    --                "Sync screen warmth" checkbox (only when the device has natural light
    --                and the lamp reports a colour temperature range)
    --   on_brightness(pct), on_colour(kelvin), on_off()   callbacks that send the light calls
    is_on = false,
}

local function percent_text(v) return string.format("%d %%", v) end
local function kelvin_text(v) return string.format("%d K", v) end

function LampDialog:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local width = math.floor(math.min(sw, sh) * 0.8)
    local pad = Size.padding.large
    local inner_w = width - 2 * pad

    local face = Font:getFace("cfont", 22)
    local small_face = Font:getFace("cfont", 18)
    local icon_size = Screen:scaleBySize(24)
    local btn_w = Screen:scaleBySize(44)
    local gap = Screen:scaleBySize(8)

    -- Value box sized to the widest value so the layout never shifts while digits change
    local value_w = 0
    local samples = { _("Off") }
    if self.brightness then table.insert(samples, percent_text(self.brightness.max)) end
    if self.colour then table.insert(samples, kelvin_text(self.colour.max)) end
    for _i, text in ipairs(samples) do
        local sample = TextWidget:new { text = text, face = face }
        value_w = math.max(value_w, sample:getSize().w)
        sample:free()
    end

    local rows = {}
    local specs = {}
    if self.brightness then
        table.insert(specs, {
            icon = "brightness", value = self.brightness.value,
            min = self.brightness.min, max = self.brightness.max,
            format = percent_text,
            send = function(v) self.on_brightness(v) end,
        })
    end
    if self.colour then
        table.insert(specs, {
            icon = "warmth", value = self.colour.value,
            min = self.colour.min, max = self.colour.max,
            format = kelvin_text,
            send = function(v) self.on_colour(v) end,
        })
    end

    -- Slider width leaves room for: icon, 2 buttons, value, and 4 gaps
    local slider_w = inner_w - icon_size - 2 * btn_w - value_w - 4 * gap

    local value_label_h = 0
    for _i, spec in ipairs(specs) do
        local row = { spec = spec, sent = spec.value, touched = false }
        row.slider = ZenSlider:new {
            width = slider_w,
            value = spec.value,
            value_min = spec.min,
            value_max = spec.max,
        }
        row.value_text = TextWidget:new { text = self:valueText(row, spec.value), face = face }
        value_label_h = math.max(value_label_h, row.value_text:getSize().h)
        table.insert(rows, row)
    end

    -- Build the row widgets after all sliders exist (their height sets the button height)
    local row_groups = VerticalGroup:new { align = "center" }
    self._rows = rows
    for i, row in ipairs(rows) do
        local slider = row.slider
        slider.on_change = function(v)
            row.touched = true
            row.value_text:setText(self:valueText(row, v))
            if slider._dragging then
                -- Live feedback while dragging: repaint the frame quickly, send nothing yet
                UIManager:setDirty(self, "fast", self._frame.dimen)
            else
                self:commit(row)
            end
        end
        slider.on_drag_end = function() self:commit(row) end

        local function step_button(text, delta)
            return Button:new {
                text = text,
                text_font_face = "infofont",
                text_font_size = 22,
                text_font_bold = false,
                width = btn_w,
                height = slider.height,
                bordersize = 0,
                show_parent = self,
                callback = function() self:step(row, delta) end,
            }
        end

        local value_box = RightContainer:new {
            dimen = Geom:new { w = value_w, h = value_label_h },
            row.value_text,
        }
        local line = HorizontalGroup:new {
            align = "center",
            IconWidget:new {
                file = self.icons_dir .. row.spec.icon .. ".svg",
                width = icon_size,
                height = icon_size,
                alpha = true,
            },
            HorizontalSpan:new { width = gap },
            step_button("−", -1),
            HorizontalSpan:new { width = gap },
            slider,
            HorizontalSpan:new { width = gap },
            step_button("＋", 1),
            HorizontalSpan:new { width = gap },
            value_box,
        }
        table.insert(row_groups, line)
        if i < #rows then
            table.insert(row_groups, VerticalSpan:new { width = Screen:scaleBySize(12) })
        end
    end

    self._status_text = TextWidget:new {
        text = self.is_on and _("On") or _("Off"),
        face = small_face,
    }
    local title_text = TextWidget:new { text = self.title, face = face, max_width = inner_w }

    local buttons = ButtonTable:new {
        width = inner_w,
        zero_sep = true,
        show_parent = self,
        buttons = { {
            {
                text = _("Off"),
                callback = function()
                    UIManager:close(self)
                    self.on_off()
                end,
            },
            {
                text = _("Close"),
                callback = function() self:onClose() end,
            },
        } },
    }

    local sync_check
    if self.sync then
        local check
        check = CheckButton:new {
            text = _("Sync screen warmth to this lamp"),
            -- Without a width, CheckButton measures its text against parent (it fails otherwise on the device)
            width = inner_w,
            parent = self,
            checked = self.sync.checked == true,
            callback = function()
                -- CheckButton flips `checked` before calling back
                self.sync.on_toggle(check.checked == true)
            end,
        }
        sync_check = check
    end

    local vgroup = VerticalGroup:new {
        align = "center",
        title_text,
        self._status_text,
        VerticalSpan:new { width = pad },
        row_groups,
    }
    if sync_check then
        table.insert(vgroup, VerticalSpan:new { width = Screen:scaleBySize(12) })
        table.insert(vgroup, sync_check)
    end
    table.insert(vgroup, VerticalSpan:new { width = pad })
    table.insert(vgroup, buttons)

    self._frame = FrameContainer:new {
        radius = Size.radius.window,
        padding = pad,
        bordersize = Size.border.window,
        background = Blitbuffer.COLOR_WHITE,
        vgroup,
    }
    self[1] = CenterContainer:new {
        dimen = Geom:new { w = sw, h = sh },
        self._frame,
    }

    local full = Geom:new { x = 0, y = 0, w = sw, h = sh }
    self.ges_events.TapClose = { GestureRange:new { ges = "tap", range = full } }
    self.ges_events.SliderPan = { GestureRange:new { ges = "pan", range = full } }
    self.ges_events.SliderPanRelease = { GestureRange:new { ges = "pan_release", range = full } }
    self.ges_events.SliderSwipe = { GestureRange:new { ges = "swipe", range = full } }
    self.ges_events.SliderMultiSwipe = { GestureRange:new { ges = "multiswipe", range = full } }
end

--- Text for one row's value: "Off" until the light is on or the row has been touched.
function LampDialog:valueText(row, v)
    if not self.is_on and not row.touched then
        return _("Off")
    end
    return row.spec.format(v)
end

--- Sends the row's value when it changed since the last send; turns the light on in the UI.
function LampDialog:commit(row)
    local v = row.slider:getValue()
    if v == row.sent then return end
    row.sent = v
    row.touched = true
    self.is_on = true
    self._status_text:setText(_("On"))
    for _i, other in ipairs(self._rows) do
        other.value_text:setText(self:valueText(other, other.slider:getValue()))
    end
    UIManager:setDirty(self, "ui")
    row.spec.send(v)
end

--- The -/+ buttons: move the slider by one step, then commit like a tap.
function LampDialog:step(row, delta)
    row.slider:setValue(row.slider:getValue() + delta)
    row.touched = true
    row.value_text:setText(self:valueText(row, row.slider:getValue()))
    self:commit(row)
    UIManager:setDirty(self, "ui")
end

-- Gesture routing: the dialog forwards touch to its sliders; a tap outside the frame closes it.
function LampDialog:onTapClose(_, ges)
    for _i, row in ipairs(self._rows or {}) do
        if row.slider:handleTap(ges) then return true end
    end
    if ges.pos:notIntersectWith(self._frame.dimen) then
        self:onClose()
    end
    return true
end

function LampDialog:onSliderPan(_, ges)
    for _i, row in ipairs(self._rows or {}) do
        if row.slider:handlePan(ges) then return true end
    end
    return true
end

function LampDialog:onSliderPanRelease(_, ges)
    for _i, row in ipairs(self._rows or {}) do
        if row.slider:handlePanRelease(ges, self, self._frame.dimen) then return true end
    end
    return true
end

function LampDialog:onSliderSwipe(_, ges)
    for _i, row in ipairs(self._rows or {}) do
        if row.slider:handleSwipe(ges, self, self._frame.dimen) then return true end
    end
    return true
end

function LampDialog:onSliderMultiSwipe(_, ges)
    for _i, row in ipairs(self._rows or {}) do
        if row.slider:handleMultiSwipe(ges, self, self._frame.dimen) then return true end
    end
    return true
end

function LampDialog:onShow()
    UIManager:setDirty(self, function()
        return "ui", self._frame.dimen
    end)
    return true
end

function LampDialog:onCloseWidget()
    UIManager:setDirty(nil, function()
        return "ui", self._frame.dimen
    end)
end

function LampDialog:onClose()
    UIManager:close(self)
    return true
end

return LampDialog
