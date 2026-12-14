-- Prints the observable flat-mode behaviour of a plugin copy, for diffing old vs new.
-- Usage: lua5.1 tests/golden_dump.lua <plugin_dir> <config_file>
-- Run once against the baseline copy and once against the new copy; the output must be identical.
local plugin_dir, config_file = arg[1], arg[2]
local H = dofile("tests/harness.lua")

local f = assert(io.open(config_file, "r"))
H.write_config(f:read("*a"))
f:close()

local plugin, rec = H.load(plugin_dir)

print("== dispatcher ==")
local ids = {}
for id in pairs(rec.dispatch) do table.insert(ids, id) end
table.sort(ids)
for _, id in ipairs(ids) do
    print(id, H.serialize(rec.dispatch[id]))
end

print("== tools menu ==")
local menu = {}
plugin:addToMainMenu(menu)
for _, item in ipairs(menu.homeassistant.sub_item_table) do
    print(tostring(item.text), tostring(item.enabled), item.callback and "<fn>" or "nil")
end
print("sorting_hint", menu.homeassistant.sorting_hint)

print("== all-entities dialog ==")
plugin:onShowHAButtonDialog()
print(H.serialize(H.last_dialog(rec)))

print("== activations ==")
for _, entity in ipairs(plugin.config.entities) do
    rec.api_calls = {}
    rec.infos = {}
    rec.api_result = true
    rec.api_error = nil
    plugin:onActivateHAEvent(entity)
    print("entity:", entity.label)
    print(H.serialize(rec.api_calls))
    print(H.serialize(rec.infos))
end

print("== warnings ==")
for _, w in ipairs(rec.warnings) do print(w) end
