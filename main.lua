--- homeassistant.koplugin
-- This plugin allows KOReader to control Home Assistant entities through its REST API.

local _ = require("gettext")
local logger = require("logger")
local Dispatcher = require("dispatcher")
local DataStorage = require("datastorage")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local Device = require("device")
local Geom = require("ui/geometry")
local Size = require("ui/size")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonProgressWidget = require("ui/widget/buttonprogresswidget")
local API = require("homeassistant_api")
local Panel = require("homeassistant_panel")

local config_path = DataStorage:getSettingsDir() .. "/homeassistant_config.lua"

local HomeAssistant = WidgetContainer:extend {
    name        = "homeassistant",
    is_doc_only = false,
}

-- Message timeouts in seconds (nil = stays until dismissed)
HomeAssistant.TIMEOUTS = {
    SIMPLE   = 5,
    RESPONSE = nil,
    ERROR    = nil
}

--- Load the user config into self.config.
-- self.config always has an `entities` list; self.has_config is false if the config is broken or invalid.
function HomeAssistant:loadConfig()
    -- No user config yet: copy the sample into the settings directory
    if lfs.attributes(config_path, "mode") ~= "file" then
        local copy_err = ffiutil.copyFile(self.path .. "/homeassistant_config.sample.lua", config_path)
        if copy_err then
            logger.warn("homeassistant: could not copy sample config:", copy_err)
        end
    end

    local ok, result = pcall(dofile, config_path) -- execute config file, catch errors

    -- Valid = ran without errors, returned a table (i.e. has 'return { ... }') containing an 'entities' table
    local has_config = ok and type(result) == "table" and type(result.entities) == "table"
    -- Use the config if valid, otherwise an empty entity list so later entity loops don't fail
    local ha_config = has_config and result or { entities = {} }

    if not has_config then
        logger.warn("homeassistant: could not load config:", result)
    end

    -- Entities without a label would crash the menu, so give them a visible placeholder.
    for i, entity in ipairs(ha_config.entities) do
        entity.label = entity.label or string.format("Entity %d (missing label in config)", i)

        -- group is optional and must be a non-empty string; anything else is ignored (ungrouped)
        if entity.group ~= nil and (type(entity.group) ~= "string" or entity.group == "") then
            logger.warn("homeassistant: group must be a non-empty string, ignoring it for:", entity.label)
            entity.group = nil
        end

        -- Lamps open the control popover; an unusable target is reported when the entity is tapped
        if Panel.isLamp(entity) then
            entity.config_error = Panel.validateLamp(entity)
        end
    end

    self.has_config, self.config = has_config, ha_config

    -- Grouped mode (grid panel) is decided after the entity cleanup above
    self.grouped = Panel.isGrouped(ha_config)
    local columns, columns_warning = Panel.columns(ha_config)
    self.grid_columns = columns
    if columns_warning then
        logger.warn("homeassistant:", columns_warning)
    end
end

--- Initialize the plugin
function HomeAssistant:init()
    self:loadConfig()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)

    API:init(self.config)
end

--- Make Home Assistant actions assignable to gestures
function HomeAssistant:onDispatcherRegisterActions()
    local entities = self.config.entities

    -- Combined action: opens a ButtonDialog listing all configured entities
    Dispatcher:registerAction("ha_show_button_dialog", {
        category = "none",
        event = "ShowHAButtonDialog",
        title = "\u{EA5B} Home Assistant: all entities",
        general = true,
        separator = (#entities == 0), -- last Home Assistant entry if no entities exist
    })

    -- Individual actions: one gesture action per configured entity
    -- Ids are position-based, so reordering or deleting entities remaps existing gestures.
    for i, entity in ipairs(entities) do
        Dispatcher:registerAction(string.format("ha_entity_%d", i), {
            category = "none",
            event = "ActivateHAEvent",
            arg = entity,
            title = entity.label,
            general = true,
            separator = (i == #entities), -- add separator after last entity
        })
    end
end

--- Add Home Assistant submenu to the Tools menu
function HomeAssistant:addToMainMenu(menu_items)
    local sub_items = {}

    -- Config missing/broken or still the shipped example: show a "Getting Started" entry that explains the setup steps
    if not self.has_config or self.config.show_setup_hint == true then
        table.insert(sub_items, {
            text = "\u{EB62} Getting Started (tap for information)",
            callback = function()
                UIManager:show(InfoMessage:new {
                    text =
                        "From your computer:\n\n" ..
                        "\u{EAA5} Go to 'koreader/settings/' and edit 'homeassistant_config.lua'\n\n" ..
                        "\u{EAA8} Configure your host, token and entities, then restart KOReader.\n\n" ..
                        "\u{E885} Full documentation: https://github.com/moritz-john/homeassistant.koplugin\n",
                })
            end,
        })
    end

    -- Config could not be loaded or is invalid: point the user to the log
    if not self.has_config then
        table.insert(sub_items, {
            text = "Config could not be loaded (see crash.log)",
            enabled = false,
        })
    end

    -- Config is still the shipped example: label the entries below as examples
    if self.config.show_setup_hint == true then
        table.insert(sub_items, {
            text = "Example entries:",
            enabled = false,
        })
    end

    -- Config loaded but has no entities: show a hint instead of an empty submenu
    if self.has_config and #self.config.entities == 0 then
        table.insert(sub_items, {
            text = " \u{ED25} No entities configured",
            callback = function()
                self:buildMessage({ label = "No Entity" }, nil, "No entities configured in 'homeassistant_config.lua'.")
            end,
        })
    end

    -- Add a menu item for each configured Home Assistant entity
    for _, entity in ipairs(self.config.entities) do
        table.insert(sub_items, {
            text = entity.label,
            callback = function()
                self:onActivateHAEvent(entity)
            end,
        })
    end

    menu_items.homeassistant = {
        text = "\u{EECE} Home Assistant", -- Home Assistant icon font glyph
        sorting_hint = "tools",
        sub_item_table = sub_items,
    }
end

--- Handle ShowHAButtonDialog: ButtonDialog listing all entities
function HomeAssistant:onShowHAButtonDialog()
    if #self.config.entities == 0 then
        self:buildMessage({ label = "No Entity" }, nil, "No entities configured in 'homeassistant_config.lua'.")
        return
    end

    -- Grouped config: grid panel with section headers (flat list below is unchanged)
    if self.grouped then
        self:showGroupedGrid()
        return
    end

    local button_dialog
    local buttons = {} -- list of rows; each row is a list of buttons (here: one button per row)

    for _, entity in ipairs(self.config.entities) do
        table.insert(buttons, {
            {
                text = entity.label,
                align = "left",
                callback = function()
                    UIManager:close(button_dialog) -- close the dialog first
                    self:onActivateHAEvent(entity)
                end,
            },
        })
    end

    button_dialog = ButtonDialog:new {
        title = "\u{EECE} Home Assistant",
        title_align = "center",
        width_factor = 0.6,
        buttons = buttons,
    }
    UIManager:show(button_dialog)
end

--- Grouped grid: a section header per group, tiles in rows of grid_columns, lamps open the control popover
function HomeAssistant:showGroupedGrid()
    local columns = self.grid_columns
    local tile_count = 0 -- unique per tile, so an entity listed twice still gets its own anchor

    local grid
    local buttons = {}

    for _, section in ipairs(Panel.buildSections(self.config.entities, columns)) do
        if section.title then
            table.insert(buttons, {
                {
                    text = section.title,
                    font_bold = true,
                    align = "left",
                    callback = function() end, -- headers do nothing; ButtonTable always wraps a callback
                },
            })
        end

        for _, row_cells in ipairs(Panel.rows(section.cells, columns)) do
            local row = {}
            for _, cell in ipairs(row_cells) do
                if cell == Panel.FILLER then
                    table.insert(row, { text = "", enabled = false, callback = function() end })
                else
                    local entity = cell
                    tile_count = tile_count + 1
                    local id = "ha_cell_" .. tile_count
                    table.insert(row, {
                        id = id,
                        text = entity.label,
                        align = "center",
                        font_bold = false, -- tiles are regular weight; headers use font_bold = true
                        callback = function()
                            if Panel.isLamp(entity) then
                                self:onShowLampPopover(entity, grid, id)
                            else
                                UIManager:close(grid) -- close the grid first, as the flat list does
                                self:onActivateHAEvent(entity)
                            end
                        end,
                    })
                end
            end
            table.insert(buttons, row)
        end
    end

    grid = ButtonDialog:new {
        title = "\u{EECE} Home Assistant",
        title_align = "center",
        width_factor = 0.9,
        buttons = buttons,
    }
    UIManager:show(grid)
end

--- Anchor for a popover opened from a grid tile: above or below the tile, or nil to centre it
function HomeAssistant:gridAnchor(grid, cell_id)
    if not (grid and cell_id) then
        return nil
    end
    return function()
        local button = grid:getButtonById(cell_id)
        if button and button.dimen then
            local d = button.dimen
            -- A fresh Geom each time: MovableContainer writes into the table it gets back
            return Geom:new { x = d.x, y = d.y, w = d.w, h = d.h }
        end
    end
end

--- Runs a Home Assistant request in a subprocess, so the reader keeps responding while it waits.
-- Must be called inside Trapper:wrap. The user can tap to stop waiting.
-- Returns result, err on completion; nil, nil, true if the user stopped waiting; nil, err if the subprocess failed.
function HomeAssistant:requestInBackground(text, request)
    local completed, outcome = Trapper:dismissableRunInSubprocess(function()
        local result, err = request()
        return { result = result, err = err }
    end, text)

    if completed == false then
        return nil, nil, true
    end
    if type(outcome) ~= "table" then
        return nil, "Could not get a response from Home Assistant (see crash.log)"
    end
    return outcome.result, outcome.err
end

--- Opens the lamp control popover: brightness and colour temperature sliders, plus Off.
-- The lamp's current state is read when the popover opens. Anchored to the tapped grid tile when opened from
-- the grid; centred otherwise. The grid stays open underneath.
function HomeAssistant:onShowLampPopover(entity, grid, cell_id)
    if entity.config_error then
        self:buildMessage(entity, nil, entity.config_error)
        return
    end

    -- Offline: open the popover once Wi-Fi is back
    if NetworkMgr:willRerunWhenOnline(function() self:onShowLampPopover(entity, grid, cell_id) end) then
        return
    end

    Trapper:wrap(function()
        local state, err, stopped = self:requestInBackground("Reading " .. entity.label .. " …", function()
            return API:getState(entity.target)
        end)
        if stopped then
            return
        end
        if err then
            self:buildMessage(entity, nil, err)
            return
        end
        if type(state) ~= "table" then
            self:buildMessage(entity, nil, "Home Assistant returned no state for " .. entity.target)
            return
        end
        self:showLampDialog(entity, Panel.lampCapabilities(state), self:gridAnchor(grid, cell_id))
    end)
end

--- Shows the lamp popover for the given capabilities; a slider tap sends one light.turn_on and redraws
function HomeAssistant:showLampDialog(entity, caps, anchor)
    local dialog
    local screen = Device.screen
    local bar_width = math.floor(math.min(screen:getWidth(), screen:getHeight()) * 0.6)
        - 2 * Size.border.window - 2 * Size.padding.button - 2 * Size.padding.large

    -- Redraws the popover with new slider positions (the change itself is sent by the slider callback)
    local function redraw(new_caps)
        UIManager:close(dialog)
        self:showLampDialog(entity, new_caps, anchor)
    end

    local function copy_caps()
        local c = {}
        for k, v in pairs(caps) do c[k] = v end
        return c
    end

    dialog = ButtonDialog:new {
        title = entity.label .. "\n" .. Panel.statusText(caps),
        title_align = "center",
        width_factor = 0.6,
        buttons = {
            {
                {
                    text = "Off",
                    align = "center",
                    callback = function()
                        UIManager:close(dialog)
                        self:onActivateHAEvent({ label = entity.label, action = "light.turn_off",
                            target = entity.target, quiet = true })
                    end,
                },
            },
        },
        anchor = anchor,
    }

    if caps.brightness then
        dialog:addWidget(ButtonProgressWidget:new {
            width = bar_width,
            num_buttons = Panel.SEGMENTS,
            position = caps.brightness_pos,
            fine_tune = true, -- -/+ buttons at the ends
            callback = function(tap)
                local pos = Panel.applyTap(caps.brightness_pos, tap)
                if pos == caps.brightness_pos and caps.on then
                    return
                end
                local new_caps = copy_caps()
                new_caps.brightness_pos, new_caps.on = pos, true
                self:sendLightData(entity, { brightness_pct = pos * 10 })
                redraw(new_caps)
            end,
        })
    end

    if caps.color_temp then
        dialog:addWidget(ButtonProgressWidget:new {
            width = bar_width,
            num_buttons = Panel.SEGMENTS,
            position = caps.temp_pos,
            fine_tune = true,
            callback = function(tap)
                local pos = Panel.applyTap(caps.temp_pos, tap)
                if pos == caps.temp_pos and caps.on then
                    return
                end
                local kelvin = Panel.kelvinForPosition(pos, caps.kelvin_min, caps.kelvin_max)
                local new_caps = copy_caps()
                new_caps.temp_pos, new_caps.on = pos, true
                self:sendLightData(entity, { color_temp_kelvin = kelvin })
                redraw(new_caps)
            end,
        })
    end

    UIManager:show(dialog)
end

--- Sends a light.turn_on with the given data, silently on success
function HomeAssistant:sendLightData(entity, data)
    self:onActivateHAEvent({
        label = entity.label,
        action = "light.turn_on",
        target = entity.target,
        data = data,
        quiet = true,
    })
end

--- Handle ActivateHAEvent (via menu or gesture)
-- Flow: validate entity -> wait for network (re-runs if Wi-Fi was off) -> call matching API method in a subprocess -> show result
function HomeAssistant:onActivateHAEvent(entity)
    -- Lamps open the control popover instead of running an action
    if Panel.isLamp(entity) then
        self:onShowLampPopover(entity)
        return
    end

    if not (entity.action or entity.template or entity.attributes) then
        self:buildMessage(entity, nil, "Invalid config: missing required fields")
        return
    end

    -- Offline: queues a re-run once Wi-Fi is up, so stop here.
    if NetworkMgr:willRerunWhenOnline(function() self:onActivateHAEvent(entity) end) then
        return
    end

    Trapper:wrap(function()
        local result, err, stopped = self:requestInBackground("Contacting Home Assistant …", function()
            return self:callApi(entity)
        end)
        if stopped then
            return
        end
        self:buildMessage(entity, result, err)
    end)
end

--- Calls the Home Assistant API for an entity. Runs in the background subprocess: no UI calls here.
function HomeAssistant:callApi(entity)
    if entity.action then
        return API:services(entity)
    elseif entity.template then
        return API:template(entity)
    elseif entity.attributes then
        return API:statesAsTemplate(entity)
    end
end

--- Build and show a user-facing message based on the API result
function HomeAssistant:buildMessage(entity, result, err)
    local title, content, timeout

    -- Quiet entries (lamp slider changes) stay silent on success; errors are still shown
    if entity.quiet and not err then
        return
    end

    if err then
        title   = "𝙀𝙧𝙧𝙤𝙧"
        content = "⏵ Details:\n" .. err
        timeout = self.TIMEOUTS.ERROR
    elseif entity.action then
        title   = "𝘗𝘦𝘳𝘧𝘰𝘳𝘮 𝘈𝘤𝘵𝘪𝘰𝘯"
        content = "action: " .. entity.action
        timeout = self.TIMEOUTS.SIMPLE
    elseif entity.template then
        title   = "𝘌𝘷𝘢𝘭𝘶𝘢𝘵𝘦 𝘛𝘦𝘮𝘱𝘭𝘢𝘵𝘦"
        content = result or ""
        timeout = self.TIMEOUTS.RESPONSE
    elseif entity.attributes then
        title   = "𝘙𝘦𝘤𝘦𝘪𝘷𝘦 𝘚𝘵𝘢𝘵𝘦"
        content = result or ""
        timeout = self.TIMEOUTS.RESPONSE
    end

    UIManager:show(InfoMessage:new {
        text = (
            title .. "\n" ..
            entity.label .. "\n\n" ..
            content),
        timeout = timeout,
    })
end

--- Uninstall hook
function HomeAssistant:deletePluginSettings()
    local ok, err = os.remove(config_path)
    if not ok then
        logger.warn("homeassistant: could not delete", err)
    end
end

return HomeAssistant
