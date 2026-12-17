-- Rootguard: keep the Blight from the Heartseed.
--
-- The Blight creeps down a winding path towards the Heartseed at its end; every one that
-- gets there takes some of its life. Plant guardians on the grass beside the path: the
-- Thornshooter fires quick darts, the Puffcap bursts spores over a crowd, the Frostbloom
-- slows everything near it, the Sunpetal strikes far through any shell, and the Goldbud
-- grows sap for more plants after every wave. Each grows twice more. Shellbacks shrug off
-- small hits, Spore Mothers split when they burst, and a Blightking comes every tenth wave.
--
-- The waves never end: how far can you hold? Waves 10, 20 and 30 earn a map's stars, and a
-- star opens the next map. A night's progress is kept at the start of each wave, so it can
-- go on later. Everyone plays their own game; the community's best stay on a shared board.
-- The game pauses by itself while the program is out of sight.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

local sqrt, floor, random, sin, cos, atan, pi = math.sqrt, math.floor, math.random, math.sin, math.cos, math.atan, math.pi
local min, max, abs = math.min, math.max, math.abs

---------------------------------------------------------------------------------------------
-- The field: a grid of cells, in world units (drawn scaled to fit, turned upright on a
-- tall canvas)

local COLS, ROWS, CELL = 14, 9, 40
local FW, FH = COLS * CELL, ROWS * CELL
local LIVES = 20
local START_SAP = 120
local MAX_FOES = 160
local MAX_SHOTS = 80
local MAX_PARTS = 120
local MAX_TEXTS = 16
local BOARD_MAX = 10
local HUD_H, BAR_H = 46, 92
local BW, BH = 460, 640            -- the menus' design box
local STARS = { 10, 20, 30 }       -- waves cleared for a map's stars

local function rgb(r, g, b, a) return { r, g, b, a or 255 } end
local WHITE = rgb(255, 255, 255)
local BLACK = rgb(0, 0, 0)
local INK = rgb(30, 26, 22)
local SAP = rgb(255, 196, 70)
local SAP_DARK = rgb(176, 112, 30)
local LIFE = rgb(240, 82, 104)
local LEAF = rgb(84, 170, 80)
local LEAF_DARK = rgb(48, 116, 58)
local POT = rgb(186, 104, 70)
local POT_DARK = rgb(132, 68, 48)
local GOOD = rgb(120, 230, 140)
local BAD = rgb(255, 90, 90)

local MAPS = {
    { id = "meadow", name = "Meadow", tough = 1,
        path = { { -1, 1 }, { 4, 1 }, { 4, 6 }, { 9, 6 }, { 9, 2 }, { 12, 2 }, { 12, 7 }, { 13, 7 } },
        rocks = { { 7, 3 }, { 1, 5 }, { 11, 0 }, { 6, 8 } },
        g1 = rgb(118, 180, 92), g2 = rgb(110, 170, 86), dirt = rgb(222, 188, 132), edge = rgb(174, 136, 90) },
    { id = "river", name = "Riverbend", tough = 1.1,
        path = { { -1, 4 }, { 3, 4 }, { 3, 1 }, { 7, 1 }, { 7, 7 }, { 11, 7 }, { 11, 4 }, { 13, 4 } },
        water = { { 5, 3 }, { 5, 4 }, { 5, 5 }, { 5, 6 }, { 5, 7 }, { 5, 8 }, { 9, 0 }, { 9, 1 }, { 9, 2 }, { 10, 2 } },
        g1 = rgb(100, 172, 104), g2 = rgb(94, 162, 98), dirt = rgb(208, 184, 140), edge = rgb(160, 132, 96) },
    { id = "spiral", name = "Spiral", tough = 1.9,
        path = { { -1, 8 }, { 12, 8 }, { 12, 1 }, { 1, 1 }, { 1, 6 }, { 9, 6 }, { 9, 3 }, { 4, 3 } },
        rocks = { { 7, 4 }, { 13, 3 }, { 6, 7 }, { 3, 4 } },
        g1 = rgb(176, 162, 86), g2 = rgb(166, 152, 80), dirt = rgb(214, 168, 112), edge = rgb(150, 108, 70) },
}

local TOWERS = {
    thorn = { name = "Thornshooter", short = "Thorn", cost = 50, up = { 60, 110 }, col = rgb(96, 190, 90),
        what = "Quick darts at one foe",
        lv = { { r = 2.4, dmg = 6, cd = 0.45 }, { r = 2.6, dmg = 10, cd = 0.4 }, { r = 2.9, dmg = 15, cd = 0.33, pierce = 2 } },
        note = { "", "Harder, quicker darts", "Darts pass through to a second foe" } },
    puff = { name = "Puffcap", short = "Puff", cost = 80, up = { 80, 140 }, col = rgb(228, 84, 84),
        what = "Spores burst over a crowd",
        lv = { { r = 2.1, dmg = 12, cd = 1.4, splash = 40 }, { r = 2.3, dmg = 20, cd = 1.3, splash = 48 },
            { r = 2.5, dmg = 32, cd = 1.2, splash = 60 } },
        note = { "", "Bigger, harder bursts", "A wide cloud of spores" } },
    frost = { name = "Frostbloom", short = "Frost", cost = 70, up = { 70, 120 }, col = rgb(140, 210, 255),
        what = "Slows everything near it",
        lv = { { r = 1.8, dmg = 2, cd = 1.0, slow = 0.4 }, { r = 2.0, dmg = 4, cd = 0.9, slow = 0.5 },
            { r = 2.3, dmg = 7, cd = 0.8, slow = 0.6, freeze = 0.12 } },
        note = { "", "Slower still, a little bite", "Sometimes freezes them still" } },
    sun = { name = "Sunpetal", short = "Sun", cost = 120, up = { 130, 220 }, col = rgb(255, 206, 60),
        what = "Strikes far, through any shell",
        lv = { { r = 3.6, dmg = 40, cd = 2.2 }, { r = 3.9, dmg = 70, cd = 2.0 }, { r = 4.3, dmg = 110, cd = 1.8, chain = 2 } },
        note = { "", "Hotter and farther", "The light jumps to two more" } },
    gold = { name = "Goldbud", short = "Gold", cost = 90, up = { 90, 150 }, col = rgb(255, 214, 100),
        what = "Grows sap after every wave",
        lv = { { sap = 15 }, { sap = 30 }, { sap = 50 } },
        note = { "", "More sap a wave", "A rich harvest every wave" } },
}
local T_ORDER = { "thorn", "puff", "frost", "sun", "gold" }

local FOES = {
    mite = { name = "Mite", hp = 20, spd = 42, bounty = 3, harm = 1, r = 9, col = rgb(120, 70, 150) },
    scut = { name = "Scuttler", hp = 14, spd = 78, bounty = 3, harm = 1, r = 8, col = rgb(200, 90, 70) },
    shell = { name = "Shellback", hp = 60, spd = 30, bounty = 8, harm = 2, r = 12, armor = 4, col = rgb(90, 110, 120) },
    swarm = { name = "Swarmlet", hp = 7, spd = 56, bounty = 1, harm = 1, r = 6, col = rgb(150, 160, 60) },
    mother = { name = "Spore Mother", hp = 120, spd = 28, bounty = 12, harm = 3, r = 15, col = rgb(170, 80, 160) },
    king = { name = "Blightking", hp = 600, spd = 22, bounty = 80, harm = 5, r = 20, armor = 2, col = rgb(70, 40, 90) },
}

-- Pictures (cv:path in a 100-unit square; older apps draw a circle)
local HEART_D = "M50 88C20 66 6 50 6 32C6 16 18 8 30 8C40 8 46 14 50 22C54 14 60 8 70 8C82 8 94 16 94 32C94 50 80 66 50 88Z"
local DROP_D = "M50 4C62 30 84 46 84 66C84 84 68 96 50 96C32 96 16 84 16 66C16 46 38 30 50 4Z"
local STAR_D = "M50 4L62 36L96 37L69 58L79 93L50 73L21 93L31 58L4 37L38 36Z"
local LOCK_D = "M30 44L30 30C30 6 70 6 70 30L70 44L80 44L80 92L20 92L20 44ZM40 44L60 44L60 30C60 18 40 18 40 30Z"

local function pic(cv, d, cx, cy, size, col)
    if cv.path then
        local sz = floor(size)
        cv:path(d, floor(cx - sz / 2), floor(cy - sz / 2), sz, col)
    else
        cv:circle(cx, cy, size * 0.4, col)
    end
end

---------------------------------------------------------------------------------------------
-- The community's best: best = { { id, n, s, w, m } }, highest score first, one a member
-- (s score, w waves held, m the map's number)

local function new_doc() return { best = {} } end

local function sort_board(list)
    table.sort(list, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
end

local function apply(doc, op, from)
    if type(op) ~= "table" or op.k ~= "run" then return false end
    local s = U.int(op.s, 1, 1 << 40)
    local w = U.int(op.w, 0, 100000)
    local m = U.int(op.m, 1, #MAPS)
    if not s or not w or not m then return false end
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
    table.insert(doc.best, { id = from, n = n, s = s, w = w, m = m })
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
            local id, s = U.int(e.id, 1, 1 << 52), U.int(e.s, 1, 1 << 40)
            local w, m = U.int(e.w, 0, 100000), U.int(e.m, 1, #MAPS)
            if id and s and w and m and not seen[id] then
                seen[id] = true
                out.best[#out.best + 1] = { id = id, n = U.str(e.n, 24, "Player"), s = s, w = w, m = m }
            end
        end
    end
    sort_board(out.best)
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "board" })

---------------------------------------------------------------------------------------------
-- State

local G = nil            -- the game
local mode = "menu"      -- menu | play | over
local clock = 0
local last_ui = -10
local best = { s = 0, w = 0, m = 1 }   -- this member's best (store)
local meta = { bw = {} }                -- waves held on each map, by map id (store)
local saved = nil                       -- the run kept at the start of a wave (store "run")
local menu_map = 1
local hint_t = -9
local hooks = { autopause = true, frozen = false }
local V = { w = 760, h = 600, u = 1, bx = 0, by = 0 }
local VW = { s = 1, ox = 0, oy = 0, rot = false, fw = FW, fh = FH }   -- the field on the canvas

local function fmt(n)
    local s = tostring(floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

local function stars_of(id)
    local w = meta.bw[id] or 0
    local n = 0
    for _, s in ipairs(STARS) do if w >= s then n = n + 1 end end
    return n
end

local function unlocked(i)
    return i == 1 or stars_of(MAPS[i - 1].id) >= 1
end

local function save_meta() if store then pcall(store.set, "meta", meta) end end

local last_snd = {}
local function snd(key, gap, delay, f, d, w, g)
    if clock - (last_snd[key] or -9) < gap then return end
    last_snd[key] = clock
    F.at(delay, f, d, w, g)
end

---------------------------------------------------------------------------------------------
-- The map: the path's points and segments, the cells nothing can be planted on

local MAP, SEG, TOTAL, PTS
local BLOCK = {}          -- cell key -> "path" | "water" | "rock" | "heart"

local function ckey(gx, gy) return gy * COLS + gx end

local function load_map(i)
    MAP = MAPS[i]
    PTS = {}
    for j, p in ipairs(MAP.path) do PTS[j] = { (p[1] + 0.5) * CELL, (p[2] + 0.5) * CELL } end
    SEG = {}
    local acc = 0
    for j = 1, #PTS - 1 do
        local a, b = PTS[j], PTS[j + 1]
        local dx, dy = b[1] - a[1], b[2] - a[2]
        local l = sqrt(dx * dx + dy * dy)
        SEG[j] = { x = a[1], y = a[2], dx = dx / l, dy = dy / l, s = acc, e = acc + l }
        acc = acc + l
    end
    TOTAL = acc
    BLOCK = {}
    local function mark(x, y, what)
        if x >= 0 and x < COLS and y >= 0 and y < ROWS then BLOCK[ckey(x, y)] = what end
    end
    for j = 1, #MAP.path - 1 do
        local a, b = MAP.path[j], MAP.path[j + 1]
        local sx = b[1] > a[1] and 1 or (b[1] < a[1] and -1 or 0)
        local sy = b[2] > a[2] and 1 or (b[2] < a[2] and -1 or 0)
        local x, y = a[1], a[2]
        while true do
            mark(x, y, "path")
            if x == b[1] and y == b[2] then break end
            x, y = x + sx, y + sy
        end
    end
    local h = MAP.path[#MAP.path]
    mark(h[1], h[2], "heart")
    for _, c in ipairs(MAP.water or {}) do mark(c[1], c[2], "water") end
    for _, c in ipairs(MAP.rocks or {}) do mark(c[1], c[2], "rock") end
end
load_map(1)

-- Foes by the cell they are in (bkey also numbers the cells just outside the field), built
-- once a step; each plant knows the path cells within its reach.
local BUCKET = {}
local function bkey(x, y) return (y // CELL + 2) * 32 + (x // CELL + 2) end

local function build_buckets()
    BUCKET = {}
    local FO = G.foes
    for i = 1, #FO do
        local e = FO[i]
        local k = (e.y // CELL + 2) * 32 + (e.x // CELL + 2)
        local b = BUCKET[k]
        if b then b[#b + 1] = e else BUCKET[k] = { e } end
    end
end

-- The path's cells (and the one outside where the Blight comes in) within r of (x, y),
-- the one nearest the Heartseed first.
local function path_cells(x, y, r)
    local out = {}
    local lim = (r + CELL * 0.75) ^ 2
    local d = -CELL
    for j = 1, #MAP.path - 1 do
        local a, b = MAP.path[j], MAP.path[j + 1]
        local sx = b[1] > a[1] and 1 or (b[1] < a[1] and -1 or 0)
        local sy = b[2] > a[2] and 1 or (b[2] < a[2] and -1 or 0)
        local cx, cy = a[1], a[2]
        while true do
            local wx, wy = (cx + 0.5) * CELL, (cy + 0.5) * CELL
            local dx, dy = wx - x, wy - y
            if cx ~= b[1] or cy ~= b[2] or j == #MAP.path - 1 then d = d + CELL end
            if dx * dx + dy * dy <= lim then out[bkey(wx, wy)] = max(out[bkey(wx, wy)] or 0, d) end
            if cx == b[1] and cy == b[2] then break end
            cx, cy = cx + sx, cy + sy
        end
    end
    local list = {}
    for k in pairs(out) do list[#list + 1] = k end
    table.sort(list, function(a, b) if out[a] ~= out[b] then return out[a] > out[b] end return a < b end)
    return list
end

-- The foes in the cells within r of (x, y), into NEAR; returns how many.
local NEAR = {}
local function near(x, y, r)
    local n = 0
    for gy = (y - r) // CELL, (y + r) // CELL do
        local row = (gy + 2) * 32 + 2
        for gx = (x - r) // CELL, (x + r) // CELL do
            local b = BUCKET[row + gx]
            if b then
                for i = 1, #b do
                    n = n + 1
                    NEAR[n] = b[i]
                end
            end
        end
    end
    return n
end

local function place_on_path(e)
    local sg = SEG[e.seg]
    while e.seg < #SEG and e.d > sg.e do
        e.seg = e.seg + 1
        sg = SEG[e.seg]
    end
    local k = e.d - sg.s
    e.x, e.y = sg.x + sg.dx * k, sg.y + sg.dy * k
end

---------------------------------------------------------------------------------------------
-- Effects

local function burst(x, y, col, n, speed, size, life)
    local P = G.parts
    for _ = 1, n do
        if #P >= MAX_PARTS then return end
        local a = random() * pi * 2
        local v = speed * (0.3 + random() * 0.7)
        local l = (life or 0.45) * (0.7 + random() * 0.6)
        P[#P + 1] = { x = x, y = y, vx = cos(a) * v, vy = sin(a) * v, life = l, max = l, col = col,
            s = (size or 3) * (0.6 + random() * 0.8) }
    end
end

local function float_text(x, y, s, col)
    G.ti = G.ti % MAX_TEXTS + 1
    G.texts[G.ti] = { x = x, y = y, s = s, col = col or WHITE, life = 0.9 }
end

local function banner(title, sub, col)
    G.banner = { title = title, sub = sub or "", col = col or WHITE, t = 2.4 }
end

---------------------------------------------------------------------------------------------
-- Waves

-- How tough a wave's foes are; a longer path makes a map's foes tougher (MAPS[].tough).
local function hp_mult(n) return 1.14 ^ (n - 1) * (1 + (n - 1) * 0.05) * (MAP and MAP.tough or 1) end
local function bounty_mult(n) return 1 + (n - 1) * 0.05 end

-- The wave's foes: { { at_seconds, kind } }, in the order they come.
local function make_wave(n)
    local q = {}
    local t = 0
    local function add(kind, count, gap)
        for _ = 1, count do
            q[#q + 1] = { t, kind }
            t = t + gap
        end
        t = t + 1
    end
    if n % 10 == 0 then add("king", 1, 4) end
    if n % 5 == 0 and n % 10 ~= 0 then
        -- a rush: only the quick ones
        add("scut", 8 + n, 0.35)
        return q
    end
    add("mite", 5 + floor(n * 1.4), max(0.4, 1 - n * 0.02))
    if n >= 3 then add("scut", floor(n * 0.7), 0.5) end
    if n >= 6 then add("shell", floor((n - 4) * 0.5), 1.4) end
    if n >= 8 and n % 2 == 0 then add("swarm", 8 + n // 2, 0.18) end
    if n >= 12 then add("mother", (n - 9) // 3, 2.4) end
    return q
end

-- What a wave brings, for the button: { kind, count } in order of first appearance.
local function wave_preview(n)
    local seen, out = {}, {}
    for _, e in ipairs(make_wave(n)) do
        if not seen[e[2]] then
            seen[e[2]] = { e[2], 0 }
            out[#out + 1] = seen[e[2]]
        end
        seen[e[2]][2] = seen[e[2]][2] + 1
    end
    return out
end

local function spawn(kind, d, hm)
    local FO = G.foes
    if #FO >= MAX_FOES then return nil end
    local T = FOES[kind]
    hm = hm or hp_mult(G.wave)
    local e = { k = kind, d = d or 0, seg = 1, x = 0, y = 0, hp = T.hp * hm, max = T.hp * hm, spd = T.spd * (0.95 + random() * 0.1),
        armor = T.armor or 0, bounty = max(1, floor(T.bounty * bounty_mult(G.wave) + 0.5)), harm = T.harm, r = T.r,
        slow = 0, slowk = 0, frozen = 0, flash = 0, ph = random() * 6.28 }
    place_on_path(e)
    FO[#FO + 1] = e
    return e
end

local function towers_sap()
    local n = 0
    for _, t in pairs(G.towers) do
        if t.k == "gold" then n = n + TOWERS.gold.lv[t.lv].sap end
    end
    return n
end

---------------------------------------------------------------------------------------------
-- Keeping a run: at the start of every wave (and while planting between waves)

local function run_doc()
    local list = {}
    for _, t in pairs(G.towers) do list[#list + 1] = { t.k, t.lv, t.gx, t.gy, t.spent } end
    table.sort(list, function(a, b) return a[4] * COLS + a[3] < b[4] * COLS + b[3] end)
    return { m = G.map, w = G.wave, sap = G.sap, l = G.lives, s = G.score, f = G.kills, t = list }
end

local function save_run()
    if not G or G.lives <= 0 then return end
    saved = run_doc()
    if store then pcall(store.set, "run", saved) end
end

local function forget_run()
    saved = nil
    if store then pcall(store.del, "run") end
end

local function checked_run(v)
    if type(v) ~= "table" then return nil end
    local m = U.int(v.m, 1, #MAPS)
    local w, sap, l = U.int(v.w, 0, 100000), U.int(v.sap, 0, 1 << 40), U.int(v.l, 1, LIVES)
    local s, f = U.int(v.s, 0, 1 << 40), U.int(v.f, 0, 1 << 40)
    if not m or not w or not sap or not l or not s or not f or type(v.t) ~= "table" then return nil end
    local out = { m = m, w = w, sap = sap, l = l, s = s, f = f, t = {} }
    for i = 1, min(#v.t, COLS * ROWS) do
        local e = v.t[i]
        if type(e) == "table" and TOWERS[e[1]] then
            local lv, gx, gy, sp = U.int(e[2], 1, 3), U.int(e[3], 0, COLS - 1), U.int(e[4], 0, ROWS - 1), U.int(e[5], 0, 1 << 30)
            if lv and gx and gy and sp then out.t[#out.t + 1] = { e[1], lv, gx, gy, sp } end
        end
    end
    return out
end

---------------------------------------------------------------------------------------------
-- Starting

local function blank(map)
    load_map(map)
    G = {
        map = map, sap = START_SAP, lives = LIVES, wave = 0, phase = "build", wait = nil,
        foes = {}, towers = {}, shots = {}, parts = {}, fxs = {}, texts = {}, ti = 0,
        queue = nil, qi = 1, qt = 0, score = 0, kills = 0, speed = 1, paused = false,
        sel = nil, place = nil, t = 0, heart_hit = 0, lost = nil, banner = nil, shake = 0,
        hover = nil, starred = stars_of(MAPS[map].id),
    }
end

local function add_tower(k, gx, gy, lv, spent)
    local t = { k = k, gx = gx, gy = gy, x = (gx + 0.5) * CELL, y = (gy + 0.5) * CELL, lv = lv or 1, cd = 0.1 + random() * 0.5,
        dx = 1, dy = 0, spent = spent or TOWERS[k].cost, grow = 0, kick = 0 }
    local L = TOWERS[k].lv[t.lv]
    t.cells = L.r and path_cells(t.x, t.y, L.r * CELL) or {}
    G.towers[ckey(gx, gy)] = t
    return t
end

local function new_game(map)
    forget_run()
    blank(map)
    mode = "play"
    banner(MAPS[map].name, "Plant guardians by the path", WHITE)
    F.seq({ 392, 523, 659, { 784, 240 } }, 0.09, "triangle", 0.1)
end

local function continue_game()
    local r = saved
    if not r then return end
    blank(r.m)
    G.wave, G.sap, G.lives, G.score, G.kills = r.w, r.sap, r.l, r.s, r.f
    for _, e in ipairs(r.t) do
        if not BLOCK[ckey(e[3], e[4])] then add_tower(e[1], e[3], e[4], e[2], e[5]).grow = 1 end
    end
    G.wait = 12
    mode = "play"
    banner(MAPS[r.m].name, "Wave " .. (G.wave + 1) .. " is next", WHITE)
end

local function finish()
    mode = "over"
    local held = max(0, G.wave - 1)
    G.result = { held = held, new_best = false }
    if G.score > best.s then
        G.result.new_best = best.s > 0
        best = { s = G.score, w = held, m = G.map }
        if store then pcall(store.set, "best", best) end
    end
    forget_run()
    if G.score > 0 then S.op({ k = "run", s = G.score, w = held, m = G.map, n = U.name(net.me()) }) end
end

---------------------------------------------------------------------------------------------
-- Planting, growing, selling

local function can_plant(gx, gy)
    return gx >= 0 and gx < COLS and gy >= 0 and gy < ROWS and not BLOCK[ckey(gx, gy)] and not G.towers[ckey(gx, gy)]
end

local function plant(k, gx, gy)
    local T = TOWERS[k]
    if not T or not can_plant(gx, gy) or G.sap < T.cost then return false end
    G.sap = G.sap - T.cost
    local t = add_tower(k, gx, gy)
    burst(t.x, t.y, LEAF, 10, 120, 3)
    F.seq({ 330, { 494, 90 } }, 0.05, "triangle", 0.09)
    F.at(0, 160, 60, "noise", 0.04)
    if G.phase == "build" then save_run() end
    return true
end

local function up_cost(t)
    local T = TOWERS[t.k]
    return T.up[t.lv]
end

local function grow(t)
    local c = up_cost(t)
    if not c or G.sap < c then return false end
    G.sap = G.sap - c
    t.lv = t.lv + 1
    t.spent = t.spent + c
    local L = TOWERS[t.k].lv[t.lv]
    if L.r then t.cells = path_cells(t.x, t.y, L.r * CELL) end
    t.grow = 0
    burst(t.x, t.y, TOWERS[t.k].col, 14, 160, 3)
    F.seq({ 523, 659, 784, { 1047, 160 } }, 0.05, "triangle", 0.1)
    if G.phase == "build" then save_run() end
    return true
end

local function sell(t)
    local back = floor(t.spent * 0.7)
    G.sap = G.sap + back
    G.towers[ckey(t.gx, t.gy)] = nil
    if G.sel == t then G.sel = nil end
    burst(t.x, t.y, SAP, 10, 120, 3)
    float_text(t.x, t.y - 16, "+" .. back, SAP)
    F.seq({ 988, 784, { 659, 100 } }, 0.04, "triangle", 0.07)
    if G.phase == "build" then save_run() end
end

---------------------------------------------------------------------------------------------
-- Hits

local function kill(e)
    e.dead = true
    G.sap = G.sap + e.bounty
    G.score = G.score + e.bounty * 10
    G.kills = G.kills + 1
    burst(e.x, e.y, FOES[e.k].col, e.k == "king" and 30 or 6, e.k == "king" and 240 or 110, 3, 0.4)
    if e.bounty >= 5 then float_text(e.x, e.y - e.r - 6, "+" .. e.bounty, SAP) end
    if e.k == "mother" then
        -- the spores she carried hatch
        local hm = hp_mult(G.wave) * 0.6
        for i = 1, 3 do
            local m = spawn("mite", max(0, e.d - i * 9), hm)
            if m then m.bounty = 1 end
        end
        F.at(0, 220, 120, "noise", 0.07)
    elseif e.k == "king" then
        G.shake = 0.4
        F.seq({ 196, 262, 330, 392, { 523, 400 } }, 0.08, "triangle", 0.12)
    end
    snd("pop", 0.04, 0, 140 + random() * 80, 45, "noise", 0.05)
end

local function damage(e, dmg, through)
    if e.dead then return end
    if not through then dmg = max(1, dmg - e.armor) end
    e.hp = e.hp - dmg
    e.flash = 0.08
    if e.hp <= 0 then kill(e) end
end

-- The foe furthest along the path within r of a plant (through its path cells).
local function first_in(t, r)
    local bestd, bestf = -1, nil
    local x, y = t.x, t.y
    local cells = t.cells
    for c = 1, #cells do
        local b = BUCKET[cells[c]]
        if b then
            for i = 1, #b do
                local e = b[i]
                if not e.dead and e.d > bestd then
                    local dx, dy = e.x - x, e.y - y
                    local rr = r + e.r
                    if dx * dx + dy * dy < rr * rr then bestd, bestf = e.d, e end
                end
            end
            -- the cells come furthest along first: one more for a foe across a corner
            if bestf and c < #cells then
                local b2 = BUCKET[cells[c + 1]]
                if b2 then
                    for i = 1, #b2 do
                        local e = b2[i]
                        if not e.dead and e.d > bestd then
                            local dx, dy = e.x - x, e.y - y
                            local rr = r + e.r
                            if dx * dx + dy * dy < rr * rr then bestd, bestf = e.d, e end
                        end
                    end
                end
                return bestf
            end
        end
    end
    return bestf
end

local function nearest_to(x, y, r, skip)
    local bd, bf = r * r, nil
    local n = near(x, y, r)
    for i = 1, n do
        local e = NEAR[i]
        if not e.dead and not skip[e] then
            local dx, dy = e.x - x, e.y - y
            local d = dx * dx + dy * dy
            if d < bd then bd, bf = d, e end
        end
    end
    return bf
end

local function fire(t)
    local T = TOWERS[t.k]
    local L = T.lv[t.lv]
    local R = L.r * CELL
    if t.k == "frost" then
        local any = false
        local cells = t.cells
        for c = 1, #cells do
            local b = BUCKET[cells[c]]
            if b then
                for i = 1, #b do
                    local e = b[i]
                    local dx, dy = e.x - t.x, e.y - t.y
                    local rr = R + e.r
                    if not e.dead and dx * dx + dy * dy < rr * rr then
                        any = true
                        e.slowk = e.slow > 0 and max(e.slowk, L.slow) or L.slow
                        e.slow = 1.2
                        if L.freeze and random() < L.freeze then e.frozen = 0.8 end
                        damage(e, L.dmg)
                    end
                end
            end
        end
        if any then
            G.fxs[#G.fxs + 1] = { k = "frost", x = t.x, y = t.y, R = R, t = 0.4 }
            snd("frost", 0.15, 0, 1760, 90, "sine", 0.03)
            return L.cd
        end
        return 0.15
    end
    local e = first_in(t, R)
    if not e then return 0.15 end
    local dx, dy = e.x - t.x, e.y - t.y
    local d = sqrt(dx * dx + dy * dy) + 0.01
    t.dx, t.dy = dx / d, dy / d
    t.kick = 0.12
    if t.k == "thorn" then
        if #G.shots < MAX_SHOTS then
            G.shots[#G.shots + 1] = { k = "dart", x = t.x + t.dx * 14, y = t.y + t.dy * 14, tgt = e, vx = t.dx, vy = t.dy,
                dmg = L.dmg, pierce = L.pierce or 1, hit = {}, life = 1.2 }
        end
        snd("thorn", 0.07, 0, 900 + random() * 200, 25, "triangle", 0.02)
    elseif t.k == "puff" then
        if #G.shots < MAX_SHOTS then
            -- lobbed where the foe will be
            local ahead = { d = e.d + e.spd * 0.5 * (e.slow > 0 and (1 - e.slowk) or 1), seg = e.seg }
            if ahead.d > TOTAL then ahead.d = TOTAL end
            place_on_path(ahead)
            G.shots[#G.shots + 1] = { k = "spore", x0 = t.x, y0 = t.y, tx = ahead.x, ty = ahead.y, x = t.x, y = t.y, t = 0, T = 0.5,
                dmg = L.dmg, splash = L.splash }
        end
        snd("puff", 0.1, 0, 300, 60, "noise", 0.04)
    elseif t.k == "sun" then
        local hitset = { [e] = true }
        local beams = { { t.x, t.y, e.x, e.y } }
        damage(e, L.dmg, true)
        local from = e
        for _ = 1, L.chain or 0 do
            local nb = nearest_to(from.x, from.y, 90, hitset)
            if not nb then break end
            hitset[nb] = true
            beams[#beams + 1] = { from.x, from.y, nb.x, nb.y }
            damage(nb, L.dmg * 0.6, true)
            from = nb
        end
        G.fxs[#G.fxs + 1] = { k = "beam", beams = beams, t = 0.22 }
        snd("sun", 0.1, 0, 1319, 120, "sine", 0.05)
        F.at(0.02, 659, 140, "triangle", 0.03)
    end
    return L.cd
end

---------------------------------------------------------------------------------------------
-- A step of the game

local function start_wave()
    if G.phase ~= "build" or G.lost then return end
    local bonus = G.wait and floor(G.wait) or 0
    if bonus > 0 and G.wave > 0 then
        G.sap = G.sap + bonus
        G.called = { n = bonus, t = 1.2 }
    end
    G.wave = G.wave + 1
    G.queue = make_wave(G.wave)
    G.qi, G.qt = 1, 0
    G.phase = "wave"
    G.wait = nil
    if G.wave % 10 == 0 then
        banner("Wave " .. G.wave, "The Blightking comes", rgb(220, 160, 255))
        F.seq({ { 98, 300 }, { 92, 300 }, { 87, 500 } }, 0.28, "square", 0.08)
    elseif G.wave % 5 == 0 then
        banner("Wave " .. G.wave, "A rush of Scuttlers", rgb(255, 170, 150))
        F.seq({ 392, 392, { 523, 200 } }, 0.1, "square", 0.06)
    else
        banner("Wave " .. G.wave, "", WHITE)
        F.seq({ 262, 330, { 392, 220 } }, 0.1, "triangle", 0.08)
    end
end

local function wave_cleared()
    local n = G.wave
    local reward = 20 + n * 2
    local grown = towers_sap()
    G.sap = G.sap + reward + grown
    G.score = G.score + 50 * n
    G.phase = "build"
    G.wait = 12
    local id = MAPS[G.map].id
    if n > (meta.bw[id] or 0) then
        meta.bw[id] = n
        save_meta()
    end
    local st = stars_of(id)
    if st > G.starred then
        G.starred = st
        banner("Star " .. st .. " of 3!", "Wave " .. n .. " held on " .. MAPS[G.map].name, SAP)
        F.seq({ 659, 784, 988, 1319, { 1568, 400 } }, 0.08, "triangle", 0.12)
        if MAPS[G.map + 1] and st == 1 then G.opened = MAPS[G.map + 1].name end
    else
        banner("Wave " .. n .. " held", "+" .. (reward + grown) .. " sap", rgb(200, 255, 200))
        F.seq({ 523, 659, { 784, 200 } }, 0.07, "sine", 0.09)
    end
    save_run()
end

local function step(dt)
    G.t = G.t + dt
    G.shake = max(0, G.shake - dt)
    G.heart_hit = max(0, G.heart_hit - dt)
    if G.banner then
        G.banner.t = G.banner.t - dt
        if G.banner.t <= 0 then
            G.banner = nil
            if G.opened then
                banner(G.opened .. " is open", "A new map on the menu", SAP)
                G.opened = nil
            end
        end
    end
    if G.called then
        G.called.t = G.called.t - dt
        if G.called.t <= 0 then G.called = nil end
    end
    -- between waves: the next comes by itself
    if G.phase == "build" and G.wait and not G.lost then
        G.wait = G.wait - dt
        if G.wait <= 0 then
            G.wait = nil
            start_wave()
        end
    end
    -- the wave comes out of the Blight
    if G.phase == "wave" then
        G.qt = G.qt + dt
        local q = G.queue
        while q[G.qi] and q[G.qi][1] <= G.qt do
            spawn(q[G.qi][2], 0)
            G.qi = G.qi + 1
        end
    end
    -- the Blight creeps on
    local FO = G.foes
    local nseg = #SEG
    for i = 1, #FO do
        local e = FO[i]
        if not e.dead then
            local sp = e.spd
            if e.frozen > 0 then
                e.frozen = e.frozen - dt
                sp = 0
            elseif e.slow > 0 then
                e.slow = e.slow - dt
                sp = sp * (1 - e.slowk)
                if e.slow <= 0 then e.slowk = 0 end
            end
            local d = e.d + sp * dt
            e.d = d
            if e.flash > 0 then e.flash = e.flash - dt end
            if d >= TOTAL then
                -- at the Heartseed
                e.dead = true
                if not G.lost then
                    G.lives = max(0, G.lives - e.harm)
                    G.heart_hit = 0.5
                    G.shake = max(G.shake, 0.25)
                    burst(PTS[#PTS][1], PTS[#PTS][2], LIFE, 10, 160, 3)
                    F.at(0, 110, 160, "square", 0.08)
                    F.at(0.06, 82, 200, "square", 0.07)
                    if G.lives <= 0 then
                        G.lost = 0
                        banner("The Heartseed fell", "", LIFE)
                        F.seq({ 392, 330, 262, { 196, 600 } }, 0.16, "triangle", 0.12)
                    end
                end
            else
                -- on along the path (place_on_path, inline)
                local sg = SEG[e.seg]
                while d > sg.e and e.seg < nseg do
                    e.seg = e.seg + 1
                    sg = SEG[e.seg]
                end
                local k = d - sg.s
                e.x, e.y = sg.x + sg.dx * k, sg.y + sg.dy * k
            end
        end
    end
    -- the guardians
    build_buckets()
    if not G.lost then
        -- at most 14 fire a step (the rest next step), starting one further on each time
        local TL = {}
        for _, t in pairs(G.towers) do TL[#TL + 1] = t end
        local n = #TL
        if n > 0 then
            table.sort(TL, function(a, b) return a.gy * COLS + a.gx < b.gy * COLS + b.gx end)
            G.rot = (G.rot or 0) % n + 1
            local fired = 0
            for j = 0, n - 1 do
                local t = TL[(G.rot + j - 1) % n + 1]
                if t.grow < 1 then t.grow = min(1, t.grow + dt * 3) end
                if t.kick > 0 then t.kick = t.kick - dt end
                if t.k ~= "gold" then
                    if t.cd > 0 then t.cd = t.cd - dt end
                    if t.cd <= 0 and fired < 14 then
                        fired = fired + 1
                        t.cd = fire(t)
                    end
                end
            end
        end
    end
    -- darts and spores
    local SH = G.shots
    for i = #SH, 1, -1 do
        local s = SH[i]
        local gone = false
        if s.k == "dart" then
            local e = s.tgt
            if e and not e.dead then
                local dx, dy = e.x - s.x, e.y - s.y
                local d = sqrt(dx * dx + dy * dy) + 0.01
                s.vx, s.vy = dx / d, dy / d
            end
            local v = 520 * dt
            local reach = 0
            if e and not e.dead then
                local dx, dy = e.x - s.x, e.y - s.y
                reach = sqrt(dx * dx + dy * dy)
            end
            s.life = s.life - dt
            if e and not e.dead and reach < v + e.r + 4 then
                -- it gets there this step
                s.x, s.y = e.x - s.vx * e.r, e.y - s.vy * e.r
                do
                    s.hit[e] = true
                    damage(e, s.dmg)
                    s.pierce = s.pierce - 1
                    s.tgt = s.pierce > 0 and nearest_to(s.x, s.y, 70, s.hit) or nil
                    if s.pierce <= 0 then gone = true end
                end
            else
                s.x, s.y = s.x + s.vx * v, s.y + s.vy * v
            end
            if not s.tgt then
                gone = s.life < 1.0
            end
            if s.life <= 0 or s.x < -40 or s.x > FW + 40 or s.y < -40 or s.y > FH + 40 then gone = true end
        else
            s.t = s.t + dt
            local k = min(1, s.t / s.T)
            s.x, s.y = s.x0 + (s.tx - s.x0) * k, s.y0 + (s.ty - s.y0) * k
            s.z = sin(k * pi) * 30
            if k >= 1 then
                gone = true
                local r2 = s.splash
                local cnt = near(s.x, s.y, r2 + 20)
                for j = 1, cnt do
                    local e = NEAR[j]
                    if not e.dead then
                        local dx, dy = e.x - s.x, e.y - s.y
                        local rr = r2 + e.r
                        if dx * dx + dy * dy < rr * rr then damage(e, s.dmg) end
                    end
                end
                G.fxs[#G.fxs + 1] = { k = "puff", x = s.x, y = s.y, R = s.splash, t = 0.45 }
                burst(s.x, s.y, rgb(255, 220, 220), 6, 90, 3.5)
                snd("burst", 0.06, 0, 200, 80, "noise", 0.05)
            end
        end
        if gone then
            SH[i] = SH[#SH]
            SH[#SH] = nil
        end
    end
    -- the burst and the arrived go
    local n = #FO
    local i = 1
    while i <= n do
        if FO[i].dead then
            FO[i] = FO[n]
            FO[n] = nil
            n = n - 1
        else
            i = i + 1
        end
    end
    -- the wave is over when the last is gone
    if G.phase == "wave" and not G.queue[G.qi] and #FO == 0 and not G.lost then wave_cleared() end
    if G.lost then
        G.lost = G.lost + dt
        if G.lost > 2 then finish() end
    end
end

local function effects(dt)
    if not G then return end
    local P = G.parts
    for i = #P, 1, -1 do
        local p = P[i]
        p.life = p.life - dt
        if p.life <= 0 then
            P[i] = P[#P]
            P[#P] = nil
        else
            p.x, p.y = p.x + p.vx * dt, p.y + p.vy * dt
            p.vx, p.vy = p.vx * (1 - 3 * dt), p.vy * (1 - 3 * dt)
        end
    end
    for i = 1, MAX_TEXTS do
        local t = G.texts[i]
        if t then
            t.life = t.life - dt
            t.y = t.y - 30 * dt
            if t.life <= 0 then G.texts[i] = false end
        end
    end
    local X = G.fxs
    for i = #X, 1, -1 do
        X[i].t = X[i].t - dt
        if X[i].t <= 0 then table.remove(X, i) end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing the field (world -> canvas through P; upright on a tall canvas)

local function P(x, y)
    if VW.rot then return VW.ox + y * VW.s, VW.oy + x * VW.s end
    return VW.ox + x * VW.s, VW.oy + y * VW.s
end

local function to_world(sx, sy)
    if VW.rot then return (sy - VW.oy) / VW.s, (sx - VW.ox) / VW.s end
    return (sx - VW.ox) / VW.s, (sy - VW.oy) / VW.s
end

-- A world direction on the canvas.
local function D(dx, dy)
    if VW.rot then return dy, dx end
    return dx, dy
end

local function draw_ground(cv)
    local s = VW.s
    local c = CELL * s
    local x0, y0 = P(0, 0)
    cv:rect(x0, y0, (VW.rot and FH or FW) * s, (VW.rot and FW or FH) * s, MAP.g1, 0)
    for gy = 0, ROWS - 1 do
        for gx = (gy % 2), COLS - 1, 2 do
            local x, y = P(gx * CELL, gy * CELL)
            cv:rect(x, y, c, c, MAP.g2, 0)
        end
    end
    -- what grows on the grass, and the cells nothing can grow on
    local tuft = U.mix(MAP.g1, LEAF_DARK, 0.4)
    for gy = 0, ROWS - 1 do
        for gx = 0, COLS - 1 do
            local b = BLOCK[ckey(gx, gy)]
            local x, y = P(gx * CELL, gy * CELL)
            if b == "water" then
                cv:rect(x, y, c, c, rgb(84, 156, 214), 0)
                local w = sin(clock * 2 + gx + gy) * 4 * s
                cv:rect(x + 8 * s + w, y + 12 * s, 14 * s, 3 * s, rgb(150, 206, 246), 1.5 * s)
                cv:rect(x + 20 * s - w, y + 26 * s, 12 * s, 3 * s, rgb(150, 206, 246), 1.5 * s)
            elseif b == "rock" then
                cv:circle(x + c * 0.5, y + c * 0.56, c * 0.36, rgb(110, 110, 116))
                cv:circle(x + c * 0.44, y + c * 0.48, c * 0.3, rgb(150, 150, 156))
                cv:circle(x + c * 0.36, y + c * 0.4, c * 0.08, rgb(190, 190, 196))
            elseif not b and not G.towers[ckey(gx, gy)] then
                local h = ((gx * 73 + gy * 151 + G.map * 37) * 2654435761) & 0xffff
                local k = h % 10
                if k < 3 then
                    local tx, ty = x + c * (0.25 + (h >> 4) % 50 / 100), y + c * (0.3 + (h >> 8) % 40 / 100)
                    cv:tri(tx - 4 * s, ty + 4 * s, tx, ty + 4 * s, tx - 3 * s, ty - 4 * s, tuft)
                    cv:tri(tx, ty + 4 * s, tx + 4 * s, ty + 4 * s, tx + 4 * s, ty - 3 * s, tuft)
                elseif k == 3 then
                    local tx, ty = x + c * 0.6, y + c * 0.4
                    cv:circle(tx, ty, 3 * s, (h % 2 == 0) and rgb(255, 240, 150) or rgb(255, 190, 220))
                end
            end
        end
    end
    -- the path: a darker edge, then the dirt, rounded at the turns
    for pass = 1, 2 do
        local wdt = (pass == 1 and 0.94 or 0.78) * c
        local col = pass == 1 and MAP.edge or MAP.dirt
        for j = 1, #PTS - 1 do
            local ax, ay = P(PTS[j][1], PTS[j][2])
            local bx, by = P(PTS[j + 1][1], PTS[j + 1][2])
            cv:line(ax, ay, bx, by, wdt, col)
        end
        for j = 2, #PTS - 1 do
            local x, y = P(PTS[j][1], PTS[j][2])
            cv:circle(x, y, wdt / 2, col)
        end
    end
    -- where the Blight comes from
    local ex, ey = P(0, PTS[1][2])
    if MAP.path[1][2] < 0 then ex, ey = P(PTS[1][1], 0) end
    local sw = clock * 2
    cv:circle(ex, ey, c * 0.55, rgb(60, 30, 80, 200))
    cv:ring(ex, ey, c * 0.3, c * 0.42, sw * 57, sw * 57 + 200, rgb(170, 90, 220, 200))
    cv:circle(ex, ey, c * 0.22, rgb(30, 10, 40))
end

local function draw_heart(cv)
    local s = VW.s
    local x, y = P(PTS[#PTS][1], PTS[#PTS][2])
    local beat = 1 + sin(clock * 3) * 0.04 + (G and G.heart_hit > 0 and G.heart_hit * 0.3 or 0)
    local r = CELL * 0.46 * s * beat
    cv:circle(x, y, r * 1.6, rgb(255, 240, 150, 40))
    cv:circle(x, y, r * 1.2, rgb(255, 240, 150, 60))
    local hurt = G and G.heart_hit > 0
    cv:circle(x, y + r * 0.1, r * 0.8, hurt and LIFE or rgb(186, 120, 60))
    cv:circle(x - r * 0.15, y - r * 0.05, r * 0.62, hurt and rgb(255, 150, 160) or rgb(226, 160, 84))
    cv:circle(x - r * 0.3, y - r * 0.25, r * 0.16, rgb(255, 230, 180))
    -- a sprout from it
    cv:rect(x - 1.5 * s, y - r * 1.1, 3 * s, r * 0.5, LEAF_DARK, 1)
    cv:circle(x - r * 0.3, y - r * 1.15, r * 0.3, LEAF)
    cv:circle(x + r * 0.32, y - r * 1.25, r * 0.26, U.mix(LEAF, WHITE, 0.2))
end

-- A guardian at (x, y) on the canvas, k px a world unit, aiming (ax, ay) on the canvas.
-- Few shapes each (a full field has 70 of them and 160 foes in 2048 shapes a frame).
local LV_RING = { nil, rgb(220, 226, 236), rgb(255, 206, 60) }
local THORN_TIP, FROST_MID, SUN_MID = rgb(190, 240, 150), rgb(240, 250, 255), rgb(140, 84, 40)
local FROZEN, FOE_EYE = rgb(200, 236, 255), rgb(255, 236, 140)
for _, T in pairs(FOES) do
    T.slowcol = U.mix(T.col, rgb(150, 210, 255), 0.45)
    T.rim = U.mix(T.col, BLACK, 0.35)
end
local function draw_tower(cv, kind, lv, x, y, k, ax, ay, grow, kick)
    local g = grow or 1
    local r = 15 * k * (0.6 + 0.4 * g)
    -- the pot, ringed silver at level 2 and gold at level 3
    cv:circle(x, y, r * 1.05, LV_RING[lv] or POT_DARK)
    cv:circle(x, y, r * (lv > 1 and 0.9 or 0.95), POT)
    local kk = (kick or 0) > 0 and (kick / 0.12) * 3 * k or 0
    local T = TOWERS[kind]
    if kind == "thorn" then
        cv:line(x, y, x + ax * (r * 1.25 - kk), y + ay * (r * 1.25 - kk), max(2, 6 * k), LEAF_DARK)
        cv:circle(x, y, r * 0.72, T.col)
        cv:circle(x + ax * r * 0.15, y + ay * r * 0.15, r * 0.3, THORN_TIP)
    elseif kind == "puff" then
        local p = 1 + ((kick or 0) > 0 and kick * 1.2 or 0)
        cv:circle(x, y, r * 0.82 * p, T.col)
        cv:circle(x - r * 0.3, y - r * 0.25, r * 0.17, WHITE)
        cv:circle(x + r * 0.3, y + r * 0.2, r * 0.14, WHITE)
    elseif kind == "frost" then
        for i = 0, 3 do
            local a = i * pi * 0.5 + clock * 0.4
            cv:circle(x + cos(a) * r * 0.42, y + sin(a) * r * 0.42, r * 0.36, T.col)
        end
        cv:circle(x, y, r * 0.28, FROST_MID)
    elseif kind == "sun" then
        cv:circle(x, y, r * 0.75, T.col)
        for i = 0, 3 do
            local a = i * pi * 0.5 + clock * 0.2
            local c, sn = cos(a), sin(a)
            cv:tri(x + cos(a - 0.5) * r * 0.6, y + sin(a - 0.5) * r * 0.6, x + cos(a + 0.5) * r * 0.6,
                y + sin(a + 0.5) * r * 0.6, x + c * r * 1.1, y + sn * r * 1.1, T.col)
        end
        cv:circle(x + ax * r * 0.12, y + ay * r * 0.12, r * 0.4, SUN_MID)
    else
        cv:circle(x, y + r * 0.1, r * 0.5, T.col)
        cv:tri(x - r * 0.5, y + r * 0.05, x - r * 0.15, y - r * 0.6, x + r * 0.1, y + r * 0.05, SAP)
        cv:tri(x - r * 0.1, y + r * 0.05, x + r * 0.15, y - r * 0.6, x + r * 0.5, y + r * 0.05, SAP)
    end
end

local function draw_foe(cv, e)
    local s = VW.s
    local x, y = P(e.x, e.y)
    local r = e.r * s
    local T = FOES[e.k]
    local fl = e.flash > 0
    local wob = sin(clock * 10 + e.ph) * 0.08
    local col = T.col
    if fl then col = WHITE
    elseif e.frozen > 0 then col = FROZEN
    elseif e.slow > 0 then col = T.slowcol end
    if e.k == "king" then
        cv:circle(x, y + r * 0.3, r * 1.1, rgb(0, 0, 0, 60))
        for i = 0, 4 do
            local a = -pi / 2 + (i - 2) * 0.42
            cv:tri(x + cos(a - 0.18) * r * 0.9, y + sin(a - 0.18) * r * 0.9, x + cos(a + 0.18) * r * 0.9,
                y + sin(a + 0.18) * r * 0.9, x + cos(a) * r * 1.45, y + sin(a) * r * 1.45, rgb(200, 150, 255))
        end
    end
    cv:circle(x, y, r * (1.08 + wob), T.rim)
    cv:circle(x, y, r * (1 + wob), col)
    if e.k == "shell" then
        cv:rect(x - r * 0.75, y - r * 0.9, r * 1.5, r * 1.1, fl and WHITE or rgb(150, 170, 176), r * 0.45)
        cv:rect(x - r * 0.06, y - r * 0.9, r * 0.12, r * 1.1, rgb(80, 96, 104), 0)
    elseif e.k == "mother" then
        cv:circle(x - r * 0.4, y - r * 0.35, r * 0.2, rgb(240, 180, 240))
        cv:circle(x + r * 0.35, y - r * 0.45, r * 0.16, rgb(240, 180, 240))
        cv:circle(x + r * 0.1, y + r * 0.45, r * 0.18, rgb(240, 180, 240))
    end
    if e.k ~= "swarm" then
        cv:circle(x - r * 0.35, y + r * 0.05, r * 0.2, FOE_EYE)
        cv:circle(x + r * 0.35, y + r * 0.05, r * 0.2, FOE_EYE)
    end
    if e.hp < e.max then
        local bw = max(14 * s, r * 2)
        cv:rect(x - bw / 2, y - r - 7 * s, bw * U.clamp(e.hp / e.max, 0.05, 1), 3.5 * s, e.armor > 0 and rgb(170, 200, 220) or BAD, 1)
    end
end

local function draw_field(cv, inp)
    local s = VW.s
    draw_ground(cv)
    draw_heart(cv)
    -- where a plant would go
    local hv = G.hover
    if hv and G.place then
        local x, y = P(hv[1] * CELL, hv[2] * CELL)
        local ok = can_plant(hv[1], hv[2]) and G.sap >= TOWERS[G.place].cost
        cv:rect(x, y, CELL * s, CELL * s, U.alpha(ok and GOOD or BAD, 90), 4 * s)
        local T = TOWERS[G.place]
        if T.lv[1].r then
            local cx, cy = P((hv[1] + 0.5) * CELL, (hv[2] + 0.5) * CELL)
            local R = T.lv[1].r * CELL * s
            cv:circle(cx, cy, R, rgb(255, 255, 255, 30))
            cv:ring(cx, cy, R - 1.5, R, 0, 360, rgb(255, 255, 255, 120))
        end
    end
    -- the chosen plant's reach
    local sel = G.sel
    if sel and TOWERS[sel.k].lv[sel.lv].r then
        local cx, cy = P(sel.x, sel.y)
        local R = TOWERS[sel.k].lv[sel.lv].r * CELL * s
        cv:circle(cx, cy, R, rgb(255, 255, 255, 34))
        cv:ring(cx, cy, R - 2, R, 0, 360, rgb(255, 255, 255, 160))
    end
    -- frost pulses and spore clouds under everything
    for _, f in ipairs(G.fxs) do
        if f.k == "frost" or f.k == "puff" then
            local x, y = P(f.x, f.y)
            local a = f.t / 0.45
            local R = f.R * s * (f.k == "frost" and (1.05 - a * 0.5) or (0.6 + 0.4 * (1 - a)))
            local col = f.k == "frost" and rgb(170, 220, 255) or rgb(255, 210, 210)
            cv:circle(x, y, R, U.alpha(col, floor(110 * a)))
        end
    end
    for _, t in pairs(G.towers) do
        local x, y = P(t.x, t.y)
        local ax, ay = D(t.dx, t.dy)
        draw_tower(cv, t.k, t.lv, x, y, s, ax, ay, t.grow, t.kick)
    end
    local FO = G.foes
    for i = 1, #FO do draw_foe(cv, FO[i]) end
    for _, sh in ipairs(G.shots) do
        if sh.k == "dart" then
            local x, y = P(sh.x, sh.y)
            local dx, dy = D(sh.vx, sh.vy)
            cv:line(x - dx * 8 * s, y - dy * 8 * s, x + dx * 4 * s, y + dy * 4 * s, max(1.5, 3 * s), rgb(220, 255, 170))
        else
            local x, y = P(sh.x, sh.y)
            cv:circle(x, y + (sh.z or 0) * 0.2 * s, 4 * s, rgb(0, 0, 0, 50))
            cv:circle(x, y - (sh.z or 0) * s, 6 * s, rgb(255, 160, 160))
        end
    end
    for _, f in ipairs(G.fxs) do
        if f.k == "beam" then
            local a = floor(255 * U.clamp(f.t / 0.22, 0, 1))
            for _, b in ipairs(f.beams) do
                local x1, y1 = P(b[1], b[2])
                local x2, y2 = P(b[3], b[4])
                cv:line(x1, y1, x2, y2, max(3, 9 * s), rgb(255, 220, 90, floor(a * 0.4)))
                cv:line(x1, y1, x2, y2, max(1.5, 3 * s), rgb(255, 250, 210, a))
            end
        end
    end
    -- (a full field leaves no shapes for sparks: 2048 a frame)
    for _, p in ipairs(#FO < 110 and G.parts or {}) do
        local k = p.life / p.max
        local x, y = P(p.x, p.y)
        cv:circle(x, y, p.s * s * (0.3 + 0.7 * k), U.alpha(p.col, floor(255 * min(1, k * 1.5))))
    end
    for i = 1, MAX_TEXTS do
        local t = G.texts[i]
        if t then
            local x, y = P(t.x, t.y)
            cv:text(x, y, t.s, "mini", U.alpha(t.col, floor(255 * U.clamp(t.life * 2, 0, 1))), "center")
        end
    end
end

---------------------------------------------------------------------------------------------
-- The bars above and below the field

local function shadow_text(cv, x, y, s, size, col, align, a)
    cv:text(x + 1, y + 2, s, size, U.alpha(BLACK, floor((a or 255) * 0.45)), align)
    cv:text(x, y, s, size, U.alpha(col, a or 255), align)
end

local function pill(cv, inp, x, y, w, h, col, label, size, tcol, enabled)
    local over = enabled ~= false and U.inside(inp, x, y, w, h)
    local c = enabled == false and rgb(90, 90, 90, 160) or (over and U.mix(col, WHITE, 0.15) or col)
    cv:rect(x, y + 3, w, h, U.mix(c, BLACK, 0.35), h / 2)
    cv:rect(x, y, w, h, c, h / 2)
    cv:text(x + w / 2, y + h / 2 - 9, label, size or "small", tcol or WHITE, "center", w - 10)
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function draw_hud(cv, inp)
    local w = V.w
    cv:rect(0, 0, w, HUD_H, rgb(30, 40, 30), 0)
    pic(cv, HEART_D, 22, 23, 20, LIFE)
    shadow_text(cv, 38, 13, tostring(G.lives), "small", G.heart_hit > 0 and LIFE or WHITE, "left")
    local x = 38 + cv:measure(tostring(G.lives), "small") + 18
    pic(cv, DROP_D, x + 8, 23, 18, SAP)
    shadow_text(cv, x + 22, 13, fmt(G.sap), "small", SAP, "left")
    x = x + 22 + cv:measure(fmt(G.sap), "small") + 18
    local hits = {}
    local right = w - 40 - 44 - 26
    if G.phase == "build" and not G.lost then
        -- the next wave: a button, counting down (calling it early pays the seconds left)
        local first = G.wave == 0
        local label = first and "Start wave 1" or ("Wave " .. (G.wave + 1) .. " now · +" .. floor(G.wait or 0))
        local pw = min(right - x, cv:measure(label, "small") + 34)
        local pulse = first and (sin(clock * 4) * 0.5 + 0.5) or 0
        hits.next = pill(cv, inp, x, 6, pw, 34, U.mix(rgb(206, 120, 50), SAP, pulse * 0.5), label, "small", WHITE)
        -- what it brings, where there is room
        local px = x + pw + 12
        for _, it in ipairs(wave_preview(G.wave + 1)) do
            local T = FOES[it[1]]
            local tw = cv:measure("×" .. it[2], "tiny")
            if px + 20 + tw > right then break end
            cv:circle(px + 8, 23, 9, T.rim)
            cv:circle(px + 8, 23, 8, T.col)
            cv:text(px + 20, 16, "×" .. it[2], "tiny", WHITE, "left")
            px = px + 20 + tw + 10
        end
    else
        shadow_text(cv, x, 13, "Wave " .. max(1, G.wave), "small", WHITE, "left")
    end
    -- speed and pause
    local bx = w - 40
    local over = U.hovered(inp, bx - 18, 5, 36, 36) or (inp.mouse_down and U.inside(inp, bx - 18, 5, 36, 36))
    cv:circle(bx, 23, 17, rgb(255, 255, 255, over and 50 or 26))
    cv:icon(G.paused and "play" or "pause", floor(bx - 10), 13, 20, WHITE)
    if over then cv:claim() end
    hits.pause = over and inp.mouse_clicked
    bx = bx - 44
    over = U.inside(inp, bx - 18, 5, 36, 36)
    cv:circle(bx, 23, 17, G.speed > 1 and U.alpha(SAP, 200) or rgb(255, 255, 255, over and 50 or 26))
    cv:text(bx, 14, G.speed .. "×", "small", G.speed > 1 and INK or WHITE, "center")
    if over then cv:claim() end
    hits.speed = over and inp.mouse_clicked
    return hits
end

-- The plants to choose from; with one chosen, its card: grow, sell.
local function draw_bar(cv, inp, y0)
    local w = V.w
    cv:rect(0, y0, w, V.h - y0, rgb(30, 40, 30), 0)
    local hit = {}
    local t = G.sel
    if t then
        local T = TOWERS[t.k]
        local L = T.lv[t.lv]
        if w < 560 then
            -- two rows: what it is, then the buttons
            draw_tower(cv, t.k, t.lv, 28, y0 + 26, 0.95, 1, 0, 1, 0)
            cv:text(52, y0 + 8, T.name .. " · level " .. t.lv, "small", WHITE, "left", w - 52 - 52)
            local info = t.k == "gold" and ("+" .. L.sap .. " sap a wave") or (L.dmg .. " damage · reach " .. L.r)
            if t.lv < 3 then info = info .. " · next: " .. T.note[t.lv + 1] end
            cv:text(52, y0 + 30, info, "tiny", rgb(200, 220, 200), "left", w - 52 - 52)
            local bw = (w - 24 - 8) / 2
            local c = up_cost(t)
            if c then
                hit.grow = pill(cv, inp, 12, y0 + 50, bw, 34, LEAF, "Grow " .. c, "small", WHITE, G.sap >= c)
            else
                cv:text(12 + bw / 2, y0 + 58, "Full grown", "small", SAP, "center")
            end
            hit.sell = pill(cv, inp, 20 + bw, y0 + 50, bw, 34, rgb(120, 96, 60), "Sell +" .. floor(t.spent * 0.7), "small")
            local cx = w - 24
            local over = U.inside(inp, cx - 18, y0 + 4, 36, 36)
            cv:circle(cx, y0 + 22, 15, rgb(255, 255, 255, over and 50 or 24))
            cv:icon("close", cx - 10, y0 + 12, 20, WHITE)
            if over then cv:claim() end
            hit.close = over and inp.mouse_clicked
            return hit
        end
        draw_tower(cv, t.k, t.lv, 36, y0 + 46, 1.2, 1, 0, 1, 0)
        cv:text(66, y0 + 14, T.name, "small", WHITE, "left", w - 66 - 250)
        local info
        if t.k == "gold" then info = "Level " .. t.lv .. " · +" .. L.sap .. " sap a wave"
        else info = "Level " .. t.lv .. " · " .. (L.dmg) .. " damage · reach " .. L.r end
        cv:text(66, y0 + 38, info, "mini", rgb(200, 220, 200), "left", w - 66 - 250)
        if t.lv < 3 then cv:text(66, y0 + 58, "Next: " .. T.note[t.lv + 1], "mini", rgb(160, 200, 160), "left", w - 66 - 250) end
        local bw = min(110, (w - 66) / 3.2)
        local bx = w - 12 - bw * 2 - 8 - 34
        local c = up_cost(t)
        if c then
            hit.grow = pill(cv, inp, bx, y0 + 22, bw, 44, LEAF, "Grow " .. c, "small", WHITE, G.sap >= c)
        else
            cv:text(bx + bw / 2, y0 + 34, "Full grown", "small", SAP, "center")
        end
        hit.sell = pill(cv, inp, bx + bw + 8, y0 + 22, bw, 44, rgb(120, 96, 60), "Sell +" .. floor(t.spent * 0.7), "small")
        local cx = w - 26
        local over = U.inside(inp, cx - 18, y0 + 26, 36, 36)
        cv:circle(cx, y0 + 44, 16, rgb(255, 255, 255, over and 50 or 24))
        cv:icon("close", cx - 10, y0 + 34, 20, WHITE)
        if over then cv:claim() end
        hit.close = over and inp.mouse_clicked
        return hit
    end
    local n = #T_ORDER
    local gap = 6
    local bw = min(120, (w - 16 - gap * (n - 1)) / n)
    local x0 = (w - (bw * n + gap * (n - 1))) / 2
    for i, k in ipairs(T_ORDER) do
        local T = TOWERS[k]
        local x = x0 + (i - 1) * (bw + gap)
        local y = y0 + 8
        local h = V.h - y0 - 16
        local can = G.sap >= T.cost
        local chosen = G.place == k
        local over = U.inside(inp, x, y, bw, h)
        cv:rect(x, y, bw, h, chosen and U.alpha(SAP, 110) or rgb(255, 255, 255, over and 34 or 16), 12)
        draw_tower(cv, k, 1, x + bw / 2, y + 26, bw >= 70 and 1.05 or 0.85, 0, -1, 1, 0)
        cv:text(x + bw / 2, y + 46, bw >= 80 and T.name or T.short, "tiny", can and WHITE or rgb(160, 160, 160), "center", bw - 6)
        pic(cv, DROP_D, x + bw / 2 - cv:measure(tostring(T.cost), "mini") / 2 - 7, y + 66, 11, can and SAP or rgb(150, 130, 90))
        cv:text(x + bw / 2 + 5, y + 58, tostring(T.cost), "mini", can and SAP or rgb(150, 130, 90), "center")
        if inp.pointer == "mouse" then cv:text(x + 6, y + 4, tostring(i), "tiny", rgb(255, 255, 255, 90), "left") end
        if over then
            cv:claim()
            if inp.mouse_clicked then hit.pick = k end
        end
    end
    return hit
end

---------------------------------------------------------------------------------------------
-- The menus, in a design box (BW x BH, u px a unit, centred)

local function BX(x) return V.bx + x * V.u end
local function BY(y) return V.by + y * V.u end
local function BL(n) return n * V.u end
local DOWN = { display = "title", title = "large", large = "medium", medium = "small", small = "mini", mini = "tiny" }
local function TS(size) return V.u < 0.85 and DOWN[size] or size end

local function button(cv, inp, label, cx, y, w, h, primary, enabled)
    local x = cx - w / 2
    local over = enabled ~= false and U.inside(inp, BX(x), BY(y), BL(w), BL(h))
    if primary then
        local col = enabled == false and rgb(120, 130, 120) or (over and U.mix(LEAF, WHITE, 0.15) or LEAF)
        cv:rect(BX(x), BY(y) + BL(5), BL(w), BL(h), LEAF_DARK, BL(h) / 2)
        cv:rect(BX(x), BY(y) + (over and BL(2) or 0), BL(w), BL(h), col, BL(h) / 2)
        cv:rect(BX(x + 18), BY(y) + BL(6) + (over and BL(2) or 0), BL(w - 36), BL(5), rgb(255, 255, 255, 80), BL(2.5))
        cv:text(BX(cx), BY(y + h / 2) - 10 + (over and BL(2) or 0), label, TS("medium"), WHITE, "center", BL(w - 16))
    else
        cv:rect(BX(x), BY(y), BL(w), BL(h), rgb(255, 255, 255, over and 70 or 40), BL(h) / 2)
        cv:text(BX(cx), BY(y + h / 2) - 9, label, TS("small"), WHITE, "center", BL(w - 16))
    end
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function card(cv, x, y, w, h, col)
    cv:rect(BX(x), BY(y) + BL(4), BL(w), BL(h), rgb(0, 0, 0, 60), BL(18))
    cv:rect(BX(x), BY(y), BL(w), BL(h), col or rgb(30, 50, 34, 225), BL(18))
end

local function title_text(cv, y, text)
    local o = max(1.5, BL(2.5))
    cv:text(BX(BW / 2), BY(y) + BL(5), text, TS("display"), rgb(20, 50, 20, 150), "center")
    for _, d in ipairs({ { -o, 0 }, { o, 0 }, { 0, -o }, { 0, o } }) do
        cv:text(BX(BW / 2) + d[1], BY(y) + d[2], text, TS("display"), LEAF_DARK, "center")
    end
    cv:text(BX(BW / 2), BY(y), text, TS("display"), rgb(240, 255, 210), "center")
end

local function draw_board_list(cv, x, y, w, rows, lh)
    local list = S.doc.best
    local dim = rgb(255, 255, 255, 170)
    if #list == 0 then
        cv:text(x, y, "No games yet: be the first", TS("small"), dim)
        return
    end
    for i = 1, min(rows, #list) do
        local e = list[i]
        local ry = y + (i - 1) * lh
        local me = e.id == net.me()
        cv:text(x, ry, tostring(i), TS("small"), i == 1 and SAP or dim)
        cv:text(x + BL(26), ry, me and "You" or e.n, TS("small"), me and SAP or WHITE, "left", w - BL(220))
        cv:text(x + w - BL(76), ry + 2, "wave " .. e.w .. " · " .. MAPS[e.m].name, TS("mini"), dim, "right")
        cv:text(x + w, ry, fmt(e.s), TS("small"), WHITE, "right")
    end
end

local function mini_map(cv, i, x, y, w, h)
    local m = MAPS[i]
    cv:rect(x, y, w, h, m.g1, BL(10))
    local sx, sy = w / FW, h / FH
    for _, c in ipairs(m.water or {}) do cv:rect(x + c[1] * CELL * sx, y + c[2] * CELL * sy, CELL * sx, CELL * sy, rgb(84, 156, 214), 0) end
    local pts = m.path
    for j = 1, #pts - 1 do
        local ax, ay = x + (max(0, pts[j][1]) + 0.5) * CELL * sx, y + (pts[j][2] + 0.5) * CELL * sy
        local bx, by = x + (pts[j + 1][1] + 0.5) * CELL * sx, y + (pts[j + 1][2] + 0.5) * CELL * sy
        cv:line(ax, ay, bx, by, max(2, CELL * sy * 0.7), m.dirt)
    end
    local h0 = pts[#pts]
    cv:circle(x + (h0[1] + 0.5) * CELL * sx, y + (h0[2] + 0.5) * CELL * sy, max(3, CELL * sy * 0.45), rgb(226, 160, 84))
end

local function draw_menu(cv, inp)
    cv:rect(0, 0, V.w, V.h, rgb(70, 120, 62), 0)
    -- a few blades of grass
    for i = 0, 40 do
        local x = (i * 97) % max(1, floor(V.w))
        local y = (i * 61) % max(1, floor(V.h))
        cv:tri(x - 4, y + 5, x, y + 5, x - 2, y - 6, rgb(90, 150, 76))
    end
    title_text(cv, 24, "Rootguard")
    cv:text(BX(BW / 2), BY(92), "Keep the Blight from the Heartseed", TS("small"), rgb(230, 255, 210), "center")
    -- the maps
    local mw, mh = 132, 118
    local gap = 10
    local x0 = BW / 2 - (#MAPS * mw + (#MAPS - 1) * gap) / 2
    local pick
    for i, m in ipairs(MAPS) do
        local x = x0 + (i - 1) * (mw + gap)
        local y = 128
        local open = unlocked(i)
        local sel = menu_map == i
        local over = U.inside(inp, BX(x), BY(y), BL(mw), BL(mh))
        if sel then cv:rect(BX(x) - BL(3), BY(y) - BL(3), BL(mw + 6), BL(mh + 6), SAP, BL(16)) end
        card(cv, x, y, mw, mh, over and rgb(44, 70, 46, 240) or rgb(30, 50, 34, 235))
        mini_map(cv, i, BX(x + 10), BY(y + 10), BL(mw - 20), BL((mw - 20) * FH / FW))
        if not open then
            cv:rect(BX(x + 10), BY(y + 10), BL(mw - 20), BL((mw - 20) * FH / FW), rgb(20, 30, 20, 170), BL(10))
            pic(cv, LOCK_D, BX(x + mw / 2), BY(y + 10 + (mw - 20) * FH / FW / 2), BL(22), rgb(255, 255, 255, 200))
        end
        cv:text(BX(x + mw / 2), BY(y + 82), m.name, TS("small"), open and WHITE or rgb(170, 170, 170), "center")
        local st = stars_of(m.id)
        for k = 1, 3 do
            pic(cv, STAR_D, BX(x + mw / 2 + (k - 2) * 18), BY(y + 106), BL(14), k <= st and SAP or rgb(255, 255, 255, 50))
        end
        if over then
            cv:claim()
            if inp.mouse_clicked then pick = i end
        end
    end
    if pick then
        if unlocked(pick) then
            menu_map = pick
            F.at(0, 880, 60, "triangle", 0.06)
        else
            hint_t = clock
        end
    end
    local m = MAPS[menu_map]
    local held = meta.bw[m.id] or 0
    local line = held > 0 and ("Best on " .. m.name .. ": wave " .. held) or "Stars at waves 10, 20 and 30"
    if clock - hint_t < 2.5 then
        local prev
        for i = 2, #MAPS do if not unlocked(i) then prev = MAPS[i - 1].name break end end
        line = "Earn a star on " .. (prev or "the map before") .. " first: hold wave 10"
    end
    cv:text(BX(BW / 2), BY(262), line, TS("mini"), rgb(230, 255, 210), "center")
    local hit = {}
    hit.play = button(cv, inp, "Play " .. m.name, BW / 2, 290, 220, 54, true)
    if saved then
        hit.cont = button(cv, inp, "Continue " .. MAPS[saved.m].name .. " · wave " .. (saved.w + 1), BW / 2, 360, 300, 42, false)
    end
    local by = saved and 418 or 372
    local rows = max(1, min(#S.doc.best, (640 - by - 60) // 26))
    card(cv, 30, by, BW - 60, 52 + rows * 26)
    cv:text(BX(50), BY(by + 14), "Community best", TS("mini"), rgb(255, 255, 255, 160))
    draw_board_list(cv, BX(50), BY(by + 38), BL(BW - 100), rows, BL(26))
    return hit
end

local function draw_over(cv, inp)
    cv:rect(0, 0, V.w, V.h, rgb(10, 20, 12, 170), 0)
    local r = G.result
    cv:text(BX(BW / 2), BY(50), "The Heartseed fell", TS("title"), rgb(255, 200, 200), "center")
    cv:text(BX(BW / 2), BY(104), fmt(G.score), TS("display"), SAP, "center")
    local sub = "Held " .. r.held .. " " .. (r.held == 1 and "wave" or "waves") .. " on " .. MAPS[G.map].name .. "  ·  " .. fmt(G.kills) .. " Blight"
    cv:text(BX(BW / 2), BY(176), sub, TS("small"), rgb(255, 255, 255, 210), "center")
    local st = stars_of(MAPS[G.map].id)
    for k = 1, 3 do pic(cv, STAR_D, BX(BW / 2 + (k - 2) * 30), BY(220), BL(24), k <= st and SAP or rgb(255, 255, 255, 50)) end
    if r.new_best then
        cv:rect(BX(BW / 2 - 60), BY(244), BL(120), BL(26), SAP, BL(13))
        cv:text(BX(BW / 2), BY(247), "New best!", TS("small"), INK, "center")
    end
    card(cv, 30, 284, BW - 60, 186)
    cv:text(BX(50), BY(298), "Community best", TS("mini"), rgb(255, 255, 255, 160))
    draw_board_list(cv, BX(50), BY(322), BL(BW - 100), 5, BL(26))
    local again = button(cv, inp, "Play again", BW / 2, 494, 220, 54, true)
    local menu = button(cv, inp, "Menu", BW / 2, 562, 140, 40, false)
    return again, menu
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
            best = { s = U.int_or(v.s, 0, 1 << 40, 0), w = U.int_or(v.w, 0, 100000, 0), m = U.int_or(v.m, 1, #MAPS, 1) }
        end
        ok, v = pcall(store.get, "meta")
        if ok and type(v) == "table" and type(v.bw) == "table" then
            for _, m in ipairs(MAPS) do meta.bw[m.id] = U.int(v.bw[m.id], 0, 100000) end
        end
        ok, v = pcall(store.get, "run")
        if ok then saved = checked_run(v) end
    end
    for i = #MAPS, 1, -1 do
        if unlocked(i) then menu_map = i break end
    end
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then
        demo.install({
            state = function() return G end,
            mode = function(m) if m then mode = m end return mode end,
            new_game = new_game, continue_game = continue_game, step = step, effects = effects, spawn = spawn,
            plant = plant, grow = grow, sell = sell, start_wave = start_wave, make_wave = make_wave, damage = damage,
            burst = burst, float_text = float_text, can_plant = can_plant, hp_mult = hp_mult, hooks = hooks, meta = meta,
            towers = TOWERS, foes = FOES, maps = MAPS, view = VW, P = P, total = function() return TOTAL end,
            saved = function() return saved end, set_best = function(b) best = b end, get_best = function() return best end,
            set_menu_map = function(i) menu_map = i end,
            consts = { COLS = COLS, ROWS = ROWS, CELL = CELL, LIVES = LIVES, START_SAP = START_SAP, MAX_FOES = MAX_FOES,
                HUD_H = HUD_H, BAR_H = BAR_H },
        })
    end
end

function on_resume(ctx)
    S.on_resume(ctx)
end

function on_background()
    if G and mode == "play" then G.paused = true end
end

function on_suspend()
    if G and mode == "play" then
        G.paused = true
        if G.phase == "build" then save_run() end
    end
    S.flush_save()
end

function on_peer_join(peer) U.remember_name(peer) end
function on_snapshot(payload, rev) S.on_snapshot(payload, rev) end
function on_host_change() S.on_host_change() end
function on_net(sender, msg) S.on_net(sender, msg) end

function on_tick(dt)
    dt = min(dt, 1 / 20)
    clock = clock + dt
    local seen = clock - last_ui < 0.4
    if hooks.autopause and G and mode == "play" and not G.paused and not seen then G.paused = true end
    local live = G and mode == "play" and not G.paused
    if G and not hooks.frozen then
        -- double speed is one step twice as long (two would cost twice the CPU)
        if live then step(dt * G.speed) end
        effects(dt)
    end
    F.tick(dt)
    if live or (G and #G.parts > 0) then app.set_tick_hz(60)
    elseif seen then app.set_tick_hz(30)
    else app.set_tick_hz(F.busy() and 40 or 10) end
    S.tick(dt)
end

-- The field's place on the canvas: as large as fits between the bars, upright when that is larger.
local function layout(cw, ch)
    local aw, ah = cw - 12, ch - HUD_H - BAR_H - 12
    local s1 = min(aw / FW, ah / FH)
    local s2 = min(aw / FH, ah / FW)
    VW.rot = s2 > s1 * 1.12
    VW.s = VW.rot and s2 or s1
    VW.fw, VW.fh = FW, FH
    local sw, sh = (VW.rot and FH or FW) * VW.s, (VW.rot and FW or FH) * VW.s
    VW.ox = floor((cw - sw) / 2)
    VW.oy = floor(HUD_H + 6 + (ah - sh) / 2)
    return VW.ox, VW.oy, sw, sh
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    last_ui = clock
    local ch = max(420, floor(h - 8))
    local cv = ui.canvas(ch, { bare = true })
    local inp = cv:input()
    V.w, V.h = inp.w, ch
    V.u = min(inp.w / BW, ch / BH, 1.35)
    V.bx = floor((inp.w - BW * V.u) / 2)
    V.by = floor((ch - BH * V.u) / 2)
    cv:clip(0, 0, inp.w, ch)
    if mode == "menu" or not G then
        local hit = draw_menu(cv, inp)
        if hit.play or cv:key_pressed("space") or cv:key_pressed("enter") then new_game(menu_map)
        elseif hit.cont then continue_game() end
        cv:unclip()
        cv:done()
        if not hooks.frozen then ui.wake_in(100) end
        return
    end
    local fx, fy, fw, fh = layout(inp.w, ch)
    cv:rect(0, 0, inp.w, ch, rgb(30, 40, 30), 0)
    local sx, sy = 0, 0
    if G.shake > 0 and not hooks.frozen then
        sx, sy = (random() - 0.5) * G.shake * 12, (random() - 0.5) * G.shake * 12
    end
    VW.ox, VW.oy = VW.ox + sx, VW.oy + sy
    cv:clip(fx, fy, fw, fh)
    -- the cell under the pointer
    G.hover = nil
    local in_field = U.inside(inp, fx, fy, fw, fh)
    if in_field then
        local wx, wy = to_world(inp.mouse_x, inp.mouse_y)
        G.hover = { floor(wx / CELL), floor(wy / CELL) }
    end
    draw_field(cv, inp)
    cv:unclip()
    VW.ox, VW.oy = VW.ox - sx, VW.oy - sy
    if G.banner and not G.paused and mode == "play" then
        local b = G.banner
        local a = floor(255 * U.clamp(min(b.t, 2.4 - b.t) * 3, 0, 1))
        shadow_text(cv, fx + fw / 2, fy + fh * 0.3, b.title, "title", b.col, "center", a)
        if b.sub ~= "" then shadow_text(cv, fx + fw / 2, fy + fh * 0.3 + 48, b.sub, "small", WHITE, "center", floor(a * 0.85)) end
    end
    if G.called then
        shadow_text(cv, fx + fw / 2, fy + 10, "+" .. G.called.n .. " sap for calling it early", "small", SAP, "center",
            floor(255 * U.clamp(G.called.t * 2, 0, 1)))
    end
    local hud = draw_hud(cv, inp)
    local bar = draw_bar(cv, inp, ch - BAR_H)
    local go = hud.next
    if mode == "over" then
        local again, menu = draw_over(cv, inp)
        if again or cv:key_pressed("enter") then new_game(G.map)
        elseif menu then
            mode = "menu"
            G = nil
        end
        cv:unclip()
        cv:done()
        if not hooks.frozen then ui.request_frame() end
        return
    end
    if G.paused then
        cv:rect(0, 0, inp.w, ch, rgb(10, 20, 12, 160), 0)
        cv:text(BX(BW / 2), BY(220), "Paused", TS("title"), WHITE, "center")
        if button(cv, inp, "Resume", BW / 2, 290, 200, 52, true) then G.paused = false end
        if button(cv, inp, "Save and quit", BW / 2, 360, 200, 40, false) then
            if G.phase == "build" then save_run() end
            mode = "menu"
            G = nil
        end
        cv:unclip()
        cv:done()
        return
    end
    -- what was pressed
    local keyn
    for i = 1, #T_ORDER do if cv:key_pressed(tostring(i)) then keyn = T_ORDER[i] end end
    if hud.pause or cv:key_pressed("p") then G.paused = true
    elseif hud.speed or cv:key_pressed("f") then G.speed = G.speed == 1 and 2 or 1
    elseif go or (cv:key_pressed("space") and G.phase == "build") then start_wave()
    elseif bar.pick or keyn then
        local k = bar.pick or keyn
        G.sel = nil
        G.place = G.place ~= k and k or nil
    elseif bar.grow then grow(G.sel)
    elseif bar.sell then sell(G.sel)
    elseif bar.close or cv:key_pressed("escape") then
        G.sel, G.place = nil, nil
    elseif G.sel and cv:key_pressed("u") then grow(G.sel)
    elseif G.sel and (cv:key_pressed("delete") or cv:key_pressed("backspace")) then sell(G.sel)
    elseif in_field and inp.mouse_clicked and G.hover then
        local gx, gy = G.hover[1], G.hover[2]
        local t = G.towers[ckey(gx, gy)]
        if t then
            G.sel, G.place = t, nil
            F.at(0, 660, 40, "sine", 0.05)
        elseif G.place and can_plant(gx, gy) then
            if not plant(G.place, gx, gy) then F.at(0, 160, 120, "square", 0.05) end
            if G.sap < TOWERS[G.place].cost then G.place = nil end
        else
            G.sel, G.place = nil, nil
        end
    end
    if in_field then cv:claim() end
    cv:unclip()
    cv:done()
    if not hooks.frozen then ui.request_frame() end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    draw_tower(cv, "sun", 1, 22, h / 2, 0.9, 1, 0, 1, 0)
    local s
    if G and mode == "play" then
        s = "Wave " .. max(1, G.wave) .. " · " .. G.lives .. " lives · " .. fmt(G.sap) .. " sap" .. (G.paused and " · paused" or "")
    else
        local top = S.doc.best[1]
        s = top and ("Best: " .. (top.id == net.me() and "You" or top.n) .. " · wave " .. top.w) or "Rootguard"
    end
    cv:text(44, h * 0.5 - 9, s, "small", "text", "left", inp.w - 50)
    cv:done()
end

function on_leave()
    if G and mode == "play" and G.phase == "build" then save_run() end
    S.flush_save()
end
