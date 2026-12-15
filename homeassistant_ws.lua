-- Minimal WebSocket client (RFC 6455) for the Home Assistant WebSocket API.
-- Used only by the screen-warmth sync child process (homeassistant_warmth_sync.lua).
-- The frame, mask and base64 helpers are pure Lua and are unit-tested without sockets;
-- WS.connect and WS.readMessage use LuaSocket and LuaSec, which exist only inside KOReader.

local WS = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- Limits: a frame or a whole message larger than this is refused. The sizes come from the server,
-- so the check happens before anything is allocated. get_states on a large house is the biggest read.
WS.MAX_PAYLOAD = 16 * 1024 * 1024
-- The device's CA bundle. WS.connect fails closed (sends nothing) when it cannot be loaded.
WS.CA_FILE = "/etc/ssl/certs/ca-certificates.crt"

--- Base64-encodes a binary string (used for Sec-WebSocket-Key).
function WS.base64(data)
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local n = (a or 0) * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
            .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

--- Bitwise XOR of two byte values (0..255) without the bit library.
local function bxor(a, b)
    local r, p = 0, 1
    while a > 0 or b > 0 do
        if (a % 2) ~= (b % 2) then r = r + p end
        a, b = math.floor(a / 2), math.floor(b / 2)
        p = p * 2
    end
    return r
end

--- Applies the 4-byte masking key to a payload (the same call masks and unmasks).
function WS.mask(payload, key)
    local out = {}
    for i = 1, #payload do
        out[i] = string.char(bxor(payload:byte(i), key:byte((i - 1) % 4 + 1)))
    end
    return table.concat(out)
end

--- Builds one masked client text frame (clients must mask every frame).
function WS.encodeText(payload, key)
    local n = #payload
    local header
    if n < 126 then
        header = string.char(0x81, 0x80 + n)
    elseif n < 65536 then
        header = string.char(0x81, 0x80 + 126, math.floor(n / 256), n % 256)
    else
        header = string.char(0x81, 0x80 + 127, 0, 0, 0, 0,
            math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
            math.floor(n / 256) % 256, n % 256)
    end
    return header .. key .. WS.mask(payload, key)
end

--- Builds one masked pong frame that answers a ping.
function WS.encodePong(payload, key)
    return string.char(0x8A, 0x80 + #payload) .. key .. WS.mask(payload, key)
end

--- Reads one frame using recv(n), which must return exactly n bytes or nil, err.
-- Returns fin (boolean), opcode (number), payload (string); or nil, err.
function WS.readFrame(recv)
    local head, err = recv(2)
    if not head then return nil, err end
    local b1, b2 = head:byte(1, 2)
    local fin = b1 >= 128
    local opcode = b1 % 16
    local len = b2 % 128
    if len == 126 then
        local ext, err2 = recv(2)
        if not ext then return nil, err2 end
        len = ext:byte(1) * 256 + ext:byte(2)
    elseif len == 127 then
        local ext, err2 = recv(8)
        if not ext then return nil, err2 end
        len = 0
        for i = 1, 8 do len = len * 256 + ext:byte(i) end
    end
    -- Refuse the frame before reading or allocating its payload
    if len > WS.MAX_PAYLOAD then return nil, "frame too large" end
    local key
    if b2 >= 128 then -- servers never mask, but tolerate it
        key, err = recv(4)
        if not key then return nil, err end
    end
    local payload = ""
    if len > 0 then
        payload, err = recv(len)
        if not payload then return nil, err end
    end
    if key then payload = WS.mask(payload, key) end
    return fin, opcode, payload
end

--- Reads one complete text message, answering pings with pongs.
-- send(frame) writes raw bytes; key() returns a fresh 4-byte masking key.
-- Returns the message text, or nil and an error string (including "closed").
function WS.readMessage(recv, send, key)
    local parts, total = {}, 0
    while true do
        local fin, opcode, payload = WS.readFrame(recv)
        if fin == nil then return nil, opcode end
        if opcode == 8 then
            return nil, "closed"
        elseif opcode == 9 then
            send(WS.encodePong(payload, key()))
        elseif opcode == 1 or opcode == 0 then
            total = total + #payload
            if total > WS.MAX_PAYLOAD then return nil, "message too large" end
            parts[#parts + 1] = payload
            if fin then return table.concat(parts) end
        end
        -- pong (10) and other opcodes are ignored
    end
end

--- Returns the HTTP upgrade request for the given host header, path and base64 key.
function WS.handshakeRequest(host_header, path, key)
    return "GET " .. path .. " HTTP/1.1\r\n"
        .. "Host: " .. host_header .. "\r\n"
        .. "Upgrade: websocket\r\n"
        .. "Connection: Upgrade\r\n"
        .. "Sec-WebSocket-Key: " .. key .. "\r\n"
        .. "Sec-WebSocket-Version: 13\r\n\r\n"
end

--- Lower-cases and matches one host name against a certificate name. "*.example.com" matches
-- exactly one label in front of example.com (not "example.com" itself, and not "a.b.example.com").
local function name_matches(pattern, host)
    pattern, host = pattern:lower(), host:lower()
    if pattern == host then return true end
    if pattern:sub(1, 2) == "*." then
        local suffix = pattern:sub(2) -- ".example.com"
        if #host > #suffix and host:sub(-#suffix) == suffix then
            local label = host:sub(1, #host - #suffix)
            return label ~= "" and not label:find(".", 1, true)
        end
    end
    return false
end

--- The DNS names a certificate is valid for: its subjectAltName dNSNames, or else its commonName.
-- cert is a LuaSec certificate (cert:extensions(), cert:subject()).
function WS.certificateNames(cert)
    local names = {}
    for _, ext in pairs(cert:extensions() or {}) do
        if type(ext) == "table" and type(ext.dNSName) == "table" then
            for _, n in ipairs(ext.dNSName) do names[#names + 1] = n end
        end
    end
    if #names == 0 then
        for _, attr in ipairs(cert:subject() or {}) do
            if attr.name == "commonName" and type(attr.value) == "string" then
                names[#names + 1] = attr.value
            end
        end
    end
    return names
end

--- True when the certificate is valid for host. A certificate with no usable name matches nothing.
function WS.certificateMatches(cert, host)
    if not cert or type(host) ~= "string" then return false end
    for _, name in ipairs(WS.certificateNames(cert)) do
        if name_matches(name, host) then return true end
    end
    return false
end

--- Returns n random bytes as a string (masking keys and the handshake key).
function WS.randomBytes(n)
    local out = {}
    for i = 1, n do out[i] = string.char(math.random(0, 255)) end
    return table.concat(out)
end

-- ---------------------------------------------------------------------------
-- Socket side (KOReader only)
-- ---------------------------------------------------------------------------

--- Reads exactly n bytes from a LuaSocket/LuaSec socket. Returns nil, err on error or timeout.
local function recv_exact(sock, n)
    local buf, got = {}, 0
    while got < n do
        local chunk, err, partial = sock:receive(n - got)
        local data = chunk or partial
        if data and #data > 0 then
            buf[#buf + 1] = data
            got = got + #data
        end
        if err then return nil, err end
    end
    return table.concat(buf)
end

--- Opens a WebSocket to opts.host:opts.port at opts.path (TLS when opts.https).
-- Returns the socket, or nil and an error string. The caller sets the read timeout.
function WS.connect(opts)
    local socket = require("socket")
    local tcp = socket.tcp()
    tcp:settimeout(10)
    local ok, err = tcp:connect(opts.host, opts.port)
    if not ok then return nil, "connect: " .. tostring(err) end

    local sock = tcp
    if opts.https then
        local ssl = require("ssl")
        -- The server's certificate must chain to a CA in the device's bundle, and must name the host.
        -- The token is sent only after this function returns a socket, so a failed check sends nothing.
        local wrapped, werr = ssl.wrap(tcp, {
            mode = "client", protocol = "any", verify = "peer",
            cafile = opts.cafile or WS.CA_FILE,
            options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
        })
        if not wrapped then return nil, "tls: " .. tostring(werr) end
        -- Server name for TLS routing: without it, a Tailscale/proxy front end rejects the handshake.
        -- KOReader's own https client does the same, before the handshake.
        wrapped:sni(opts.host)
        wrapped:settimeout(10)
        local hs, herr = wrapped:dohandshake()
        if not hs then return nil, "tls handshake: " .. tostring(herr) end
        if not wrapped:getpeerverification() then return nil, "tls: certificate not verified" end
        if not WS.certificateMatches(wrapped:getpeercertificate(), opts.host) then
            return nil, "tls: certificate does not name " .. tostring(opts.host)
        end
        sock = wrapped
    end

    local key = WS.base64(WS.randomBytes(16))
    local host_header = opts.host
    if (opts.https and opts.port ~= 443) or (not opts.https and opts.port ~= 80) then
        host_header = opts.host .. ":" .. tostring(opts.port)
    end
    sock:send(WS.handshakeRequest(host_header, opts.path, key))

    -- Read the response head up to the blank line; expect 101 Switching Protocols
    local head = {}
    while true do
        local line, err = sock:receive("*l")
        if not line then return nil, "handshake: " .. tostring(err) end
        if line == "" then break end
        head[#head + 1] = line
    end
    if not head[1] or not head[1]:find(" 101 ", 1, true) then
        return nil, "handshake: " .. tostring(head[1])
    end
    return sock
end

--- Returns (recv, send, key) closures over a connected socket, for WS.readMessage.
function WS.channel(sock)
    local function recv(n) return recv_exact(sock, n) end
    local function send(frame) return sock:send(frame) end
    local function key() return WS.randomBytes(4) end
    return recv, send, key
end

return WS
