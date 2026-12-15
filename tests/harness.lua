-- Test harness: loads main.lua with stubbed KOReader modules and a recording Home Assistant API.
-- Plain Lua 5.1. Used by main_test.lua and golden_dump.lua.
local H = {}

local SETTINGS_DIR = os.getenv("HA_TEST_SETTINGS_DIR") or "/tmp/ha_test_settings"
local CONFIG_PATH = SETTINGS_DIR .. "/homeassistant_config.lua"

-- Minimal class system with :new and :extend
local function newclass(parent)
    local cls = {}
    cls.__index = cls
    if parent then setmetatable(cls, { __index = parent }) end
    cls.extend = function(self, fields)
        local sub = newclass(self)
        for k, v in pairs(fields or {}) do sub[k] = v end
        return sub
    end
    cls.new = function(self, o)
        o = o or {}
        return setmetatable(o, { __index = self })
    end
    return cls
end

-- Geometry rectangles with the two hit-test methods the widgets use
local GeomMT = {}
GeomMT.__index = GeomMT
function GeomMT:notIntersectWith(r)
    return self.x + self.w <= r.x or r.x + r.w <= self.x
        or self.y + self.h <= r.y or r.y + r.h <= self.y
end
function GeomMT:intersectWith(r) return not self:notIntersectWith(r) end
function GeomMT:copy() return H.geom(self.x, self.y, self.w, self.h) end
function GeomMT:combine(o) return self end

--- A Geom-like rectangle; used for gesture positions (w = h = 1) and widget dimen values.
function H.geom(x, y, w, h)
    return setmetatable({ x = x or 0, y = y or 0, w = w or 0, h = h or 0 }, GeomMT)
end

--- A gesture position (1-pixel rectangle) at x, y
function H.point(x, y)
    return H.geom(x, y, 1, 1)
end

-- Shared methods for every stubbed widget (text, icons, containers, buttons)
local WidgetMethods = {}
WidgetMethods.__index = WidgetMethods
function WidgetMethods:getSize()
    return { w = self.width or self.w or 40, h = self.height or self.h or 20 }
end
function WidgetMethods:free() end
function WidgetMethods:setText(text) self.text = text end
function WidgetMethods:paintTo() end
function WidgetMethods:getButtonById() return nil end
-- KOReader's WidgetContainer:propagateEvent: each child gets the event in order, and a child that consumes it stops
-- the walk. Every child must have handleEvent, so a plain table placed in a container fails here as it does on the device.
function WidgetMethods:handleEvent(event)
    for _, child in ipairs(self) do
        if child:handleEvent(event) then return true end
    end
    return false
end

local function widget_class(name)
    return {
        new = function(_, o)
            o = o or {}
            o.widget_name = name
            return setmetatable(o, WidgetMethods)
        end,
    }
end

--- Writes config_text as the plugin's config file.
function H.write_config(config_text)
    os.execute("mkdir -p " .. SETTINGS_DIR)
    local f = assert(io.open(CONFIG_PATH, "w"))
    f:write(config_text)
    f:close()
end

--- Loads a copy of the plugin from `dir` and returns (HomeAssistant class, recorder).
function H.load(dir)
    local rec = {
        shown = {}, closed = {}, dialogs = {}, infos = {}, warnings = {},
        dispatch = {}, api_calls = {}, api_result = nil, offline = false, rerun = nil,
        trap_texts = {}, dismiss = false, state_value = nil,
        natural_light = false, warmth = {}, scheduled = {}, dirty = 0,
        forks = {}, terminated = {}, child_done = false, fork_pid = 4242,
    }

    -- Drop cached plugin modules so every load binds to this load's stubs
    for _, name in ipairs({ "homeassistant_lamp_dialog", "homeassistant_zen_slider",
        "homeassistant_warmth_sync", "homeassistant_ws", "homeassistant_panel" }) do
        package.loaded[name] = nil
    end

    package.path = dir .. "/?.lua;" .. package.path

    package.loaded["gettext"] = function(s) return s end
    package.loaded["logger"] = {
        warn = function(...) table.insert(rec.warnings, table.concat({ ... }, " ")) end,
        info = function() end,
        dbg = function() end,
    }
    package.loaded["dispatcher"] = {
        registerAction = function(_, id, t) rec.dispatch[id] = t end,
    }
    package.loaded["datastorage"] = { getSettingsDir = function() return SETTINGS_DIR end }
    package.loaded["ffi/util"] = {
        copyFile = function() return nil end,
        -- Subprocesses: the fork returns a fake pid and records the task; tests run the child by hand
        runInSubProcess = function(task)
            table.insert(rec.forks, task)
            return rec.fork_pid
        end,
        isSubProcessDone = function() return rec.child_done end,
        terminateSubProcess = function(pid) table.insert(rec.terminated, pid) end,
    }
    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(path)
            local f = io.open(path, "r")
            if f then f:close() return "file" end
            return nil
        end,
    }
    package.loaded["ui/uimanager"] = {
        show = function(_, w)
            -- As on the device, the widget is on the stack before the Show event is broadcast, so a failure
            -- in the broadcast leaves it there. rec.show_error simulates that failure (once, for the next show).
            table.insert(rec.shown, w)
            if rec.show_error then
                local message = rec.show_error
                rec.show_error = nil
                error(message, 0)
            end
            if type(w) == "table" and type(w.handleEvent) == "function" then
                w:handleEvent({ handler = "onShow", args = { n = 0 } })
            end
        end,
        close = function(_, w) table.insert(rec.closed, w) end,
        setDirty = function() rec.dirty = rec.dirty + 1 end,
        scheduleIn = function(_, delay, fn) table.insert(rec.scheduled, { delay = delay, fn = fn }) end,
    }
    package.loaded["ui/network/manager"] = {
        willRerunWhenOnline = function(_, fn)
            if rec.offline then
                rec.rerun = fn
                return true
            end
            return false
        end,
    }
    package.loaded["ui/widget/container/widgetcontainer"] = newclass(nil)
    package.loaded["ui/widget/infomessage"] = {
        new = function(_, o) table.insert(rec.infos, o) return o end,
    }
    package.loaded["ui/geometry"] = {
        new = function(_, t) return H.geom(t.x, t.y, t.w, t.h) end,
    }
    package.loaded["ui/size"] = {
        border = { window = 2 },
        padding = { button = 2, large = 10 },
        radius = { window = 8 },
    }
    package.loaded["optmath"] = {
        round = function(x) return math.floor(x + 0.5) end,
    }
    package.loaded["ffi/blitbuffer"] = {
        COLOR_WHITE = 0xFF, COLOR_BLACK = 0x00, COLOR_DARK_GRAY = 0x55,
        isColor8 = function() return true end,
    }

    local screen = {
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
        scaleBySize = function(_, n) return n end,
        night_mode = false,
        bb = {},
    }
    package.loaded["device"] = {
        screen = screen,
        powerd = {
            setWarmth = function(_, warmth) table.insert(rec.warmth, warmth) end,
        },
        hasNaturalLight = function() return rec.natural_light end,
    }

    -- Trapper: runs the wrapped function directly, and the "subprocess" as a direct call.
    -- A dismissed wait is simulated with rec.dismiss = true.
    package.loaded["ui/trapper"] = {
        wrap = function(_, func) func() return true end,
        dismissableRunInSubprocess = function(_, task, text)
            table.insert(rec.trap_texts, text)
            if rec.dismiss then return false end
            return true, task()
        end,
    }

    -- ButtonDialog: records every dialog; getButtonById returns the button with a fake on-screen rectangle
    local ButtonDialog = newclass(nil)
    ButtonDialog.new = function(_, o)
        o = o or {}
        table.insert(rec.dialogs, o)
        return setmetatable(o, { __index = ButtonDialog })
    end
    ButtonDialog.addWidget = function(self, widget)
        self.added_widgets = self.added_widgets or {}
        table.insert(self.added_widgets, widget)
    end
    ButtonDialog.getButtonById = function(self, id)
        for _, row in ipairs(self.buttons or {}) do
            for _, btn in ipairs(row) do
                if btn.id == id then
                    btn.dimen = { x = 100, y = 200, w = 300, h = 60 } -- as if painted
                    return btn
                end
            end
        end
        return nil
    end
    package.loaded["ui/widget/buttondialog"] = ButtonDialog

    -- Widgets used by the lamp popover: plain recording tables
    package.loaded["ui/font"] = { getFace = function(_, name, size) return { name = name, size = size } end }
    package.loaded["ui/gesturerange"] = { new = function(_, o) return o end }
    package.loaded["ui/widget/button"] = widget_class("Button")
    package.loaded["ui/widget/buttontable"] = widget_class("ButtonTable")
    -- CheckButton as on the device: without a width it measures its text against self.parent
    package.loaded["ui/widget/checkbutton"] = {
        new = function(_, o)
            o = o or {}
            if o.width == nil then
                o.parent:getAddedWidgetAvailableWidth()
            end
            o.widget_name = "CheckButton"
            return setmetatable(o, WidgetMethods)
        end,
    }
    package.loaded["ui/widget/container/centercontainer"] = widget_class("CenterContainer")
    package.loaded["ui/widget/container/framecontainer"] = widget_class("FrameContainer")
    package.loaded["ui/widget/container/rightcontainer"] = widget_class("RightContainer")
    package.loaded["ui/widget/horizontalgroup"] = widget_class("HorizontalGroup")
    package.loaded["ui/widget/horizontalspan"] = widget_class("HorizontalSpan")
    package.loaded["ui/widget/iconwidget"] = widget_class("IconWidget")
    package.loaded["ui/widget/textwidget"] = widget_class("TextWidget")
    package.loaded["ui/widget/verticalgroup"] = widget_class("VerticalGroup")
    package.loaded["ui/widget/verticalspan"] = widget_class("VerticalSpan")

    -- InputContainer: as in KOReader, new() runs init() and gives each widget its own ges_events
    local InputContainer = {}
    InputContainer.__index = InputContainer
    InputContainer.extend = function(self, fields)
        local sub = setmetatable({}, { __index = self })
        sub.__index = sub
        for k, v in pairs(fields or {}) do sub[k] = v end
        sub.extend = InputContainer.extend
        sub.new = InputContainer.new
        return sub
    end
    InputContainer.new = function(self, o)
        o = o or {}
        o.ges_events = o.ges_events or {}
        setmetatable(o, { __index = self })
        if self.init then o:init() end
        return o
    end
    InputContainer.handleEvent = WidgetMethods.handleEvent
    package.loaded["ui/widget/container/inputcontainer"] = InputContainer

    -- Recording Home Assistant API
    local API = {}
    function API:init() end
    function API:services(entity)
        table.insert(rec.api_calls, { kind = "services", entity = entity })
        return rec.api_result, rec.api_error
    end
    -- Template and state calls return rendered text in the real API
    function API:getState(entity_id)
        table.insert(rec.api_calls, { kind = "getState", entity_id = entity_id })
        return rec.state_value, rec.api_error
    end
    function API:template(entity)
        table.insert(rec.api_calls, { kind = "template", entity = entity })
        return rec.api_text or "rendered text", rec.api_error
    end
    function API:statesAsTemplate(entity)
        table.insert(rec.api_calls, { kind = "states", entity = entity })
        return rec.api_text or "rendered text", rec.api_error
    end
    package.loaded["homeassistant_api"] = API

    local HomeAssistant = dofile(dir .. "/main.lua")
    local plugin = HomeAssistant:new {
        ui = { menu = { registerToMainMenu = function() end } },
        path = dir,
    }
    plugin:init()
    return plugin, rec
end

--- Returns the last dialog recorded (ButtonDialog args)
function H.last_dialog(rec)
    return rec.dialogs[#rec.dialogs]
end

--- Returns the last widget passed to UIManager:show (for the lamp popover, the LampDialog)
function H.last_shown(rec)
    return rec.shown[#rec.shown]
end

--- Finds the first button in a dialog whose text matches exactly
function H.find_button(dialog, text)
    for _, row in ipairs(dialog.buttons or {}) do
        for _, btn in ipairs(row) do
            if btn.text == text then return btn end
        end
    end
    return nil
end

--- Depth-first search of a widget tree (array parts only) for the first widget with this widget_name
function H.find_widget(root, name)
    if type(root) ~= "table" then return nil end
    if root.widget_name == name then return root end
    for _, child in ipairs(root) do
        local found = H.find_widget(child, name)
        if found then return found end
    end
    return nil
end

--- Every widget with this widget_name in the tree, in order
function H.find_widgets(root, name, out)
    out = out or {}
    if type(root) ~= "table" then return out end
    if root.widget_name == name then table.insert(out, root) end
    for _, child in ipairs(root) do H.find_widgets(child, name, out) end
    return out
end

--- Serializes a value deterministically; functions become "<fn>" and internal keys are skipped
function H.serialize(v, indent)
    indent = indent or ""
    if type(v) == "function" then return "<fn>" end
    if type(v) ~= "table" then
        if type(v) == "string" then return string.format("%q", v) end
        return tostring(v)
    end
    local keys = {}
    for k in pairs(v) do
        if not (type(k) == "string" and k:sub(1, 2) == "__") then
            table.insert(keys, k)
        end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
        table.insert(parts, indent .. "  " .. tostring(k) .. " = " .. H.serialize(v[k], indent .. "  "))
    end
    return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
end

return H
