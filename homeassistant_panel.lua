--- Pure helpers for the grouped grid panel and lamp brightness popovers.
-- No KOReader requires in this file, so it can be unit-tested with plain Lua 5.1.

local Panel = {}

--- Sentinel for empty grid cells that pad the last row of a section.
Panel.FILLER = {}

local MIN_COLUMNS, MAX_COLUMNS, DEFAULT_COLUMNS = 1, 4, 2
local MIN_LEVEL, MAX_LEVEL = 1, 100

--- Grouped mode is on when the config sets `columns` or any entity has a `group`.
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

--- Validates brightness_levels (percentages 1..100).
-- Returns a sorted, de-duplicated list, or nil plus an error message.
function Panel.validateLevels(levels)
    if type(levels) ~= "table" then
        return nil, "brightness_levels must be a list of percentages from 1 to 100"
    end
    -- Count every key, not just the sequence: ipairs would stop at a hole and skip the rest silently
    local count = 0
    for _ in pairs(levels) do
        count = count + 1
    end
    local seen, cleaned = {}, {}
    for i = 1, count do
        local level = levels[i]
        if type(level) ~= "number" or level ~= math.floor(level) or level < MIN_LEVEL or level > MAX_LEVEL then
            return nil, "brightness_levels must be a list of whole numbers from 1 to 100"
        end
        if not seen[level] then
            seen[level] = true
            table.insert(cleaned, level)
        end
    end
    if #cleaned == 0 then
        return nil, "brightness_levels is empty"
    end
    table.sort(cleaned)
    return cleaned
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

--- Text shown for a brightness level, e.g. "25 %".
function Panel.percentLabel(percent)
    return string.format("%d %%", percent)
end

--- Choices for a lamp popover: Off first, then one choice per brightness level.
-- Every choice is a plain entity table for onActivateHAEvent. `text` is the button text,
-- `label` is used in messages, and `quiet` hides the success message.
function Panel.popoverChoices(entity)
    local choices = {
        {
            text = "Off",
            label = entity.label .. ": Off",
            action = "light.turn_off",
            target = entity.target,
            quiet = true,
        },
    }
    for _, percent in ipairs(entity.levels or {}) do
        table.insert(choices, {
            text = Panel.percentLabel(percent),
            label = entity.label .. ": " .. Panel.percentLabel(percent),
            action = "light.turn_on",
            target = entity.target,
            data = { brightness_pct = percent },
            quiet = true,
        })
    end
    return choices
end

return Panel
