--- Pure helpers for the grouped grid panel and the lamp control popover.
-- No KOReader requires in this file, so it can be unit-tested with plain Lua 5.1.

local Panel = {}

--- Sentinel for empty grid cells that pad the last row of a section.
Panel.FILLER = {}

local MIN_COLUMNS, MAX_COLUMNS, DEFAULT_COLUMNS = 1, 4, 2

--- Number of segments on each lamp slider. Segment n means n * 10 % brightness.
Panel.SEGMENTS = 10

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

--- Maps a 1..SEGMENTS position to a colour temperature in Kelvin, rounded to 50 K.
function Panel.kelvinForPosition(position, kelvin_min, kelvin_max)
    local fraction = (position - 1) / (Panel.SEGMENTS - 1)
    local kelvin = kelvin_min + (kelvin_max - kelvin_min) * fraction
    local rounded = math.floor(kelvin / 50 + 0.5) * 50
    -- Rounding can overshoot the lamp's range, so keep the result inside it
    return math.max(kelvin_min, math.min(kelvin_max, rounded))
end

--- Maps a Kelvin value to the nearest 1..SEGMENTS position.
function Panel.positionForKelvin(kelvin, kelvin_min, kelvin_max)
    if kelvin_max <= kelvin_min then
        return 1
    end
    local fraction = (kelvin - kelvin_min) / (kelvin_max - kelvin_min)
    local position = math.floor(1 + fraction * (Panel.SEGMENTS - 1) + 0.5)
    return math.max(1, math.min(Panel.SEGMENTS, position))
end

--- Reads what a lamp can do and where its sliders should sit, from a Home Assistant state object.
-- Returns a table:
--   on            boolean
--   brightness    boolean  (the lamp can dim)
--   brightness_pos 0..SEGMENTS (0 when the lamp is off)
--   color_temp    boolean  (the lamp reports a Kelvin range)
--   temp_pos      1..SEGMENTS or nil
--   kelvin_min, kelvin_max, kelvin  numbers or nil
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

    local percent_of_255 = type(attrs.brightness) == "number" and attrs.brightness / 255 or nil
    if caps.on and percent_of_255 then
        caps.brightness_pos = math.max(1, math.min(Panel.SEGMENTS, math.ceil(percent_of_255 * Panel.SEGMENTS - 0.0001)))
    else
        caps.brightness_pos = 0
    end

    caps.kelvin_min = attrs.min_color_temp_kelvin
    caps.kelvin_max = attrs.max_color_temp_kelvin
    caps.kelvin = attrs.color_temp_kelvin
    caps.color_temp = modes.color_temp == true and type(caps.kelvin_min) == "number"
        and type(caps.kelvin_max) == "number" and caps.kelvin_max > caps.kelvin_min
    if caps.color_temp then
        if caps.on and type(caps.kelvin) == "number" then
            caps.temp_pos = Panel.positionForKelvin(caps.kelvin, caps.kelvin_min, caps.kelvin_max)
        else
            caps.temp_pos = 0
        end
    end
    return caps
end

--- Applies a ButtonProgressWidget callback value to a position.
-- `tap` is "-", "+", a segment number, or anything else (ignored, e.g. the "more" button).
function Panel.applyTap(current, tap)
    if tap == "-" then
        return math.max(1, current - 1)
    elseif tap == "+" then
        return math.min(Panel.SEGMENTS, current + 1)
    elseif type(tap) == "number" and tap >= 1 and tap <= Panel.SEGMENTS then
        return tap
    end
    return current
end

--- Status line for the popover title, e.g. "On · 80 % · 3000 K" or "Off".
function Panel.statusText(caps)
    if not caps.on then
        return "Off"
    end
    local parts = {}
    if caps.brightness then
        table.insert(parts, string.format("%d %%", caps.brightness_pos * 10))
    end
    if caps.color_temp and caps.temp_pos and caps.temp_pos > 0 then
        table.insert(parts, string.format("%d K", Panel.kelvinForPosition(caps.temp_pos, caps.kelvin_min, caps.kelvin_max)))
    end
    if #parts == 0 then
        return "On"
    end
    return "On · " .. table.concat(parts, " · ")
end

return Panel
