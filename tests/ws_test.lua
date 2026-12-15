-- Unit tests for homeassistant_ws.lua: base64, masking, frame encode/decode, message reassembly, handshake.
-- No sockets are used: the frame functions take recv/send closures.
-- Run from the repository root: lua5.1 tests/ws_test.lua
package.path = "./?.lua;" .. package.path
local WS = require("homeassistant_ws")

local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. name .. (detail and (" -- " .. detail) or ""))
    end
end

--- Builds a server-to-client frame (servers never mask their frames)
local function server_frame(opcode, payload, fin)
    if fin == nil then fin = true end
    local b1 = (fin and 128 or 0) + opcode
    local n = #payload
    local header
    if n < 126 then
        header = string.char(b1, n)
    elseif n < 65536 then
        header = string.char(b1, 126, math.floor(n / 256), n % 256)
    else
        header = string.char(b1, 127, 0, 0, 0, 0,
            math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
            math.floor(n / 256) % 256, n % 256)
    end
    return header .. payload
end

--- A recv(n) over a fixed byte string: exactly n bytes, or nil and "closed" when the data runs out
local function reader(data)
    local pos = 1
    return function(n)
        if pos + n - 1 > #data then return nil, "closed" end
        local s = data:sub(pos, pos + n - 1)
        pos = pos + n
        return s
    end
end

local key = "\1\2\3\4"
local function key_fn() return key end

-- 1. Base64 (Sec-WebSocket-Key) ----------------------------------------------------------------------
check("base64: Man", WS.base64("Man") == "TWFu")
check("base64: Ma pads one =", WS.base64("Ma") == "TWE=")
check("base64: M pads two ==", WS.base64("M") == "TQ==")
check("base64: hello", WS.base64("hello") == "aGVsbG8=")
check("base64: empty", WS.base64("") == "")
check("base64: 16 bytes encode to 24 characters", #WS.base64(string.rep("\255", 16)) == 24)

-- 2. Masking ----------------------------------------------------------------------------------------------
check("mask: a known byte (1 xor 255 = 254)", WS.mask("\1", "\255\0\0\0") == "\254")
local all_bytes = {}
for i = 0, 255 do all_bytes[#all_bytes + 1] = string.char(i) end
local bytes = table.concat(all_bytes)
check("mask: applying twice gives back the original", WS.mask(WS.mask(bytes, key), key) == bytes)
check("mask: output differs from input", WS.mask(bytes, key) ~= bytes)

-- 3. Client frames -----------------------------------------------------------------------------------------
local small = WS.encodeText("hi", key)
check("encode: FIN bit and text opcode", small:byte(1) == 0x81)
check("encode: mask bit and 7-bit length 2", small:byte(2) == 0x80 + 2)
check("encode: masking key follows the header", small:sub(3, 6) == key)
check("encode: payload is masked on the wire", small:sub(7) ~= "hi" and WS.mask(small:sub(7), key) == "hi")

local edge125 = WS.encodeText(string.rep("c", 125), key)
check("encode: 125 bytes still use the 7-bit length", edge125:byte(2) == 0x80 + 125)
local edge126 = WS.encodeText(string.rep("c", 126), key)
check("encode: 126 bytes use the 16-bit length", edge126:byte(2) == 0x80 + 126)
check("encode: 126 bytes total size is 4 + 4 + 126", #edge126 == 4 + 4 + 126)

local mid = WS.encodeText(string.rep("a", 300), key)
check("encode: 300 bytes use the 16-bit length", mid:byte(2) == 0x80 + 126
    and mid:byte(3) * 256 + mid:byte(4) == 300 and #mid == 4 + 4 + 300)

local big = WS.encodeText(string.rep("b", 70000), key)
local big_len = 0
for i = 3, 10 do big_len = big_len * 256 + big:byte(i) end
check("encode: 70000 bytes use the 64-bit length", big:byte(2) == 0x80 + 127 and big_len == 70000, tostring(big_len))
check("encode: 70000 bytes total size", #big == 2 + 8 + 4 + 70000)

local pong = WS.encodePong("x", key)
check("pong: opcode 10 with FIN", pong:byte(1) == 0x8A)
check("pong: masked, length 1, echoes the payload", pong:byte(2) == 0x81 and WS.mask(pong:sub(7), key) == "x")

-- 4. Reading server frames ---------------------------------------------------------------------------------
local fin, op, payload = WS.readFrame(reader(server_frame(1, "hello")))
check("read: text frame", fin == true and op == 1 and payload == "hello")
local fin2, op2, p2 = WS.readFrame(reader(server_frame(1, string.rep("x", 300))))
check("read: 16-bit length", fin2 == true and op2 == 1 and #p2 == 300)
local fin3, op3, p3 = WS.readFrame(reader(server_frame(2, string.rep("y", 70000))))
check("read: 64-bit length", fin3 == true and op3 == 2 and #p3 == 70000)
local fin4, op4 = WS.readFrame(reader(server_frame(1, "part", false)))
check("read: FIN bit clear for a fragment", fin4 == false and op4 == 1)
check("read: no data reports closed", WS.readFrame(reader("")) == nil)

-- 5. Messages: fragments, ping, pong, close -------------------------------------------------------------------
local sent = {}
local function send(frame) table.insert(sent, frame) end

local joined = WS.readMessage(reader(server_frame(1, "Hel", false) .. server_frame(0, "lo")), send, key_fn)
check("message: fragments are joined", joined == "Hello", tostring(joined))

sent = {}
local after_ping = WS.readMessage(reader(server_frame(9, "p") .. server_frame(1, "ok")), send, key_fn)
check("message: a ping is answered with a pong", #sent == 1 and sent[1]:byte(1) == 0x8A)
check("message: the text after a ping is returned", after_ping == "ok", tostring(after_ping))

local closed_text, close_err = WS.readMessage(reader(server_frame(8, "")), send, key_fn)
check("message: a close frame ends the read", closed_text == nil and close_err == "closed")

local after_pong = WS.readMessage(reader(server_frame(10, "x") .. server_frame(1, "after")), send, key_fn)
check("message: an unsolicited pong is ignored", after_pong == "after")

local truncated = WS.readMessage(reader(server_frame(1, "half", false)), send, key_fn)
check("message: a truncated fragment reports an error", truncated == nil)

-- 6. Handshake request -------------------------------------------------------------------------------------
local req = WS.handshakeRequest("ha.local:8123", "/api/websocket", "dGhlIHNhbXBsZSBub25jZQ==")
check("handshake: GET line with the path", req:find("GET /api/websocket HTTP/1.1\r\n", 1, true) == 1)
check("handshake: host header", req:find("\r\nHost: ha.local:8123\r\n", 1, true) ~= nil)
check("handshake: upgrade headers", req:find("Upgrade: websocket\r\nConnection: Upgrade\r\n", 1, true) ~= nil)
check("handshake: key and version 13, then a blank line",
    req:find("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", 1, true) ~= nil)

check("random: 16 bytes", #WS.randomBytes(16) == 16)
check("random: 4-byte masking keys", #WS.randomBytes(4) == 4)

-- 7. Size limits: refused before anything is allocated ---------------------------------------------------
do
    -- A header that declares a 20,000,000-byte payload, with no payload bytes after it
    local header_only = string.char(0x81, 127, 0, 0, 0, 0, 0x01, 0x31, 0x2D, 0x00)
    local fin_big, err_big = WS.readFrame(reader(header_only))
    check("limit: a frame declaring 20 MB is refused before its payload is read",
        fin_big == nil and err_big == "frame too large", tostring(err_big))

    check("limit: the default is 16 MiB", WS.MAX_PAYLOAD == 16 * 1024 * 1024)
    local old_max = WS.MAX_PAYLOAD
    WS.MAX_PAYLOAD = 10
    local joined_big, big_err = WS.readMessage(reader(server_frame(1, "123456", false) .. server_frame(0, "7890ab")),
        send, key_fn)
    WS.MAX_PAYLOAD = old_max
    check("limit: a message over the total limit is refused",
        joined_big == nil and big_err == "message too large", tostring(big_err))
end

-- 8. Certificate names: the host must be named by the certificate ------------------------------------------
do
    -- Minimal stand-ins for LuaSec's certificate: extensions() keyed by OID, subject() as a list of attributes
    local function fake_cert(sans, cn)
        local ext = {}
        if sans then ext["2.5.29.17"] = { name = "X509v3 Subject Alternative Name", dNSName = sans } end
        local subject = {}
        if cn then subject[1] = { name = "commonName", value = cn, oid = "2.5.4.3" } end
        return { extensions = function() return ext end, subject = function() return subject end }
    end

    check("cert: an exact subjectAltName matches, ignoring case",
        WS.certificateMatches(fake_cert({ "HA.example.com" }), "ha.example.com"))
    check("cert: a different name does not match",
        not WS.certificateMatches(fake_cert({ "other.example.com" }), "ha.example.com"))
    check("cert: a wildcard matches one label", WS.certificateMatches(fake_cert({ "*.example.com" }), "ha.example.com"))
    check("cert: a wildcard does not match two labels",
        not WS.certificateMatches(fake_cert({ "*.example.com" }), "a.b.example.com"))
    check("cert: a wildcard does not match the bare domain",
        not WS.certificateMatches(fake_cert({ "*.example.com" }), "example.com"))
    check("cert: with a subjectAltName the commonName is ignored",
        not WS.certificateMatches(fake_cert({ "other.example.com" }, "ha.example.com"), "ha.example.com"))
    check("cert: the commonName is used when there is no subjectAltName",
        WS.certificateMatches(fake_cert(nil, "ha.example.com"), "ha.example.com"))
    check("cert: no certificate matches nothing", not WS.certificateMatches(nil, "ha.example.com"))
    check("cert: a certificate with no names matches nothing",
        not WS.certificateMatches(fake_cert(nil, nil), "ha.example.com"))
end

print(string.format("ws_test: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
