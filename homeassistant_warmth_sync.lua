-- Screen warmth sync: keeps the Kindle's warm light level in step with one lamp's colour temperature.
--
-- Home Assistant pushes the lamp's colour temperature changes over its WebSocket API
-- (subscribe_trigger: a state trigger on the lamp's color_temp_kelvin attribute), so a small child
-- process holds that connection (Sync.runChild) and appends each colour temperature change to a file. The parent (Sync:poll, every second) reads the new lines and
-- sets the screen warmth. Doing the socket work in a child keeps the reader responsive.

local Sync = {}
Sync.__index = Sync

-- Reconnect delays in seconds after the child drops; after the last one the sync stops
local RETRY_DELAYS = { 5, 10, 30, 60, 60, 60 }

--- Maps a colour temperature onto KOReader's 0..100 warmth scale (100 = warmest = lowest Kelvin).
-- Returns nil when the lamp's range is unusable.
function Sync.warmthFor(kelvin, kmin, kmax)
    if type(kelvin) ~= "number" or type(kmin) ~= "number" or type(kmax) ~= "number" or kmax <= kmin then
        return nil
    end
    local frac = (kmax - kelvin) / (kmax - kmin)
    frac = math.max(0, math.min(1, frac))
    return math.floor(frac * 100 + 0.5)
end

--- Creates a sync for one light.
-- deps: config {host, port, https, token}, entity_id, range {min, max},
--       apply(warmth), fork(task) -> pid, is_done(pid) -> bool, terminate(pid),
--       UIManager, on_stop(reason), out_path (optional, for tests)
function Sync.new(deps)
    local self = setmetatable({}, Sync)
    self.deps = deps
    self.active = false
    self.offset = 0
    self.attempts = 0
    self.last_warmth = nil
    return self
end

--- Starts the child and the once-a-second poll. Safe to call once per Sync.
function Sync:start()
    local deps = self.deps
    self.out_path = deps.out_path
        or string.format("/tmp/ha_warmth_sync_%d_%d.log", os.time(), math.random(100000, 999999))
    self.active = true
    self.offset = 0
    self.attempts = 0
    self:spawn()
    if self.active then self:schedule() end
end

--- Applies a colour temperature now (used right after the checkbox is ticked).
function Sync:applyKelvin(kelvin, kmin, kmax)
    local warmth = Sync.warmthFor(kelvin, kmin or self.deps.range.min, kmax or self.deps.range.max)
    if warmth and warmth ~= self.last_warmth then
        self.last_warmth = warmth
        self.deps.apply(warmth)
    end
end

function Sync:spawn()
    local deps = self.deps
    self.last_error = nil
    self.pid = deps.fork(function()
        Sync.runChild(deps.config, deps.entity_id, self.out_path)
    end)
    if not self.pid then
        self:stop("Could not start the Home Assistant connection")
    end
end

function Sync:schedule()
    self.deps.UIManager:scheduleIn(1, function() self:poll() end)
end

--- Reads new child output, applies colour changes, and handles a child that has exited.
function Sync:poll()
    if not self.active then return end
    self:readLines()
    if self.pid and self.deps.is_done(self.pid) then
        self.pid = nil
        self:childExited()
    end
    if self.active then self:schedule() end
end

function Sync:readLines()
    local f = io.open(self.out_path, "r")
    if not f then return end
    f:seek("set", self.offset)
    local data = f:read("*a") or ""
    f:close()
    -- Only complete lines are consumed; a partial last line waits for the next poll
    local last_nl = data:match(".*()\n")
    if not last_nl then return end
    self.offset = self.offset + last_nl
    local latest_k
    for line in data:sub(1, last_nl):gmatch("[^\n]+") do
        local tag, a, b, c = line:match("^(%u)%s*(%S*)%s*(%S*)%s*(%S*)")
        if tag == "R" then
            self.attempts = 0
        elseif tag == "K" then
            latest_k = { tonumber(a), tonumber(b), tonumber(c) }
        elseif tag == "E" then
            self.last_error = line:sub(3)
        end
    end
    if latest_k and latest_k[1] then
        local kmin = (latest_k[2] or 0) > 0 and latest_k[2] or self.deps.range.min
        local kmax = (latest_k[3] or 0) > 0 and latest_k[3] or self.deps.range.max
        self:applyKelvin(latest_k[1], kmin, kmax)
    end
end

function Sync:childExited()
    local err = self.last_error or "connection closed"
    if err:find("auth", 1, true) then
        self:stop("Home Assistant rejected the access token")
        return
    end
    self.attempts = self.attempts + 1
    local delay = RETRY_DELAYS[self.attempts]
    if not delay then
        self:stop("Lost the Home Assistant connection (" .. err .. ")")
        return
    end
    self.deps.UIManager:scheduleIn(delay, function()
        if self.active and not self.pid then self:spawn() end
    end)
end

--- Stops the child and the poll. Removes the output file. The reason (if any) is reported once.
function Sync:stop(reason)
    if self.pid then
        self.deps.terminate(self.pid)
        self.pid = nil
    end
    self.active = false
    if self.out_path then os.remove(self.out_path) end
    if reason and self.deps.on_stop then self.deps.on_stop(reason) end
end

-- ---------------------------------------------------------------------------
-- Child process: holds the WebSocket and appends lines to the output file.
-- Lines: "R" ready, "K <kelvin> <min> <max>" colour temperature, "E <reason>" error (then exit).
-- The token is only sent over the socket and never written to the file.
-- ---------------------------------------------------------------------------

function Sync.runChild(cfg, entity_id, out_path)
    local WS = require("homeassistant_ws")
    local rapidjson = require("rapidjson")

    local function emit(line)
        local f = io.open(out_path, "a")
        if f then
            f:write(line, "\n")
            f:close()
        end
    end

    local sock, err = WS.connect({
        host = cfg.host, port = cfg.port, https = cfg.https, path = "/api/websocket",
    })
    if not sock then
        return emit("E " .. tostring(err))
    end
    -- No traffic for this long counts as a dropped connection; the parent then reconnects and resyncs
    sock:settimeout(cfg.idle_timeout or 300)

    local recv, send, key = WS.channel(sock)
    local function read()
        local text, rerr = WS.readMessage(recv, send, key)
        if not text then return nil, rerr end
        local ok, msg = pcall(rapidjson.decode, text)
        if not ok or type(msg) ~= "table" then return nil, "bad message" end
        return msg
    end
    local function send_json(obj)
        send(WS.encodeText(rapidjson.encode(obj), key()))
    end

    local msg, rerr = read()
    if not msg or msg.type ~= "auth_required" then
        return emit("E no auth_required (" .. tostring(rerr) .. ")")
    end
    send_json({ type = "auth", access_token = cfg.token })
    msg, rerr = read()
    if not msg or msg.type ~= "auth_ok" then
        return emit("E auth " .. tostring(msg and msg.type or rerr))
    end

    -- Wait for the reply to request `id`; returns the result message, or nil after an error
    local function result_of(id)
        while true do
            msg, rerr = read()
            if not msg then return nil, rerr end
            if msg.id == id and msg.type == "result" then return msg end
        end
    end

    -- Only this lamp's colour temperature changes: a state trigger on its colour attribute.
    -- Older Home Assistant versions lack subscribe_trigger; they get subscribe_events, which sends
    -- every state change in the house, so the lamp is picked out in handle_event below.
    send_json({ id = 1, type = "subscribe_trigger", trigger = {
        platform = "state", entity_id = entity_id, attribute = "color_temp_kelvin" } })
    local sub, serr = result_of(1)
    if not sub then return emit("E " .. tostring(serr)) end
    if not sub.success then
        send_json({ id = 1, type = "subscribe_events", event_type = "state_changed" })
        sub, serr = result_of(1)
        if not sub then return emit("E " .. tostring(serr)) end
        if not sub.success then return emit("E subscribe failed") end
    end
    emit("R")

    local function emit_kelvin(state)
        local attrs = type(state) == "table" and state.attributes
        if attrs and type(attrs.color_temp_kelvin) == "number" then
            emit(string.format("K %d %d %d", attrs.color_temp_kelvin,
                attrs.min_color_temp_kelvin or 0, attrs.max_color_temp_kelvin or 0))
        end
    end

    -- Read the lamp's current colour now. Home Assistant does not replay changes that happened
    -- while this socket was down, so a reconnect would otherwise leave the old warmth in place.
    send_json({ id = 2, type = "get_states" })
    while true do
        msg, rerr = read()
        if not msg then return emit("E " .. tostring(rerr)) end
        if msg.id == 2 and msg.type == "result" then
            for _, st in ipairs(msg.success and msg.result or {}) do
                if st.entity_id == entity_id then emit_kelvin(st) end
            end
            break
        end
    end

    local function handle_event(event_msg)
        if event_msg.type ~= "event" or not event_msg.event then return end
        local trig = event_msg.event.variables and event_msg.event.variables.trigger
        if trig then
            -- subscribe_trigger: a change of this lamp's colour temperature
            if trig.entity_id == entity_id then emit_kelvin(trig.to_state) end
        elseif event_msg.event.event_type == "state_changed" then
            -- subscribe_events fallback: every state change, so pick out this lamp
            local data = event_msg.event.data or {}
            if data.entity_id == entity_id then emit_kelvin(data.new_state) end
        end
    end

    while true do
        msg, rerr = read()
        if not msg then return emit("E " .. tostring(rerr)) end
        handle_event(msg)
    end
end

return Sync
