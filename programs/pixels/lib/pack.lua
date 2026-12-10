-- Packs a string of hex digits into 2 characters per 3 digits (a 64-symbol alphabet), so a
-- whole board (1024 cells, 683 characters) fits in one message.

local P = {}

local A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local HEX = "0123456789abcdef"
local inv = {}
for i = 1, 64 do inv[A:byte(i)] = i - 1 end

local function hexval(b)
    if b >= 48 and b <= 57 then return b - 48 end
    if b >= 97 and b <= 102 then return b - 87 end
    return 0
end

function P.pack(hex)
    local out = {}
    for i = 1, #hex, 3 do
        local a, b, c = hex:byte(i, i + 2)
        local v = hexval(a) * 256 + hexval(b or 48) * 16 + hexval(c or 48)
        out[#out + 1] = A:sub(v // 64 + 1, v // 64 + 1) .. A:sub(v % 64 + 1, v % 64 + 1)
    end
    return table.concat(out)
end

-- The hex string of n digits, or nil when s is not a packing of one.
function P.unpack(s, n)
    if type(s) ~= "string" or #s ~= math.ceil(n / 3) * 2 then return nil end
    local out = {}
    for i = 1, #s, 2 do
        local x, y = inv[s:byte(i)], inv[s:byte(i + 1)]
        if not x or not y then return nil end
        local v = x * 64 + y
        out[#out + 1] = HEX:sub(v // 256 + 1, v // 256 + 1) .. HEX:sub(v // 16 % 16 + 1, v // 16 % 16 + 1) ..
            HEX:sub(v % 16 + 1, v % 16 + 1)
    end
    return table.concat(out):sub(1, n)
end

return P
