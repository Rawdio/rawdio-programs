-- MD5 (RFC 1321) in plain Lua 5.4 integers. Used for the Subsonic token: md5(password .. salt).

local K = {}
for i = 0, 63 do
    K[i] = math.floor(math.abs(math.sin(i + 1)) * 4294967296) & 0xffffffff
end

local S = {
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
}

local function rotl(x, n)
    x = x & 0xffffffff
    return ((x << n) | (x >> (32 - n))) & 0xffffffff
end

local function hex_le(x)
    return string.format("%02x%02x%02x%02x", x & 0xff, (x >> 8) & 0xff, (x >> 16) & 0xff, (x >> 24) & 0xff)
end

local function md5(msg)
    local len = #msg
    msg = msg .. "\128" .. string.rep("\0", (55 - len) % 64) .. string.pack("<I8", (len * 8) & 0xffffffffffffffff)
    local a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
    local M = {}
    for chunk = 1, #msg, 64 do
        for i = 0, 15 do
            M[i] = string.unpack("<I4", msg, chunk + i * 4)
        end
        local A, B, C, D = a0, b0, c0, d0
        for i = 0, 63 do
            local F, g
            if i < 16 then
                F = (B & C) | (~B & D)
                g = i
            elseif i < 32 then
                F = (D & B) | (~D & C)
                g = (5 * i + 1) % 16
            elseif i < 48 then
                F = B ~ C ~ D
                g = (3 * i + 5) % 16
            else
                F = C ~ (B | ~D)
                g = (7 * i) % 16
            end
            F = (F + A + K[i] + M[g]) & 0xffffffff
            A = D
            D = C
            C = B
            B = (B + rotl(F, S[i + 1])) & 0xffffffff
        end
        a0 = (a0 + A) & 0xffffffff
        b0 = (b0 + B) & 0xffffffff
        c0 = (c0 + C) & 0xffffffff
        d0 = (d0 + D) & 0xffffffff
    end
    return hex_le(a0) .. hex_le(b0) .. hex_le(c0) .. hex_le(d0)
end

return md5
