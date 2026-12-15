-- Unit tests for homeassistant_warmth_sync.lua: the warmth mapping, the poll loop with fake dependencies
-- (reads, partial lines, backoff, stop), and the child protocol (Sync.runChild) with a fake WebSocket and JSON.
-- Run from the repository root: lua5.1 tests/sync_test.lua
package.path = "./?.lua;" .. package.path
local Sync = require("homeassistant_warmth_sync")

local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. name .. (detail and (" -- " .. detail) or ""))
    end
end

local function tmp_path(tag)
    return string.format("/tmp/ha_sync_test_%s_%d.log", tag, math.random(100000, 999999))
end

local function write_file(path, text, mode)
    local f = assert(io.open(path, mode or "w"))
    f:write(text)
    f:close()
end

local function read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

--- Fake dependencies for Sync.new; everything the sync does is recorded in the returned table
local function fake_deps(out_path, opts)
    opts = opts or {}
    local d = { applied = {}, forks = {}, terminated = {}, scheduled = {}, stops = {}, child_done = false }
    d.deps = {
        config = {}, entity_id = "light.ceiling", range = { min = 2702, max = 6535 },
        apply = function(warmth) table.insert(d.applied, warmth) end,
        fork = function(task)
            table.insert(d.forks, task)
            if opts.no_fork then return nil end
            return 7
        end,
        is_done = function() return d.child_done end,
        terminate = function(pid) table.insert(d.terminated, pid) end,
        UIManager = {
            scheduleIn = function(_, delay, fn) table.insert(d.scheduled, { delay = delay, fn = fn }) end,
        },
        on_stop = function(reason) table.insert(d.stops, reason) end,
        out_path = out_path,
    }
    return d
end

-- 1. Warmth mapping -----------------------------------------------------------------------------------------
check("warmth: lowest kelvin is 100 (warmest)", Sync.warmthFor(2702, 2702, 6535) == 100)
check("warmth: highest kelvin is 0 (coolest)", Sync.warmthFor(6535, 2702, 6535) == 0)
check("warmth: middle of the range is 50", Sync.warmthFor(4618.5, 2702, 6535) == 50)
check("warmth: 3000 K is 92", Sync.warmthFor(3000, 2702, 6535) == 92)
check("warmth: below the range clamps to 100", Sync.warmthFor(1000, 2702, 6535) == 100)
check("warmth: above the range clamps to 0", Sync.warmthFor(9000, 2702, 6535) == 0)
check("warmth: an empty range gives nil", Sync.warmthFor(3000, 6535, 6535) == nil)
check("warmth: a non-number gives nil", Sync.warmthFor("3000", 2702, 6535) == nil)

-- 2. Start, read lines, apply once per change, stop -----------------------------------------------------------
do
    local path = tmp_path("a")
    local d = fake_deps(path)
    local sync = Sync.new(d.deps)
    sync:start()
    check("start: child forked once", #d.forks == 1)
    check("start: poll scheduled 1 s ahead", #d.scheduled == 1 and d.scheduled[1].delay == 1)

    write_file(path, "R\nK 3000 2702 6535\n")
    sync:poll()
    check("poll: a colour line applies warmth 92", #d.applied == 1 and d.applied[1] == 92)

    write_file(path, "K 3000 2702 6535\n", "a")
    sync:poll()
    check("poll: the same warmth is not applied twice", #d.applied == 1)

    write_file(path, "K 6535 2702 6535\nK 2702 2702 6535\n", "a")
    sync:poll()
    check("poll: only the latest colour in one read is applied", #d.applied == 2 and d.applied[2] == 100)
    check("poll: keeps polling", #d.scheduled >= 3)

    sync:stop()
    check("stop: the child is terminated", d.terminated[1] == 7)
    check("stop: the output file is removed", read_file(path) == nil)
    check("stop: no reason, so no message", #d.stops == 0)
    local before = #d.scheduled
    sync:poll()
    check("stop: a poll after stop does nothing", #d.scheduled == before)
end

-- 3. An unfinished line waits for its newline ----------------------------------------------------------------
do
    local path = tmp_path("b")
    local d = fake_deps(path)
    local sync = Sync.new(d.deps)
    sync:start()
    write_file(path, "K 3000 2702")
    sync:poll()
    check("partial: an unfinished line is not applied", #d.applied == 0)
    write_file(path, " 6535\n", "a")
    sync:poll()
    check("partial: the completed line is applied", #d.applied == 1 and d.applied[1] == 92)
    sync:stop()
end

-- 4. Backoff after the child drops, then give up --------------------------------------------------------------
do
    local path = tmp_path("c")
    local d = fake_deps(path)
    local sync = Sync.new(d.deps)
    sync:start()
    local delays = {}
    for _ = 1, 7 do
        d.child_done = true
        local before = #d.scheduled
        sync:poll()
        if not sync.active then break end
        -- The first entry this poll added is the retry; the poll itself is added after it
        local retry = d.scheduled[before + 1]
        table.insert(delays, retry.delay)
        d.child_done = false
        retry.fn()   -- the retry starts the child again
    end
    check("backoff: retries wait 5, 10, 30, 60, 60, 60 seconds", table.concat(delays, ",") == "5,10,30,60,60,60",
        table.concat(delays, ","))
    check("backoff: one start plus six retries", #d.forks == 7, tostring(#d.forks))
    check("backoff: gives up with a message", #d.stops == 1
        and d.stops[1]:find("Lost the Home Assistant connection", 1, true) == 1, tostring(d.stops[1]))
    check("backoff: the output file is removed", read_file(path) == nil)
end

-- 5. A ready line resets the backoff ------------------------------------------------------------------------
do
    local path = tmp_path("d")
    local d = fake_deps(path)
    local sync = Sync.new(d.deps)
    sync:start()
    d.child_done = true
    sync:poll()                                  -- first drop: retry in 5 s
    d.child_done = false
    d.scheduled[#d.scheduled - 1].fn()            -- the retry starts the child again (not the poll)
    write_file(path, "R\n", "a")                 -- it connects, then drops again
    d.child_done = true
    local before = #d.scheduled
    sync:poll()
    check("ready: the next retry is back to 5 s", d.scheduled[before + 1].delay == 5,
        tostring(d.scheduled[before + 1] and d.scheduled[before + 1].delay))
    sync:stop()
end

-- 6. The token is rejected: stop at once, with a message and no retry -----------------------------------------
do
    local path = tmp_path("e")
    local d = fake_deps(path)
    local sync = Sync.new(d.deps)
    sync:start()
    write_file(path, "E auth invalid_auth\n")
    d.child_done = true
    sync:poll()
    check("auth: the sync stops", sync.active == false)
    check("auth: the message names the token", d.stops[1] == "Home Assistant rejected the access token",
        tostring(d.stops[1]))
    check("auth: no retry is queued", #d.scheduled == 1)
    check("auth: the output file is removed", read_file(path) == nil)
end

-- 7. The child cannot be started ------------------------------------------------------------------------------
do
    local path = tmp_path("f")
    local d = fake_deps(path, { no_fork = true })
    local sync = Sync.new(d.deps)
    sync:start()
    check("spawn failure: stops with a message",
        d.stops[1] == "Could not start the Home Assistant connection", tostring(d.stops[1]))
    check("spawn failure: no poll is scheduled", #d.scheduled == 0)
end

-- 8. The child's protocol, with a fake WebSocket and JSON module -----------------------------------------------
--- Runs Sync.runChild with the given inbound messages (as Lua tables); returns the output file content
-- and the objects the child sent to Home Assistant.
local function run_child(inbound, connect_err)
    local out = tmp_path("child")
    local sent, objects, queue = {}, {}, {}
    for i, obj in ipairs(inbound) do
        local token = "in#" .. i
        objects[token] = obj
        table.insert(queue, token)
    end

    package.loaded["rapidjson"] = {
        encode = function(obj)
            table.insert(sent, obj)
            return "sent#" .. #sent
        end,
        decode = function(text) return objects[text] end,
    }
    package.loaded["homeassistant_ws"] = {
        connect = function()
            if connect_err then return nil, connect_err end
            return { settimeout = function() end }
        end,
        channel = function()
            return function() end, function() end, function() return "KKKK" end
        end,
        readMessage = function()
            local token = table.remove(queue, 1)
            if not token then return nil, "closed" end
            return token
        end,
        encodeText = function(text) return text end,
    }

    local cfg = { host = "ha.local", port = 8123, https = false, token = "SECRET", idle_timeout = 5 }
    Sync.runChild(cfg, "light.ceiling", out)
    local content = read_file(out) or ""
    os.remove(out)
    package.loaded["rapidjson"] = nil
    package.loaded["homeassistant_ws"] = nil
    return content, sent
end

-- The lamp's colour change, as delivered by subscribe_trigger (variables.trigger, with to_state)
local function trigger_event(entity, kelvin)
    return { id = 1, type = "event", event = { variables = { trigger = {
        platform = "state", entity_id = entity,
        to_state = { entity_id = entity, state = "on", attributes = {
            color_temp_kelvin = kelvin, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535 } } } } } }
end

do
    local content, sent = run_child({
        { type = "auth_required", ha_version = "2027.1" },
        { type = "auth_ok" },
        { id = 1, type = "result", success = true },                 -- subscribe_trigger accepted
        { id = 2, type = "result", success = true, result = {        -- get_states: the current colour
            { entity_id = "light.desk", state = "on", attributes = { color_temp_kelvin = 3000 } },
            { entity_id = "light.ceiling", state = "on", attributes = {
                color_temp_kelvin = 4000, min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535 } },
        } },
        trigger_event("light.ceiling", 3500),                        -- a change of this lamp
        { id = 1, type = "event", event = { variables = { trigger = {  -- a change of another lamp: ignored
            entity_id = "light.desk", to_state = { attributes = { color_temp_kelvin = 3000 } } } } } },
        { id = 1, type = "event", event = { variables = { trigger = {  -- a brightness-only change: no colour
            entity_id = "light.ceiling", to_state = { attributes = { brightness = 100 } } } } } },
    })
    check("child: ready, the current colour from get_states, then this lamp's changes, then the end",
        content == "R\nK 4000 2702 6535\nK 3500 2702 6535\nE closed\n", content)
    check("child: the first message sent is the auth with the token",
        sent[1] ~= nil and sent[1].type == "auth" and sent[1].access_token == "SECRET")
    check("child: the token is never written to the output file", content:find("SECRET", 1, true) == nil)
    check("child: subscribes with a state trigger on this lamp's colour attribute",
        sent[2] ~= nil and sent[2].type == "subscribe_trigger" and sent[2].trigger.platform == "state"
        and sent[2].trigger.entity_id == "light.ceiling" and sent[2].trigger.attribute == "color_temp_kelvin")
    check("child: asks for the current states after subscribing",
        sent[3] ~= nil and sent[3].type == "get_states" and sent[3].id == 2)
    check("child: no event subscription when the trigger is accepted", #sent == 3, tostring(#sent))
end

-- Older Home Assistant: subscribe_trigger refused, so subscribe_events is used and the lamp is picked out here
do
    local content, sent = run_child({
        { type = "auth_required" },
        { type = "auth_ok" },
        { id = 1, type = "result", success = false, error = { code = "unknown_command" } },
        { id = 1, type = "result", success = true },
        { id = 2, type = "result", success = true, result = {} },
        { id = 1, type = "event", event = { event_type = "state_changed", data = {
            entity_id = "light.desk", new_state = { attributes = { color_temp_kelvin = 3000 } } } } },
        { id = 1, type = "event", event = { event_type = "state_changed", data = {
            entity_id = "light.ceiling", new_state = { attributes = { color_temp_kelvin = 3300,
                min_color_temp_kelvin = 2702, max_color_temp_kelvin = 6535 } } } } },
    })
    check("fallback: ready, then only this lamp's state_changed events",
        content == "R\nK 3300 2702 6535\nE closed\n", content)
    check("fallback: subscribe_trigger was tried first, then subscribe_events",
        sent[2] ~= nil and sent[2].type == "subscribe_trigger" and sent[3] ~= nil and sent[3].type == "subscribe_events"
        and sent[3].event_type == "state_changed")
end

do
    local content = run_child({ { type = "auth_required" }, { type = "invalid_auth" } })
    check("child: a rejected token is reported as an auth error", content == "E auth invalid_auth\n", content)
end

do
    local content = run_child({}, "connect: connection refused")
    check("child: a failed connect is reported", content == "E connect: connection refused\n", content)
end

print(string.format("sync_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
