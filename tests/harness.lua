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
        bars = {}, trap_texts = {}, dismiss = false, state_value = nil,
    }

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
    package.loaded["ffi/util"] = { copyFile = function() return nil end }
    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(path)
            local f = io.open(path, "r")
            if f then f:close() return "file" end
            return nil
        end,
    }
    package.loaded["ui/uimanager"] = {
        show = function(_, w) table.insert(rec.shown, w) end,
        close = function(_, w) table.insert(rec.closed, w) end,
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
    package.loaded["ui/geometry"] = { new = function(_, t) return t end }
    package.loaded["ui/size"] = { border = { window = 2 }, padding = { button = 2, large = 10 } }
    package.loaded["device"] = {
        screen = { getWidth = function() return 600 end, getHeight = function() return 800 end },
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

    -- ButtonProgressWidget: records each bar; tests call bar.callback(tap) like a tap would
    package.loaded["ui/widget/buttonprogresswidget"] = {
        new = function(_, o)
            table.insert(rec.bars, o)
            return o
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

--- Finds the first button in a dialog whose text matches exactly
function H.find_button(dialog, text)
    for _, row in ipairs(dialog.buttons or {}) do
        for _, btn in ipairs(row) do
            if btn.text == text then return btn end
        end
    end
    return nil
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
