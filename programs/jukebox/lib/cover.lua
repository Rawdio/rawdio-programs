-- Cover art drawn from a name: a hue and one of four patterns picked by a hash, all opaque.

local U = require("lib.util")

local C = {}

local cache = {}
local cache_n = 0

-- seed -> { hue, pattern, top, bottom, light, dark, initial }
function C.style(seed, title)
    local st = cache[seed]
    if st then return st end
    local h = U.hash(seed)
    local hue = h % 360
    st = {
        hue = hue,
        pattern = (h >> 9) % 4,
        top = U.hsl(hue, 0.55, 0.56),
        bottom = U.hsl(hue + 38, 0.60, 0.30),
        light = U.hsl(hue + 10, 0.70, 0.74),
        dark = U.hsl(hue + 50, 0.55, 0.22),
        initial = ((title or ""):match("[%w]") or "#"):upper(),
        flip = ((h >> 13) & 1) == 1,
        glyph = U.hsl(hue + 30, 0.35, 0.86),
    }
    if cache_n > 400 then
        cache = {}
        cache_n = 0
    end
    cache[seed] = st
    cache_n = cache_n + 1
    return st
end

-- The seed of a collection's cover; an album's is its name, so its tracks match it anywhere.
function C.seed(kind, id, name)
    if kind == "album" then return "album:" .. (name or "") end
    return kind .. (id or "")
end

-- The seed of a track's thumbnail: its album's cover, or its own.
function C.track_seed(t)
    if t.st then return "station:" .. t.st end
    if t.al and t.al ~= "" then return "album:" .. t.al end
    return "track" .. (t.id or t.url or "")
end

-- A deep tone of the cover's hue, for a hero wash.
function C.wash(seed, title)
    local st = C.style(seed, title)
    return U.hsl(st.hue, 0.45, 0.34)
end

C.RADIO_WAVES = {
    { "M41 50 C41 45 45 41 50 41 C55 41 59 45 59 50 C59 55 55 59 50 59 C45 59 41 55 41 50 Z" },
    { "M33 30 C22 41 22 59 33 70", false, nil, 8 },
    { "M67 30 C78 41 78 59 67 70", false, nil, 8 },
    { "M19 16 C1 36 1 64 19 84", false, nil, 8 },
    { "M81 16 C99 36 99 64 81 84", false, nil, 8 },
}

-- kind: "playlist" | "album" | "track" (picks the glyph)
function C.draw(cv, x, y, size, seed, title, kind)
    local st = C.style(seed, title)
    cv:gradient(x, y, size, size, st.top, st.bottom)
    local p = st.pattern
    if size >= 40 then
        cv:clip(x, y, size, size)
        if p == 0 then
            -- concentric rings off one corner
            local cx = st.flip and (x + size * 0.22) or (x + size * 0.78)
            local cy = y + size * 0.26
            cv:ring(cx, cy, size * 0.30, size * 0.36, 0, 360, st.light)
            cv:ring(cx, cy, size * 0.14, size * 0.19, 0, 360, st.light)
        elseif p == 1 then
            -- diagonal band
            if st.flip then
                cv:tri(x, y + size * 0.55, x + size * 0.45, y + size, x, y + size, st.dark)
                cv:tri(x + size, y, x + size, y + size * 0.40, x + size * 0.60, y, st.light)
            else
                cv:tri(x + size * 0.55, y + size, x + size, y + size * 0.55, x + size, y + size, st.dark)
                cv:tri(x, y, x + size * 0.40, y, x, y + size * 0.40, st.light)
            end
        elseif p == 2 then
            -- circles
            cv:circle(x + size * 0.70, y + size * 0.70, size * 0.26, st.dark)
            cv:circle(x + size * 0.30, y + size * 0.36, size * 0.16, st.light)
        else
            -- the name's first letter, large
            if size >= 96 then
                cv:text(x + size * 0.10, y + size * 0.08, st.initial, "display", st.light)
            else
                cv:text(x + size * 0.12, y + size * 0.08, st.initial, "large", st.light)
            end
        end
        cv:unclip()
    end
    local g = size * 0.22
    if kind == "station" and g >= 8 then
        -- radio waves (cv:path; older apps draw the eq glyph)
        local gx = math.floor(x + size - g - size * 0.08 + 0.5)
        local gy = math.floor(y + size - g - size * 0.08 + 0.5)
        if cv.path then
            cv:path(C.RADIO_WAVES, gx, gy, g, st.glyph, st.glyph, 0)
        else
            cv:icon("graphic_eq", gx, gy, g, st.glyph)
        end
        return
    end
    if g >= 10 then
        local glyph = kind == "album" and "album" or (kind == "track" and "music_note" or "library_music")
        local gx = x + size - g - size * 0.08
        local gy = y + size - g - size * 0.08
        cv:icon(glyph, gx, gy, g, st.glyph)
    end
end

return C
