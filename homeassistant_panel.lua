--- Pure helpers for the grouped grid panel and the lamp control popover.
-- No KOReader requires in this file, so it can be unit-tested with plain Lua 5.1.

local Panel = {}

--- Sentinel for empty grid cells that pad the last row of a section.
Panel.FILLER = {}

local MIN_COLUMNS, MAX_COLUMNS, DEFAULT_COLUMNS = 1, 4, 2

--- Grouped mode is on when the config sets `columns` or any entity has a non-empty `group`.
function Panel.isGrouped(config)
    if config.columns ~= nil then
        return true
    end
    for _, entity in ipairs(config.entities or {}) do
        if type(entity.group) == "string" and entity.group ~= "" then
            return true
        end
    end
    return false
end

--- Returns the number of grid columns (clamped to 1..4) and an optional warning message.
function Panel.columns(config)
    local value = config.columns
    if value == nil then
        return DEFAULT_COLUMNS
    end
    if type(value) ~= "number" or value ~= math.floor(value) then
        return DEFAULT_COLUMNS, string.format("columns must be a whole number, using %d", DEFAULT_COLUMNS)
    end
    if value < MIN_COLUMNS or value > MAX_COLUMNS then
        local clamped = math.min(MAX_COLUMNS, math.max(MIN_COLUMNS, value))
        return clamped, string.format("columns %d is outside %d..%d, using %d", value, MIN_COLUMNS, MAX_COLUMNS, clamped)
    end
    return value
end

--- Builds the grid sections in display order.
-- Grouped entities get one section per group name, in order of first appearance (non-contiguous members merge).
-- Ungrouped entities form one trailing section without a title.
-- Each section's cells are padded with Panel.FILLER so its length is a multiple of `columns`.
-- Returns a list of { title = string|nil, cells = { entity | Panel.FILLER, ... } }.
function Panel.buildSections(entities, columns)
    local per_column = math.max(MIN_COLUMNS, columns)
    local sections, by_title = {}, {}
    local ungrouped = { title = nil, cells = {} }

    for _, entity in ipairs(entities) do
        local group = entity.group
        if type(group) == "string" and group ~= "" then
            local section = by_title[group]
            if not section then
                section = { title = group, cells = {} }
                by_title[group] = section
                table.insert(sections, section)
            end
            table.insert(section.cells, entity)
        else
            table.insert(ungrouped.cells, entity)
        end
    end

    if #ungrouped.cells > 0 then
        table.insert(sections, ungrouped)
    end

    for _, section in ipairs(sections) do
        while #section.cells % per_column ~= 0 do
            table.insert(section.cells, Panel.FILLER)
        end
    end

    return sections
end

--- Splits a list into rows of at most `size` items.
function Panel.rows(list, size)
    local rows = {}
    for first = 1, #list, size do
        local row = {}
        for i = first, math.min(first + size - 1, #list) do
            table.insert(row, list[i])
        end
        table.insert(rows, row)
    end
    return rows
end

--- A lamp is an entity that opens the control popover instead of running an action.
-- Either `lamp = true`, or the older `brightness_levels` key (its levels are no longer used).
function Panel.isLamp(entity)
    return entity.lamp == true or entity.brightness_levels ~= nil
end

--- Returns an error message for a lamp with an unusable target, or nil when it is fine.
function Panel.validateLamp(entity)
    if type(entity.target) ~= "string" or entity.target:match("^light%.[%w_]+$") == nil then
        return "a lamp needs one light entity as target, for example light.ceiling"
    end
    return nil
end

--- Reads what a lamp can do, from a Home Assistant state object.
-- Returns a table:
--   on              boolean
--   brightness      boolean  (the lamp can dim)
--   brightness_pct  1..100 or nil (nil when the lamp is off or reports no brightness)
--   color_temp      boolean  (the lamp reports a Kelvin range)
--   kelvin_min, kelvin_max  numbers or nil
--   kelvin          number or nil (the current colour temperature)
function Panel.lampCapabilities(state)
    local attrs = (state and state.attributes) or {}
    local modes = {}
    for _, mode in ipairs(attrs.supported_color_modes or {}) do
        modes[mode] = true
    end

    local caps = { on = (state ~= nil) and (state.state == "on") }

    -- A lamp can dim when it reports brightness, or supports any colour mode other than plain on/off
    local can_dim = false
    for mode in pairs(modes) do
        if mode ~= "onoff" then
            can_dim = true
        end
    end
    caps.brightness = attrs.brightness ~= nil or can_dim

    if caps.on and type(attrs.brightness) == "number" then
        caps.brightness_pct = math.max(1, math.min(100, math.floor(attrs.brightness / 255 * 100 + 0.5)))
    end

    caps.kelvin_min = attrs.min_color_temp_kelvin
    caps.kelvin_max = attrs.max_color_temp_kelvin
    caps.kelvin = attrs.color_temp_kelvin
    caps.color_temp = modes.color_temp == true and type(caps.kelvin_min) == "number"
        and type(caps.kelvin_max) == "number" and caps.kelvin_max > caps.kelvin_min
    return caps
end

--- Starting value of the brightness slider: the lamp's brightness, or 100 when it is off.
function Panel.brightnessStart(caps)
    return caps.brightness_pct or 100
end

--- Starting value of the colour slider: the lamp's Kelvin, or the middle of its range when unknown.
function Panel.kelvinStart(caps)
    if type(caps.kelvin) == "number" then
        return math.max(caps.kelvin_min, math.min(caps.kelvin_max, caps.kelvin))
    end
    return math.floor((caps.kelvin_min + caps.kelvin_max) / 2)
end

--- Status line for the popover, "On" or "Off".
function Panel.statusText(caps)
    return caps.on and "On" or "Off"
end

return Panel
