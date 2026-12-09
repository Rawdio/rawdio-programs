-- Small helpers: time formatting, text, colours, hashing.

local U = {}

function U.clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- 185000 -> "3:05"; an hour or more -> "1:02:03".
function U.fmt_ms(ms)
    ms = tonumber(ms)
    if not ms or ms ~= ms or ms < 0 then ms = 0 end
    if ms > 359999999000 then ms = 359999999000 end
    local s = math.floor(ms / 1000)
    if s >= 3600 then
        return string.format("%d:%02d:%02d", s // 3600, (s // 60) % 60, s % 60)
    end
    return string.format("%d:%02d", s // 60, s % 60)
end

-- Seconds -> "1 h 32 min" / "24 min" / "45 s".
function U.fmt_total(sec)
    sec = tonumber(sec)
    if not sec or sec ~= sec or sec < 0 then sec = 0 end
    if sec > 359999999 then sec = 359999999 end
    sec = math.floor(sec)
    if sec >= 3600 then
        local m = (sec // 60) % 60
        if m == 0 then return string.format("%d h", sec // 3600) end
        return string.format("%d h %d min", sec // 3600, m)
    elseif sec >= 60 then
        return string.format("%d min", sec // 60)
    end
    return string.format("%d s", sec)
end

function U.plural(n, one, many)
    return tostring(n) .. " " .. (n == 1 and one or many)
end

-- At most max_bytes of s, cut on a UTF-8 character boundary.
function U.cut(s, max_bytes)
    if type(s) ~= "string" then return "" end
    if #s <= max_bytes then return s end
    local i = max_bytes
    while i > 0 do
        local b = s:byte(i + 1)
        if not b or (b & 0xC0) ~= 0x80 then break end
        i = i - 1
    end
    return s:sub(1, i)
end

function U.trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function U.urlencode(s)
    return (tostring(s):gsub("[^%w%-%._~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

-- "https://music.example.com:4533/sub" -> "music.example.com"
function U.host_of(url)
    return (url or ""):match("^%a+://([^/:%?#]+)") or url or ""
end

-- FNV-1a, 32 bit.
function U.hash(s)
    local h = 2166136261
    for i = 1, #s do
        h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
    end
    return h
end

-- h in degrees, s and l in 0..1 -> {r, g, b, 255}.
function U.hsl(h, s, l)
    h = (h % 360) / 360
    local function f(p, q, t)
        if t < 0 then t = t + 1 end
        if t > 1 then t = t - 1 end
        if t < 1 / 6 then return p + (q - p) * 6 * t end
        if t < 1 / 2 then return q end
        if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
        return p
    end
    local r, g, b
    if s == 0 then
        r, g, b = l, l, l
    else
        local q = l < 0.5 and l * (1 + s) or l + s - l * s
        local p = 2 * l - q
        r, g, b = f(p, q, h + 1 / 3), f(p, q, h), f(p, q, h - 1 / 3)
    end
    return { math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5), 255 }
end

-- Opaque blend of two {r, g, b} colours: t = 0 gives a, 1 gives b.
function U.mix(a, b, t)
    return {
        math.floor(a[1] + (b[1] - a[1]) * t + 0.5),
        math.floor(a[2] + (b[2] - a[2]) * t + 0.5),
        math.floor(a[3] + (b[3] - a[3]) * t + 0.5),
        255,
    }
end

function U.inside(inp, x, y, w, h)
    local mx, my = inp.mouse_x, inp.mouse_y
    return mx >= x and mx < x + w and my >= y and my < y + h
end

-- A click (or a tap) inside the rect this frame.
function U.clicked(inp, x, y, w, h)
    return inp.mouse_clicked and U.inside(inp, x, y, w, h)
end

-- Hovered by a mouse (fingers have no hover).
function U.hovered(inp, x, y, w, h)
    return inp.hovered and inp.pointer == "mouse" and U.inside(inp, x, y, w, h)
end

-- An array from a Subsonic list field (some servers send one object instead of a list of one).
function U.list(v)
    if type(v) ~= "table" then return {} end
    if v[1] ~= nil then return v end
    if next(v) == nil then return {} end
    return { v }
end

function U.shuffle(t)
    for i = #t, 2, -1 do
        local j = math.random(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

return U
