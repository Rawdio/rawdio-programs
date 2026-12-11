-- Small helpers shared by the example programs: checks on values from the network, text,
-- colours, time and names. A copy lives in each program's lib/ (see ../sync_common.sh).

local U = {}

function U.clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- An integer in [lo, hi], or nil: for anything that came over the network.
function U.int(v, lo, hi)
    if math.type(v) ~= "integer" then return nil end
    if v < lo or v > hi then return nil end
    return v
end

-- At most max_bytes of s, cut on a UTF-8 character boundary; "" for a non-string.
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

-- Trimmed, single-line, at most max_bytes: what a program shows of a string someone sent.
function U.clean(s, max_bytes)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s%s+", " ")
    return U.cut(s, max_bytes)
end

-- Checks for whole documents: a clean value or the default.
function U.str(v, max_bytes, default)
    if type(v) ~= "string" then return default or "" end
    return U.clean(v, max_bytes)
end

function U.bool(v)
    return v == true
end

function U.int_or(v, lo, hi, default)
    return U.int(v, lo, hi) or default
end

function U.plural(n, one, many)
    return tostring(n) .. " " .. (n == 1 and one or (many or one .. "s"))
end

-- 185 -> "3:05"; an hour or more -> "1:02:03".
function U.fmt_clock(sec)
    sec = math.floor(math.max(0, tonumber(sec) or 0))
    if sec >= 3600 then
        return string.format("%d:%02d:%02d", sec // 3600, (sec // 60) % 60, sec % 60)
    end
    return string.format("%d:%02d", sec // 60, sec % 60)
end

-- 5400 -> "1 h 30 min"; 600 -> "10 min".
function U.fmt_minutes(sec)
    local m = math.floor(math.max(0, tonumber(sec) or 0) / 60)
    if m >= 60 then
        if m % 60 == 0 then return string.format("%d h", m // 60) end
        return string.format("%d h %d min", m // 60, m % 60)
    end
    return string.format("%d min", m)
end

-- "now", "12 s ago", "4 min ago", "2 h ago", "3 d ago" from two server-time ms.
function U.ago(then_ms, now_ms)
    local s = math.max(0, (now_ms - then_ms) // 1000)
    if s < 5 then return "now" end
    if s < 60 then return s .. " s ago" end
    if s < 3600 then return (s // 60) .. " min ago" end
    if s < 86400 then return (s // 3600) .. " h ago" end
    return (s // 86400) .. " d ago"
end

-- The day number (UTC) of a server-time ms: for "today" counters.
function U.day(ms)
    return ms // 86400000
end

-- FNV-1a, 32 bit.
function U.hash(s)
    local h = 2166136261
    for i = 1, #s do
        h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
    end
    return h
end

---------------------------------------------------------------------------------------------
-- Colours: {r, g, b[, a]} tables.

function U.mix(a, b, t)
    return {
        math.floor(a[1] + (b[1] - a[1]) * t + 0.5),
        math.floor(a[2] + (b[2] - a[2]) * t + 0.5),
        math.floor(a[3] + (b[3] - a[3]) * t + 0.5),
        a[4] or 255,
    }
end

function U.alpha(c, a)
    return { c[1], c[2], c[3], a }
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

-- A stable colour for a person (avatars, cursors, chart bars).
function U.person_color(id, dark)
    local h = U.hash(tostring(id)) % 360
    return U.hsl(h, 0.62, dark and 0.62 or 0.48)
end

---------------------------------------------------------------------------------------------
-- Pointer helpers over cv:input().

function U.inside(inp, x, y, w, h)
    return inp.hovered and inp.mouse_x >= x and inp.mouse_x < x + w and
        inp.mouse_y >= y and inp.mouse_y < y + h
end

-- Hover that shows only for a mouse: a finger leaves the pointer where it lifted.
function U.hovered(inp, x, y, w, h)
    return inp.pointer == "mouse" and U.inside(inp, x, y, w, h)
end

function U.clicked(inp, x, y, w, h)
    return inp.mouse_clicked and U.inside(inp, x, y, w, h)
end

---------------------------------------------------------------------------------------------
-- Names of the people who joined: net.name (newer apps) or on_peer_join, else a number.

local names = {}

function U.remember_name(peer)
    if type(peer) == "table" and math.type(peer.id) == "integer" and type(peer.name) == "string" and
       peer.name ~= "" then
        names[peer.id] = U.clean(peer.name, 40)
    end
end

function U.name(id)
    if math.type(id) ~= "integer" then return "Someone" end
    local n = names[id]
    if n then return n end
    if net.name then
        local ok, v = pcall(net.name, id)
        if ok and type(v) == "string" and v ~= "" then
            n = U.clean(v, 40)
            names[id] = n
            return n
        end
    end
    if id == net.me() then return "You" end
    return "Member " .. tostring(id % 1000)
end

-- "Ann" -> "A"; the first character for an avatar.
function U.initial(name)
    local c = (name or "?"):match("^[%z\1-\127\194-\244][\128-\191]*") or "?"
    return c:upper()
end

return U
