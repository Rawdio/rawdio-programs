-- Skyhop: bounce up through the sky.
--
-- Pip, a jelly with a sprout on its head, bounces by itself whenever it lands; steer it left
-- and right (pointer, finger, or ← →) from one platform to the next and climb as high as you
-- can. The sky changes on the way up: a meadow at dawn, open sky, golden hour (the sun sets
-- under you), dusk, night, the aurora and the starfield. Platforms drift, crumble after one
-- bounce, or blink in and out; springs throw you high, an updraft carries you, a bubble saves
-- you once. Thornlings hover in the way: land on one to pop it, touch it anywhere else and you
-- fall. Climbing onto each higher platform plays the next note of a scale.
--
-- Everyone plays their own game; the community's best climbs stay on a shared board, and
-- each one is a flag at its height, so you see yourself pass it. The game pauses by itself
-- while the program is out of sight.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

---------------------------------------------------------------------------------------------
-- The world, in its own units (drawn scaled to fit). y grows downward; height is START_Y - y.

local FW, FH = 480, 760
local START_Y = FH - 70       -- the ground
local M = 10                  -- world units in a metre
local GRAV = 2000
local JUMP = -930             -- a bounce: about 21 m
local SPRING_V = -1580        -- a spring: about 62 m
local GUST_V = -1250          -- while the updraft lasts
local GUST_T = 1.9
local MAX_FALL = 1400
local PR = 17                 -- Pip's half width
local PLAT_H = 15
local MAX_PARTS = 160
local BOARD_MAX = 10

local function rgb(r, g, b) return { r, g, b } end
local WHITE = rgb(255, 255, 255)
local BLACK = rgb(0, 0, 0)
local PIP = rgb(255, 128, 92)
local PIP_DARK = rgb(214, 82, 70)
local PIP_BELLY = rgb(255, 196, 150)
local LEAF = rgb(92, 196, 96)
local GOLD = rgb(255, 210, 80)

-- A major pentatonic scale: climbing onto each higher platform plays the next note
local SCALE = { 392, 440, 523, 587, 659, 784, 880, 1047, 1175, 1319, 1568, 1760 }

local BIOMES = {
    { h = 0, name = "Meadow", top = rgb(118, 170, 245), bot = rgb(255, 208, 172) },
    { h = 150, name = "Open sky", top = rgb(56, 136, 238), bot = rgb(176, 222, 255) },
    { h = 450, name = "Golden hour", top = rgb(86, 92, 196), bot = rgb(255, 168, 108) },
    { h = 800, name = "Dusk", top = rgb(42, 30, 96), bot = rgb(214, 96, 138) },
    { h = 1200, name = "Night", top = rgb(10, 14, 42), bot = rgb(38, 44, 108) },
    { h = 1700, name = "Aurora", top = rgb(6, 18, 40), bot = rgb(18, 64, 86) },
    { h = 2400, name = "Starfield", top = rgb(4, 4, 16), bot = rgb(32, 12, 50) },
}

local function biome_index(hm)
    local i = 1
    while BIOMES[i + 1] and hm >= BIOMES[i + 1].h do i = i + 1 end
    return i
end

-- The sky's top and bottom colours at a height: each biome melts into the next over the last
-- 45% of its span.
local function sky(hm)
    local i = biome_index(hm)
    local a, b = BIOMES[i], BIOMES[i + 1]
    if not b then return a.top, a.bot end
    local span = b.h - a.h
    local t = U.clamp((hm - (b.h - span * 0.45)) / (span * 0.45), 0, 1)
    t = t * t * (3 - 2 * t)
    return U.mix(a.top, b.top, t), U.mix(a.bot, b.bot, t)
end

-- Pictures (cv:path, older apps draw circles)
local STAR_D = "M50 4L62 36L96 37L69 58L79 93L50 73L21 93L31 58L4 37L38 36Z"

---------------------------------------------------------------------------------------------
-- The community's best climbs: best = { { id, n, s, h } }, highest score first, one a member

local function new_doc() return { best = {} } end

local function sort_board(list)
    table.sort(list, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
end

local function apply(doc, op, from)
    if type(op) ~= "table" or op.k ~= "score" then return false end
    local s = U.int(op.s, 1, 1 << 40)
    local h = U.int(op.h, 0, 1 << 30)
    if not s or not h then return false end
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
    table.insert(doc.best, { id = from, n = n, s = s, h = h })
    sort_board(doc.best)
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
            local id, s, h = U.int(e.id, 1, 1 << 52), U.int(e.s, 1, 1 << 40), U.int(e.h, 0, 1 << 30)
            if id and s and h and not seen[id] then
                seen[id] = true
                out.best[#out.best + 1] = { id = id, n = U.str(e.n, 24, "Player"), s = s, h = h }
            end
        end
    end
    sort_board(out.best)
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "board" })

---------------------------------------------------------------------------------------------
-- The game

local G = nil            -- the run
local mode = "menu"      -- menu | play | over
local clock = 0          -- seconds, for animation
local last_ui = -10      -- when on_ui last ran (the game pauses when it stops)
local key_dir = 0
local best = { s = 0, h = 0 }   -- this member's best (store)
local hooks = { autopause = true, frozen = false }

local function lcg(seed)
    return function()
        seed = (seed * 1103515245 + 12345) % 2147483648
        return seed / 2147483648
    end
end

local STARS, CLOUDS = {}, {}
do
    local r = lcg(4242)
    for i = 1, 64 do STARS[i] = { r() * FW, r() * FH, 0.6 + r() * 1.4, r() * 6.28 } end
    for i = 1, 8 do
        CLOUDS[i] = { 30 + r() * (FW - 60), (i - 1) * (FH + 300) / 8 + r() * 60, 0.7 + r() * 0.7, 0.18 + r() * 0.22 }
    end
end

local function fmt(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

local function lerp(a, b, t) return a + (b - a) * t end

local function height_m() return math.max(0, math.floor((START_Y - G.top) / M)) end
local function score() return height_m() + G.bonus end

-- The middle of the view, in metres (the sky follows it).
local function view_m()
    if not G then return 0 end
    return math.max(0, (START_Y - (G.cam + FH * 0.5)) / M)
end

---------------------------------------------------------------------------------------------
-- Effects

local function burst(x, y, col, n, speed, size, grav)
    for _ = 1, n do
        if #G.parts >= MAX_PARTS then return end
        local a = math.random() * math.pi * 2
        local v = speed * (0.3 + math.random() * 0.7)
        local life = 0.45 + math.random() * 0.4
        G.parts[#G.parts + 1] = { x = x, y = y, vx = math.cos(a) * v, vy = math.sin(a) * v - speed * 0.25,
            life = life, max = life, col = col, s = (size or 3) * (0.6 + math.random() * 0.8), g = grav or 700 }
    end
end

local function dust(x, y, n, col)
    for i = 1, n do
        if #G.parts >= MAX_PARTS then return end
        local side = (i % 2 == 0) and 1 or -1
        local life = 0.3 + math.random() * 0.25
        G.parts[#G.parts + 1] = { x = x + side * (4 + math.random() * 10), y = y - 2,
            vx = side * (60 + math.random() * 90), vy = -20 - math.random() * 50,
            life = life, max = life, col = col, s = 3 + math.random() * 3, g = 120 }
    end
end

local function float_text(x, y, s, col)
    if #G.texts > 12 then table.remove(G.texts, 1) end
    G.texts[#G.texts + 1] = { x = x, y = y, s = s, col = col or WHITE, life = 1.0 }
end

local function banner(title, sub, col)
    G.banner = { title = title, sub = sub, col = col or GOLD, t = 2.4 }
end

---------------------------------------------------------------------------------------------
-- Making the level as it scrolls into view

local function add_platform(k, x, y, w, hm)
    local p = { k = k, x = x, y = y, w = w, dip = 0, dv = 0, hue = 105 + U.clamp(hm / 2600, 0, 1) * 175,
        ph = math.random() * 6.28, alpha = 1 }
    G.plats[#G.plats + 1] = p
    return p
end

local function add_item(k, x, y)
    G.items[#G.items + 1] = { k = k, x = x, y = y, ph = math.random() * 6.28 }
end

-- The next platform of the path (always reachable: no gap over 182 of a bounce's 216), and
-- sometimes extras around it: decoys, stars, a power-up, a Thornling off to the side.
local function gen_next()
    local prev_x, prev_y = G.gen_x, G.gen_y
    local hm = (START_Y - prev_y) / M
    local d = U.clamp(hm / 2600, 0, 1)
    local gap = lerp(56, 150, d) + math.random() * lerp(22, 32, d)
    if hm < 25 then gap = 58 + math.random() * 16 end
    local y = prev_y - gap
    local w = lerp(92, 60, d) + math.random() * 16
    local x = w / 2 + 6 + math.random() * (FW - w - 12)
    local k = "n"
    local r = math.random()
    local pm = hm > 60 and lerp(0.08, 0.34, d) or 0
    local pf = hm > 150 and lerp(0.08, 0.2, d) or 0
    if r < pm then k = "m" elseif r < pm + pf then k = "f" end
    local p = add_platform(k, x, y, w, hm)
    if k == "m" then p.vx = (math.random() < 0.5 and -1 or 1) * lerp(55, 150, d) * (0.75 + math.random() * 0.5) end
    -- a spring on it
    if k ~= "f" and hm > 30 and math.random() < 0.07 then p.spring = (math.random() - 0.5) * (w - 26) end
    -- a power-up resting above a still platform
    if k == "n" and not p.spring and hm > 80 then
        local q = math.random()
        if q < 0.014 then add_item("gust", x, y - 30)
        elseif q < 0.024 and hm > 300 then add_item("bubble", x, y - 30) end
    end
    -- a decoy: one more platform beside the path (a blinking one higher up)
    if hm > 40 and math.random() < lerp(0.35, 0.22, d) then
        local dy = y + gap * (0.3 + math.random() * 0.4)
        local dw = lerp(80, 60, d)
        local dx = (x < FW / 2) and (FW * 0.62 + math.random() * (FW * 0.38 - dw / 2 - 6)) or
            (dw / 2 + 6 + math.random() * (FW * 0.38 - dw / 2 - 6))
        local dk = "n"
        local q = math.random()
        if hm > 500 and q < 0.45 then dk = "g" elseif hm > 150 and q < 0.75 then dk = "f" end
        add_platform(dk, dx, dy, dw, hm)
    end
    -- stars in an arc over the gap
    if hm > 10 and math.random() < 0.16 then
        local n = 3 + math.random(0, 2)
        for i = 1, n do
            local t = i / (n + 1)
            add_item("star", lerp(prev_x, x, t), lerp(prev_y, y, t) - 46 - math.sin(t * math.pi) * 36)
        end
    end
    -- a Thornling, hovering on the side away from the path
    if hm > 220 and math.random() < lerp(0.03, 0.13, d) then
        local mid = (prev_x + x) / 2
        local ex = mid < FW / 2 and FW * (0.7 + math.random() * 0.16) or FW * (0.14 + math.random() * 0.16)
        G.foes[#G.foes + 1] = { x = ex, x0 = ex, y = y + gap * 0.5, amp = 30 + math.random() * lerp(30, 90, d),
            ph = math.random() * 6.28, sp = 1 + math.random() * 1.2 * (0.5 + d), r = 17 }
    end
    G.gen_x, G.gen_y = x, y
end

---------------------------------------------------------------------------------------------
-- Starting

local function new_game()
    G = {
        p = { x = FW / 2, y = START_Y, vx = 0, vy = 0, sq = 0, sqv = 0, face = 1, blink = 2.5, dead = false,
            trail = {} },
        plats = {}, items = {}, foes = {}, parts = {}, texts = {},
        cam = START_Y + 70 - FH, top = START_Y, bonus = 0, streak = 0, last_land = START_Y + 1,
        stars = 0, stomps = 0, air_stomps = 0, star_chain = 0, star_t = 0,
        gust = 0, shield = false, shake = 0, paused = false, banner = nil, falling = nil,
        biome = 1, passed = {}, new_best = false, cause = nil, aim = nil, t = 0,
        gen_x = FW / 2, gen_y = START_Y,
    }
    local ground = add_platform("ground", FW / 2, START_Y, FW * 4, 0)
    ground.hue = 105
    while G.gen_y > G.cam - 220 do gen_next() end
    mode = "play"
    banner("Meadow", "Climb!", WHITE)
    F.seq({ 523, 659, { 784, 160 } }, 0.07, "triangle", 0.12)
end

local function finish()
    mode = "over"
    local s, h = score(), height_m()
    if s > best.s then
        G.new_best = best.s > 0
        best = { s = s, h = h }
        if store then pcall(store.set, "best", best) end
    end
    if s > 0 then S.op({ k = "score", s = s, h = h, n = U.name(net.me()) }) end
end

---------------------------------------------------------------------------------------------
-- A step of the game

local function land(p)
    local P = G.p
    local spring = p.spring and math.abs(P.x - (p.x + p.spring)) < 18
    P.vy = spring and SPRING_V or JUMP
    P.y = p.y
    P.sqv = 0
    P.sq = spring and -0.1 or 0.34
    p.dv = spring and 60 or 150
    G.air_stomps = 0
    -- climbing onto a higher platform plays the next note; the same or a lower one starts over
    if p.y < G.last_land - 4 then G.streak = G.streak + 1 else G.streak = 0 end
    G.last_land = p.y
    local note = SCALE[math.min(#SCALE, G.streak + 1)]
    if spring then
        p.spring_t = 0.35
        G.shake = math.max(G.shake, 0.18)
        burst(p.x + p.spring, p.y - 10, GOLD, 12, 260, 3.2)
        F.seq({ 330, 494, 659, 988, { 1319, 140 } }, 0.035, "triangle", 0.11)
    else
        F.at(0, note, 70, "sine", 0.13)
        F.at(0.012, note * 2, 40, "triangle", 0.035)
    end
    local col = p.k == "ground" and rgb(120, 200, 110) or (p.k == "f" and rgb(226, 186, 128) or rgb(255, 255, 255))
    dust(P.x, p.y, 6, U.alpha(col, 200))
    if p.k == "f" then
        -- one bounce, then it crumbles
        p.gone = true
        for i = 1, 8 do
            if #G.parts < MAX_PARTS then
                local life = 0.7 + math.random() * 0.3
                G.parts[#G.parts + 1] = { x = p.x - p.w / 2 + (i - 0.5) * p.w / 8, y = p.y + PLAT_H / 2,
                    vx = (math.random() - 0.5) * 80, vy = 40 + math.random() * 120, life = life, max = life,
                    col = rgb(196, 146, 88), s = 5 + math.random() * 3, g = 1300, sq = true }
            end
        end
        F.at(0.02, 140, 90, "noise", 0.08)
    end
end

local function hurt(foe)
    local P = G.p
    if G.shield then
        G.shield = false
        foe.dead = true
        P.vy = JUMP
        burst(P.x, P.y - PR, rgb(150, 220, 255), 18, 300, 3.5)
        burst(foe.x, foe.y, rgb(170, 90, 220), 12, 240, 3.5)
        float_text(foe.x, foe.y - 20, "Saved!", rgb(150, 220, 255))
        F.seq({ 880, 660, { 1320, 120 } }, 0.05, "triangle", 0.14)
        return
    end
    P.dead = true
    G.cause = "thorn"
    P.vx, P.vy = 0, -420
    G.gust = 0
    G.shake = math.max(G.shake, 0.4)
    burst(P.x, P.y - PR, PIP, 14, 260, 3.5)
    F.seq({ 600, 420, 300, { 200, 240 } }, 0.06, "square", 0.1)
end

local function stomp(foe)
    local P = G.p
    foe.dead = true
    G.air_stomps = G.air_stomps + 1
    G.stomps = G.stomps + 1
    local pts = 50 * G.air_stomps
    G.bonus = G.bonus + pts
    P.vy = JUMP * 1.08
    P.sq, P.sqv = 0.3, 0
    G.shake = math.max(G.shake, 0.15)
    burst(foe.x, foe.y, rgb(186, 110, 236), 16, 280, 3.6)
    burst(foe.x, foe.y, WHITE, 6, 180, 2.4)
    float_text(foe.x, foe.y - 24, "+" .. pts, rgb(255, 170, 240))
    F.at(0, 160, 90, "noise", 0.16)
    F.seq({ 523 * (1 + 0.12 * G.air_stomps), { 1047 * (1 + 0.12 * G.air_stomps), 110 } }, 0.05, "square", 0.08)
end

local function take(it)
    local P = G.p
    it.gone = true
    if it.k == "star" then
        G.stars = G.stars + 1
        if G.t - G.star_t < 0.8 then G.star_chain = G.star_chain + 1 else G.star_chain = 0 end
        G.star_t = G.t
        G.bonus = G.bonus + 10
        local f = SCALE[math.min(#SCALE, 5 + G.star_chain)]
        F.at(0, f * 2, 60, "triangle", 0.09)
        F.at(0.05, f * 3, 90, "sine", 0.05)
        burst(it.x, it.y, GOLD, 7, 170, 2.6, 200)
        float_text(it.x, it.y - 16, "+10", GOLD)
    elseif it.k == "gust" then
        G.gust = GUST_T
        P.sq, P.sqv = -0.25, 0
        G.shake = math.max(G.shake, 0.2)
        burst(it.x, it.y, rgb(170, 240, 255), 18, 300, 3.2, 100)
        float_text(it.x, it.y - 22, "Updraft!", rgb(170, 240, 255))
        F.seq({ 300, 400, 520, 700, 900, { 1200, 200 } }, 0.05, "triangle", 0.1)
        for i = 0, 6 do F.at(i * 0.25, 220 + i * 40, 160, "noise", 0.05) end
    elseif it.k == "bubble" then
        G.shield = true
        burst(it.x, it.y, rgb(150, 220, 255), 12, 200, 3)
        float_text(it.x, it.y - 22, "Bubble", rgb(150, 220, 255))
        F.seq({ 660, 990, { 1320, 160 } }, 0.06, "sine", 0.12)
    end
end

-- Shortest horizontal distance on a field whose sides join.
local function dx_wrap(a, b)
    local d = a - b
    if d > FW / 2 then d = d - FW elseif d < -FW / 2 then d = d + FW end
    return d
end

local function ghost_alpha(p)
    local v = math.sin(G.t * 1.5 + p.ph)
    return U.clamp((v + 0.35) * 1.6, 0, 1)
end

local function step(dt)
    G.t = G.t + dt
    local P = G.p
    G.shake = math.max(0, G.shake - dt)
    if G.banner then
        G.banner.t = G.banner.t - dt
        if G.banner.t <= 0 then G.banner = nil end
    end
    -- the platforms
    for _, p in ipairs(G.plats) do
        if p.vx then
            p.x = p.x + p.vx * dt
            if p.x < p.w / 2 + 4 then p.x, p.vx = p.w / 2 + 4, math.abs(p.vx)
            elseif p.x > FW - p.w / 2 - 4 then p.x, p.vx = FW - p.w / 2 - 4, -math.abs(p.vx) end
        end
        if p.k == "g" then p.alpha = ghost_alpha(p) end
        p.dv = p.dv + (-320 * p.dip - 16 * p.dv) * dt
        p.dip = p.dip + p.dv * dt
        if p.spring_t then
            p.spring_t = p.spring_t - dt
            if p.spring_t <= 0 then p.spring_t = nil end
        end
    end
    -- Pip, sideways: towards the pointer, or with the keys; the sides join
    if not P.dead then
        local want, acc = 0, 1800
        if key_dir ~= 0 then
            want, acc = key_dir * 430, 3200
            G.aim = nil
        elseif G.aim then
            want, acc = U.clamp(dx_wrap(G.aim, P.x) * 9, -620, 620), 3800
        end
        P.vx = P.vx + U.clamp(want - P.vx, -acc * dt, acc * dt)
        if math.abs(P.vx) > 30 then P.face = P.vx > 0 and 1 or -1 end
    end
    P.x = P.x + P.vx * dt
    if P.x < 0 then P.x = P.x + FW elseif P.x >= FW then P.x = P.x - FW end
    -- up and down
    if G.gust > 0 then
        G.gust = G.gust - dt
        P.vy = GUST_V
        if #G.parts < MAX_PARTS and math.random() < 0.7 then
            G.parts[#G.parts + 1] = { x = P.x + (math.random() - 0.5) * 30, y = P.y + 4, vx = (math.random() - 0.5) * 60,
                vy = 160 + math.random() * 120, life = 0.4, max = 0.4, col = rgb(190, 245, 255), s = 2.5, g = 0 }
        end
    else
        P.vy = math.min(MAX_FALL, P.vy + GRAV * dt)
    end
    local prev = P.y
    P.y = P.y + P.vy * dt
    -- landing: only on the way down, the feet crossing a platform's top
    if P.vy > 0 and not P.dead and not G.falling then
        for _, p in ipairs(G.plats) do
            if not p.gone and (p.k ~= "g" or p.alpha > 0.45) and prev <= p.y + 1 and P.y >= p.y and
                math.abs(dx_wrap(P.x, p.x)) <= p.w / 2 + PR * 0.55 then
                land(p)
                break
            end
        end
    end
    -- jelly: a damped spring
    P.sqv = P.sqv + (-380 * P.sq - 13 * P.sqv) * dt
    P.sq = P.sq + P.sqv * dt
    P.blink = P.blink - dt
    if P.blink < -0.12 then P.blink = 2 + math.random() * 3 end
    -- the trail when fast
    local t = P.trail
    if P.vy < -1100 then
        table.insert(t, 1, { P.x, P.y })
        if #t > 7 then t[8] = nil end
    elseif #t > 0 then
        t[#t] = nil
    end
    -- the highest point, the camera, what comes into view
    if not P.dead and P.y < G.top then G.top = P.y end
    if not G.falling then
        local target = P.y - FH * 0.46
        if target < G.cam then G.cam = G.cam + (target - G.cam) * math.min(1, dt * 14) end
        while G.gen_y > G.cam - 220 do gen_next() end
        -- drop what fell under the view
        local limit = G.cam + FH + 90
        for i = #G.plats, 1, -1 do
            if G.plats[i].y > limit or G.plats[i].gone then table.remove(G.plats, i) end
        end
        for i = #G.items, 1, -1 do
            if G.items[i].y > limit or G.items[i].gone then table.remove(G.items, i) end
        end
        for i = #G.foes, 1, -1 do
            if G.foes[i].y > limit or G.foes[i].dead then table.remove(G.foes, i) end
        end
    end
    -- power-ups and stars
    if not P.dead then
        local cy = P.y - PR
        for _, it in ipairs(G.items) do
            if not it.gone then
                local dx, dy = dx_wrap(P.x, it.x), cy - it.y
                if dx * dx + dy * dy < (PR + 14) * (PR + 14) then take(it) end
            end
        end
    end
    -- Thornlings: land on one to pop it; touch one anywhere else and fall
    for _, f in ipairs(G.foes) do
        f.ph = f.ph + dt * f.sp
        f.x = f.x0 + math.sin(f.ph) * f.amp
        if not f.dead and not P.dead then
            local cy = P.y - PR
            local dx, dy = dx_wrap(P.x, f.x), cy - f.y
            local dd = dx * dx + dy * dy
            local rr = f.r + PR * 0.85
            if dd < rr * rr then
                if (P.vy > 0 and cy < f.y - 4) or G.gust > 0 then stomp(f) else hurt(f) end
            end
        end
    end
    -- a new part of the sky; passing someone's best
    local hm = height_m()
    local bi = biome_index(hm)
    if bi > G.biome then
        G.biome = bi
        banner(BIOMES[bi].name, fmt(BIOMES[bi].h) .. " m", WHITE)
        F.seq({ 659, 784, 988, { 1319, 300 } }, 0.09, "sine", 0.1)
    end
    if not P.dead then
        for _, e in ipairs(S.doc.best) do
            if e.id ~= net.me() and e.h >= 20 and hm > e.h and not G.passed[e.id] then
                G.passed[e.id] = true
                banner("Passed " .. e.n .. "!", fmt(e.h) .. " m", GOLD)
                burst(P.x, P.y - PR, GOLD, 16, 260, 3)
                F.seq({ 784, 988, 1175, { 1568, 220 } }, 0.07, "triangle", 0.12)
            end
        end
        if best.h >= 20 and hm > best.h and not G.passed.me then
            G.passed.me = true
            banner("New best!", fmt(best.h) .. " m was yours", GOLD)
            burst(P.x, P.y - PR, GOLD, 20, 300, 3.2)
            F.seq({ 659, 784, 1047, 1319, { 1568, 300 } }, 0.07, "triangle", 0.14)
        end
    end
    -- falling out of the view: the camera follows a moment, then it is over
    if not G.falling and P.y - PR * 2 > G.cam + FH then
        G.falling = 0
        G.cause = G.cause or "fall"
        F.seq({ 784, 660, 523, 392, 330, { 262, 300 } }, 0.08, "triangle", 0.11)
    end
    if G.falling then
        G.falling = G.falling + dt
        G.cam = G.cam + (P.y - FH * 0.55 - G.cam) * math.min(1, dt * 6)
        if G.falling > 1.1 then finish() end
    end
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
            p.vy = p.vy + p.g * dt
        end
    end
    for i = #G.texts, 1, -1 do
        local t = G.texts[i]
        t.life = t.life - dt
        t.y = t.y - 46 * dt
        if t.life <= 0 then table.remove(G.texts, i) end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local V = { ox = 0, oy = 0, s = 1 }   -- the field's place on the canvas
local CAM = 0                         -- the world y at the top of the view while drawing

local DOWN = { display = "title", title = "large", large = "medium", medium = "small", small = "mini", mini = "tiny" }
local function TS(size) return V.s < 0.85 and DOWN[size] or size end

local function X(x) return V.ox + x * V.s end
local function Y(y) return V.oy + y * V.s end
local function L(n) return n * V.s end
local function WY(y) return V.oy + (y - CAM) * V.s end   -- a world y on the canvas

local function shadow_text(cv, x, y, s, size, col, align, a)
    cv:text(x + 1, y + 2, s, size, U.alpha(BLACK, math.floor((a or 255) * 0.42)), align)
    cv:text(x, y, s, size, U.alpha(col, a or 255), align)
end

local function button(cv, inp, label, cx, y, w, h, primary)
    local x = cx - w / 2
    local over = U.inside(inp, X(x), Y(y), L(w), L(h))
    if primary then
        cv:rect(X(x), Y(y) + L(5), L(w), L(h), U.alpha(PIP_DARK, 255), L(h) / 2)
        cv:rect(X(x), Y(y) + (over and L(2) or 0), L(w), L(h), over and U.mix(PIP, WHITE, 0.15) or PIP, L(h) / 2)
        cv:rect(X(x + 18), Y(y) + L(6) + (over and L(2) or 0), L(w - 36), L(5), U.alpha(WHITE, 90), L(2.5))
        cv:text(X(cx), Y(y + h / 2) - 10 + (over and L(2) or 0), label, TS("medium"), WHITE, "center")
    else
        cv:rect(X(x), Y(y), L(w), L(h), U.alpha(WHITE, over and 70 or 40), L(h) / 2)
        cv:text(X(cx), Y(y + h / 2) - 9, label, TS("small"), WHITE, "center")
    end
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

-- The sky: its gradient, the sun setting, clouds, the moon, stars, the aurora, a planet.
local function draw_sky(cv, vm, cam)
    local top, bot = sky(vm)
    cv:gradient(X(0), Y(0), L(FW), L(FH), top, bot)
    -- stars, fading in after dusk
    local sa = U.clamp((vm - 850) / 450, 0, 1)
    if sa > 0 then
        for i, st in ipairs(STARS) do
            local y = (st[2] - cam * 0.03) % FH
            local tw = 0.55 + 0.45 * math.sin(clock * 2.2 + st[4] + i)
            cv:circle(X(st[1]), Y(y), L(st[3]), U.alpha(rgb(235, 240, 255), math.floor(220 * sa * tw)))
        end
    end
    -- the aurora: curtains swaying
    local aa = U.clamp((vm - 1450) / 300, 0, 1) * (1 - U.clamp((vm - 2600) / 400, 0, 1))
    if aa > 0 then
        local g, v = rgb(90, 255, 180), rgb(176, 116, 255)
        local n = 40
        local cw = FW / n
        for i = 0, n - 1 do
            local x = i * cw
            local k = i / n * 18
            local h = 160 + math.sin(clock * 0.7 + k * 0.45) * 60 + math.sin(clock * 1.3 + k * 0.9) * 26
            local y0 = 64 + math.sin(clock * 0.5 + k * 0.3) * 34
            local ga = math.floor((60 + 40 * math.sin(clock * 1.1 + k * 0.7)) * aa)
            cv:gradient(X(x), Y(y0), L(cw + 0.6), L(h), U.alpha(g, 0), U.alpha(g, ga))
            cv:gradient(X(x), Y(y0 + h), L(cw + 0.6), L(30), U.alpha(g, ga), U.alpha(g, 0))
            local h2 = 100 + math.sin(clock * 0.9 + k * 0.6 + 2) * 36
            local va = math.floor(44 * aa)
            cv:gradient(X(x), Y(y0 - 56), L(cw + 0.6), L(h2), U.alpha(v, 0), U.alpha(v, va))
            cv:gradient(X(x), Y(y0 - 56 + h2), L(cw + 0.6), L(24), U.alpha(v, va), U.alpha(v, 0))
        end
    end
    -- a planet in the starfield
    local pa = U.clamp((vm - 2250) / 300, 0, 1)
    if pa > 0 then
        local py = math.min(210, -140 + (vm - 2250) * 0.5)
        local px = FW * 0.78
        cv:circle(X(px), Y(py), L(86), U.alpha(rgb(255, 150, 110), math.floor(24 * pa)))
        cv:circle(X(px), Y(py), L(62), U.alpha(rgb(236, 128, 96), math.floor(255 * pa)))
        cv:rect(X(px - 58), Y(py - 14), L(116), L(9), U.alpha(rgb(250, 176, 130), math.floor(180 * pa)), L(4))
        cv:rect(X(px - 52), Y(py + 14), L(104), L(7), U.alpha(rgb(200, 96, 80), math.floor(160 * pa)), L(3))
        cv:circle(X(px + 22), Y(py + 20), L(52), U.alpha(rgb(20, 8, 30), math.floor(120 * pa)))
    end
    -- the moon
    if vm > 900 then
        local my = math.min(150, -80 + (vm - 900) * 0.45)
        local mx = FW * 0.24
        cv:circle(X(mx), Y(my), L(60), U.alpha(rgb(230, 230, 255), 16))
        cv:circle(X(mx), Y(my), L(40), U.alpha(rgb(230, 230, 255), 26))
        cv:circle(X(mx), Y(my), L(26), rgb(246, 242, 226))
        cv:circle(X(mx + 10), Y(my - 7), L(22), U.mix(top, bot, U.clamp(my / FH, 0, 1)))
    end
    -- the sun, setting as you climb
    local sun_y = 250 + vm * 0.72
    if sun_y < FH + 120 then
        local sx = FW * 0.76
        local warm = U.clamp(vm / 650, 0, 1)
        local core = U.mix(rgb(255, 240, 160), rgb(255, 110, 70), warm)
        cv:circle(X(sx), Y(sun_y), L(110), U.alpha(core, 22))
        cv:circle(X(sx), Y(sun_y), L(72), U.alpha(core, 40))
        cv:circle(X(sx), Y(sun_y), L(46), U.alpha(core, 90))
        cv:circle(X(sx), Y(sun_y), L(36), core)
    end
    -- clouds, fading out with the light
    local ca = 1 - U.clamp((vm - 950) / 350, 0, 1)
    if ca > 0 then
        local tint = U.mix(WHITE, bot, 0.3)
        local span = FH + 300
        for _, c in ipairs(CLOUDS) do
            local y = (c[2] - cam * c[4]) % span - 150
            local x = (c[1] + clock * 6 * c[3]) % (FW + 160) - 80
            local s = c[3]
            local col = U.alpha(tint, math.floor((150 + 80 * c[4]) * ca))
            cv:circle(X(x - 22 * s), Y(y), L(18 * s), col)
            cv:circle(X(x), Y(y - 10 * s), L(25 * s), col)
            cv:circle(X(x + 25 * s), Y(y - 1 * s), L(19 * s), col)
            cv:rect(X(x - 40 * s), Y(y), L(83 * s), L(18 * s), col, L(9 * s))
        end
    end
end

-- The meadow: hills and the ground, while they are in view.
local function draw_ground(cv)
    local gy = START_Y - CAM
    if gy > FH + 40 then return end
    local back = (FH - 70) - 30 + (gy - (FH - 70)) * 0.55
    for i, hx in ipairs({ -30, 150, 330, 510 }) do
        cv:circle(X(hx), Y(back + 110), L(150 + (i % 2) * 30), rgb(126, 186, 160))
    end
    for i, hx in ipairs({ 60, 260, 440 }) do
        cv:circle(X(hx), Y(gy + 80), L(120 + (i % 2) * 24), rgb(108, 178, 106))
    end
    cv:rect(X(0), Y(gy), L(FW), L(math.max(0, FH - gy + 4)), rgb(98, 170, 92), 0)
    cv:rect(X(0), Y(gy), L(FW), L(7), rgb(140, 210, 110), 0)
    -- flowers
    for i = 0, 11 do
        local fx = 18 + i * 40 + (i % 3) * 7
        local fy = gy + 20 + (i % 4) * 9
        cv:circle(X(fx), Y(fy), L(3.2), (i % 2 == 0) and rgb(255, 236, 140) or rgb(255, 170, 200))
        cv:circle(X(fx), Y(fy), L(1.3), rgb(255, 255, 255))
    end
end

-- Every 100 m a faint line; every best climb on the board a flag.
local function draw_markers(cv)
    local top_m = math.floor((START_Y - CAM) / M)
    local bot_m = math.floor((START_Y - CAM - FH) / M)
    local m0 = math.max(100, (bot_m // 100 + 1) * 100)
    for m = m0, top_m, 100 do
        local y = WY(START_Y - m * M)
        cv:rect(X(0), y, L(FW), math.max(1, L(1)), U.alpha(WHITE, 34), 0)
        cv:text(X(8), y - L(18), fmt(m) .. " m", TS("mini"), U.alpha(WHITE, 110), "left")
    end
    local function flag(h, label, col)
        if h < 20 or h < bot_m - 2 or h > top_m + 4 then return end
        local y = WY(START_Y - h * M)
        for i = 0, 15 do
            cv:rect(X(i * 30 + 4), y, L(16), math.max(1, L(2)), U.alpha(col, 120), 0)
        end
        local tw = cv:measure(label, TS("mini"))
        local fx = X(FW - 12) - tw - L(20)
        cv:rect(fx - L(10), y - L(26), tw + L(20), L(22), U.alpha(col, 220), L(11))
        cv:tri(X(FW - 22), y - L(4), X(FW - 14), y - L(4), X(FW - 18), y + L(2), U.alpha(col, 220))
        cv:text(fx, y - L(23), label, TS("mini"), rgb(30, 24, 40), "left")
    end
    for _, e in ipairs(S.doc.best) do
        if e.id ~= net.me() then flag(e.h, e.n .. " · " .. fmt(e.h) .. " m", U.person_color(e.id, true)) end
    end
    if best.h > 0 then flag(best.h, "Your best · " .. fmt(best.h) .. " m", GOLD) end
end

local function draw_spring(cv, x, top, ext)
    local h = 10 + ext * 18
    local base = WY(top)
    local col = rgb(200, 205, 220)
    for i = 0, 2 do
        local y0 = base - L(h * i / 3)
        local y1 = base - L(h * (i + 1) / 3)
        cv:line(X(x - 7), y0, X(x + 7), (y0 + y1) / 2, math.max(1.5, L(2.6)), col)
        cv:line(X(x + 7), (y0 + y1) / 2, X(x - 7), y1, math.max(1.5, L(2.6)), col)
    end
    cv:rect(X(x - 12), base - L(h + 5), L(24), L(7), rgb(244, 84, 96), L(3.5))
    cv:rect(X(x - 9), base - L(h + 4), L(18), L(2), U.alpha(WHITE, 150), L(1))
end

local function draw_platform(cv, p)
    if p.k == "ground" then return end
    local a = p.k == "g" and p.alpha or 1
    if a <= 0.02 then
        cv:rect_lines(X(p.x - p.w / 2), WY(p.y), L(p.w), L(PLAT_H), 1, U.alpha(WHITE, 40), L(7))
        return
    end
    local x, y, w, h = X(p.x - p.w / 2), WY(p.y + p.dip), L(p.w), L(PLAT_H)
    local col, dark
    if p.k == "m" then
        col, dark = rgb(92, 200, 250), rgb(46, 120, 200)
    elseif p.k == "f" then
        col, dark = rgb(226, 182, 122), rgb(170, 120, 74)
    elseif p.k == "g" then
        col, dark = rgb(206, 170, 255), rgb(140, 100, 220)
    else
        col, dark = U.hsl(p.hue, 0.56, 0.56), U.hsl(p.hue + 8, 0.5, 0.36)
    end
    local ai = math.floor(255 * a)
    cv:rect(x + L(2), y + L(6), w, h, U.alpha(BLACK, math.floor(36 * a)), L(7))
    cv:rect(x, y, w, h, U.alpha(dark, ai), L(7))
    cv:rect(x, y, w, h - L(4), U.alpha(col, ai), L(7))
    cv:rect(x + L(7), y + L(2.5), w - L(14), L(2.5), U.alpha(WHITE, math.floor(120 * a)), L(1.2))
    if p.k == "n" and p.hue < 160 then
        -- moss hanging under a meadow platform
        cv:circle(x + w * 0.25, y + h, L(3.5), U.alpha(dark, ai))
        cv:circle(x + w * 0.62, y + h + L(1), L(4.5), U.alpha(dark, ai))
    elseif p.k == "m" then
        -- arrows at both ends
        local my = y + h / 2 - L(2)
        cv:tri(x + L(5), my, x + L(11), my - L(4), x + L(11), my + L(4), U.alpha(WHITE, 170))
        cv:tri(x + w - L(5), my, x + w - L(11), my - L(4), x + w - L(11), my + L(4), U.alpha(WHITE, 170))
    elseif p.k == "f" then
        local cc = U.alpha(dark, 220)
        cv:line(x + w * 0.3, y + L(1), x + w * 0.38, y + h * 0.7, math.max(1, L(1.4)), cc)
        cv:line(x + w * 0.38, y + h * 0.7, x + w * 0.33, y + h, math.max(1, L(1.4)), cc)
        cv:line(x + w * 0.7, y + L(1), x + w * 0.64, y + h - L(2), math.max(1, L(1.4)), cc)
    elseif p.k == "g" then
        cv:rect(x - L(3), y - L(3), w + L(6), h + L(6), U.alpha(col, math.floor(40 * a)), L(9))
    end
    if p.spring then draw_spring(cv, p.x + p.spring, p.y + p.dip, p.spring_t and (p.spring_t / 0.35) or 0) end
end

local function draw_item(cv, it)
    local bob = math.sin(clock * 3 + it.ph) * 4
    local x, y = X(it.x), WY(it.y + bob)
    if it.k == "star" then
        local tw = 0.7 + 0.3 * math.sin(clock * 5 + it.ph)
        cv:circle(x, y, L(14), U.alpha(GOLD, math.floor(60 * tw)))
        if cv.path then
            cv:path(STAR_D, math.floor(x - L(11)), math.floor(y - L(11)), math.floor(L(22)), GOLD, rgb(255, 250, 220), 5)
        else
            cv:circle(x, y, L(8), GOLD)
        end
    elseif it.k == "gust" then
        local c = rgb(150, 236, 255)
        cv:circle(x, y, L(22), U.alpha(c, 50))
        local a0 = (clock * 320) % 360
        cv:ring(x, y, L(13), L(16), a0, a0 + 220, U.alpha(WHITE, 230))
        cv:circle(x, y, L(10), U.alpha(rgb(40, 150, 200), 200))
        cv:tri(x, y - L(7), x - L(6), y + L(1), x + L(6), y + L(1), WHITE)
        cv:rect(x - L(2.2), y, L(4.4), L(6), WHITE, L(1))
    elseif it.k == "bubble" then
        local c = rgb(150, 220, 255)
        cv:circle(x, y, L(17), U.alpha(c, 70))
        cv:ring(x, y, L(14), L(17), 0, 360, U.alpha(c, 220))
        cv:circle(x - L(6), y - L(6), L(4), U.alpha(WHITE, 200))
    end
end

local function draw_foe(cv, f)
    local x, y = X(f.x), WY(f.y + math.sin(f.ph * 2) * 6)
    local r = L(f.r)
    local body = rgb(124, 66, 178)
    local spin = clock * 1.6 + f.ph
    for i = 0, 7 do
        local a = spin + i * math.pi / 4
        local c, s = math.cos(a), math.sin(a)
        local w = 0.32
        cv:tri(x + math.cos(a - w) * r * 0.8, y + math.sin(a - w) * r * 0.8,
            x + math.cos(a + w) * r * 0.8, y + math.sin(a + w) * r * 0.8,
            x + c * r * 1.55, y + s * r * 1.55, rgb(214, 120, 255))
    end
    cv:circle(x, y, r * 1.05, rgb(70, 30, 110))
    cv:circle(x, y, r, body)
    cv:circle(x - r * 0.3, y - r * 0.35, r * 0.28, U.alpha(WHITE, 60))
    -- eyes on Pip
    local P = G.p
    local lx = U.clamp(dx_wrap(P.x, f.x) / 120, -1, 1)
    local ly = U.clamp((P.y - PR - f.y) / 120, -1, 1)
    for _, sx in ipairs({ -1, 1 }) do
        local ex, ey = x + sx * r * 0.38, y - r * 0.05
        cv:circle(ex, ey, r * 0.27, WHITE)
        cv:circle(ex + lx * r * 0.1, ey + ly * r * 0.1, r * 0.14, rgb(30, 10, 40))
        cv:line(ex - sx * r * 0.3, ey - r * 0.42, ex + sx * r * 0.22, ey - r * 0.22, math.max(1.5, L(2.4)), rgb(40, 14, 60))
    end
end

-- Pip at (x, feet) in field units, its squash and stretch from sq and its speed.
local function draw_pip(cv, x, feet, sq, vy, face, blink, dead, mini)
    local st = U.clamp(-vy / 3200, -0.1, 0.15)   -- stretch while flying up
    local sx = U.clamp(1 + sq - st * 0.6, 0.6, 1.5)
    local sy = U.clamp(1 - sq * 0.9 + st, 0.6, 1.5)
    local w, h = PR * 2 * sx, PR * 2 * sy
    local bx, by = X(x - w / 2), Y(feet - h)
    -- feet
    local spread = U.clamp(sq * 18, -2, 6)
    cv:rect(X(x - 11 - spread), Y(feet - 5), L(9), L(6), PIP_DARK, L(3))
    cv:rect(X(x + 2 + spread), Y(feet - 5), L(9), L(6), PIP_DARK, L(3))
    -- the sprout, leaning against the motion
    local lean = U.clamp(-face * 3 + sq * 4, -6, 6)
    local tx, ty = X(x + lean * 0.4), Y(feet - h - 1)
    cv:line(tx, ty + L(4), tx + L(lean * 0.6), ty - L(7), math.max(1.5, L(2.6)), rgb(70, 150, 70))
    cv:circle(tx + L(lean * 0.6 - 6), ty - L(9), L(6), LEAF)
    cv:circle(tx + L(lean * 0.6 + 6), ty - L(11), L(5.2), U.mix(LEAF, WHITE, 0.15))
    -- the body
    cv:rect(bx, by, L(w), L(h), PIP_DARK, L(math.min(w, h) / 2))
    cv:rect(bx, by, L(w), L(h - 3.5), PIP, L(math.min(w, h - 3.5) / 2))
    cv:rect(X(x - w * 0.3), Y(feet - h * 0.48), L(w * 0.6), L(h * 0.38), U.alpha(PIP_BELLY, 170), L(math.min(w * 0.6, h * 0.38) / 2))
    cv:circle(X(x - w * 0.24), Y(feet - h * 0.78), L(3.6), U.alpha(WHITE, 150))
    -- the face
    local eye_y = feet - h * 0.62
    local look = face * 2.2
    local up = U.clamp(vy / 600, -1, 1) * 1.8
    for _, ex in ipairs({ -6.5, 6.5 }) do
        local cx = x + ex + face * 2
        if dead then
            cv:line(X(cx - 3.5), Y(eye_y - 3.5), X(cx + 3.5), Y(eye_y + 3.5), math.max(1.5, L(2.2)), rgb(60, 20, 20))
            cv:line(X(cx - 3.5), Y(eye_y + 3.5), X(cx + 3.5), Y(eye_y - 3.5), math.max(1.5, L(2.2)), rgb(60, 20, 20))
        elseif blink < 0 then
            cv:rect(X(cx - 4), Y(eye_y), L(8), math.max(1.5, L(2.2)), rgb(60, 20, 20), L(1))
        else
            cv:circle(X(cx), Y(eye_y), L(5.4), WHITE)
            cv:circle(X(cx + look * 0.5), Y(eye_y + up), L(3), rgb(40, 18, 30))
            cv:circle(X(cx + look * 0.5 - 1), Y(eye_y + up - 1.2), L(1), WHITE)
        end
    end
    if not mini then
        cv:circle(X(x - 11 + face * 2), Y(eye_y + 6), L(3), U.alpha(rgb(255, 90, 120), 90))
        cv:circle(X(x + 11 + face * 2), Y(eye_y + 6), L(3), U.alpha(rgb(255, 90, 120), 90))
        if dead then
            cv:circle(X(x + face * 2), Y(eye_y + 9), L(3), rgb(90, 30, 30))
        elseif vy < -300 then
            cv:circle(X(x + face * 2), Y(eye_y + 8), L(2.6), rgb(90, 30, 30))
        else
            cv:rect(X(x - 3 + face * 2), Y(eye_y + 7), L(6), L(2.2), rgb(90, 30, 30), L(1.1))
        end
    end
end

local function draw_player(cv)
    local P = G.p
    -- the trail when fast
    for i = #P.trail, 2, -1 do
        local t = P.trail[i]
        local a = 1 - i / (#P.trail + 1)
        cv:circle(X(t[1]), WY(t[2] - PR), L(PR * (0.35 + 0.55 * a)), U.alpha(rgb(255, 196, 140), math.floor(a * 170)))
    end
    if G.gust > 0 then
        local a0 = (clock * 600) % 360
        local cx, cy = X(P.x), WY(P.y - PR)
        cv:ring(cx, cy, L(PR + 10), L(PR + 13), a0, a0 + 140, U.alpha(rgb(190, 245, 255), 200))
        cv:ring(cx, cy, L(PR + 16), L(PR + 18), -a0, -a0 + 100, U.alpha(WHITE, 150))
    end
    local wy = P.y - CAM
    draw_pip(cv, P.x, wy, P.sq, P.vy, P.face, P.blink, P.dead)
    -- across the joined sides: the part showing on the other side
    if P.x < PR + 4 then draw_pip(cv, P.x + FW, wy, P.sq, P.vy, P.face, P.blink, P.dead)
    elseif P.x > FW - PR - 4 then draw_pip(cv, P.x - FW, wy, P.sq, P.vy, P.face, P.blink, P.dead) end
    if G.shield then
        local cx, cy = X(P.x), WY(P.y - PR)
        local wob = math.sin(clock * 5) * 1.5
        cv:circle(cx, cy, L(PR + 9 + wob), U.alpha(rgb(150, 220, 255), 46))
        cv:ring(cx, cy, L(PR + 7 + wob), L(PR + 9 + wob), 0, 360, U.alpha(rgb(170, 230, 255), 200))
        cv:circle(cx - L(10), cy - L(12), L(3.5), U.alpha(WHITE, 190))
    end
end

local function draw_hud(cv, inp)
    shadow_text(cv, X(16), Y(10), fmt(score()), TS("title"), WHITE, "left")
    shadow_text(cv, X(18), Y(56), fmt(height_m()) .. " m", TS("small"), WHITE, "left", 210)
    local ix = 18 + cv:measure(fmt(height_m()) .. " m", TS("small")) / V.s + 14
    if G.shield then
        cv:circle(X(ix + 8), Y(66), L(8), U.alpha(rgb(150, 220, 255), 200))
        ix = ix + 24
    end
    if G.gust > 0 then
        cv:rect(X(ix), Y(61), L(46), L(10), U.alpha(WHITE, 60), L(5))
        cv:rect(X(ix), Y(61), L(46 * G.gust / GUST_T), L(10), rgb(150, 236, 255), L(5))
    end
    -- pause
    local bx, by = X(FW - 30), Y(30)
    local over = (inp.pointer == "mouse" or inp.mouse_down) and U.inside(inp, bx - L(20), by - L(20), L(40), L(40))
    cv:circle(bx, by, L(17), U.alpha(BLACK, over and 70 or 40))
    cv:icon(G.paused and "play" or "pause", math.floor(bx - 10), math.floor(by - 10), 20, WHITE)
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function draw_board_list(cv, x, y, w, rows, dark)
    local list = S.doc.best
    local col = dark and WHITE or K.T.text
    local dim = dark and U.alpha(WHITE, 160) or K.T.dim
    if #list == 0 then
        cv:text(x, y, "No climbs yet: be the first", dark and TS("small") or "small", dim)
        return 24
    end
    local sm, mi = dark and TS("small") or "small", dark and TS("mini") or "mini"
    local lh = dark and math.max(18, math.floor(26 * math.min(1, V.s))) or 26
    for i = 1, math.min(rows, #list) do
        local e = list[i]
        local ry = y + (i - 1) * lh
        local me = e.id == net.me()
        cv:text(x, ry, tostring(i), sm, i == 1 and GOLD or dim)
        cv:text(x + 26, ry, me and "You" or e.n, sm, me and GOLD or col, "left", w - 170)
        cv:text(x + w - 80, ry + 2, fmt(e.h) .. " m", mi, dim, "right")
        cv:text(x + w, ry, fmt(e.s), sm, col, "right")
    end
    return math.min(rows, #list) * lh
end

local function overlay(cv, a)
    cv:rect(X(0), Y(0), L(FW), L(FH), U.alpha(rgb(16, 12, 40), a or 170), 0)
end

local function card(cv, y, h)
    cv:rect(X(28), Y(y) + L(4), L(FW - 56), L(h), U.alpha(rgb(10, 8, 30), 70), L(22))
    cv:rect(X(28), Y(y), L(FW - 56), L(h), U.alpha(rgb(26, 22, 60), 200), L(22))
end

local function title(cv, y)
    local t = "Skyhop"
    local o = math.max(1.5, L(2.5))
    cv:text(X(FW / 2), Y(y) + L(6), t, TS("display"), U.alpha(rgb(120, 40, 40), 140), "center")
    for _, d in ipairs({ { -o, 0 }, { o, 0 }, { 0, -o }, { 0, o }, { -o, -o }, { o, o }, { -o, o }, { o, -o } }) do
        cv:text(X(FW / 2) + d[1], Y(y) + d[2], t, TS("display"), PIP_DARK, "center")
    end
    cv:text(X(FW / 2), Y(y), t, TS("display"), WHITE, "center")
end

-- The menu: the meadow, Pip bouncing on a platform, the board.
local function draw_menu(cv, inp)
    CAM = START_Y + 70 - FH
    draw_ground(cv)
    local px, py, pw = FW / 2, 520, 110
    cv:rect(X(px - pw / 2) + L(2), Y(py) + L(6), L(pw), L(PLAT_H), U.alpha(BLACK, 36), L(7))
    cv:rect(X(px - pw / 2), Y(py), L(pw), L(PLAT_H), U.hsl(113, 0.5, 0.36), L(7))
    cv:rect(X(px - pw / 2), Y(py), L(pw), L(PLAT_H - 4), U.hsl(105, 0.56, 0.56), L(7))
    cv:rect(X(px - pw / 2 + 7), Y(py) + L(2.5), L(pw - 14), L(2.5), U.alpha(WHITE, 120), L(1.2))
    -- a bounce every 0.9 s
    local period = 0.9
    local ph = (clock % period) / period
    local hgt = 4 * ph * (1 - ph) * 130
    local vy = (ph < 0.5) and -800 * (1 - ph * 2) or 800 * (ph * 2 - 1)
    local sq = 0
    local since = ph * period
    if since < 0.25 then sq = 0.34 * math.exp(-since * 13) * math.cos(since * 19.5) end
    draw_pip(cv, px, py - hgt, sq, vy, 1, (clock % 3.1) < 0.12 and -1 or 1, false)
    title(cv, 120)
    shadow_text(cv, X(FW / 2), Y(206), "Bounce up through the sky", TS("small"), WHITE, "center")
    local go = button(cv, inp, "Play", FW / 2, 250, 200, 56, true)
    if best.s > 0 then
        shadow_text(cv, X(FW / 2), Y(320), "Your best  " .. fmt(best.s) .. "  ·  " .. fmt(best.h) .. " m", TS("small"),
            WHITE, "center")
    end
    if not V.panel then
        card(cv, 572, 160)
        cv:text(X(52), Y(584), "Community best", TS("mini"), U.alpha(WHITE, 150))
        draw_board_list(cv, X(52), Y(608), L(FW - 104), 4, true)
    else
        cv:rect(X(FW / 2 - 170), Y(FH - 46), L(340), L(30), U.alpha(rgb(20, 60, 20), 90), L(15))
        cv:text(X(FW / 2), Y(FH - 46) + L(15) - 8, "Steer: pointer, finger or ← →   ·   Pause: P", TS("mini"),
            WHITE, "center")
    end
    return go
end

local function draw_over(cv, inp)
    overlay(cv, 150)
    local msg = G.cause == "thorn" and "Caught by a Thornling" or "You fell"
    cv:text(X(FW / 2), Y(120), msg, TS("title"), WHITE, "center")
    cv:text(X(FW / 2), Y(180), fmt(score()), TS("display"), GOLD, "center")
    local sub = fmt(height_m()) .. " m  ·  " .. G.stars .. " " .. U.plural(G.stars, "star", "stars")
    if G.stomps > 0 then sub = sub .. "  ·  " .. G.stomps .. " popped" end
    cv:text(X(FW / 2), Y(252), sub, TS("small"), U.alpha(WHITE, 190), "center")
    if G.new_best then
        cv:rect(X(FW / 2 - 60), Y(282), L(120), L(26), GOLD, L(13))
        cv:text(X(FW / 2), Y(285), "New best!", TS("small"), rgb(60, 30, 10), "center")
    end
    card(cv, 326, 200)
    cv:text(X(52), Y(340), "Community best", TS("mini"), U.alpha(WHITE, 150))
    draw_board_list(cv, X(52), Y(364), L(FW - 104), 6, true)
    local again = button(cv, inp, "Play again", FW / 2, 556, 220, 56, true)
    local menu = button(cv, inp, "Menu", FW / 2, 628, 140, 40, false)
    return again, menu
end

local function draw_play(cv, inp)
    local sx, sy = 0, 0
    if G.shake > 0 and not hooks.frozen then
        local a = L(G.shake * 16)
        sx, sy = (math.random() - 0.5) * a, (math.random() - 0.5) * a
    end
    local ox, oy = V.ox, V.oy
    V.ox, V.oy = ox + sx, oy + sy
    CAM = G.cam
    draw_ground(cv)
    draw_markers(cv)
    -- speed lines
    if G.p.vy < -1150 then
        local k = math.floor(clock * 30)
        for i = 1, 7 do
            local lx = (i * 97 + k * 53) % FW
            local ly = (i * 151 + k * 89) % FH
            cv:rect(X(lx), Y(ly), math.max(1, L(1.5)), L(46), U.alpha(WHITE, 70), 0)
        end
    end
    local top, bot = CAM - 40, CAM + FH + 40
    for _, p in ipairs(G.plats) do
        if p.y > top and p.y < bot then draw_platform(cv, p) end
    end
    for _, it in ipairs(G.items) do
        if not it.gone and it.y > top and it.y < bot then draw_item(cv, it) end
    end
    for _, f in ipairs(G.foes) do
        if not f.dead and f.y > top and f.y < bot then draw_foe(cv, f) end
    end
    for _, p in ipairs(G.parts) do
        local a = U.clamp(p.life / p.max * 1.5, 0, 1)
        if p.sq then
            cv:rect(X(p.x - p.s / 2), WY(p.y - p.s / 2), L(p.s), L(p.s), U.alpha(p.col, math.floor(255 * a)), L(1.5))
        else
            cv:circle(X(p.x), WY(p.y), L(p.s * (0.4 + 0.6 * a)), U.alpha(p.col, math.floor((p.col[4] or 255) * a)))
        end
    end
    draw_player(cv)
    for _, t in ipairs(G.texts) do
        local a = math.floor(255 * U.clamp(t.life * 1.6, 0, 1))
        shadow_text(cv, X(t.x), WY(t.y), t.s, TS("small"), t.col, "center", a)
    end
    V.ox, V.oy = ox, oy
end

local function draw_field(cv, inp)
    local vm = (mode == "menu" or not G) and 0 or view_m()
    draw_sky(cv, vm, (mode == "menu" or not G) and 0 or G.cam)
    if mode == "menu" or not G then return draw_menu(cv, inp) end
    draw_play(cv, inp)
    if mode == "over" then
        local again, menu = draw_over(cv, inp)
        if again then new_game() elseif menu then
            mode = "menu"
            G = nil
        end
        return
    end
    local pause_hit = draw_hud(cv, inp)
    if G.banner and not G.paused then
        local b = G.banner
        local a = math.floor(255 * U.clamp(math.min(b.t, 2.4 - b.t) * 3, 0, 1))
        shadow_text(cv, X(FW / 2), Y(FH * 0.27), b.title, TS("title"), b.col, "center", a)
        shadow_text(cv, X(FW / 2), Y(FH * 0.27 + 52), b.sub, TS("small"), WHITE, "center", math.floor(a * 0.8))
    end
    if G.paused then
        overlay(cv, 150)
        cv:text(X(FW / 2), Y(FH * 0.33), "Paused", TS("title"), WHITE, "center")
        if button(cv, inp, "Resume", FW / 2, FH * 0.33 + 70, 200, 52, true) then G.paused = false end
        if button(cv, inp, "Quit to menu", FW / 2, FH * 0.33 + 140, 180, 40, false) then
            mode = "menu"
            G = nil
            return
        end
    end
    if pause_hit then G.paused = not G.paused end
end

-- The panel beside the field, when there is room.
local function draw_panel(cv, x, y, w, h)
    K.card(cv, x, y, w, h, { r = 16 })
    cv:text(x + 16, y + 14, "Community best", "small", "text")
    local lh = draw_board_list(cv, x + 16, y + 44, w - 32, math.max(1, math.min(BOARD_MAX, (h - 64) // 26)), false)
    local py = y + 44 + lh + 24
    if py + 120 <= y + h then
        cv:text(x + 16, py, "How to play", "small", "text")
        py = py + 30
        local tips = {
            { rgb(92, 200, 250), "Blue platforms drift" },
            { rgb(226, 182, 122), "Cracked ones hold one bounce" },
            { rgb(206, 170, 255), "Violet ones blink" },
            { rgb(124, 66, 178), "Land on Thornlings to pop them" },
            { rgb(150, 236, 255), "Updrafts carry you up" },
        }
        for _, t in ipairs(tips) do
            if py > y + h - 26 then break end
            cv:rect(x + 16, py + 5, 18, 9, t[1], 4)
            cv:text(x + 44, py, t[2], "small", "dim", "left", w - 60)
            py = py + 24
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
            best = { s = U.int_or(v.s, 0, 1 << 40, 0), h = U.int_or(v.h, 0, 1 << 30, 0) }
        end
    end
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then
        demo.install({
            state = function() return G end,
            mode = function(m) if m then mode = m end return mode end,
            new_game = new_game, step = step, effects = effects, land = land, take = take, stomp = stomp,
            hurt = hurt, gen_next = gen_next, add_platform = add_platform, add_item = add_item,
            height_m = height_m, score = score, sky = sky, biomes = BIOMES, hooks = hooks,
            set_best = function(b) best = b end, get_best = function() return best end, burst = burst,
            float_text = float_text, consts = { START_Y = START_Y, M = M, FW = FW, FH = FH, JUMP = JUMP, PR = PR },
        })
    end
end

-- Opened again after the app suspended it: the game is where it was, paused; the board's
-- session is new.
function on_resume(ctx)
    S.on_resume(ctx)
end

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
    local seen = clock - last_ui < 0.4
    -- out of sight: pause
    if hooks.autopause and G and mode == "play" and not G.paused and not seen then G.paused = true end
    if G and not hooks.frozen then
        if mode == "play" and not G.paused then
            -- two half steps: steadier landings on a slow tick
            step(dt / 2)
            if mode == "play" then step(dt / 2) end
        end
        effects(dt)
    end
    F.tick(dt)
    local live = G and (mode == "play" and not G.paused or #G.parts > 0)
    if live then app.set_tick_hz(60)
    elseif seen and (mode == "menu" or mode == "over") then app.set_tick_hz(30)
    else app.set_tick_hz(F.busy() and 40 or 10) end
    S.tick(dt)
end

local last_mx = nil
function on_ui(ui, w, h)
    K.begin_frame(ui)
    last_ui = clock
    local vw = ui.viewport().w
    local ch = math.max(380, math.floor(h - 8))
    local cv = ui.canvas(ch, { bare = true })
    local inp = cv:input()
    local panel_w = vw >= 1100 and 300 or 260
    local gap = 24
    local s = math.min((inp.w - 16) / FW, (ch - 8) / FH)
    local wide = inp.w - panel_w - gap - 16 >= FW * 0.7
    if wide then s = math.min((inp.w - panel_w - gap - 16) / FW, (ch - 8) / FH) end
    V.s = s
    if wide then
        V.ox = math.floor((inp.w - (FW * s + gap + panel_w)) / 2)
        V.oy = math.floor((ch - FH * s) / 2)
    else
        V.ox = math.floor((inp.w - FW * s) / 2)
        V.oy = 4
    end
    local below = not wide and ch - (V.oy + FH * s) - 16 >= 96
    V.panel = wide or below
    -- input: the keys, or the pointer (a mouse that moves, a finger that is down)
    key_dir = 0
    if cv:key_down("left") or cv:key_down("a") then key_dir = -1 end
    if cv:key_down("right") or cv:key_down("d") then key_dir = key_dir + 1 end
    local in_field = U.inside(inp, V.ox, V.oy, FW * s, FH * s)
    if G and mode == "play" and not G.paused and in_field then
        local moved = last_mx ~= nil and inp.mouse_x ~= last_mx
        if inp.mouse_down or (inp.pointer == "mouse" and moved) then
            G.aim = U.clamp((inp.mouse_x - V.ox) / s, PR, FW - PR)
        end
        if inp.mouse_y > V.oy + 60 * s then cv:claim() end
    end
    last_mx = inp.hovered and inp.mouse_x or nil
    if G and mode == "play" and (cv:key_pressed("p") or cv:key_pressed("escape")) then G.paused = not G.paused end
    if (mode == "menu" or mode == "over") and (cv:key_pressed("space") or cv:key_pressed("enter")) then new_game() end
    -- draw
    cv:clip(V.ox, V.oy, math.ceil(FW * s), math.ceil(FH * s))
    local go = draw_field(cv, inp)
    cv:unclip()
    if mode == "menu" and go then new_game() end
    if wide then
        draw_panel(cv, math.floor(V.ox + FW * s + gap), V.oy, panel_w, math.floor(FH * s))
    elseif below then
        local py = math.floor(V.oy + FH * s + 12)
        draw_panel(cv, V.ox, py, math.floor(FW * s), ch - py - 4)
    end
    cv:done()
    -- the game, the bouncing menu and the particles move; a paused game does not
    if not hooks.frozen and not (G and mode == "play" and G.paused and #G.parts == 0) then ui.request_frame() end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local sv = V.s
    local ox, oy = V.ox, V.oy
    V.s, V.ox, V.oy = 0.55, 0, 0
    draw_pip(cv, 34, h / 0.55 - 10, 0, 0, 1, 1, false, true)
    V.s, V.ox, V.oy = sv, ox, oy
    local s
    if G and mode ~= "menu" then
        s = fmt(height_m()) .. " m · " .. fmt(score()) .. (G.paused and " · paused" or "")
    else
        local top = S.doc.best[1]
        s = top and ("Best: " .. (top.id == net.me() and "You" or top.n) .. " · " .. fmt(top.h) .. " m") or "Skyhop"
    end
    cv:text(40, h * 0.5 - 9, s, "small", "text", "left", inp.w - 46)
    cv:done()
end

function on_leave() S.flush_save() end
