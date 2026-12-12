-- Bricklight: a neon brick breaker.
--
-- Keep the ball in play with the paddle and clear every brick to finish a level. Ten
-- levels are drawn by hand, and the ones after are made up, harder each time. Bricks can
-- be tough (two or three hits), metal (they never break), explosive (they take their
-- neighbours with them), gold (points and a boost) or a mystery (always a boost). Boosts
-- fall from broken bricks: catch them with the paddle. After each level pick one of three
-- perks; they stay for the rest of the run. Breaking bricks without touching the paddle
-- climbs the score multiplier.
--
-- Everyone plays their own game; the community's best scores stay on a shared board. The
-- game pauses by itself while the program is out of sight.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

---------------------------------------------------------------------------------------------
-- The field, in its own units (drawn scaled to fit)

local FW, FH = 520, 740
local COLS, BW, BH = 13, 40, 20
local HUD_H = 58            -- the score bar at the top of the field
local TOP = HUD_H + 34      -- the first row of bricks
local PY, PH = FH - 64, 14  -- the paddle
local R = 7                 -- the ball
local NET_Y = FH - 30
local MAX_BALLS = 8
local MAX_PARTS = 140
local BOARD_MAX = 10

local function rgb(r, g, b) return { r, g, b } end
local WHITE = rgb(255, 255, 255)
local BLACK = rgb(0, 0, 0)

---------------------------------------------------------------------------------------------
-- Levels: 13 columns; "." empty, a..h a coloured brick, T tough (2 hits), H hard (3),
-- M metal, X explosive, G gold, ? mystery

local HUES = { a = 350, b = 22, c = 45, d = 140, e = 178, f = 210, g = 262, h = 318 }

local LEVELS = {
    { name = "First light", rows = {
        ".............",
        "aaaaaaaaaaaaa",
        "bbbbbbbbbbbbb",
        "ccccccccccccc",
        "ddddddddddddd",
        "eeeeeeeeeeeee",
    } },
    { name = "Pyramid", rows = {
        "......G......",
        ".....f?f.....",
        "....fffff....",
        "...eeeeeee...",
        "..ddddXdddd..",
        ".ccccccccccc.",
        "bbbbbbbbbbbbb",
    } },
    { name = "Checkers", rows = {
        "a.b.c.d.e.f.g",
        ".T.T.T.T.T.T.",
        "g.f.e.?.c.b.a",
        ".T.T.T.T.T.T.",
        "a.b.c.X.e.f.g",
        ".h.h.h.h.h.h.",
    } },
    { name = "Fortress", rows = {
        "M...........M",
        "M.HHHHHHHHH.M",
        "M.TffXfffXT.M",
        "M.Tff?Gfff..M",
        "M.TTTTTTTTT.M",
        "M...........M",
        "MMMMM...MMMMM",
    } },
    { name = "Diamond", rows = {
        "......h......",
        ".....hTh.....",
        "....hgXgh....",
        "...hgf?fgh...",
        "..hgfeGefgh..",
        "...hgf?fgh...",
        "....hgXgh....",
        ".....hTh.....",
        "......h......",
    } },
    { name = "Chain reaction", rows = {
        "XaXaXaXaXaXaX",
        "bbbbbbbbbbbbb",
        "XcXcXcXcXcXcX",
        "ddddddddddddd",
        "XeXeX?XeXeXeX",
        "TTTTTTTTTTTTT",
    } },
    { name = "Columns", rows = {
        "H.H.H.H.H.H.H",
        "f.g.f.?.f.g.f",
        "f.g.f.g.f.g.f",
        "f.g.f.G.f.g.f",
        "T.T.T.T.T.T.T",
        ".............",
        "M...M...M...M",
    } },
    { name = "Heart", rows = {
        "..hh.....hh..",
        ".hhhh...hhhh.",
        "hhhhhh.hhhhhh",
        "hhhhhhXhhhhhh",
        ".hhhhhGhhhhh.",
        "..hhhh?hhhh..",
        "...hhhhhhh...",
        "....hhhhh....",
        ".....hhh.....",
        "......h......",
    } },
    { name = "Gauntlet", rows = {
        "GTTTTTTTTTTTG",
        "M.....?.....M",
        "M.MMMM.MMMM.M",
        "M.e.e.X.e.e.M",
        "M.ddddddddd.M",
        "M...........M",
        "MM..M...M..MM",
    } },
    { name = "Last stand", rows = {
        "HHHHHHHHHHHHH",
        "HgXgggGgggXgH",
        "HfffffffffffH",
        "TeeeeX?XeeeeT",
        "TdddddddddddT",
        ".ccc.MMM.ccc.",
        ".bbb.....bbb.",
    } },
}

-- Levels after the tenth: mirrored, with more armour and metal each time.
local function made_level(n)
    local seed = n * 7919
    local function rnd()
        seed = (seed * 1103515245 + 12345) % 2147483648
        return seed / 2147483648
    end
    local rows = {}
    local nrows = math.min(10, 6 + (n - 10) // 3)
    local letters = "abcdefgh"
    local tough = math.min(0.35, 0.12 + 0.02 * (n - 10))
    local hard = math.min(0.2, 0.03 * (n - 9))
    local metal = math.min(0.1, 0.03 + 0.005 * (n - 10))
    for r = 1, nrows do
        local half = {}
        local base = letters:sub((r + n) % 8 + 1, (r + n) % 8 + 1)
        for c = 1, 7 do
            local x = rnd()
            local ch
            if x < 0.16 then ch = "."
            elseif x < 0.16 + metal then ch = "M"
            elseif x < 0.16 + metal + 0.05 then ch = "X"
            elseif x < 0.16 + metal + 0.07 then ch = "?"
            elseif x < 0.16 + metal + 0.07 + hard then ch = "H"
            elseif x < 0.16 + metal + 0.07 + hard + tough then ch = "T"
            else ch = base end
            half[c] = ch
        end
        rows[r] = table.concat(half) .. table.concat(half, "", 1, 6):reverse()
    end
    -- one gold brick somewhere
    local gr = 1 + math.floor(rnd() * nrows)
    rows[gr] = rows[gr]:sub(1, 6) .. "G" .. rows[gr]:sub(8)
    return { name = "Endless " .. (n - 10), rows = rows }
end

local function level_def(n) return LEVELS[n] or made_level(n) end

---------------------------------------------------------------------------------------------
-- Boosts (capsules) and perks

local BOOSTS = {
    wide = { label = "W", name = "Wide paddle", short = "Wide", col = rgb(70, 210, 120), w = 14, dur = 16 },
    multi = { label = "3", name = "Multi-ball", short = "Multi", col = rgb(70, 150, 255), w = 12 },
    slow = { label = "S", name = "Slow-mo", short = "Slow-mo", col = rgb(40, 200, 210), w = 10, dur = 12 },
    laser = { label = "L", name = "Lasers", short = "Lasers", col = rgb(255, 70, 90), w = 10, dur = 10 },
    catch = { label = "C", name = "Catch", short = "Catch", col = rgb(250, 200, 50), w = 9, dur = 14 },
    fire = { label = "F", name = "Fireball", short = "Fire", col = rgb(255, 130, 40), w = 6, dur = 7 },
    net = { label = "N", name = "Safety net", short = "Net", col = rgb(170, 110, 255), w = 8 },
    life = { label = "+", name = "Extra life", short = "Life", col = rgb(255, 100, 180), w = 3 },
    shrink = { label = "-", name = "Shrink", short = "Shrink", col = rgb(120, 120, 140), w = 7, dur = 10, bad = true },
}
local BOOST_ORDER = { "wide", "multi", "slow", "laser", "catch", "fire", "net", "life", "shrink" }
local TIMED = { "wide", "shrink", "slow", "laser", "catch", "fire" }

local PERKS = {
    { id = "life", name = "Extra life", desc = "One more ball in reserve, now", max = 99, col = rgb(255, 100, 180), glyph = "+" },
    { id = "wide", name = "Long paddle", desc = "Your paddle is 12% longer for the rest of the run", max = 3, col = rgb(70, 210, 120), glyph = "W" },
    { id = "heavy", name = "Heavy ball", desc = "Every hit does one more damage", max = 2, col = rgb(255, 150, 60), glyph = "H" },
    { id = "lucky", name = "Lucky bricks", desc = "Bricks drop boosts more often", max = 3, col = rgb(250, 200, 50), glyph = "?" },
    { id = "long", name = "Long boosts", desc = "Timed boosts last 40% longer", max = 3, col = rgb(40, 200, 210), glyph = "T" },
    { id = "net", name = "Safety net", desc = "Every level starts with a net that saves one ball", max = 1, col = rgb(170, 110, 255), glyph = "N" },
    { id = "magnet", name = "Magnet", desc = "Falling boosts drift towards your paddle", max = 1, col = rgb(120, 170, 255), glyph = "M" },
    { id = "combo", name = "Combo master", desc = "The score multiplier climbs faster, up to ×10", max = 1, col = rgb(255, 90, 120), glyph = "×" },
    { id = "twin", name = "Twin start", desc = "Every new ball comes with a second one", max = 1, col = rgb(70, 150, 255), glyph = "2" },
    { id = "steady", name = "Steady hands", desc = "The ball is 8% slower", max = 2, col = rgb(150, 220, 120), glyph = "~" },
    { id = "gun", name = "Sharpshooter", desc = "Lasers fire twice as fast", max = 1, col = rgb(255, 70, 90), glyph = "L" },
}
-- Perk pictures (cv:path, white on the perk's colour); older apps draw the glyph letter
local PERK_D = {
    life = {
        { "M50 86C46 82 14 62 14 38C14 24 24 15 35 15C42 15 47 19 50 24C53 19 58 15 65 15C76 15 86 24 86 38C86 62 54 82 50 86Z", nil, false },
    },
    wide = {
        { "M26 42H74C78.4 42 82 45.6 82 50V50C82 54.4 78.4 58 74 58H26C21.6 58 18 54.4 18 50V50C18 45.6 21.6 42 26 42Z", nil, false },
        { "M14 50L4 50M10 42L3 50L10 58", false, nil, 8 },
        { "M86 50L96 50M90 42L97 50L90 58", false, nil, 8 },
    },
    heavy = {
        { "M28 40H72L84 86H16Z", nil, false },
        { "M38 40C38 22 62 22 62 40", false, nil, 9 },
    },
    lucky = {
        { "M53 34C53 43.4 45.4 51 36 51C26.6 51 19 43.4 19 34C19 24.6 26.6 17 36 17C45.4 17 53 24.6 53 34Z", nil, false },
        { "M81 34C81 43.4 73.4 51 64 51C54.6 51 47 43.4 47 34C47 24.6 54.6 17 64 17C73.4 17 81 24.6 81 34Z", nil, false },
        { "M53 62C53 71.4 45.4 79 36 79C26.6 79 19 71.4 19 62C19 52.6 26.6 45 36 45C45.4 45 53 52.6 53 62Z", nil, false },
        { "M81 62C81 71.4 73.4 79 64 79C54.6 79 47 71.4 47 62C47 52.6 54.6 45 64 45C73.4 45 81 52.6 81 62Z", nil, false },
        { "M50 50C52 68 60 80 72 90", false, nil, 7 },
    },
    long = {
        { "M22 10H78M22 90H78", false, nil, 9 },
        { "M28 10C28 36 46 42 50 50C54 58 72 64 72 90M72 10C72 36 54 42 50 50C46 58 28 64 28 90", false, nil, 7 },
        { "M36 86C40 74 46 70 50 70C54 70 60 74 64 86Z", nil, false },
    },
    net = {
        { "M10 24C30 34 70 34 90 24M10 50C30 60 70 60 90 50M10 76C30 86 70 86 90 76", false, nil, 6.5 },
        { "M26 28V82M50 32V86M74 28V82", false, nil, 6.5 },
    },
    magnet = {
        { "M26 14V52C26 66 37 78 50 78C63 78 74 66 74 52V14", false, nil, 17 },
        { "M18.5 8H33.5C35.2 8 36.5 9.3 36.5 11V25C36.5 26.7 35.2 28 33.5 28H18.5C16.8 28 15.5 26.7 15.5 25V11C15.5 9.3 16.8 8 18.5 8Z", nil, false },
        { "M66.5 8H81.5C83.2 8 84.5 9.3 84.5 11V25C84.5 26.7 83.2 28 81.5 28H66.5C64.8 28 63.5 26.7 63.5 25V11C63.5 9.3 64.8 8 66.5 8Z", nil, false },
    },
    combo = {
        { "M50 92C30 92 18 78 18 62C18 44 34 36 36 16C48 24 54 34 52 48C58 44 62 38 62 30C76 42 82 52 82 64C82 80 70 92 50 92Z", nil, false },
    },
    twin = {
        { "M56 60C56 72.2 46.2 82 34 82C21.8 82 12 72.2 12 60C12 47.8 21.8 38 34 38C46.2 38 56 47.8 56 60Z", nil, false },
        { "M87 32C87 41.4 79.4 49 70 49C60.6 49 53 41.4 53 32C53 22.6 60.6 15 70 15C79.4 15 87 22.6 87 32Z", nil, false },
        { "M8 86L18 76M22 92L28 86", false, nil, 6 },
    },
    steady = {
        { "M14 74C14 46 30 26 50 26C70 26 86 46 86 74", false, nil, 9 },
        { "M50 74L30 52", false, nil, 9 },
        { "M59 74C59 79 55 83 50 83C45 83 41 79 41 74C41 69 45 65 50 65C55 65 59 69 59 74Z", nil, false },
    },
    gun = {
        { "M80 50C80 66.6 66.6 80 50 80C33.4 80 20 66.6 20 50C20 33.4 33.4 20 50 20C66.6 20 80 33.4 80 50Z", false, nil, 8 },
        { "M50 6V30M50 70V94M6 50H30M70 50H94", false, nil, 8 },
        { "M57 50C57 53.9 53.9 57 50 57C46.1 57 43 53.9 43 50C43 46.1 46.1 43 50 43C53.9 43 57 46.1 57 50Z", nil, false },
    },
}
local PERK_BY_ID = {}
for _, p in ipairs(PERKS) do PERK_BY_ID[p.id] = p end

---------------------------------------------------------------------------------------------
-- The community's best scores: best = { { id, n, s, lv } }, highest first, one per member

local function new_doc() return { best = {} } end

local function apply(doc, op, from)
    if type(op) ~= "table" or op.k ~= "score" then return false end
    local s = U.int(op.s, 1, 1 << 40)
    local lv = U.int(op.lv, 1, 9999)
    if not s or not lv then return false end
    local n = U.clean(op.n, 24)
    if n == "" then n = "Player" end
    for i, e in ipairs(doc.best) do
        if e.id == from then
            if e.s >= s then
                e.n = n
                return true
            end
            table.remove(doc.best, i)
            break
        end
    end
    table.insert(doc.best, { id = from, n = n, s = s, lv = lv })
    table.sort(doc.best, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
    while #doc.best > BOARD_MAX do table.remove(doc.best) end
    return true
end

local function check(d)
    local out = new_doc()
    if type(d.best) ~= "table" then return out end
    local seen = {}
    for i = 1, math.min(#d.best, BOARD_MAX) do
        local e = d.best[i]
        if type(e) == "table" then
            local id, s, lv = U.int(e.id, 1, 1 << 52), U.int(e.s, 1, 1 << 40), U.int(e.lv, 1, 9999)
            if id and s and lv and not seen[id] then
                seen[id] = true
                out.best[#out.best + 1] = { id = id, n = U.str(e.n, 24, "Player"), s = s, lv = lv }
            end
        end
    end
    table.sort(out.best, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "board" })

---------------------------------------------------------------------------------------------
-- The game

local G = nil            -- the run
local mode = "menu"      -- menu | play | perk | over
local clock = 0          -- seconds, for animation
local last_ui = 0        -- when on_ui last ran (the game pauses when it stops)
local key_dir = 0
local best = { s = 0, lv = 0 }   -- this member's best (store)
local hooks = { autopause = true, frozen = false }
local STARS = {}
do
    local seed = 12345
    for i = 1, 46 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        local x = seed % FW
        seed = (seed * 1103515245 + 12345) % 2147483648
        local y = seed % FH
        STARS[i] = { x, y, 1 + (i % 3) * 0.6, 20 + (i * 37) % 70 }
    end
end

local function fmt(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

local function perk(id) return G.perks[id] or 0 end

local function paddle_w()
    local w = 96 * (1 + 0.12 * perk("wide"))
    if G.boost.wide then w = w * 1.55 end
    if G.boost.shrink then w = w * 0.62 end
    return U.clamp(w, 48, 230)
end

local function ball_speed()
    local v = math.min(560, 300 + 16 * (G.level - 1))
    v = v * (1 + math.min(0.2, G.lt / 150))
    if G.boost.slow then v = v * 0.7 end
    v = v * (0.92 ^ perk("steady"))
    return v
end

local function brick_at(c, r)
    if c < 0 or c >= COLS or r < 0 then return nil end
    return G.bricks[r * COLS + c]
end

local function brick_colour(ch, r)
    if HUES[ch] then return U.hsl(HUES[ch], 0.78, 0.56) end
    if ch == "T" then return U.hsl(205 + r * 6, 0.55, 0.5) end
    if ch == "H" then return U.hsl(255 + r * 4, 0.5, 0.45) end
    if ch == "M" then return rgb(150, 158, 176) end
    if ch == "X" then return rgb(255, 84, 48) end
    if ch == "G" then return rgb(244, 192, 60) end
    if ch == "?" then return rgb(150, 90, 240) end
    return WHITE
end

local HP = { T = 2, H = 3, G = 2, M = 1e9 }
local PTS = { T = 20, H = 30, X = 25, G = 200, ["?"] = 50 }

local function load_level(n)
    local def = level_def(n)
    G.level = n
    G.name = def.name
    G.bricks = {}
    G.left = 0
    for r, row in ipairs(def.rows) do
        for c = 1, COLS do
            local ch = row:sub(c, c)
            if ch ~= "." and ch ~= "" then
                local hp = HP[ch] or 1
                G.bricks[(r - 1) * COLS + (c - 1)] = { k = ch, hp = hp, max = hp, col = brick_colour(ch, r - 1),
                    pts = PTS[ch] or 10, flash = 0, c = c - 1, r = r - 1 }
                if ch ~= "M" then G.left = G.left + 1 end
            end
        end
    end
    G.balls, G.caps, G.bolts = {}, {}, {}
    G.boost = {}
    if perk("net") > 0 then G.boost.net = 1 end
    G.lt = 0
    G.combo = 0
    G.banner = 2.2
    G.laser_cd = 0
end

local function new_ball(stuck_off)
    local b = { x = G.px, y = PY - R - 1, vx = 0, vy = 0, stuck = true, off = stuck_off or 0, st = 0, trail = {} }
    G.balls[#G.balls + 1] = b
    return b
end

local function serve()
    G.balls = {}
    new_ball(-6)
    if perk("twin") > 0 then new_ball(10) end
    G.ready = true
end

local function new_game()
    G = { score = 0, lives = 3, perks = {}, parts = {}, texts = {}, shake = 0, px = FW / 2, aim = nil,
        paused = false, clear_t = 0, choices = nil, new_best = false }
    load_level(1)
    serve()
    mode = "play"
end

local function launch()
    if not G or mode ~= "play" then return end
    for _, b in ipairs(G.balls) do
        if b.stuck then
            local sp = ball_speed()
            local ang = math.rad(U.clamp(b.off / (paddle_w() / 2), -1, 1) * 50 + (math.random() - 0.5) * 16)
            b.vx, b.vy = sp * math.sin(ang), -sp * math.cos(ang)
            b.stuck = false
        end
    end
    G.ready = false
    G.banner = math.min(G.banner, 0.4)
end

---------------------------------------------------------------------------------------------
-- Effects

local function burst(x, y, col, n, speed, size)
    for _ = 1, n do
        if #G.parts >= MAX_PARTS then return end
        local a = math.random() * math.pi * 2
        local v = speed * (0.35 + math.random() * 0.65)
        G.parts[#G.parts + 1] = { x = x, y = y, vx = math.cos(a) * v, vy = math.sin(a) * v - speed * 0.3,
            life = 0.5 + math.random() * 0.4, max = 0.9, col = col, s = (size or 3) * (0.6 + math.random() * 0.8) }
    end
end

local function float_text(x, y, s, col)
    if #G.texts > 14 then table.remove(G.texts, 1) end
    G.texts[#G.texts + 1] = { x = x, y = y, s = s, col = col or WHITE, life = 0.9 }
end

local hit_sounds = 0
local function sound_hit(freq, wave, dur, gain)
    if hit_sounds >= 2 then return end
    hit_sounds = hit_sounds + 1
    F.at(0, freq, dur or 30, wave or "square", gain or 0.08)
end

local function multiplier()
    local per = perk("combo") > 0 and 3 or 4
    local cap = perk("combo") > 0 and 10 or 8
    return math.min(cap, 1 + G.combo // per)
end

---------------------------------------------------------------------------------------------
-- Breaking bricks

local damage

local function drop(b, force)
    local chance = 0.12 + 0.05 * perk("lucky")
    if not force and math.random() > chance then return end
    local total = 0
    for _, k in ipairs(BOOST_ORDER) do
        if not (k == "life" and G.lives >= 9) then total = total + BOOSTS[k].w end
    end
    local x = math.random() * total
    for _, k in ipairs(BOOST_ORDER) do
        if not (k == "life" and G.lives >= 9) then
            x = x - BOOSTS[k].w
            if x <= 0 then
                G.caps[#G.caps + 1] = { k = k, x = b.c * BW + BW / 2, y = TOP + b.r * BH + BH / 2, t = 0 }
                return
            end
        end
    end
end

local function destroy(b)
    G.bricks[b.r * COLS + b.c] = nil
    G.left = G.left - 1
    G.combo = G.combo + 1
    local m = multiplier()
    local pts = b.pts * m
    G.score = G.score + pts
    local cx, cy = b.c * BW + BW / 2, TOP + b.r * BH + BH / 2
    burst(cx, cy, b.col, b.k == "G" and 14 or 8, 160, 3.2)
    float_text(cx, cy - 6, "+" .. pts .. (m > 1 and (" ×" .. m) or ""), b.k == "G" and rgb(255, 214, 90) or WHITE)
    sound_hit(math.min(1600, 440 + G.combo * 34), "square", 32, 0.07)
    drop(b, b.k == "G" or b.k == "?")
    if b.k == "X" then
        G.shake = math.max(G.shake, 0.3)
        burst(cx, cy, rgb(255, 200, 90), 18, 280, 4)
        F.at(0, 120, 220, "noise", 0.22)
        F.at(0.01, 70, 200, "sine", 0.2)
        for dr = -1, 1 do
            for dc = -1, 1 do
                local n = brick_at(b.c + dc, b.r + dr)
                if n then damage(n, 2) end
            end
        end
    end
end

damage = function(b, d)
    if G.bricks[b.r * COLS + b.c] ~= b then return end
    if b.k == "M" then
        b.flash = 0.1
        sound_hit(1900, "triangle", 22, 0.06)
        return
    end
    b.hp = b.hp - d
    b.flash = 0.12
    G.quiet = 0
    if b.hp <= 0 then
        destroy(b)
    else
        sound_hit(300 + b.hp * 60, "triangle", 30, 0.09)
        burst(b.c * BW + BW / 2, TOP + b.r * BH + BH / 2, b.col, 3, 90, 2.4)
    end
end

---------------------------------------------------------------------------------------------
-- Boosts

local function boost_time(k) return BOOSTS[k].dur * (1 + 0.4 * perk("long")) end

local function release_stuck()
    for _, b in ipairs(G.balls) do
        if b.stuck and not G.ready then
            local sp = ball_speed()
            local ang = math.rad(U.clamp(b.off / (paddle_w() / 2), -1, 1) * 55)
            b.vx, b.vy, b.stuck = sp * math.sin(ang), -sp * math.cos(ang), false
        end
    end
end

local function take_boost(k)
    local d = BOOSTS[k]
    if k == "multi" then
        local now = {}
        for _, b in ipairs(G.balls) do now[#now + 1] = b end
        if G.ready then launch() end
        release_stuck()
        for _, b in ipairs(now) do
            for _, turn in ipairs({ -0.4, 0.4 }) do
                if #G.balls >= MAX_BALLS then break end
                local c, s = math.cos(turn), math.sin(turn)
                G.balls[#G.balls + 1] = { x = b.x, y = b.y, vx = b.vx * c - b.vy * s, vy = b.vx * s + b.vy * c,
                    stuck = false, off = 0, st = 0, trail = {} }
            end
        end
    elseif k == "life" then
        G.lives = math.min(9, G.lives + 1)
    elseif k == "net" then
        G.boost.net = 1
    else
        if k == "wide" then G.boost.shrink = nil end
        if k == "shrink" then G.boost.wide = nil end
        G.boost[k] = (G.boost[k] or 0) + boost_time(k)
        G.boost[k] = math.min(G.boost[k], boost_time(k) * 1.6)
    end
    float_text(G.px, PY - 26, d.name, d.col)
    if d.bad then
        F.seq({ 400, 300, { 220, 120 } }, 0.06, "square", 0.08)
    else
        F.seq({ 660, 880, { 1180, 120 } }, 0.055, "triangle", 0.12)
    end
end

---------------------------------------------------------------------------------------------
-- A step of the game

local function lose_ball()
    G.lives = G.lives - 1
    G.combo = 0
    G.shake = math.max(G.shake, 0.25)
    if G.lives <= 0 then
        mode = "over"
        F.seq({ 392, 330, 262, { 196, 500 } }, 0.2, "triangle", 0.16)
        if G.score > best.s then
            G.new_best = best.s > 0
            best = { s = G.score, lv = G.level }
            if store then pcall(store.set, "best", best) end
        end
        if G.score > 0 then S.op({ k = "score", s = G.score, lv = G.level, n = U.name(net.me()) }) end
        return
    end
    F.seq({ 330, { 220, 220 } }, 0.12, "triangle", 0.14)
    for _, k in ipairs(TIMED) do G.boost[k] = nil end
    G.caps, G.bolts = {}, {}
    serve()
end

local function level_done()
    local bonus = 250 * G.level
    G.score = G.score + bonus
    float_text(FW / 2, FH / 2, "Level clear  +" .. fmt(bonus), rgb(255, 214, 90))
    G.clear_t = 1.8
    for _ = 1, 4 do burst(math.random() * FW, TOP + math.random() * 200, U.hsl(math.random() * 360, 0.8, 0.6), 12, 260, 3.5) end
    F.seq({ 523, 659, 784, 1047, 0, 784, { 1047, 400 } }, 0.09, "triangle", 0.18)
end

local function choose_perks()
    local pool = {}
    for _, p in ipairs(PERKS) do
        if perk(p.id) < p.max and not (p.id == "life" and G.lives >= 9) then pool[#pool + 1] = p end
    end
    local out = {}
    for _ = 1, math.min(3, #pool) do
        local i = math.random(#pool)
        out[#out + 1] = table.remove(pool, i)
    end
    return out
end

local function pick_perk(i)
    local p = G.choices and G.choices[i]
    if not p then return end
    G.perks[p.id] = perk(p.id) + 1
    if p.id == "life" then G.lives = math.min(9, G.lives + 1) end
    G.choices = nil
    F.seq({ 784, { 1175, 160 } }, 0.07, "triangle", 0.14)
    load_level(G.level + 1)
    serve()
    mode = "play"
end

local function bounce_bricks(b)
    local c0, c1 = (b.x - R) // BW, (b.x + R) // BW
    local r0, r1 = (b.y - R - TOP) // BH, (b.y + R - TOP) // BH
    local fire = G.boost.fire
    local dmg = 1 + perk("heavy")
    for r = r0, r1 do
        for c = c0, c1 do
            local br = brick_at(c, r)
            if br then
                local rx, ry = c * BW + 1, TOP + r * BH + 1
                local nx = U.clamp(b.x, rx, rx + BW - 2)
                local ny = U.clamp(b.y, ry, ry + BH - 2)
                local dx, dy = b.x - nx, b.y - ny
                if dx * dx + dy * dy < R * R then
                    if fire and br.k ~= "M" then
                        damage(br, 99)
                    else
                        if math.abs(dx) > math.abs(dy) then
                            b.vx = (dx > 0 and 1 or -1) * math.abs(b.vx)
                            b.x = nx + (dx > 0 and R or -R)
                        elseif dy ~= 0 then
                            b.vy = (dy > 0 and 1 or -1) * math.abs(b.vy)
                            b.y = ny + (dy > 0 and R or -R)
                        else
                            b.vy = -b.vy
                        end
                        damage(br, dmg)
                        return
                    end
                end
            end
        end
    end
end

local function move_ball(b, dt, px, pw)
    local sp = ball_speed()
    local v = math.sqrt(b.vx * b.vx + b.vy * b.vy)
    if v < 1 then b.vx, b.vy, v = 0, -sp, sp end
    -- never too flat
    if math.abs(b.vy) < sp * 0.28 then
        b.vy = (b.vy >= 0 and 1 or -1) * sp * 0.28
        v = math.sqrt(b.vx * b.vx + b.vy * b.vy)
    end
    b.vx, b.vy = b.vx / v * sp, b.vy / v * sp
    local steps = math.max(1, math.ceil(sp * dt / 5))
    local h = dt / steps
    for _ = 1, steps do
        b.x, b.y = b.x + b.vx * h, b.y + b.vy * h
        if b.x < R then
            b.x, b.vx = R, math.abs(b.vx)
            sound_hit(340, "triangle", 14, 0.04)
        elseif b.x > FW - R then
            b.x, b.vx = FW - R, -math.abs(b.vx)
            sound_hit(340, "triangle", 14, 0.04)
        end
        if b.y < HUD_H + R then
            b.y, b.vy = HUD_H + R, math.abs(b.vy)
            sound_hit(340, "triangle", 14, 0.04)
        end
        -- the paddle
        if b.vy > 0 and b.y + R >= PY and b.y - R <= PY + PH and b.x >= px - pw / 2 - R and b.x <= px + pw / 2 + R then
            local off = U.clamp((b.x - px) / (pw / 2), -1, 1)
            local ang = math.rad(off * 62)
            b.vx, b.vy = sp * math.sin(ang), -sp * math.cos(ang)
            b.y = PY - R
            G.combo = 0
            F.at(0, 220, 40, "sine", 0.12)
            if G.boost.catch then
                b.stuck, b.off, b.st = true, b.x - px, 0
                return
            end
        end
        if b.y > TOP - R and b.y < TOP + 12 * BH + R then bounce_bricks(b) end
        if G.boost.net and b.vy > 0 and b.y + R >= NET_Y then
            b.vy = -math.abs(b.vy)
            b.y = NET_Y - R
            G.boost.net = nil
            burst(b.x, NET_Y, BOOSTS.net.col, 10, 180, 3)
            F.seq({ 520, { 780, 100 } }, 0.05, "triangle", 0.12)
        end
        if b.y - R > FH then
            b.dead = true
            return
        end
    end
end

local function step(dt)
    G.lt = G.lt + dt
    G.banner = math.max(0, G.banner - dt)
    G.shake = math.max(0, G.shake - dt)
    for _, k in ipairs(TIMED) do
        if G.boost[k] then
            G.boost[k] = G.boost[k] - dt
            if G.boost[k] <= 0 then
                G.boost[k] = nil
                if k == "catch" then release_stuck() end
            end
        end
    end
    -- the paddle: the pointer, or the keys
    local pw = paddle_w()
    if key_dir ~= 0 then
        G.px = G.px + key_dir * 780 * dt
        G.aim = nil
    elseif G.aim then
        local d = G.aim - G.px
        G.px = G.px + U.clamp(d, -1600 * dt, 1600 * dt)
    end
    G.px = U.clamp(G.px, pw / 2, FW - pw / 2)
    local px = G.px
    -- balls
    for i = #G.balls, 1, -1 do
        local b = G.balls[i]
        if b.stuck then
            b.x, b.y = U.clamp(px + b.off, R, FW - R), PY - R
            if not G.ready then
                b.st = b.st + dt
                if b.st > 2 then
                    local sp = ball_speed()
                    local ang = math.rad(U.clamp(b.off / (pw / 2), -1, 1) * 55)
                    b.vx, b.vy, b.stuck = sp * math.sin(ang), -sp * math.cos(ang), false
                end
            end
        else
            move_ball(b, dt, px, pw)
        end
        local t = b.trail
        table.insert(t, 1, { b.x, b.y })
        if #t > 6 then t[7] = nil end
        if b.dead then table.remove(G.balls, i) end
    end
    if #G.balls == 0 then
        lose_ball()
        return
    end
    -- lasers
    if G.boost.laser then
        G.laser_cd = G.laser_cd - dt
        if G.laser_cd <= 0 then
            G.laser_cd = perk("gun") > 0 and 0.17 or 0.34
            G.bolts[#G.bolts + 1] = { x = px - pw / 2 + 8, y = PY - 4 }
            G.bolts[#G.bolts + 1] = { x = px + pw / 2 - 8, y = PY - 4 }
            F.at(0, 1300, 16, "square", 0.035)
        end
    end
    for i = #G.bolts, 1, -1 do
        local bl = G.bolts[i]
        bl.y = bl.y - 860 * dt
        local br = brick_at(bl.x // BW, (bl.y - TOP) // BH)
        if br and bl.y >= TOP then
            damage(br, 1)
            table.remove(G.bolts, i)
        elseif bl.y < HUD_H then
            table.remove(G.bolts, i)
        end
    end
    -- capsules
    local magnet = perk("magnet") > 0
    for i = #G.caps, 1, -1 do
        local c = G.caps[i]
        c.y = c.y + 150 * dt
        c.t = c.t + dt
        if magnet and c.y > TOP + 100 then c.x = c.x + U.clamp(px - c.x, -170 * dt, 170 * dt) end
        if c.y + 8 >= PY and c.y - 8 <= PY + PH and math.abs(c.x - px) <= pw / 2 + 18 then
            table.remove(G.caps, i)
            take_boost(c.k)
        elseif c.y > FH + 10 then
            table.remove(G.caps, i)
        end
    end
    -- the last few bricks: a laser or fireball arrives when nothing has broken for a while
    G.quiet = (G.quiet or 0) + dt
    if G.left > 0 and G.left <= 4 and G.quiet > 15 and #G.caps == 0 then
        G.quiet = 0
        G.caps[#G.caps + 1] = { k = math.random() < 0.5 and "laser" or "fire", x = FW / 2, y = HUD_H + 10, t = 0 }
    end
    -- the level
    if G.left <= 0 and G.clear_t == 0 then level_done() end
end

local function effects(dt)
    if not G then return end
    for i = #G.parts, 1, -1 do
        local p = G.parts[i]
        p.life = p.life - dt
        if p.life <= 0 then
            table.remove(G.parts, i)
        else
            p.x, p.y = p.x + p.vx * dt, p.y + p.vy * dt
            p.vy = p.vy + 520 * dt
        end
    end
    for i = #G.texts, 1, -1 do
        local t = G.texts[i]
        t.life = t.life - dt
        t.y = t.y - 40 * dt
        if t.life <= 0 then table.remove(G.texts, i) end
    end
    for _, br in pairs(G.bricks) do
        if br.flash > 0 then br.flash = math.max(0, br.flash - dt) end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local V = {}   -- the field's place on the canvas: ox, oy, s

-- Text sizes a step smaller when the field is drawn small (a phone).
local DOWN = { display = "title", title = "large", large = "medium", medium = "small", small = "mini", mini = "tiny" }
local function TS(size) return V.s < 0.85 and DOWN[size] or size end

-- Text cut into at most n lines of maxw.
local function wrap(cv, text, size, maxw, n)
    local lines, cur = {}, ""
    for word in text:gmatch("%S+") do
        local try = cur == "" and word or (cur .. " " .. word)
        if cur ~= "" and cv:measure(try, size) > maxw then
            lines[#lines + 1] = cur
            cur = word
            if #lines == n then return lines end
        else
            cur = try
        end
    end
    if cur ~= "" and #lines < n then lines[#lines + 1] = cur end
    return lines
end

local function X(x) return V.ox + x * V.s end
local function Y(y) return V.oy + y * V.s end
local function L(n) return n * V.s end

local function button(cv, inp, label, cx, y, w, h, primary)
    local x = cx - w / 2
    local over = U.inside(inp, X(x), Y(y), L(w), L(h))
    local col = primary and rgb(255, 196, 70) or rgb(255, 255, 255)
    if primary then
        cv:rect(X(x) - 3, Y(y) - 3, L(w) + 6, L(h) + 6, U.alpha(col, over and 90 or 50), L(h) / 2 + 3)
        cv:rect(X(x), Y(y), L(w), L(h), over and U.mix(col, WHITE, 0.2) or col, L(h) / 2)
        cv:text(X(cx), Y(y + h / 2) - 10, label, "medium", rgb(40, 24, 10), "center")
    else
        cv:rect(X(x), Y(y), L(w), L(h), U.alpha(WHITE, over and 40 or 22), L(h) / 2)
        cv:text(X(cx), Y(y + h / 2) - 9, label, "small", WHITE, "center")
    end
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function draw_background(cv)
    cv:gradient(X(0), Y(0), L(FW), L(FH), rgb(14, 16, 38), rgb(36, 14, 52))
    for _, st in ipairs(STARS) do
        cv:circle(X(st[1]), Y(st[2]), L(st[3]) * 0.7 + 0.4, U.alpha(rgb(200, 210, 255), st[4]))
    end
    -- faint floor glow
    cv:gradient(X(0), Y(FH - 200), L(FW), L(200), U.alpha(rgb(120, 60, 200), 0), U.alpha(rgb(120, 60, 200), 34))
end

local function draw_brick(cv, b)
    local x, y = X(b.c * BW + 1), Y(TOP + b.r * BH + 1)
    local w, h = L(BW - 2), L(BH - 2)
    local col = b.col
    if b.k == "G" then
        -- shimmer
        local f = (math.sin(clock * 3 + b.c) + 1) * 0.5
        col = U.mix(col, rgb(255, 240, 170), f * 0.35)
    end
    if b.flash > 0 then col = U.mix(col, WHITE, math.min(1, b.flash * 7)) end
    local rad = L(4)
    cv:rect(x + L(1), y + L(3), w, h, U.alpha(BLACK, 70), rad)
    cv:rect(x, y, w, h, U.mix(col, BLACK, 0.4), rad)
    cv:rect(x, y, w, h - L(3), col, rad)
    cv:rect(x + L(3), y + L(2), w - L(6), L(3), U.alpha(WHITE, 80), L(1.5))
    if b.k == "M" then
        cv:circle(x + L(5), y + h * 0.5, L(1.8), U.mix(col, BLACK, 0.45))
        cv:circle(x + w - L(5), y + h * 0.5, L(1.8), U.mix(col, BLACK, 0.45))
    elseif b.k == "X" then
        local cx, cy = x + w / 2, y + h / 2 - L(1)
        cv:circle(cx, cy, L(4), rgb(60, 20, 10))
        cv:circle(cx, cy, L(2), rgb(255, 230, 120))
    elseif b.k == "?" then
        cv:text(x + w / 2, y + h / 2 - 8, "?", TS("small"), WHITE, "center")
    elseif b.max > 1 and b.k ~= "G" then
        -- armour: a pip a hit left, cracks once damaged
        for i = 1, b.hp do
            cv:circle(x + w / 2 + (i - (b.hp + 1) / 2) * L(6), y + h - L(6), L(1.6), U.alpha(WHITE, 170))
        end
        if b.hp < b.max then
            local cc = U.alpha(BLACK, 110)
            cv:line(x + w * 0.3, y + L(2), x + w * 0.42, y + h * 0.6, math.max(1, L(1.2)), cc)
            cv:line(x + w * 0.42, y + h * 0.6, x + w * 0.36, y + h - L(3), math.max(1, L(1.2)), cc)
            if b.hp < b.max - 1 then cv:line(x + w * 0.7, y + L(2), x + w * 0.62, y + h - L(4), math.max(1, L(1.2)), cc) end
        end
    end
end

local function draw_paddle(cv, px, pw)
    local x, y, w, h = X(px - pw / 2), Y(PY), L(pw), L(PH)
    local col = rgb(90, 220, 255)
    if G.boost.catch then col = rgb(255, 214, 80) end
    if G.boost.shrink then col = rgb(160, 160, 190) end
    cv:rect(x - L(5), y - L(5), w + L(10), h + L(10), U.alpha(col, 36), (h + L(10)) / 2)
    cv:rect(x, y, w, h, U.mix(col, BLACK, 0.35), h / 2)
    cv:rect(x, y, w, h - L(4), col, h / 2)
    cv:rect(x + L(10), y + L(2), w - L(20), L(2.5), U.alpha(WHITE, 150), L(1.2))
    if G.boost.laser then
        for _, ex in ipairs({ px - pw / 2 + 8, px + pw / 2 - 8 }) do
            cv:rect(X(ex) - L(3), Y(PY - 8), L(6), L(10), BOOSTS.laser.col, L(2))
        end
    end
end

local function draw_ball(cv, b)
    local fire = G.boost.fire
    local glow = fire and rgb(255, 120, 40) or rgb(140, 220, 255)
    local core = fire and rgb(255, 220, 150) or WHITE
    local t = b.trail
    for i = #t, 2, -1 do
        local a = (1 - i / (#t + 1))
        cv:circle(X(t[i][1]), Y(t[i][2]), L(R) * (0.35 + a * 0.55), U.alpha(glow, math.floor(a * 90)))
    end
    cv:circle(X(b.x), Y(b.y), L(R) * 2.1, U.alpha(glow, 34))
    cv:circle(X(b.x), Y(b.y), L(R) * 1.4, U.alpha(glow, 70))
    cv:circle(X(b.x), Y(b.y), L(R), core)
end

local function draw_capsule(cv, c)
    local d = BOOSTS[c.k]
    local w, h = 38, 18
    local x, y = X(c.x - w / 2), Y(c.y - h / 2)
    cv:rect(x - L(3), y - L(3), L(w + 6), L(h + 6), U.alpha(d.col, 50), L(h / 2 + 3))
    cv:rect(x, y, L(w), L(h), U.mix(d.col, BLACK, 0.3), L(h / 2))
    cv:rect(x, y, L(w), L(h - 4), d.col, L(h / 2))
    cv:text(X(c.x), y + L(h / 2) - 9, d.label, TS("small"), WHITE, "center")
end

local function draw_hud(cv, inp)
    cv:rect(X(0), Y(0), L(FW), L(HUD_H), U.alpha(BLACK, 70), 0)
    cv:text(X(16), Y(10), fmt(G.score), TS("large"), WHITE, "left")
    local m = multiplier()
    if m > 1 then
        local tw = cv:measure(fmt(G.score), "large")
        local col = U.hsl(40 - m * 6, 0.9, 0.6)
        cv:rect(X(16) + tw + 10, Y(17), 40, 22, U.alpha(col, 60), 11)
        cv:text(X(16) + tw + 30, Y(19), "×" .. m, TS("small"), col, "center")
    end
    cv:text(X(FW / 2), Y(8), "Level " .. G.level, TS("small"), WHITE, "center")
    cv:text(X(FW / 2), Y(30), G.name, TS("mini"), U.alpha(WHITE, 150), "center", L(170))
    -- lives
    local lx = FW - 64
    for i = 1, math.min(G.lives, 6) do
        cv:circle(X(lx - (i - 1) * 16), Y(HUD_H / 2), L(5), rgb(140, 220, 255))
    end
    if G.lives > 6 then cv:text(X(lx - 6 * 16), Y(HUD_H / 2) - 8, "+" .. (G.lives - 6), TS("mini"), WHITE, "right") end
    -- pause
    local bx, by = X(FW - 30), Y(HUD_H / 2)
    local over = (inp.pointer == "mouse" or inp.mouse_down) and
        U.inside(inp, bx - L(18), by - L(18), L(36), L(36))
    cv:circle(bx, by, L(16), U.alpha(WHITE, over and 50 or 24))
    cv:icon(G.paused and "play" or "pause", math.floor(bx - 10), math.floor(by - 10), 20, WHITE)
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function draw_boost_bar(cv)
    local x = 12
    for _, k in ipairs(TIMED) do
        local left = G.boost[k]
        if left then
            local d = BOOSTS[k]
            local w = 78
            cv:rect(X(x), Y(FH - 22), L(w), L(16), U.alpha(d.col, 40), L(8))
            cv:rect(X(x), Y(FH - 22), L(w) * U.clamp(left / boost_time(k), 0, 1), L(16), U.alpha(d.col, 120), L(8))
            cv:text(X(x + w / 2), Y(FH - 22) + L(8) - 8, d.short, TS("mini"), WHITE, "center", L(w - 6))
            x = x + w + 6
        end
    end
    if G.boost.net then
        cv:rect(X(0), Y(NET_Y), L(FW), math.max(2, L(3)), U.alpha(BOOSTS.net.col, 200), 0)
        cv:rect(X(0), Y(NET_Y) - L(3), L(FW), L(9), U.alpha(BOOSTS.net.col, 40), 0)
    end
end

local function draw_perk_card(cv, inp, p, i, y, h)
    local x, w = 30, FW - 60
    local over = U.inside(inp, X(x), Y(y), L(w), L(h))
    cv:rect(X(x), Y(y), L(w), L(h), U.alpha(over and p.col or WHITE, over and 60 or 22), L(16))
    cv:rect(X(x) + 1, Y(y) + 1, L(w) - 2, L(h) - 2, U.alpha(BLACK, 90), L(16))
    cv:circle(X(x + 48), Y(y + h / 2), L(26), U.alpha(p.col, 70))
    cv:circle(X(x + 48), Y(y + h / 2), L(20), p.col)
    if cv.path and PERK_D[p.id] then
        cv:path(PERK_D[p.id], X(x + 48) - L(14), Y(y + h / 2) - L(14), L(28), WHITE, WHITE, 0)
    else
        cv:text(X(x + 48), Y(y + h / 2) - 13, p.glyph, TS("large"), WHITE, "center")
    end
    cv:text(X(x + 92), Y(y + 18), p.name, TS("medium"), WHITE, "left", L(w - 150))
    local ds = TS("small")
    local _, dh = cv:measure("Ag", ds)
    for li, line in ipairs(wrap(cv, p.desc, ds, L(w - 110), 2)) do
        cv:text(X(x + 92), Y(y + 48) + (li - 1) * (dh + 2), line, ds, U.alpha(WHITE, 170), "left", L(w - 110))
    end
    local have = perk(p.id)
    if p.max > 1 and p.max < 99 then
        cv:text(X(x + w - 16), Y(y + 20), have .. "/" .. p.max, TS("mini"), U.alpha(WHITE, 140), "right")
    end
    cv:text(X(x + w - 16), Y(y + h - 26), tostring(i), TS("mini"), U.alpha(WHITE, 90), "right")
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function draw_board_list(cv, x, y, w, rows, dark)
    local list = S.doc.best
    local col = dark and WHITE or K.T.text
    local dim = dark and U.alpha(WHITE, 150) or K.T.dim
    if #list == 0 then
        cv:text(x, y, "No scores yet: be the first", dark and TS("small") or "small", dim)
        return 24
    end
    local sm, mi = dark and TS("small") or "small", dark and TS("mini") or "mini"
    local lh = dark and math.max(18, math.floor(26 * math.min(1, V.s))) or 26
    for i = 1, math.min(rows, #list) do
        local e = list[i]
        local ry = y + (i - 1) * lh
        local me = e.id == net.me()
        cv:text(x, ry, tostring(i), sm, i == 1 and rgb(255, 200, 70) or dim)
        cv:text(x + 26, ry, me and "You" or e.n, sm, me and rgb(255, 200, 70) or col, "left", w - 150)
        cv:text(x + w - 70, ry + 2, "L" .. e.lv, mi, dim, "right")
        cv:text(x + w, ry, fmt(e.s), sm, col, "right")
    end
    return math.min(rows, #list) * lh
end

local function overlay(cv, a)
    cv:rect(X(0), Y(0), L(FW), L(FH), U.alpha(rgb(6, 6, 18), a or 170), 0)
end

local function title(cv, y)
    local t = "Bricklight"
    cv:text(X(FW / 2) + 2, Y(y) + 3, t, TS("display"), U.alpha(rgb(255, 80, 200), 120), "center")
    cv:text(X(FW / 2) - 1, Y(y) - 1, t, TS("display"), U.alpha(rgb(80, 200, 255), 140), "center")
    cv:text(X(FW / 2), Y(y), t, TS("display"), WHITE, "center")
end

local function draw_menu(cv, inp)
    -- a few bricks for decoration
    for c = 0, COLS - 1 do
        for r = 0, 3 do
            if (c + r) % 3 ~= 0 then
                local col = U.hsl((c * 24 + r * 40) % 360, 0.75, 0.55)
                cv:rect(X(c * BW + 1), Y(TOP + r * BH + 1), L(BW - 2), L(BH - 3), U.alpha(col, 120), L(4))
            end
        end
    end
    overlay(cv, 120)
    title(cv, 250)
    cv:text(X(FW / 2), Y(330), "Break every brick. Catch the boosts. Pick a perk.", TS("small"), U.alpha(WHITE, 180),
        "center", L(FW - 40))
    local go = button(cv, inp, "Play", FW / 2, 380, 200, 56, true)
    if best.s > 0 then
        cv:text(X(FW / 2), Y(452), "Your best  " .. fmt(best.s) .. "  ·  level " .. best.lv, TS("small"),
            U.alpha(WHITE, 170), "center")
    end
    cv:text(X(60), Y(500), "Community best", TS("mini"), U.alpha(WHITE, 130))
    draw_board_list(cv, X(60), Y(524), L(FW - 120), 5, true)
    cv:text(X(FW / 2), Y(FH - 40), "Move: pointer or ← →   ·   Launch: tap or space   ·   Pause: P", TS("mini"),
        U.alpha(WHITE, 120), "center", L(FW - 20))
    return go
end

local function draw_over(cv, inp)
    overlay(cv, 190)
    cv:text(X(FW / 2), Y(170), "Game over", TS("title"), WHITE, "center")
    cv:text(X(FW / 2), Y(236), fmt(G.score), TS("display"), rgb(255, 200, 70), "center")
    cv:text(X(FW / 2), Y(306), (G.new_best and "A new best!  ·  " or "") .. "Reached level " .. G.level, TS("small"),
        U.alpha(WHITE, 180), "center")
    cv:text(X(60), Y(352), "Community best", TS("mini"), U.alpha(WHITE, 130))
    local lh = draw_board_list(cv, X(60), Y(376), L(FW - 120), 6, true)
    local y = 376 + lh / V.s + 30
    local again = button(cv, inp, "Play again", FW / 2, y, 220, 56, true)
    local menu = button(cv, inp, "Menu", FW / 2, y + 72, 140, 40, false)
    return again, menu
end

local function draw_field(cv, inp)
    if mode == "menu" or not G then return draw_menu(cv, inp) end
    local pw = paddle_w()
    local sx, sy = 0, 0
    if G.shake > 0 and not hooks.frozen then
        local a = L(G.shake * 14)
        sx, sy = (math.random() - 0.5) * a, (math.random() - 0.5) * a
    end
    local ox, oy = V.ox, V.oy
    V.ox, V.oy = ox + sx, oy + sy
    for _, br in pairs(G.bricks) do draw_brick(cv, br) end
    for _, c in ipairs(G.caps) do draw_capsule(cv, c) end
    for _, bl in ipairs(G.bolts) do
        cv:rect(X(bl.x) - L(2.5), Y(bl.y) - L(2), L(5), L(16), U.alpha(BOOSTS.laser.col, 70), L(2))
        cv:rect(X(bl.x) - L(1), Y(bl.y), L(2), L(12), rgb(255, 200, 210), L(1))
    end
    draw_paddle(cv, G.px, pw)
    for _, b in ipairs(G.balls) do draw_ball(cv, b) end
    for _, p in ipairs(G.parts) do
        local a = math.floor(255 * U.clamp(p.life / p.max * 1.4, 0, 1))
        cv:rect(X(p.x - p.s / 2), Y(p.y - p.s / 2), L(p.s), L(p.s), U.alpha(p.col, a), L(1))
    end
    for _, t in ipairs(G.texts) do
        cv:text(X(t.x), Y(t.y), t.s, TS("small"), U.alpha(t.col, math.floor(255 * U.clamp(t.life * 1.6, 0, 1))), "center")
    end
    V.ox, V.oy = ox, oy
    draw_boost_bar(cv)
    local pause_hit = draw_hud(cv, inp)
    if mode == "play" then
        if G.banner > 0 then
            local a = math.floor(255 * U.clamp(G.banner, 0, 1))
            cv:text(X(FW / 2), Y(FH * 0.52), "Level " .. G.level, TS("title"), U.alpha(WHITE, a), "center")
            cv:text(X(FW / 2), Y(FH * 0.52 + 52), G.name, TS("medium"), U.alpha(rgb(255, 200, 70), a), "center")
        end
        if G.ready and not G.paused then
            cv:text(X(FW / 2), Y(PY - 70), inp.pointer == "touch" and "Tap to launch" or "Click or press space to launch",
                "small", U.alpha(WHITE, 150 + math.floor(math.sin(clock * 4) * 60)), "center")
        end
        if G.paused then
            overlay(cv, 150)
            cv:text(X(FW / 2), Y(FH * 0.36), "Paused", TS("title"), WHITE, "center")
            if button(cv, inp, "Resume", FW / 2, FH * 0.36 + 70, 200, 52, true) then G.paused = false end
            if button(cv, inp, "Quit to menu", FW / 2, FH * 0.36 + 140, 180, 40, false) then
                mode = "menu"
                G = nil
                return
            end
        end
    elseif mode == "perk" then
        overlay(cv, 175)
        cv:text(X(FW / 2), Y(118), "Level " .. G.level .. " clear!", TS("title"), WHITE, "center")
        cv:text(X(FW / 2), Y(174), "Pick a perk for the rest of the run", TS("small"), U.alpha(WHITE, 170), "center")
        for i, p in ipairs(G.choices or {}) do
            if draw_perk_card(cv, inp, p, i, 214 + (i - 1) * 132, 116) then
                pick_perk(i)
                return
            end
        end
    elseif mode == "over" then
        local again, menu = draw_over(cv, inp)
        if again then new_game() elseif menu then
            mode = "menu"
            G = nil
        end
        return
    end
    if pause_hit then G.paused = not G.paused end
end

-- The panel beside the field, when there is room.
local function draw_panel(cv, x, y, w, h)
    K.card(cv, x, y, w, h, { r = 16 })
    cv:text(x + 16, y + 14, "Community best", "small", "text")
    local lh = draw_board_list(cv, x + 16, y + 44, w - 32, math.max(1, math.min(BOARD_MAX, (h - 64) // 26)), false)
    local py = y + 44 + lh + 24
    if G and next(G.perks) and py + 30 + 26 <= y + h then
        cv:text(x + 16, py, "Your perks", "small", "text")
        py = py + 30
        for _, p in ipairs(PERKS) do
            local n = perk(p.id)
            if n > 0 and py < y + h - 30 then
                cv:circle(x + 28, py + 9, 10, p.col)
                if cv.path and PERK_D[p.id] then cv:path(PERK_D[p.id], x + 20, py + 1, 16, WHITE, WHITE, 0)
                else cv:text(x + 28, py, p.glyph, "mini", WHITE, "center") end
                cv:text(x + 46, py, p.name .. (n > 1 and (" ×" .. n) or ""), "small", "dim", "left", w - 60)
                py = py + 26
            end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ (net.me() << 12))
    S.on_init(ctx)
    if store then
        local ok, v = pcall(store.get, "best")
        if ok and type(v) == "table" then
            best = { s = U.int_or(v.s, 0, 1 << 40, 0), lv = U.int_or(v.lv, 0, 9999, 0) }
        end
    end
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then
        demo.install({
            state = function() return G end,
            mode = function(m) if m then mode = m end return mode end,
            new_game = new_game, launch = launch, load_level = load_level, serve = serve,
            take_boost = take_boost, pick_perk = pick_perk, choose_perks = choose_perks, destroy = destroy,
            damage = damage, step = step, effects = effects, hooks = hooks, levels = LEVELS, made_level = made_level,
            set_best = function(b) best = b end, burst = burst, float_text = float_text,
        })
    end
end

-- Opened again after the app suspended it (another program was opened): the game is where it
-- was, paused; the board's session is new.
function on_resume(ctx)
    S.on_resume(ctx)
end

-- Another program became the current one, or the app is about to suspend this one: pause.
function on_background()
    if G and mode == "play" then G.paused = true end
end

function on_suspend()
    if G and mode == "play" then G.paused = true end
    S.flush_save()
end

function on_peer_join(peer) U.remember_name(peer) end
function on_snapshot(payload, rev) S.on_snapshot(payload, rev) end
function on_host_change() S.on_host_change() end
function on_net(sender, msg) S.on_net(sender, msg) end

function on_tick(dt)
    dt = math.min(dt, 1 / 20)
    clock = clock + dt
    hit_sounds = 0
    -- out of sight: pause
    if hooks.autopause and G and mode == "play" and not G.paused and clock - last_ui > 0.4 then G.paused = true end
    if G and not hooks.frozen then
        if mode == "play" and not G.paused then
            step(dt)
            if G and G.clear_t > 0 then
                G.clear_t = G.clear_t - dt
                if G.clear_t <= 0 then
                    G.clear_t = 0
                    G.choices = choose_perks()
                    G.balls, G.caps, G.bolts = {}, {}, {}
                    mode = #G.choices > 0 and "perk" or mode
                    if mode ~= "perk" then
                        load_level(G.level + 1)
                        serve()
                    end
                end
            end
        end
        effects(dt)
    end
    F.tick(dt)
    local live = G and (mode == "play" and not G.paused or #G.parts > 0)
    app.set_tick_hz(live and 60 or (F.busy() and 40 or 10))
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    last_ui = clock
    local vw = ui.viewport().w
    local ch = math.max(380, math.floor(h - 8))
    local cv = ui.canvas(ch, { bare = true })
    local inp = cv:input()
    -- the field, scaled to fit; the panel beside it when there is room
    local panel_w = vw >= 1100 and 300 or 260
    local gap = 24
    local s = math.min((inp.w - 16) / FW, (ch - 8) / FH)
    -- beside the field when the field keeps at least 70% of its size
    local wide = inp.w - panel_w - gap - 16 >= FW * 0.7
    if wide then s = math.min((inp.w - panel_w - gap - 16) / FW, (ch - 8) / FH) end
    V.s = s
    if wide then
        -- the field and the panel side by side, centred together
        V.ox = math.floor((inp.w - (FW * s + gap + panel_w)) / 2)
        V.oy = math.floor((ch - FH * s) / 2)
    else
        -- narrow: the field at the top, the panel in the room under it
        V.ox = math.floor((inp.w - FW * s) / 2)
        V.oy = 4
    end
    local below = not wide and ch - (V.oy + FH * s) - 16 >= 96
    -- input
    key_dir = 0
    if cv:key_down("left") or cv:key_down("a") then key_dir = -1 end
    if cv:key_down("right") or cv:key_down("d") then key_dir = key_dir + 1 end
    local in_field = U.inside(inp, V.ox, V.oy, FW * s, FH * s)
    if G and mode == "play" and not G.paused then
        if in_field and (inp.pointer == "mouse" and inp.hovered or inp.mouse_down) then
            G.aim = (inp.mouse_x - V.ox) / s
            cv:claim()
        end
        if (inp.mouse_clicked and in_field and inp.mouse_y > V.oy + HUD_H * s) or cv:key_pressed("space") then
            if G.ready then launch() else release_stuck() end
        end
    end
    if G and mode == "play" and (cv:key_pressed("p") or cv:key_pressed("escape")) then G.paused = not G.paused end
    if G and mode == "perk" then
        for i = 1, 3 do if cv:key_pressed(tostring(i)) then pick_perk(i) end end
    end
    if (mode == "menu" or mode == "over") and (cv:key_pressed("space") or cv:key_pressed("enter")) then new_game() end
    -- draw
    cv:clip(V.ox, V.oy, math.ceil(FW * s), math.ceil(FH * s))
    draw_background(cv)
    local go = draw_field(cv, inp)
    cv:unclip()
    cv:rect_lines(V.ox - 1, V.oy - 1, FW * s + 2, FH * s + 2, 1, U.alpha(rgb(140, 120, 255), 90))
    if mode == "menu" and go then new_game() end
    if wide then
        draw_panel(cv, math.floor(V.ox + FW * s + gap), V.oy, panel_w, FH * s)
    elseif below then
        local py = math.floor(V.oy + FH * s + 12)
        draw_panel(cv, V.ox, py, math.floor(FW * s), ch - py - 4)
    end
    cv:done()
    if G and (mode == "play" and not G.paused or #G.parts > 0 or G.clear_t > 0) or mode == "perk" then
        ui.request_frame()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:rect(4, h * 0.5 + 4, 26, 6, rgb(90, 220, 255), 3)
    cv:circle(17, h * 0.5 - 5, 5, WHITE)
    local s
    if G and mode ~= "menu" then
        s = "Level " .. G.level .. " · " .. fmt(G.score) .. (G.paused and " · paused" or "")
    else
        local top = S.doc.best[1]
        s = top and ("Best: " .. (top.id == net.me() and "You" or top.n) .. " · " .. fmt(top.s)) or "Bricklight"
    end
    cv:text(38, h * 0.5 - 9, s, "small", "text", "left", inp.w - 44)
    cv:done()
end

function on_leave() S.flush_save() end
