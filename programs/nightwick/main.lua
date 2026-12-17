-- Nightwick: hold the light until dawn.
--
-- Wick, a little candle, walks a dark wood while the night's creatures close in from every
-- side. Walking is all you do (arrows or WASD, or drag anywhere: a stick appears under your
-- finger); your weapons strike by themselves. Fallen creatures leave motes of light: gather
-- them to level up and pick one of three gifts, a new weapon or a stronger one, or a charm
-- that helps them all. Four weapons and four charms fit at once.
--
-- Every two minutes a Warden comes. Its chest awakens a weapon at its top level when you
-- carry the charm it pairs with (Sparks and Quickwick, Moths and Echo, Halo and Heart, Sweep
-- and Might, Bell and Glow). Survive ten minutes and the dawn burns the night away.
--
-- Embers you find and earn stay between nights: spend them on Kindling, upgrades for every
-- night after. A weapon taken to its top level once can start a night.
--
-- Everyone plays their own night; the community's best stay on a shared board. The game
-- pauses by itself while the program is out of sight.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

local sqrt, floor, random, sin, cos, atan, pi = math.sqrt, math.floor, math.random, math.sin, math.cos, math.atan, math.pi
local min, max, abs = math.min, math.max, math.abs

---------------------------------------------------------------------------------------------
-- The world, in its own units; the camera follows Wick and the view scales to the canvas.

local VIEW = 540              -- world units across the canvas's shorter side
local HERO_R = 12
local DAWN = 600              -- seconds: the sun comes up and the night is won
local MAX_FOES = 200          -- what the CPU budget allows a frame (see test/nightwick.lua)
local MAX_MOTES = 150
local MAX_SHOTS = 60
local MAX_ORBS = 30
local MAX_PARTS = 150
local MAX_NUMS = 24
local CELL = 40               -- the collision grid
local BIG_R = 34              -- the largest foe's radius (queries reach this far)
local BOARD_MAX = 10
local SLOTS = 4               -- weapons, and charms, at once
local BW, BH = 460, 640       -- the menus' design box

local function rgb(r, g, b, a) return { r, g, b, a or 255 } end
local WHITE = rgb(255, 255, 255)
local BLACK = rgb(0, 0, 0)
local WAX = rgb(250, 236, 206)
local WAX_DARK = rgb(214, 182, 146)
local FLAME = rgb(255, 162, 58)
local FLAME_CORE = rgb(255, 242, 178)
local GOLD = rgb(255, 206, 92)
local EMBER = rgb(255, 128, 64)
local EMBER_DARK = rgb(176, 70, 40)
local HP_RED = rgb(236, 72, 84)
local XP_COL = rgb(120, 228, 255)
local INK = rgb(22, 16, 36)
local MOTE_COL = { rgb(120, 230, 255), rgb(150, 255, 140), rgb(255, 140, 190) }

-- A rising scale: motes gathered close together climb it
local SCALE = { 523, 587, 659, 784, 880, 1047, 1175, 1319, 1568, 1760, 2093 }

-- The night, as it passes: the ground's colour and what the banner says
local NIGHT = {
    { t = 0, name = "Dusk", bg = rgb(58, 46, 76), deco = rgb(104, 82, 118) },
    { t = 120, name = "Moonrise", bg = rgb(30, 38, 66), deco = rgb(62, 78, 112) },
    { t = 270, name = "Midnight", bg = rgb(16, 20, 42), deco = rgb(42, 52, 90) },
    { t = 420, name = "The deep night", bg = rgb(11, 10, 28), deco = rgb(40, 32, 76) },
    { t = 540, name = "First light", bg = rgb(44, 40, 78), deco = rgb(92, 80, 126) },
    { t = 600, name = "Dawn", bg = rgb(156, 116, 124), deco = rgb(214, 160, 146) },
}

local function night_index(t)
    local i = 1
    while NIGHT[i + 1] and t >= NIGHT[i + 1].t do i = i + 1 end
    return i
end

local function night_colors(t)
    local i = night_index(t)
    local a, b = NIGHT[i], NIGHT[i + 1]
    if not b then return a.bg, a.deco end
    local k = U.clamp((t - a.t) / (b.t - a.t), 0, 1)
    k = k * k * (3 - 2 * k)
    return U.mix(a.bg, b.bg, k), U.mix(a.deco, b.deco, k)
end

---------------------------------------------------------------------------------------------
-- Weapons and charms

local WEAPONS = {
    sparks = { name = "Sparks", max = 6, pair = "quick", awake = "Sunburst", col = rgb(255, 214, 90),
        what = "Bolts fly at the nearest foe",
        up = { "", "+1 bolt", "+5 damage", "+1 bolt", "Fires 20% faster", "+1 bolt, pierces one more" },
        aw = "Faster, pierces three, bursts in a ring" },
    moths = { name = "Moths", max = 6, pair = "echo", awake = "Moonmoths", col = rgb(206, 226, 255),
        what = "Moths circle you and bite",
        up = { "", "+1 moth", "+4 damage", "+1 moth, wider circle", "+4 damage, faster", "+1 moth" },
        aw = "Two more moths, bigger and stronger" },
    halo = { name = "Halo", max = 6, pair = "heart", awake = "Sanctum", col = rgb(255, 232, 140),
        what = "A warm ring burns what comes close",
        up = { "", "Wider, +2 damage", "Wider, +2 damage", "Wider, +2 damage", "Wider, +2 damage", "Wider, +3 damage" },
        aw = "Much wider, slows foes, heals you" },
    sweep = { name = "Sweep", max = 6, pair = "might", awake = "Crescent", col = rgb(255, 156, 108),
        what = "Your lantern swings where you walk",
        up = { "", "+5 damage", "Longer reach", "Swings behind you too", "+5 damage, quicker", "+8 damage, longer reach" },
        aw = "A full circle, harder and more often" },
    bell = { name = "Bell", max = 6, pair = "glow", awake = "Thunderbell", col = rgb(170, 200, 255),
        what = "Light strikes foes from above",
        up = { "", "+1 strike", "Bigger blast", "+1 strike", "+8 damage, quicker", "+1 strike" },
        aw = "Every strike jumps to three more" },
}
local W_ORDER = { "sparks", "moths", "halo", "sweep", "bell" }

local CHARMS = {
    might = { name = "Might", max = 5, what = "+10% damage", col = rgb(255, 118, 100) },
    quick = { name = "Quickwick", max = 5, what = "Weapons 7% quicker", col = rgb(255, 196, 86) },
    glow = { name = "Glow", max = 5, what = "+10% area", col = rgb(255, 240, 170) },
    heart = { name = "Heart", max = 5, what = "+20 health, slow healing", col = rgb(240, 92, 122) },
    echo = { name = "Echo", max = 2, what = "+1 of every bolt, moth and strike", col = rgb(190, 150, 255) },
    swift = { name = "Swift", max = 5, what = "+8% speed", col = rgb(120, 230, 200) },
    lode = { name = "Lodestone", max = 5, what = "Pull motes from 25% farther", col = rgb(120, 196, 255) },
}
local C_ORDER = { "might", "quick", "glow", "heart", "echo", "swift", "lode" }
local PAIRED = {}   -- charm -> the weapon it awakens
for id, w in pairs(WEAPONS) do PAIRED[w.pair] = id end

-- Kindling: upgrades bought with embers, kept for every night after
local PERKS = {
    { id = "might", name = "Might", max = 5, cost = 40, what = "+5% damage" },
    { id = "heart", name = "Heart", max = 5, cost = 30, what = "+10 health" },
    { id = "swift", name = "Swift", max = 3, cost = 40, what = "+5% speed" },
    { id = "lode", name = "Lodestone", max = 3, cost = 25, what = "+15% pull reach" },
    { id = "quick", name = "Quickwick", max = 3, cost = 60, what = "Weapons 4% quicker" },
    { id = "growth", name = "Growth", max = 5, cost = 35, what = "+5% from every mote" },
    { id = "wind", name = "Second wind", max = 1, cost = 240, what = "Get up once with half health" },
}

local FOES = {
    murk = { r = 11, hp = 7, spd = 48, dmg = 6, xp = 1, kb = 1 },
    flit = { r = 8, hp = 4, spd = 96, dmg = 4, xp = 1, kb = 1.2 },
    husk = { r = 19, hp = 40, spd = 34, dmg = 12, xp = 6, kb = 0.35 },
    wisp = { r = 10, hp = 12, spd = 46, dmg = 7, xp = 3, kb = 0.8 },
    warden = { r = 32, hp = 520, spd = 44, dmg = 20, xp = 40, kb = 0.06 },
}

-- What happens when: swarms that close in from every side, streams of Flitters, Wardens
local EVENTS = {
    { t = 60, k = "stream", foe = "flit", n = 14, msg = "Flitters!" },
    { t = 100, k = "ring", foe = "murk", n = 22, msg = "Surrounded!" },
    { t = 120, k = "warden" },
    { t = 200, k = "stream", foe = "flit", n = 20, msg = "Flitters!" },
    { t = 240, k = "warden" },
    { t = 280, k = "ring", foe = "husk", n = 14, msg = "The husks close in" },
    { t = 330, k = "stream", foe = "flit", n = 26, msg = "Flitters!" },
    { t = 360, k = "warden" },
    { t = 400, k = "ring", foe = "murk", n = 36, msg = "Surrounded!" },
    { t = 450, k = "stream", foe = "flit", n = 30, msg = "Flitters!" },
    { t = 480, k = "warden", n = 2 },
    { t = 520, k = "ring", foe = "wisp", n = 18, msg = "Wisps all around" },
    { t = 560, k = "ring", foe = "husk", n = 20, msg = "Hold on!" },
    { t = 585, k = "ring", foe = "murk", n = 40, msg = "The last of the night" },
}

-- Pictures (cv:path in a 100-unit square; older apps draw a circle and a letter)
local ICONS = {
    sparks = "M50 4L60 40L96 50L60 60L50 96L40 60L4 50L40 40Z",
    moths = "M50 34L22 10C6 14 4 34 18 50C8 66 18 86 34 84L50 62L66 84C82 86 92 66 82 50C96 34 94 14 78 10Z",
    halo = { { "M50 12C71 12 88 29 88 50C88 71 71 88 50 88C29 88 12 71 12 50C12 29 29 12 50 12Z", false, nil, 13 } },
    sweep = "M14 84C22 34 58 6 94 22C62 24 38 46 30 88Z",
    bell = "M50 8C30 8 26 28 26 50L14 72L86 72L74 50C74 28 70 8 50 8ZM40 78C42 92 58 92 60 78Z",
    might = "M45 4L55 4L57 62L72 62L72 72L57 72L57 94L43 94L43 72L28 72L28 62L43 62Z",
    quick = "M60 4L20 56L46 56L36 96L82 38L54 38Z",
    glow = "M50 2L58 36L86 14L64 42L98 50L64 58L86 86L58 64L50 98L42 64L14 86L36 58L2 50L36 42L14 14L42 36Z",
    heart = "M50 88C20 66 6 50 6 32C6 16 18 8 30 8C40 8 46 14 50 22C54 14 60 8 70 8C82 8 94 16 94 32C94 50 80 66 50 88Z",
    echo = "M8 18L40 50L8 82L24 82L56 50L24 18ZM44 18L76 50L44 82L60 82L92 50L60 18Z",
    swift = "M6 74C28 22 70 6 96 8C82 30 64 44 40 50C56 52 66 56 72 60C52 74 30 80 6 74Z",
    lode = "M16 10L38 10L38 54C38 70 62 70 62 54L62 10L84 10L84 54C84 98 16 98 16 54Z",
    ember = "M50 4C60 26 84 40 84 64C84 84 68 96 50 96C32 96 16 84 16 64C16 48 28 40 34 26C40 40 44 46 50 48C46 32 46 18 50 4Z",
    growth = "M48 96L52 96L52 50C70 50 86 38 90 14C68 14 54 28 52 44C50 30 40 20 16 20C18 40 32 52 48 52Z",
    wind = "M6 40C30 40 50 40 64 40C78 40 84 30 80 20C76 12 64 12 60 22M6 58C40 58 60 58 76 58C90 58 96 70 90 80C84 88 72 86 70 78",
}
local LOCK_D = "M30 44L30 30C30 6 70 6 70 30L70 44L80 44L80 92L20 92L20 44ZM40 44L60 44L60 30C60 18 40 18 40 30Z"

local function icon_col(id)
    if WEAPONS[id] then return WEAPONS[id].col end
    if CHARMS[id] then return CHARMS[id].col end
    if id == "ember" then return EMBER end
    if id == "growth" then return rgb(140, 220, 120) end
    if id == "wind" then return rgb(180, 220, 255) end
    return WHITE
end

local function draw_icon(cv, id, cx, cy, size, col)
    col = col or icon_col(id)
    local d = ICONS[id]
    local sz = floor(size)
    if cv.path and d then
        local x, y = floor(cx - sz / 2), floor(cy - sz / 2)
        if type(d) == "table" then cv:path(d, x, y, sz, false, col, 13)
        elseif id == "wind" then cv:path(d, x, y, sz, false, col, 10)
        else cv:path(d, x, y, sz, col) end
    else
        cv:circle(cx, cy, size * 0.42, col)
        local name = (WEAPONS[id] or CHARMS[id] or { name = id }).name
        cv:text(cx, cy - 8, U.initial(name), "small", INK, "center")
    end
end

---------------------------------------------------------------------------------------------
-- The community's best nights: best = { { id, n, s, t, f } }, highest score first, one a member
-- (s score, t seconds survived, f foes felled)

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
    local t = U.int(op.t, 0, 1 << 20)
    local f = U.int(op.f, 0, 1 << 30)
    if not s or not t or not f then return false end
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
    table.insert(doc.best, { id = from, n = n, s = s, t = t, f = f })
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
            local t, f = U.int(e.t, 0, 1 << 20), U.int(e.f, 0, 1 << 30)
            if id and s and t and f and not seen[id] then
                seen[id] = true
                out.best[#out.best + 1] = { id = id, n = U.str(e.n, 24, "Player"), s = s, t = t, f = f }
            end
        end
    end
    sort_board(out.best)
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "board" })

---------------------------------------------------------------------------------------------
-- State

local G = nil            -- the night
local mode = "menu"      -- menu | shop | play | over
local clock = 0          -- seconds, for animation
local last_ui = -10      -- when on_ui last ran (the game pauses when it stops)
local best = { s = 0, t = 0, f = 0 }                  -- this member's best (store)
local meta = { e = 0, r = {}, u = { sparks = true }, start = "sparks" }   -- embers, Kindling, starters
local hooks = { autopause = true, frozen = false }
local input = { x = 0, y = 0 }                       -- where Wick is told to walk, length <= 1
local stick = nil                                    -- the drag stick: { x, y, kx, ky } on the canvas
local V = { w = 760, h = 600, s = 1, u = 1, bx = 0, by = 0 }
local hint_t = -9                                    -- when a locked start was tapped

local function save_meta() if store then pcall(store.set, "meta", meta) end end

local function fmt(n)
    local s = tostring(floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

local function rank(id) return meta.r[id] or 0 end
local function lv(id) return G.lv[id] or 0 end

local last_snd = {}
local function snd(key, gap, delay, f, d, w, g)
    if clock - (last_snd[key] or -9) < gap then return end
    last_snd[key] = clock
    F.at(delay, f, d, w, g)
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

local function add_num(x, y, n, col)
    G.ni = G.ni % MAX_NUMS + 1
    G.nums[G.ni] = { x = x + (random() - 0.5) * 10, y = y, n = tostring(max(1, floor(n + 0.5))), life = 0.6, col = col }
end

local function banner(title, sub, col)
    G.banner = { title = title, sub = sub or "", col = col or WHITE, t = 2.6 }
end

local function shake(a) G.shake = max(G.shake, a) end

---------------------------------------------------------------------------------------------
-- Wick's numbers, from the gifts of this night and the Kindling of every night

local function restat()
    local st = G.st
    st.dmg = (1 + 0.1 * lv("might")) * (1 + 0.05 * rank("might"))
    st.cd = (1 - 0.07 * lv("quick")) * (1 - 0.04 * rank("quick"))
    st.area = 1 + 0.1 * lv("glow")
    st.amount = lv("echo")
    st.speed = 150 * (1 + 0.08 * lv("swift")) * (1 + 0.05 * rank("swift"))
    st.magnet = 60 * (1 + 0.25 * lv("lode")) * (1 + 0.15 * rank("lode"))
    st.growth = 1 + 0.05 * rank("growth")
    st.regen = 0.25 * lv("heart")
    local mh = 100 + 20 * lv("heart") + 10 * rank("heart")
    if st.maxhp and mh > st.maxhp then G.hp = G.hp + (mh - st.maxhp) end
    st.maxhp = mh
end

local function need(l)
    if l < 20 then return 4 + (l - 1) * 5 end
    if l < 40 then return 110 + (l - 20) * 11 end
    return 330 + (l - 40) * 15
end

---------------------------------------------------------------------------------------------
-- Foes

local function hp_mult(t) return 1 + t / 120 + (t / 300) ^ 2 end

-- A point on the ring just outside the view (ahead of Wick half the time while walking).
local function ring_point(bias)
    local a = random() * pi * 2
    if bias and (G.mx ~= 0 or G.my ~= 0) and random() < 0.5 then a = atan(G.my, G.mx) + (random() - 0.5) * 1.8 end
    return G.px + cos(a) * G.spawn_r, G.py + sin(a) * G.spawn_r
end

local function spawn(kind, x, y)
    local FO = G.foes
    if #FO >= MAX_FOES then return nil end
    local T = FOES[kind]
    local hm = hp_mult(G.t)
    if kind == "warden" then hm = hm * (1 + 0.6 * G.wardens) end
    local e = { k = kind, x = x, y = y, r = T.r, hp = T.hp * hm, max = T.hp * hm, spd = T.spd * (0.9 + random() * 0.2),
        dmg = T.dmg, xp = T.xp, kb = T.kb, kx = 0, ky = 0, flash = 0, ph = random() * 6.28, mt = -9, slow = -9,
        ux = 0, uy = 0, st = 2 + random() * 2 }
    FO[#FO + 1] = e
    return e
end

-- Room for n more: the ones farthest out of sight go first.
local function make_room(n)
    local FO = G.foes
    local free = MAX_FOES - #FO
    if free >= n then return end
    local r2 = (G.spawn_r * 0.9) ^ 2
    for i = #FO, 1, -1 do
        if free >= n then break end
        local e = FO[i]
        local dx, dy = e.x - G.px, e.y - G.py
        if e.k ~= "warden" and dx * dx + dy * dy > r2 then
            FO[i] = FO[#FO]
            FO[#FO] = nil
            free = free + 1
        end
    end
end

local function pick_kind(t)
    local r = random()
    if t > 200 and r < 0.1 then return "wisp" end
    if t > 150 and r < 0.2 then return "husk" end
    if t > 45 and r < 0.42 then return "flit" end
    return "murk"
end

local function run_event(ev)
    if ev.k == "warden" then
        make_room(ev.n or 1)
        for _ = 1, ev.n or 1 do
            local e = spawn("warden", ring_point(false))
            if e then G.wardens = G.wardens + 1 end
        end
        banner("A Warden stirs", "It carries a chest", rgb(200, 150, 255))
        F.seq({ { 98, 300 }, { 92, 300 }, { 87, 500 } }, 0.28, "square", 0.09)
        F.at(0, 60, 900, "noise", 0.05)
        return
    end
    make_room(ev.n)
    if ev.k == "ring" then
        local r = G.spawn_r * 0.82
        for i = 1, ev.n do
            local a = i / ev.n * pi * 2
            spawn(ev.foe, G.px + cos(a) * r, G.py + sin(a) * r)
        end
    elseif ev.k == "stream" then
        -- a line of Flitters crossing the view
        local a = random() * pi * 2
        local dx, dy = cos(a), sin(a)
        local nx, ny = -dy, dx
        for i = 1, ev.n do
            local off = (i - ev.n / 2) * 24
            local e = spawn(ev.foe, G.px - dx * G.spawn_r + nx * off, G.py - dy * G.spawn_r + ny * off)
            if e then e.lx, e.ly, e.spd = dx, dy, 150 end
        end
    end
    banner(ev.msg, "", rgb(255, 180, 200))
    F.seq({ 330, 311, { 294, 200 } }, 0.09, "triangle", 0.08)
end

---------------------------------------------------------------------------------------------
-- The grid: foes by cell, for whatever hits near a point

local grid = {}
local NEAR = {}

local function grid_build()
    grid = {}
    local FO = G.foes
    for i = 1, #FO do
        local e = FO[i]
        local k = (e.x // CELL) * 65536 + (e.y // CELL)
        local c = grid[k]
        if c then c[#c + 1] = e else grid[k] = { e } end
    end
end

-- The foes in the cells within r of (x, y), into NEAR; returns how many.
local function query(x, y, r)
    local n = 0
    local x0, x1 = (x - r) // CELL, (x + r) // CELL
    local y0, y1 = (y - r) // CELL, (y + r) // CELL
    for cx = x0, x1 do
        local base = cx * 65536
        for cy = y0, y1 do
            local c = grid[base + cy]
            if c then
                for i = 1, #c do
                    n = n + 1
                    NEAR[n] = c[i]
                end
            end
        end
    end
    return n
end

---------------------------------------------------------------------------------------------
-- Hits, kills, drops

local function add_mote(x, y, v)
    local MO = G.motes
    if #MO >= MAX_MOTES then
        -- too many on the ground: they gather into one
        local m = MO[random(1, #MO)]
        m.v = m.v + v
        return
    end
    MO[#MO + 1] = { x = x + (random() - 0.5) * 8, y = y + (random() - 0.5) * 8, v = v, pull = false, sp = 0 }
end

local FOE_BURST = {
    murk = rgb(150, 110, 210), flit = rgb(140, 110, 190), husk = rgb(160, 140, 110),
    wisp = rgb(236, 90, 170), warden = rgb(200, 140, 255),
}

local function kill(e)
    e.dead = true
    G.kills = G.kills + 1
    add_mote(e.x, e.y, e.xp)
    burst(e.x, e.y, FOE_BURST[e.k], e.k == "warden" and 30 or 5, e.k == "warden" and 320 or 140, 3, 0.4)
    if e.k == "warden" then
        G.items[#G.items + 1] = { k = "chest", x = e.x, y = e.y, ph = 0 }
        shake(0.5)
        F.seq({ 196, 247, 294, 392, { 494, 300 } }, 0.07, "triangle", 0.12)
        return
    end
    local r = random()
    if r < 0.012 then G.items[#G.items + 1] = { k = "ember", x = e.x, y = e.y, ph = random() * 6 }
    elseif r < 0.016 then G.items[#G.items + 1] = { k = "cake", x = e.x, y = e.y, ph = random() * 6 }
    elseif r < 0.0175 then G.items[#G.items + 1] = { k = "stone", x = e.x, y = e.y, ph = random() * 6 } end
    snd("pop", 0.05, 0, 120 + random() * 60, 50, "noise", 0.05)
end

local function hit(e, dmg, kx, ky)
    if e.dead or e.burn then return end
    e.hp = e.hp - dmg
    e.flash = 0.1
    if kx then
        e.kx = e.kx + kx * e.kb
        e.ky = e.ky + ky * e.kb
    end
    add_num(e.x, e.y - e.r - 4, dmg)
    if e.hp <= 0 then kill(e) end
end

local function hurt(dmg)
    if G.ifr > 0 or G.dawn or G.dying then return end
    G.hp = G.hp - dmg
    G.ifr = 0.45
    G.hurt_t = 0.3
    shake(0.18)
    F.at(0, 150, 90, "square", 0.07)
    F.at(0.05, 110, 110, "square", 0.06)
    if G.hp > 0 then return end
    if G.revives > 0 then
        -- Second wind: up again, and everything near is thrown back
        G.revives = G.revives - 1
        G.hp = G.st.maxhp * 0.5
        G.ifr = 2
        for _, e in ipairs(G.foes) do
            local dx, dy = e.x - G.px, e.y - G.py
            local d = sqrt(dx * dx + dy * dy) + 0.01
            if d < 220 then hit(e, 40, dx / d * 600, dy / d * 600) end
        end
        burst(G.px, G.py, FLAME, 30, 360, 4, 0.7)
        banner("Second wind!", "Up again", GOLD)
        F.seq({ 392, 523, 659, { 1047, 400 } }, 0.08, "triangle", 0.14)
        return
    end
    G.hp = 0
    G.dying = 0
    burst(G.px, G.py - 10, FLAME, 24, 200, 3.5, 0.9)
    F.seq({ 523, 466, 392, 330, { 262, 500 } }, 0.12, "triangle", 0.12)
end

---------------------------------------------------------------------------------------------
-- Gifts: the three choices at a level up

-- The gifts there are now: { k = "w" | "c" | "cake" | "embers", id }
local function gift_pool()
    local pool = {}
    for _, id in ipairs(W_ORDER) do
        local l = lv(id)
        if (l > 0 and l < WEAPONS[id].max) or (l == 0 and #G.wl < SLOTS) then pool[#pool + 1] = { k = "w", id = id } end
    end
    for _, id in ipairs(C_ORDER) do
        local l = lv(id)
        if (l > 0 and l < CHARMS[id].max) or (l == 0 and #G.cl < SLOTS) then pool[#pool + 1] = { k = "c", id = id } end
    end
    return pool
end

local function pick_gifts(n)
    local pool = gift_pool()
    local out = {}
    -- what you carry comes up a little more often than what is new
    for _ = 1, n do
        if #pool == 0 then break end
        local total = 0
        for _, g in ipairs(pool) do
            g.wt = lv(g.id) > 0 and 1.3 or 1
            total = total + g.wt
        end
        local r = random() * total
        local idx = #pool
        for i, g in ipairs(pool) do
            r = r - g.wt
            if r <= 0 then idx = i break end
        end
        out[#out + 1] = table.remove(pool, idx)
    end
    if #out == 0 then
        out = { { k = "cake" }, { k = "embers" } }
    end
    return out
end

local function gift_name(g)
    if g.k == "cake" then return "Honeycake" end
    if g.k == "embers" then return "A handful of embers" end
    return (WEAPONS[g.id] or CHARMS[g.id]).name
end

local function take_gift(g)
    if g.k == "cake" then
        G.hp = min(G.st.maxhp, G.hp + 40)
        return
    elseif g.k == "embers" then
        G.embers = G.embers + 10
        return
    end
    local l = lv(g.id) + 1
    G.lv[g.id] = l
    if l == 1 then
        if g.k == "w" then
            G.wl[#G.wl + 1] = g.id
            G.cd[g.id] = 0.3
        else
            G.cl[#G.cl + 1] = g.id
        end
    end
    restat()
    if g.k == "w" and l == WEAPONS[g.id].max and not meta.u[g.id] then
        meta.u[g.id] = true
        save_meta()
        G.unlocked = g.id
    end
end

local function offer()
    G.choice = pick_gifts(3)
    G.choice_t = 0
    F.seq({ 523, 659, 784, { 1047, 220 } }, 0.06, "triangle", 0.12)
end

local function choose(i)
    local g = G.choice and G.choice[i]
    if not g or G.choice_t < 0.35 then return end
    take_gift(g)
    G.pending = G.pending - 1
    burst(G.px, G.py - 14, GOLD, 16, 240, 3, 0.6)
    F.seq({ 784, { 1175, 160 } }, 0.05, "sine", 0.1)
    if G.unlocked then
        banner(WEAPONS[G.unlocked].name .. " unlocked", "Start a night with it", GOLD)
        G.unlocked = nil
    end
    if G.pending > 0 then offer() else G.choice = nil end
end

local function open_chest()
    local lines = {}
    local awoke
    for _, id in ipairs(G.wl) do
        local W = WEAPONS[id]
        if lv(id) >= W.max and lv(W.pair) > 0 and not G.aw[id] then
            G.aw[id] = true
            awoke = id
            lines[#lines + 1] = { id = id, text = W.name .. " awakens: " .. W.awake, sub = W.aw }
            break
        end
    end
    if not awoke then
        local n = random() < 0.25 and 3 or 1
        for _, g in ipairs(pick_gifts(n)) do
            take_gift(g)
            local sub = g.id and ("Level " .. lv(g.id)) or ""
            lines[#lines + 1] = { id = g.id or "heart", text = gift_name(g), sub = sub }
        end
    end
    G.embers = G.embers + 15
    lines[#lines + 1] = { id = "ember", text = "+15 embers", sub = "" }
    G.chest = { t = 0, lines = lines, awoke = awoke }
    shake(0.3)
    burst(G.px, G.py, GOLD, 30, 320, 3.6, 0.8)
    if awoke then
        F.seq({ 392, 523, 659, 784, 1047, 1319, { 1568, 500 } }, 0.08, "triangle", 0.13)
        F.seq({ 196, 262, 330, { 392, 800 } }, 0.16, "sine", 0.08)
    else
        F.seq({ 659, 784, 988, { 1319, 300 } }, 0.07, "triangle", 0.12)
    end
end

---------------------------------------------------------------------------------------------
-- Weapons

local function cd_of(id)
    local l, st = lv(id), G.st
    if id == "sparks" then return 1.05 * (l >= 5 and 0.8 or 1) * st.cd * (G.aw.sparks and 0.6 or 1) end
    if id == "halo" then return 0.5 end
    if id == "sweep" then return (1.35 - (l >= 5 and 0.2 or 0)) * st.cd * (G.aw.sweep and 0.75 or 1) end
    if id == "bell" then return (2.6 - (l >= 5 and 0.4 or 0)) * st.cd end
    return 1
end

local TGT = {}
local function fire_sparks()
    local l, st, aw = lv("sparks"), G.st, G.aw.sparks
    local n = 1 + (l >= 2 and 1 or 0) + (l >= 4 and 1 or 0) + (l >= 6 and 1 or 0) + st.amount
    local dmg = (10 + (l >= 3 and 5 or 0)) * st.dmg * (aw and 1.25 or 1)
    local pierce = 1 + (l >= 6 and 1 or 0) + (aw and 2 or 0)
    -- the nearest few (n of them, nearest first)
    local cnt = 0
    local px, py = G.px, G.py
    local FO = G.foes
    local lim = (G.spawn_r * 0.8) ^ 2
    for i = 1, #FO do
        local e = FO[i]
        if not e.dead then
            local dx, dy = e.x - px, e.y - py
            local d = dx * dx + dy * dy
            if d < lim and (cnt < n or d < TGT[cnt][2]) then
                local j = min(cnt + 1, n)
                cnt = j
                while j > 1 and TGT[j - 1][2] > d do
                    TGT[j] = TGT[j - 1]
                    j = j - 1
                end
                TGT[j] = { e, d }
            end
        end
    end
    local SH = G.shots
    local function shot(a)
        if #SH >= MAX_SHOTS then return end
        SH[#SH + 1] = { x = px, y = py - 10, vx = cos(a) * 430, vy = sin(a) * 430, dmg = dmg, pierce = pierce, life = 1.2, hit = {} }
    end
    for i = 1, n do
        local a
        if cnt > 0 then
            local e = TGT[(i - 1) % cnt + 1][1]
            a = atan(e.y - (py - 10), e.x - px) + (i > cnt and (random() - 0.5) * 0.5 or 0)
        else
            a = atan(G.dy, G.dx) + (i - (n + 1) / 2) * 0.25
        end
        shot(a)
    end
    if aw then
        G.volley = G.volley + 1
        if G.volley % 3 == 0 then
            for i = 0, 7 do shot(i * pi / 4 + G.t) end
        end
    end
    snd("spark", 0.12, 0, 1400 + random() * 300, 30, "triangle", 0.02)
end

local function fire_halo()
    local l, st, aw = lv("halo"), G.st, G.aw.halo
    local R = (52 + 9 * (l - 1)) * st.area * (aw and 1.3 or 1)
    local dmg = (4 + 2 * (l - 1) + (l >= 6 and 1 or 0)) * st.dmg * (aw and 1.3 or 1)
    local FO, px, py, t = G.foes, G.px, G.py, G.t
    for i = 1, #FO do
        local e = FO[i]
        local dx, dy = e.x - px, e.y - py
        local rr = R + e.r
        if dx * dx + dy * dy < rr * rr then
            hit(e, dmg)
            if aw then e.slow = t + 0.6 end
        end
    end
    if aw then G.hp = min(G.st.maxhp, G.hp + 0.25) end
    G.halo_pulse = 0.25
end

local function fire_sweep()
    local l, st, aw = lv("sweep"), G.st, G.aw.sweep
    local R = (90 + (l >= 3 and 18 or 0) + (l >= 6 and 14 or 0)) * st.area * (aw and 1.15 or 1)
    local dmg = (16 + (l >= 2 and 5 or 0) + (l >= 5 and 5 or 0) + (l >= 6 and 8 or 0)) * st.dmg * (aw and 1.4 or 1)
    local back = l >= 4
    local fx, fy = G.dx, G.dy
    local cosw = 0.62   -- about 104 degrees wide
    local FO, px, py = G.foes, G.px, G.py
    for i = 1, #FO do
        local e = FO[i]
        local dx, dy = e.x - px, e.y - py
        local rr = R + e.r
        local d2 = dx * dx + dy * dy
        if d2 < rr * rr then
            local d = sqrt(d2) + 0.01
            local dot = (dx * fx + dy * fy) / d
            if aw or dot > cosw or (back and dot < -cosw) or d < e.r + 16 then
                hit(e, dmg, dx / d * 260, dy / d * 260)
            end
        end
    end
    G.fxs[#G.fxs + 1] = { k = "sweep", t = 0.22, a = atan(fy, fx), R = R, full = aw, back = back }
    snd("sweep", 0.1, 0, 260, 70, "noise", 0.05)
end

local function fire_bell()
    local l, st, aw = lv("bell"), G.st, G.aw.bell
    local n = 1 + (l >= 2 and 1 or 0) + (l >= 4 and 1 or 0) + (l >= 6 and 1 or 0) + st.amount
    local dmg = (22 + (l >= 5 and 8 or 0)) * st.dmg * (aw and 1.2 or 1)
    local R = (28 + (l >= 3 and 12 or 0)) * st.area
    local FO = G.foes
    if #FO == 0 then return end
    local hw, hh = G.view_hw, G.view_hh
    for _ = 1, n do
        local e
        for _ = 1, 10 do
            local c = FO[random(1, #FO)]
            if not c.dead and abs(c.x - G.px) < hw and abs(c.y - G.py) < hh then e = c break end
        end
        if not e then break end
        local x, y = e.x, e.y
        local fx = { k = "bolt", t = 0.3, x = x, y = y, R = R, chain = {} }
        local cnt = query(x, y, R + BIG_R)
        for i = 1, cnt do
            local f = NEAR[i]
            local dx, dy = f.x - x, f.y - y
            local rr = R + f.r
            if dx * dx + dy * dy < rr * rr then hit(f, dmg) end
        end
        if aw then
            -- Thunderbell: the light jumps on, three times
            local from = e
            local done = { [e] = true }
            for _ = 1, 3 do
                local nb, nd = nil, 120 * 120
                cnt = query(from.x, from.y, 120)
                for i = 1, cnt do
                    local f = NEAR[i]
                    if not done[f] and not f.dead then
                        local dx, dy = f.x - from.x, f.y - from.y
                        local d = dx * dx + dy * dy
                        if d < nd then nb, nd = f, d end
                    end
                end
                if not nb then break end
                done[nb] = true
                fx.chain[#fx.chain + 1] = { from.x, from.y, nb.x, nb.y }
                hit(nb, dmg * 0.6)
                from = nb
            end
        end
        G.fxs[#G.fxs + 1] = fx
    end
    snd("bell", 0.1, 0, 1568, 260, "sine", 0.05)
    snd("bell2", 0.1, 0.01, 2093, 200, "triangle", 0.025)
end

local function moths_spec()
    local l, st, aw = lv("moths"), G.st, G.aw.moths
    local n = 2 + (l >= 2 and 1 or 0) + (l >= 4 and 1 or 0) + (l >= 6 and 1 or 0) + st.amount + (aw and 2 or 0)
    local R = (64 + (l >= 4 and 12 or 0) + (aw and 16 or 0)) * st.area
    local dmg = (7 + (l >= 3 and 4 or 0) + (l >= 5 and 4 or 0)) * st.dmg * (aw and 1.5 or 1)
    local sp = 3 + (l >= 5 and 0.8 or 0)
    return n, R, dmg, sp, aw and 11 or 8
end

local function moths_step(dt)
    local n, R, dmg, sp, mr = moths_spec()
    G.moth_a = G.moth_a + dt * sp
    local t, px, py = G.t, G.px, G.py
    for m = 0, n - 1 do
        local a = G.moth_a + m * pi * 2 / n
        local x, y = px + cos(a) * R, py - 8 + sin(a) * R
        local cnt = query(x, y, mr + BIG_R)
        for i = 1, cnt do
            local e = NEAR[i]
            if t - e.mt > 0.4 then
                local dx, dy = e.x - x, e.y - y
                local rr = mr + e.r
                if dx * dx + dy * dy < rr * rr then
                    e.mt = t
                    hit(e, dmg, -sin(a) * 120, cos(a) * 120)
                end
            end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Starting

local function new_game()
    G = {
        t = 0, px = 0, py = 0, dx = 1, dy = 0, mx = 0, my = 0, walk = 0,
        hp = 0, ifr = 0, hurt_t = 0, lvl = 1, xp = 0, pending = 0, choice = nil, choice_t = 0, chest = nil,
        kills = 0, embers = 0, lv = {}, wl = {}, cl = {}, aw = {}, cd = {},
        st = {}, foes = {}, motes = {}, items = {}, shots = {}, orbs = {}, parts = {}, nums = {}, ni = 0, fxs = {},
        spawn_acc = 0, ev = 1, phase = 1, moth_a = 0, volley = 0, shake = 0, paused = false, banner = nil,
        revives = rank("wind") > 0 and 1 or 0, dying = nil, dawn = nil, chime = 0, chime_t = -9,
        view_hw = 400, view_hh = 300, spawn_r = 560, wardens = 0, halo_pulse = 0, result = nil,
    }
    restat()
    G.hp = G.st.maxhp
    local start = meta.u[meta.start] and WEAPONS[meta.start] and meta.start or "sparks"
    G.lv[start] = 1
    G.wl[1] = start
    G.cd[start] = 0.4
    for _ = 1, 8 do spawn("murk", ring_point(false)) end
    mode = "play"
    stick = nil
    banner("Dusk", "Hold the light until dawn", WHITE)
    F.seq({ 392, 523, 659, { 784, 260 } }, 0.09, "triangle", 0.11)
end

local function score_now()
    local secs = floor(min(G.t, DAWN))
    return G.kills + secs * 3 + (G.won and 1000 or 0), secs
end

local function finish(won)
    mode = "over"
    G.won = won
    local s, secs = score_now()
    local earned = G.kills // 40 + (secs // 60) * 4 + G.embers + (won and 60 or 0)
    meta.e = meta.e + earned
    save_meta()
    G.result = { s = s, earned = earned, new_best = false }
    if s > best.s then
        G.result.new_best = best.s > 0
        best = { s = s, t = secs, f = G.kills }
        if store then pcall(store.set, "best", best) end
    end
    S.op({ k = "run", s = s, t = secs, f = G.kills, n = U.name(net.me()) })
    if won then
        F.seq({ 523, 659, 784, 1047, 1319, { 1568, 700 } }, 0.11, "triangle", 0.13)
    end
end

---------------------------------------------------------------------------------------------
-- A step of the night

local function step(dt)
    local t = G.t + dt
    G.t = t
    G.shake = max(0, G.shake - dt)
    G.ifr = max(0, G.ifr - dt)
    G.hurt_t = max(0, G.hurt_t - dt)
    G.halo_pulse = max(0, G.halo_pulse - dt)
    if G.banner then
        G.banner.t = G.banner.t - dt
        if G.banner.t <= 0 then G.banner = nil end
    end
    local st = G.st
    -- Wick walks
    local mx, my = 0, 0
    if not G.dying then mx, my = input.x, input.y end
    G.mx, G.my = mx, my
    local mm = mx * mx + my * my
    if mm > 0.0025 then
        local m = sqrt(mm)
        G.dx, G.dy = mx / m, my / m
        local sp = st.speed * min(1, m)
        G.px = G.px + G.dx * sp * dt
        G.py = G.py + G.dy * sp * dt
        G.walk = G.walk + dt * min(1, m)
    end
    local px, py = G.px, G.py
    if not G.dying then G.hp = min(st.maxhp, G.hp + st.regen * dt) end
    -- the night's creatures come
    if not G.dawn then
        local rate = 1.3 + t / 42
        G.spawn_acc = G.spawn_acc + dt * rate
        if #G.foes < 8 + t / 5 then G.spawn_acc = G.spawn_acc + dt * 3 end
        while G.spawn_acc >= 1 do
            G.spawn_acc = G.spawn_acc - 1
            spawn(pick_kind(t), ring_point(true))
        end
        local ev = EVENTS[G.ev]
        if ev and t >= ev.t then
            G.ev = G.ev + 1
            run_event(ev)
        end
    end
    -- the night moves on
    local ni = night_index(t)
    if ni > G.phase and ni < #NIGHT then
        G.phase = ni
        banner(NIGHT[ni].name, U.fmt_clock(NIGHT[ni].t), rgb(200, 210, 255))
        F.seq({ 392, 494, { 587, 400 } }, 0.14, "sine", 0.08)
    end
    if t >= DAWN and not G.dawn and not G.dying then
        G.dawn = 0
        G.phase = #NIGHT
        for _, e in ipairs(G.foes) do e.burn = 0.2 + random() * 1.4 end
        G.orbs = {}
        banner("Dawn!", "You held the light", GOLD)
        F.seq({ 392, 523, 659, 784, { 1047, 600 } }, 0.12, "sine", 0.12)
    end
    grid_build()
    -- foes move: towards Wick, apart from each other
    local FO = G.foes
    local k7 = min(1, 7 * dt)
    local far2 = (G.spawn_r + 200) ^ 2
    for i = 1, #FO do
        local e = FO[i]
        if e.burn then
            e.burn = e.burn - dt
            if e.burn <= 0 and not e.dead then
                e.dead = true
                burst(e.x, e.y, rgb(255, 190, 120), 4, 120, 3, 0.5)
            end
        end
        local dx, dy = px - e.x, py - e.y
        local d = sqrt(dx * dx + dy * dy) + 0.001
        local ux, uy = dx / d, dy / d
        e.ux, e.uy = ux, uy
        local sp = e.spd
        if e.slow > t then sp = sp * 0.55 end
        if G.dawn then sp = sp * 0.2 end
        local vx, vy
        if e.lx then
            vx, vy = e.lx * sp, e.ly * sp
        elseif e.k == "flit" then
            local w = sin(t * 5 + e.ph) * 0.7
            vx, vy = (ux - uy * w) * sp, (uy + ux * w) * sp
        elseif e.k == "wisp" then
            if d < 150 then sp = -sp * 0.6 elseif d < 190 then sp = 0 end
            vx, vy = ux * sp, uy * sp
            e.st = e.st - dt
            if e.st <= 0 and d < 320 and not G.dawn then
                e.st = 3 + random() * 1.5
                if #G.orbs < MAX_ORBS then
                    G.orbs[#G.orbs + 1] = { x = e.x, y = e.y, vx = ux * 135, vy = uy * 135, life = 4 }
                end
            end
        else
            vx, vy = ux * sp, uy * sp
        end
        e.x = e.x + (vx + e.kx) * dt
        e.y = e.y + (vy + e.ky) * dt
        e.kx = e.kx - e.kx * k7
        e.ky = e.ky - e.ky * k7
        if e.flash > 0 then e.flash = e.flash - dt end
        -- far behind: comes round again ahead
        if d * d > far2 and e.k ~= "warden" then
            if e.lx then e.dead = true else e.x, e.y = ring_point(true) end
        end
    end
    -- apart: pairs in one cell push away from each other
    for _, c in pairs(grid) do
        local n = #c
        if n > 1 then
            for a = 1, n - 1 do
                local e = c[a]
                for b = a + 1, n do
                    local f = c[b]
                    local dx, dy = f.x - e.x, f.y - e.y
                    local rr = e.r + f.r
                    local d2 = dx * dx + dy * dy
                    if d2 < rr * rr and d2 > 0.01 then
                        local d = sqrt(d2)
                        local push = (rr - d) * 0.5 / d
                        local we = e.k == "warden" and 0.1 or 1
                        local wf = f.k == "warden" and 0.1 or 1
                        e.x, e.y = e.x - dx * push * we, e.y - dy * push * we
                        f.x, f.y = f.x + dx * push * wf, f.y + dy * push * wf
                    end
                end
            end
        end
    end
    -- weapons
    if not G.dying and not G.dawn then
        for _, id in ipairs(G.wl) do
            if id == "moths" then
                moths_step(dt)
            else
                G.cd[id] = (G.cd[id] or 0) - dt
                if G.cd[id] <= 0 then
                    G.cd[id] = cd_of(id)
                    if id == "sparks" then fire_sparks()
                    elseif id == "halo" then fire_halo()
                    elseif id == "sweep" then fire_sweep()
                    elseif id == "bell" then fire_bell() end
                end
            end
        end
    end
    -- bolts in flight
    local SH = G.shots
    for i = #SH, 1, -1 do
        local s = SH[i]
        s.x, s.y = s.x + s.vx * dt, s.y + s.vy * dt
        s.life = s.life - dt
        local cnt = query(s.x, s.y, 5 + BIG_R)
        for j = 1, cnt do
            local e = NEAR[j]
            if not e.dead and not s.hit[e] then
                local dx, dy = e.x - s.x, e.y - s.y
                local rr = e.r + 5
                if dx * dx + dy * dy < rr * rr then
                    s.hit[e] = true
                    hit(e, s.dmg, s.vx * 0.25, s.vy * 0.25)
                    s.pierce = s.pierce - 1
                    if s.pierce <= 0 then break end
                end
            end
        end
        if s.life <= 0 or s.pierce <= 0 then
            SH[i] = SH[#SH]
            SH[#SH] = nil
        end
    end
    -- the Wisps' orbs
    local OR = G.orbs
    for i = #OR, 1, -1 do
        local o = OR[i]
        o.x, o.y = o.x + o.vx * dt, o.y + o.vy * dt
        o.life = o.life - dt
        local dx, dy = o.x - px, o.y - (py - 10)
        if dx * dx + dy * dy < (HERO_R + 6) ^ 2 then
            hurt(8)
            o.life = 0
        end
        if o.life <= 0 then
            OR[i] = OR[#OR]
            OR[#OR] = nil
        end
    end
    -- touching Wick
    if G.ifr <= 0 and not G.dying and not G.dawn then
        local cnt = query(px, py - 6, HERO_R + BIG_R)
        for j = 1, cnt do
            local e = NEAR[j]
            if not e.dead then
                local dx, dy = e.x - px, e.y - (py - 6)
                local rr = e.r + HERO_R
                if dx * dx + dy * dy < rr * rr then
                    hurt(e.dmg)
                    break
                end
            end
        end
    end
    -- the fallen go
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
    -- motes drift to Wick
    local MO = G.motes
    local mr2 = st.magnet * st.magnet
    local grab = (HERO_R + 8) ^ 2
    for j = #MO, 1, -1 do
        local m = MO[j]
        local dx, dy = px - m.x, py - 8 - m.y
        local d2 = dx * dx + dy * dy
        if m.pull or d2 < mr2 then
            m.pull = true
            m.sp = min(900, m.sp + 1400 * dt)
            local d = sqrt(d2) + 0.01
            local s = min(d, m.sp * dt)
            m.x, m.y = m.x + dx / d * s, m.y + dy / d * s
            d2 = (d - s) * (d - s)
        end
        if d2 < grab and not G.dying then
            G.xp = G.xp + m.v * st.growth
            MO[j] = MO[#MO]
            MO[#MO] = nil
            if t - G.chime_t < 0.35 then G.chime = min(#SCALE, G.chime + 1) else G.chime = 1 end
            G.chime_t = t
            snd("mote", 0.04, 0, SCALE[G.chime], 60, "sine", 0.05)
        end
    end
    -- things on the ground
    local IT = G.items
    for j = #IT, 1, -1 do
        local it = IT[j]
        local dx, dy = px - it.x, py - 8 - it.y
        local d2 = dx * dx + dy * dy
        if it.k == "ember" and d2 < mr2 then
            local d = sqrt(d2) + 0.01
            local s = min(d, 420 * dt)
            it.x, it.y = it.x + dx / d * s, it.y + dy / d * s
        end
        if d2 < (HERO_R + 14) ^ 2 and not G.dying then
            table.remove(IT, j)
            if it.k == "ember" then
                G.embers = G.embers + 1
                add_num(it.x, it.y - 14, 1, EMBER)
                F.seq({ 1319, { 1760, 90 } }, 0.04, "triangle", 0.06)
            elseif it.k == "cake" then
                G.hp = min(st.maxhp, G.hp + 30)
                burst(px, py - 10, rgb(255, 200, 120), 10, 160, 3)
                F.seq({ 659, 880, { 1047, 140 } }, 0.05, "sine", 0.1)
            elseif it.k == "stone" then
                for _, m in ipairs(MO) do m.pull = true end
                burst(px, py - 10, XP_COL, 18, 300, 3)
                F.seq({ 880, 1175, 1568, { 2093, 300 } }, 0.05, "sine", 0.09)
            elseif it.k == "chest" then
                open_chest()
            end
        end
    end
    -- level up
    while G.xp >= need(G.lvl) do
        G.xp = G.xp - need(G.lvl)
        G.lvl = G.lvl + 1
        G.pending = G.pending + 1
    end
    if G.pending > 0 and not G.choice and not G.chest and not G.dying then offer() end
    -- the end of the night, either way
    if G.dawn then
        G.dawn = G.dawn + dt
        if G.dawn > 3.2 then finish(true) end
    elseif G.dying then
        G.dying = G.dying + dt
        if G.dying > 1.6 then finish(false) end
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
    for i = 1, MAX_NUMS do
        local n = G.nums[i]
        if n then
            n.life = n.life - dt
            n.y = n.y - 40 * dt
            if n.life <= 0 then G.nums[i] = false end
        end
    end
    local X = G.fxs
    for i = #X, 1, -1 do
        X[i].t = X[i].t - dt
        if X[i].t <= 0 then table.remove(X, i) end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing: the world (SS px a unit; world x on the canvas is SX0 + x * SS)

local SS, SX0, SY0 = 1, 0, 0

local DOWN = { display = "title", title = "large", large = "medium", medium = "small", small = "mini", mini = "tiny" }
local function TS(size) return V.u < 0.85 and DOWN[size] or size end

local function shadow_text(cv, x, y, s, size, col, align, a)
    cv:text(x + 1, y + 2, s, size, U.alpha(BLACK, floor((a or 255) * 0.5)), align)
    cv:text(x, y, s, size, U.alpha(col, a or 255), align)
end

local DECO = 110
local function draw_ground(cv, t)
    local bg, deco = night_colors(t)
    cv:rect(0, 0, V.w, V.h, bg, 0)
    local stone = U.mix(deco, bg, 0.35)
    local grass = U.mix(deco, rgb(90, 150, 110), 0.35)
    local glow = rgb(120, 220, 255, 40)
    local cap = rgb(130, 226, 255)
    local x0, x1 = floor((-SX0) / SS / DECO) - 1, floor((V.w - SX0) / SS / DECO)
    local y0, y1 = floor((-SY0) / SS / DECO) - 1, floor((V.h - SY0) / SS / DECO)
    for cx = x0, x1 do
        for cy = y0, y1 do
            local h = (cx * 374761393 + cy * 668265263) & 0x7fffffff
            h = ((h ~ (h >> 13)) * 1274126177) & 0x7fffffff
            local kind = h % 100
            if kind < 64 then
                local x = SX0 + (cx * DECO + 10 + (h >> 8) % 90) * SS
                local y = SY0 + (cy * DECO + 10 + (h >> 16) % 90) * SS
                if kind < 32 then
                    cv:tri(x - 6 * SS, y, x - 2 * SS, y, x - 6 * SS, y - 9 * SS, grass)
                    cv:tri(x - 2 * SS, y, x + 3 * SS, y, x + 1 * SS, y - 12 * SS, grass)
                    cv:tri(x + 2 * SS, y, x + 7 * SS, y, x + 8 * SS, y - 8 * SS, grass)
                elseif kind < 46 then
                    cv:circle(x, y, 7 * SS, stone)
                    cv:circle(x + 8 * SS, y + 3 * SS, 4 * SS, stone)
                elseif kind < 53 then
                    local pulse = 0.7 + 0.3 * sin(clock * 1.7 + kind)
                    cv:circle(x, y - 3 * SS, 13 * SS * pulse, glow)
                    cv:rect(x - 1.5 * SS, y - 4 * SS, 3 * SS, 7 * SS, stone, 1)
                    cv:circle(x, y - 5 * SS, 4.5 * SS, cap)
                elseif kind < 60 then
                    cv:circle(x, y, 2.6 * SS, rgb(255, 210, 230, 170))
                    cv:circle(x + 6 * SS, y + 4 * SS, 2.2 * SS, rgb(255, 240, 170, 150))
                else
                    cv:rect(x - 14 * SS, y - 4 * SS, 28 * SS, 8 * SS, U.mix(stone, BLACK, 0.2), 4 * SS)
                end
            end
        end
    end
end

local SHADOW = rgb(0, 0, 0, 60)
local MURK, MURK_HI, MURK_EYE = rgb(88, 60, 136), rgb(118, 88, 170), rgb(255, 226, 120)
local FLIT, FLIT_WING, FLIT_EYE = rgb(58, 46, 92), rgb(100, 82, 150), rgb(255, 110, 140)
local HUSK, HUSK_D, HUSK_MOSS, HUSK_EYE = rgb(104, 88, 76), rgb(70, 58, 52), rgb(92, 136, 88), rgb(255, 156, 70)
-- Wisps and their shots are pink and dark-rimmed: cyan is only for what Wick picks up
local WISP_RIM, WISP, WISP_TAIL = rgb(58, 16, 50), rgb(214, 74, 160), rgb(150, 40, 120)
local WISP_EYE, WISP_PUPIL = rgb(255, 236, 120), rgb(40, 6, 30)
local SHOT_RIM, SHOT_HOT, SHOT_CORE = rgb(255, 64, 136), rgb(255, 64, 136, 120), rgb(46, 6, 30)
local WARDEN, WARDEN_RIM, CROWN = rgb(48, 28, 70), rgb(150, 92, 206), rgb(196, 130, 255)
local BURN = rgb(255, 200, 140)

local function draw_foe(cv, e)
    local x, y = SX0 + e.x * SS, SY0 + e.y * SS
    local r = e.r * SS
    local k = e.k
    local fl = e.flash > 0
    local ex, ey = e.ux * r * 0.12, e.uy * r * 0.12
    if e.burn then
        cv:circle(x, y, r, U.alpha(BURN, floor(255 * U.clamp(e.burn, 0, 1))))
        return
    end
    if k == "murk" then
        local wob = sin(clock * 7 + e.ph) * 0.1
        local w, h = r * (1 + wob), r * (1 - wob)
        cv:rect(x - w, y - h, w * 2, h * 2, fl and WHITE or MURK, h)
        cv:circle(x - r * 0.36 + ex, y - r * 0.18 + ey, r * 0.2, MURK_EYE)
        cv:circle(x + r * 0.36 + ex, y - r * 0.18 + ey, r * 0.2, MURK_EYE)
    elseif k == "flit" then
        local flap = sin(clock * 22 + e.ph) * r * 0.9
        local wc = fl and WHITE or FLIT_WING
        cv:tri(x - r * 0.4, y, x - r * 2.2, y - flap, x - r * 1.2, y + r * 0.5, wc)
        cv:tri(x + r * 0.4, y, x + r * 2.2, y - flap, x + r * 1.2, y + r * 0.5, wc)
        cv:circle(x, y, r, fl and WHITE or FLIT)
        cv:rect(x - r * 0.5 + ex, y - r * 0.3 + ey, r, r * 0.3, FLIT_EYE, r * 0.15)
    elseif k == "husk" then
        cv:circle(x, y + r * 0.8, r * 0.9, SHADOW)
        cv:rect(x - r * 0.9, y - r, r * 1.8, r * 2, fl and WHITE or HUSK_D, r * 0.5)
        cv:rect(x - r * 0.9, y - r, r * 1.8, r * 1.6, fl and WHITE or HUSK, r * 0.5)
        cv:rect(x - r * 0.8, y - r * 1.05, r * 1.6, r * 0.45, HUSK_MOSS, r * 0.22)
        cv:rect(x - r * 0.5 + ex, y - r * 0.25 + ey, r, r * 0.22, HUSK_EYE, r * 0.1)
    elseif k == "wisp" then
        -- a flame-shaped ghost: its tail streams away from Wick, one angry eye on him
        local sway = sin(clock * 7 + e.ph) * 0.35
        local tx, ty = -e.ux - e.uy * sway, -e.uy + e.ux * sway
        cv:tri(x - e.uy * r * 0.85, y + e.ux * r * 0.85, x + e.uy * r * 0.85, y - e.ux * r * 0.85,
            x + tx * r * 2.3, y + ty * r * 2.3, fl and WHITE or WISP_TAIL)
        cv:circle(x, y, r * 1.12, WISP_RIM)
        cv:circle(x, y, r, fl and WHITE or WISP)
        local cx, cy = x + ex * 1.6, y + ey * 1.6
        cv:circle(cx, cy, r * 0.42, WISP_EYE)
        cv:circle(cx + e.ux * r * 0.14, cy + e.uy * r * 0.14, r * 0.2, WISP_PUPIL)
        cv:line(cx - r * 0.5, cy - r * 0.62, cx + r * 0.5, cy - r * 0.3, max(1.5, r * 0.16), WISP_RIM)
    else
        cv:circle(x, y + r * 0.85, r * 0.9, SHADOW)
        local spin = clock * 0.8 + e.ph
        for i = 0, 4 do
            local a = spin + i * pi * 0.4
            local c, s = cos(a), sin(a)
            cv:tri(x + cos(a - 0.3) * r * 0.85, y + sin(a - 0.3) * r * 0.85, x + cos(a + 0.3) * r * 0.85,
                y + sin(a + 0.3) * r * 0.85, x + c * r * 1.45, y + s * r * 1.45, CROWN)
        end
        cv:circle(x, y, r * 1.04, WARDEN_RIM)
        cv:circle(x, y, r, fl and WHITE or WARDEN)
        cv:circle(x - r * 0.34 + ex * 1.5, y - r * 0.1 + ey * 1.5, r * 0.16, MURK_EYE)
        cv:circle(x + r * 0.34 + ex * 1.5, y - r * 0.1 + ey * 1.5, r * 0.16, MURK_EYE)
        cv:rect(x - r * 0.3 + ex, y + r * 0.3 + ey, r * 0.6, r * 0.12, CROWN, r * 0.06)
    end
end

-- Wick at (x, feet) on the canvas, k px a unit.
local function draw_wick(cv, x, y, k, face, walk, hurt_t, a, flame_h)
    a = a or 255
    local bob = abs(sin(walk * 11)) * 2.5 * k
    local lean = sin(walk * 11) * 1.2 * k
    y = y - bob
    local body = hurt_t > 0 and U.mix(WAX, HP_RED, 0.55) or WAX
    cv:rect(x - 11 * k, y + bob - 2 * k, 22 * k, 6 * k, U.alpha(BLACK, floor(a * 0.3)), 3 * k)
    -- glow around the flame
    local fl = 1 + sin(clock * 13) * 0.06 + sin(clock * 7.3) * 0.05
    local top = y - 26 * k
    cv:circle(x + lean, top - 8 * k, 22 * k * fl, U.alpha(FLAME, floor(a * 0.16)))
    -- the candle
    cv:rect(x - 10 * k, top, 20 * k, 26 * k, U.alpha(U.mix(body, WAX_DARK, 0.6), a), 7 * k)
    cv:rect(x - 10 * k, top, 17 * k, 24 * k, U.alpha(body, a), 7 * k)
    cv:circle(x + 6 * k, top + 6 * k, 3 * k, U.alpha(body, a))
    -- the face
    local fx = face * 2.5 * k
    local blink = (clock % 3.7) < 0.12
    if blink then
        cv:rect(x - 6 * k + fx, top + 11 * k, 4 * k, 1.6 * k, U.alpha(INK, a), 0.8 * k)
        cv:rect(x + 2 * k + fx, top + 11 * k, 4 * k, 1.6 * k, U.alpha(INK, a), 0.8 * k)
    else
        cv:circle(x - 4 * k + fx, top + 11 * k, 2.2 * k, U.alpha(INK, a))
        cv:circle(x + 4 * k + fx, top + 11 * k, 2.2 * k, U.alpha(INK, a))
    end
    cv:circle(x - 7 * k + fx, top + 15 * k, 2 * k, U.alpha(rgb(255, 140, 140), floor(a * 0.5)))
    cv:circle(x + 7 * k + fx, top + 15 * k, 2 * k, U.alpha(rgb(255, 140, 140), floor(a * 0.5)))
    -- the wick and the flame, leaning against the walk
    local fh = (flame_h or 1) * fl
    local tx = x + lean - face * 1.5 * k
    cv:rect(x - 1 * k, top - 4 * k, 2 * k, 5 * k, U.alpha(INK, a), 1)
    cv:circle(x, top - 8 * k, 5.5 * k * fh, U.alpha(FLAME, a))
    cv:tri(x - 5.3 * k * fh, top - 9 * k, x + 5.3 * k * fh, top - 9 * k, tx, top - 22 * k * fh, U.alpha(FLAME, a))
    cv:circle(x, top - 7.5 * k, 2.8 * k * fh, U.alpha(FLAME_CORE, a))
end

local function draw_world(cv)
    local P = G
    local w, h = V.w, V.h
    local t = G.t
    -- the light around Wick
    local hx, hy = SX0 + P.px * SS, SY0 + P.py * SS
    cv:circle(hx, hy - 10 * SS, 230 * SS, rgb(255, 170, 80, 10))
    cv:circle(hx, hy - 10 * SS, 150 * SS, rgb(255, 170, 80, 14))
    cv:circle(hx, hy - 10 * SS, 85 * SS, rgb(255, 190, 110, 18))
    -- the halo
    if lv("halo") > 0 and not G.dawn then
        local l, aw = lv("halo"), G.aw.halo
        local R = (52 + 9 * (l - 1)) * G.st.area * (aw and 1.3 or 1) * SS
        local pa = G.halo_pulse / 0.25
        local col = aw and rgb(255, 220, 120) or rgb(255, 232, 140)
        cv:circle(hx, hy, R, U.alpha(col, floor(18 + 26 * pa)))
        cv:ring(hx, hy, R - 2 * SS, R, 0, 360, U.alpha(col, floor(90 + 100 * pa)))
    end
    -- motes and things on the ground
    local xmin, xmax, ymin, ymax = -20, w + 20, -20, h + 20
    local MO = G.motes
    local m1, m2, m3 = MOTE_COL[1], MOTE_COL[2], MOTE_COL[3]
    for i = 1, #MO do
        local m = MO[i]
        local x, y = SX0 + m.x * SS, SY0 + m.y * SS
        if x > xmin and x < xmax and y > ymin and y < ymax then
            local v = m.v
            if v < 5 then
                cv:circle(x, y, 3.4 * SS, m1)
            else
                local r = (v < 25 and 5 or 7) * SS
                local c = v < 25 and m2 or m3
                cv:tri(x - r, y, x + r, y, x, y - r * 1.5, c)
                cv:tri(x - r, y, x + r, y, x, y + r * 1.2, U.mix(c, BLACK, 0.2))
            end
        end
    end
    for _, it in ipairs(G.items) do
        local x, y = SX0 + it.x * SS, SY0 + it.y * SS
        if x > xmin - 40 and x < xmax + 40 and y > ymin - 40 and y < ymax + 40 then
            local bob = sin(clock * 3 + it.ph) * 2 * SS
            if it.k == "ember" then
                draw_icon(cv, "ember", x, y - 8 * SS + bob, 16 * SS, EMBER)
            elseif it.k == "cake" then
                cv:rect(x - 9 * SS, y - 8 * SS + bob, 18 * SS, 12 * SS, rgb(230, 170, 90), 4 * SS)
                cv:rect(x - 9 * SS, y - 9 * SS + bob, 18 * SS, 5 * SS, rgb(255, 236, 200), 2.5 * SS)
                cv:circle(x, y - 12 * SS + bob, 2.5 * SS, HP_RED)
            elseif it.k == "stone" then
                cv:circle(x, y - 8 * SS + bob, 14 * SS, rgb(140, 200, 255, 60))
                cv:tri(x - 7 * SS, y - 8 * SS + bob, x + 7 * SS, y - 8 * SS + bob, x, y - 19 * SS + bob, rgb(180, 220, 255))
                cv:tri(x - 7 * SS, y - 8 * SS + bob, x + 7 * SS, y - 8 * SS + bob, x, y + 2 * SS + bob, rgb(120, 170, 240))
            elseif it.k == "chest" then
                local g = 0.6 + 0.4 * sin(clock * 4)
                cv:circle(x, y - 10 * SS, 34 * SS, U.alpha(GOLD, floor(40 * g)))
                cv:rect(x - 16 * SS, y - 20 * SS, 32 * SS, 22 * SS, rgb(132, 78, 44), 4 * SS)
                cv:rect(x - 17 * SS, y - 24 * SS, 34 * SS, 10 * SS, rgb(168, 100, 56), 4 * SS)
                cv:rect(x - 3 * SS, y - 20 * SS, 6 * SS, 22 * SS, GOLD, 1)
                cv:rect(x - 4 * SS, y - 14 * SS, 8 * SS, 7 * SS, rgb(255, 236, 160), 2 * SS)
            end
        end
    end
    -- the foes, Wardens last
    local FO = G.foes
    local m = 40 * SS
    local boss = nil
    for i = 1, #FO do
        local e = FO[i]
        if e.k == "warden" then
            boss = boss or {}
            boss[#boss + 1] = e
        else
            local x, y = SX0 + e.x * SS, SY0 + e.y * SS
            if x > -m and x < w + m and y > -m and y < h + m then draw_foe(cv, e) end
        end
    end
    if boss then for _, e in ipairs(boss) do draw_foe(cv, e) end end
    -- the Wisps' orbs
    for _, o in ipairs(G.orbs) do
        local x, y = SX0 + o.x * SS, SY0 + o.y * SS
        -- a spiked dark ball with a hot edge and a trail: it hurts
        local sp = (o.vx * o.vx + o.vy * o.vy) ^ 0.5 + 0.01
        local dx, dy = o.vx / sp, o.vy / sp
        cv:line(x, y, x - dx * 26 * SS, y - dy * 26 * SS, max(2, 7 * SS), SHOT_HOT)
        local spin = clock * 6
        for i = 0, 3 do
            local a = spin + i * pi * 0.5
            local c, sn = cos(a), sin(a)
            cv:tri(x + cos(a - 0.5) * 7 * SS, y + sin(a - 0.5) * 7 * SS, x + cos(a + 0.5) * 7 * SS,
                y + sin(a + 0.5) * 7 * SS, x + c * 14 * SS, y + sn * 14 * SS, SHOT_RIM)
        end
        cv:circle(x, y, 9 * SS, SHOT_RIM)
        cv:circle(x, y, 5.5 * SS, SHOT_CORE)
    end
    -- bolts
    local sc = WEAPONS.sparks.col
    for _, s in ipairs(G.shots) do
        local x, y = SX0 + s.x * SS, SY0 + s.y * SS
        cv:line(x, y, x - s.vx * 0.03 * SS, y - s.vy * 0.03 * SS, max(1.5, 3 * SS), U.alpha(sc, 140))
        cv:circle(x, y, 4 * SS, FLAME_CORE)
    end
    -- Wick
    local face = G.dx < -0.2 and -1 or (G.dx > 0.2 and 1 or 0)
    local wa = 255
    if G.dying then wa = floor(255 * U.clamp(1 - G.dying / 1.4, 0, 1))
    elseif G.ifr > 0 and (clock * 20) % 2 < 1 then wa = 150 end
    draw_wick(cv, hx, hy, SS * 1.3, face, G.walk, G.hurt_t, wa, G.dying and max(0.1, 1 - G.dying) or 1)
    -- health under Wick
    if not G.dying then
        local bw = 34 * SS
        cv:rect(hx - bw / 2, hy + 6 * SS, bw, 4 * SS, rgb(40, 20, 30, 200), 2 * SS)
        cv:rect(hx - bw / 2, hy + 6 * SS, bw * U.clamp(G.hp / G.st.maxhp, 0, 1), 4 * SS, HP_RED, 2 * SS)
    end
    -- moths
    if lv("moths") > 0 and not G.dying and not G.dawn then
        local n, R, _, _, mr = moths_spec()
        local mc = G.aw.moths and rgb(200, 220, 255) or WEAPONS.moths.col
        for i = 0, n - 1 do
            local a = G.moth_a + i * pi * 2 / n
            local x, y = hx + cos(a) * R * SS, hy + (sin(a) * R - 8) * SS
            local flap = sin(clock * 30 + i) * mr * 0.6 * SS
            cv:circle(x, y, mr * 1.6 * SS, U.alpha(mc, 40))
            cv:tri(x, y, x - mr * SS, y - flap, x - mr * 0.8 * SS, y + mr * 0.6 * SS, mc)
            cv:tri(x, y, x + mr * SS, y - flap, x + mr * 0.8 * SS, y + mr * 0.6 * SS, mc)
            cv:circle(x, y, mr * 0.32 * SS, FLAME_CORE)
        end
    end
    -- swings and strikes
    for _, f in ipairs(G.fxs) do
        local a = U.clamp(f.t / 0.22, 0, 1)
        if f.k == "sweep" then
            local R = f.R * SS
            local col = U.alpha(G.aw.sweep and rgb(255, 210, 150) or WEAPONS.sweep.col, floor(200 * a))
            if f.full then
                cv:ring(hx, hy - 6 * SS, R * 0.55, R, 0, 360, U.alpha(col, floor(120 * a)))
            else
                local deg = f.a * 180 / pi
                local sw = (1 - a) * 40
                cv:ring(hx, hy - 6 * SS, R * 0.55, R, deg - 52 + sw, deg + 52 + sw, col)
                if f.back then cv:ring(hx, hy - 6 * SS, R * 0.55, R, deg + 128 + sw, deg + 232 + sw, col) end
            end
        else
            local x, y = SX0 + f.x * SS, SY0 + f.y * SS
            local ba = floor(255 * U.clamp(f.t / 0.3, 0, 1))
            local bc = WEAPONS.bell.col
            cv:line(x, y - 300 * SS, x, y, max(2, 5 * SS * a + 1), U.alpha(WHITE, ba))
            cv:circle(x, y, f.R * SS * (1.2 - a * 0.2), U.alpha(bc, floor(ba * 0.45)))
            for _, c in ipairs(f.chain) do
                cv:line(SX0 + c[1] * SS, SY0 + c[2] * SS, SX0 + c[3] * SS, SY0 + c[4] * SS, max(1.5, 3 * SS), U.alpha(bc, ba))
            end
        end
    end
    -- sparks of the fallen; numbers
    local PA = G.parts
    for i = 1, #PA do
        local p = PA[i]
        local k = p.life / p.max
        cv:circle(SX0 + p.x * SS, SY0 + p.y * SS, p.s * SS * (0.3 + 0.7 * k), U.alpha(p.col, floor(255 * min(1, k * 1.5))))
    end
    for i = 1, MAX_NUMS do
        local n = G.nums[i]
        if n then
            local a = floor(255 * U.clamp(n.life * 3, 0, 1))
            cv:text(SX0 + n.x * SS, SY0 + n.y * SS, n.n, "mini", U.alpha(n.col or WHITE, a), "center")
        end
    end
    -- the edges darker
    cv:gradient(0, 0, w, h * 0.22, rgb(0, 0, 0, 110), rgb(0, 0, 0, 0))
    cv:gradient(0, h * 0.78, w, h * 0.22, rgb(0, 0, 0, 0), rgb(0, 0, 0, 110))
    -- dawn's light
    if G.dawn then
        cv:rect(0, 0, w, h, U.alpha(rgb(255, 210, 160), floor(120 * U.clamp(G.dawn / 3, 0, 1))), 0)
    end
end

---------------------------------------------------------------------------------------------
-- Drawing: the menus, in a design box (BW x BH, u px a unit, centred)

local function BX(x) return V.bx + x * V.u end
local function BY(y) return V.by + y * V.u end
local function BL(n) return n * V.u end

local function button(cv, inp, label, cx, y, w, h, primary, enabled)
    local x = cx - w / 2
    local over = U.inside(inp, BX(x), BY(y), BL(w), BL(h)) and enabled ~= false
    if primary then
        cv:rect(BX(x), BY(y) + BL(5), BL(w), BL(h), EMBER_DARK, BL(h) / 2)
        local col = enabled == false and rgb(120, 100, 100) or (over and U.mix(EMBER, WHITE, 0.15) or EMBER)
        cv:rect(BX(x), BY(y) + (over and BL(2) or 0), BL(w), BL(h), col, BL(h) / 2)
        cv:rect(BX(x + 18), BY(y) + BL(6) + (over and BL(2) or 0), BL(w - 36), BL(5), U.alpha(WHITE, 80), BL(2.5))
        cv:text(BX(cx), BY(y + h / 2) - 10 + (over and BL(2) or 0), label, TS("medium"), WHITE, "center")
    else
        cv:rect(BX(x), BY(y), BL(w), BL(h), U.alpha(WHITE, over and 60 or 30), BL(h) / 2)
        cv:text(BX(cx), BY(y + h / 2) - 9, label, TS("small"), U.alpha(WHITE, enabled == false and 110 or 255), "center")
    end
    if over then cv:claim() end
    return over and inp.mouse_clicked
end

local function card(cv, x, y, w, h, col)
    cv:rect(BX(x), BY(y) + BL(4), BL(w), BL(h), rgb(0, 0, 0, 70), BL(18))
    cv:rect(BX(x), BY(y), BL(w), BL(h), col or rgb(30, 24, 56, 225), BL(18))
end

-- A rounded box with a border (cv:rect_lines has square corners).
local function framed(cv, x, y, w, h, fill, border, r, t)
    t = t or max(1, BL(1.5))
    cv:rect(BX(x), BY(y), BL(w), BL(h), border, BL(r))
    cv:rect(BX(x) + t, BY(y) + t, BL(w) - 2 * t, BL(h) - 2 * t, fill, max(0, BL(r) - t))
end

local function overlay(cv, a)
    cv:rect(0, 0, V.w, V.h, rgb(10, 8, 26, a or 170), 0)
end

local function draw_board_list(cv, x, y, w, rows, lh)
    local list = S.doc.best
    local dim = U.alpha(WHITE, 160)
    if #list == 0 then
        cv:text(x, y, "No nights yet: be the first", TS("small"), dim)
        return
    end
    local sm, mi = TS("small"), TS("mini")
    for i = 1, min(rows, #list) do
        local e = list[i]
        local ry = y + (i - 1) * lh
        local me = e.id == net.me()
        cv:text(x, ry, tostring(i), sm, i == 1 and GOLD or dim)
        cv:text(x + BL(26), ry, me and "You" or e.n, sm, me and GOLD or WHITE, "left", w - BL(200))
        local tl = e.t >= DAWN and "dawn" or U.fmt_clock(e.t)
        cv:text(x + w - BL(76), ry + 2, tl .. " · " .. fmt(e.f), mi, e.t >= DAWN and GOLD or dim, "right")
        cv:text(x + w, ry, fmt(e.s), sm, WHITE, "right")
    end
end

local function title_text(cv, y, text)
    local o = max(1.5, BL(2.5))
    cv:text(BX(BW / 2), BY(y) + BL(5), text, TS("display"), rgb(60, 20, 10, 160), "center")
    for _, d in ipairs({ { -o, 0 }, { o, 0 }, { 0, -o }, { 0, o } }) do
        cv:text(BX(BW / 2) + d[1], BY(y) + d[2], text, TS("display"), EMBER_DARK, "center")
    end
    cv:text(BX(BW / 2), BY(y), text, TS("display"), FLAME_CORE, "center")
end

local function ember_count(cv, x, y, n, align)
    local s = fmt(n)
    local tw = cv:measure(s, TS("small"))
    local ix = align == "center" and x - (tw + BL(20)) / 2 or x
    draw_icon(cv, "ember", ix + BL(8), y + BL(9), BL(16), EMBER)
    cv:text(ix + BL(20), y, s, TS("small"), rgb(255, 200, 150), "left")
end

-- The menu: Wick in the clearing with the night circling, Play, the start, Kindling, the board.
local function draw_menu(cv, inp)
    SS = V.u * 1.2
    SX0, SY0 = BX(BW / 2), BY(250)
    draw_ground(cv, 130)
    local cx, cy = BX(BW / 2), BY(250)
    cv:circle(cx, cy - BL(12), BL(150), rgb(255, 170, 80, 14))
    cv:circle(cx, cy - BL(12), BL(95), rgb(255, 180, 100, 20))
    -- murklings circling, just outside the light
    for i = 0, 7 do
        local a = clock * 0.35 + i * pi / 4
        local rr = BL(130 + sin(clock * 1.3 + i) * 10)
        local e = { k = i % 4 == 3 and "flit" or "murk", x = 0, y = 0, r = i % 4 == 3 and 8 or 11, flash = 0, ph = i,
            ux = -cos(a), uy = -sin(a) }
        local sx, sy = cx + cos(a) * rr, cy - BL(10) + sin(a) * rr * 0.55
        e.x, e.y = (sx - SX0) / SS, (sy - SY0) / SS
        draw_foe(cv, e)
    end
    draw_wick(cv, cx, cy + BL(18), BL(2.2), sin(clock * 0.7) > 0.6 and 1 or 0, clock * 0.25, 0, 255, 1)
    cv:gradient(0, 0, V.w, V.h * 0.3, rgb(0, 0, 0, 120), rgb(0, 0, 0, 0))
    title_text(cv, 34, "Nightwick")
    shadow_text(cv, BX(BW / 2), BY(104), "Hold the light until dawn", TS("small"), rgb(255, 226, 190), "center")
    local go = button(cv, inp, "Play", BW / 2, 342, 200, 54, true)
    -- what to start with
    cv:text(BX(BW / 2), BY(414), "Start with", TS("mini"), U.alpha(WHITE, 150), "center")
    local chip = 64
    local x0 = BW / 2 - (#W_ORDER * chip + (#W_ORDER - 1) * 10) / 2
    local pick
    for i, id in ipairs(W_ORDER) do
        local x = x0 + (i - 1) * (chip + 10)
        local open = meta.u[id]
        local sel = meta.start == id
        local over = U.inside(inp, BX(x), BY(436), BL(chip), BL(56))
        if sel then
            framed(cv, x, 436, chip, 56, rgb(110, 56, 40), EMBER, 14, max(1.5, BL(2)))
        else
            cv:rect(BX(x), BY(436), BL(chip), BL(56), U.alpha(WHITE, over and 40 or 20), BL(14))
        end
        if open then
            draw_icon(cv, id, BX(x + chip / 2), BY(458), BL(28))
        else
            if cv.path then cv:path(LOCK_D, floor(BX(x + chip / 2 - 10)), floor(BY(448)), floor(BL(20)), U.alpha(WHITE, 90))
            else cv:circle(BX(x + chip / 2), BY(458), BL(8), U.alpha(WHITE, 90)) end
        end
        cv:text(BX(x + chip / 2), BY(474), WEAPONS[id].name, TS("tiny"), U.alpha(WHITE, open and 200 or 90), "center")
        if over then
            cv:claim()
            if inp.mouse_clicked then pick = id end
        end
    end
    if pick then
        if meta.u[pick] then
            meta.start = pick
            save_meta()
            F.at(0, 880, 60, "triangle", 0.06)
        else
            hint_t = clock
        end
    end
    local hint = (clock - hint_t < 2.5) and "Take a weapon to its top level to start with it" or
        (best.s > 0 and ("Your best  " .. fmt(best.s) .. "  ·  " .. (best.t >= DAWN and "dawn" or U.fmt_clock(best.t))) or "")
    shadow_text(cv, BX(BW / 2), BY(502), hint, TS("mini"), rgb(255, 226, 190), "center")
    local shop = button(cv, inp, "Kindling", BW / 2 - 70, 530, 140, 40, false)
    ember_count(cv, BX(BW / 2 + 10), BY(540), meta.e, "left")
    if V.h >= BL(BH) + 4 or V.u >= 0.75 then
        card(cv, 30, 584, BW - 60, 50 + 0)
        draw_board_list(cv, BX(50), BY(598), BL(BW - 100), 1, BL(24))
    end
    return go, shop
end

local function draw_shop(cv, inp)
    local bg = night_colors(300)
    cv:rect(0, 0, V.w, V.h, bg, 0)
    title_text(cv, 18, "Kindling")
    shadow_text(cv, BX(BW / 2), BY(86), "Kept for every night after", TS("small"), rgb(255, 226, 190), "center")
    ember_count(cv, BX(BW / 2), BY(114), meta.e, "center")
    local y = 148
    local bought
    for _, p in ipairs(PERKS) do
        local r = rank(p.id)
        local cost = p.cost * (r + 1)
        local maxed = r >= p.max
        card(cv, 20, y, BW - 40, 58, rgb(34, 28, 62, 230))
        draw_icon(cv, p.id, BX(52), BY(y + 29), BL(28))
        cv:text(BX(80), BY(y + 9), p.name, TS("small"), WHITE, "left", BL(200))
        cv:text(BX(80), BY(y + 31), p.what, TS("mini"), U.alpha(WHITE, 160), "left", BL(190))
        for i = 1, p.max do
            cv:circle(BX(80 + 196 + (i - 1) * 12), BY(y + 19), BL(4), i <= r and EMBER or U.alpha(WHITE, 40))
        end
        local bx, bw = BW - 40 - 96, 96
        if maxed then
            cv:text(BX(bx + bw / 2), BY(y + 19), "Full", TS("small"), GOLD, "center")
        else
            local can = meta.e >= cost
            local over = can and U.inside(inp, BX(bx), BY(y + 12), BL(bw), BL(34))
            cv:rect(BX(bx), BY(y + 12), BL(bw), BL(34), can and (over and U.mix(EMBER, WHITE, 0.15) or EMBER) or U.alpha(WHITE, 24), BL(17))
            local s = fmt(cost)
            local tw = cv:measure(s, TS("small"))
            local ix = BX(bx + bw / 2) - (tw + BL(18)) / 2
            draw_icon(cv, "ember", ix + BL(7), BY(y + 29), BL(14), can and WHITE or EMBER)
            cv:text(ix + BL(18), BY(y + 19), s, TS("small"), can and WHITE or U.alpha(WHITE, 120), "left")
            if over then
                cv:claim()
                if inp.mouse_clicked then bought = { p, cost } end
            end
        end
        y = y + 64
    end
    if bought then
        local p, cost = bought[1], bought[2]
        meta.e = meta.e - cost
        meta.r[p.id] = rank(p.id) + 1
        save_meta()
        F.seq({ 659, 880, { 1319, 200 } }, 0.06, "triangle", 0.1)
    end
    return button(cv, inp, "Back", BW / 2, y + 12, 160, 42, true)
end

local function gift_tag(g)
    if g.k == "cake" then return "Heals 40", nil end
    if g.k == "embers" then return "+10 embers", nil end
    local l = lv(g.id)
    if l == 0 then return "New!", GOLD end
    return "Level " .. (l + 1), nil
end

local function gift_text(g)
    if g.k == "cake" then return "A warm treat" end
    if g.k == "embers" then return "Kept after tonight" end
    local l = lv(g.id)
    if g.k == "w" then
        local W = WEAPONS[g.id]
        if l == 0 then return W.what end
        local s = W.up[l + 1]
        if l + 1 == W.max and not G.aw[g.id] then
            s = s .. (lv(W.pair) > 0 and " · ready to awaken" or (" · awakens with " .. CHARMS[W.pair].name))
        end
        return s
    end
    local C = CHARMS[g.id]
    local w = PAIRED[g.id]
    if l == 0 and w and lv(w) > 0 then return C.what .. " · pairs with " .. WEAPONS[w].name end
    return C.what
end

local function draw_choice(cv, inp)
    overlay(cv, 175)
    G.choice_t = G.choice_t or 0
    shadow_text(cv, BX(BW / 2), BY(70), "Level " .. G.lvl .. "!", TS("title"), GOLD, "center")
    shadow_text(cv, BX(BW / 2), BY(124), "Choose a gift", TS("small"), WHITE, "center")
    local picked
    for i, g in ipairs(G.choice) do
        local y = 160 + (i - 1) * 108
        local x, w, h = 24, BW - 48, 96
        local over = U.inside(inp, BX(x), BY(y), BL(w), BL(h))
        local col = g.id and icon_col(g.id) or GOLD
        cv:rect(BX(x), BY(y) + BL(4), BL(w), BL(h), rgb(0, 0, 0, 70), BL(18))
        framed(cv, x, y, w, h, over and rgb(56, 44, 92) or rgb(36, 28, 66), U.mix(rgb(36, 28, 66), col, over and 0.9 or 0.45), 18)
        cv:circle(BX(x + 50), BY(y + h / 2), BL(30), U.alpha(col, 40))
        draw_icon(cv, g.id or (g.k == "cake" and "heart" or "ember"), BX(x + 50), BY(y + h / 2), BL(34), col)
        cv:text(BX(x + 96), BY(y + 16), gift_name(g), TS("medium"), WHITE, "left", BL(w - 190))
        local tag, tcol = gift_tag(g)
        cv:text(BX(x + w - 18), BY(y + 19), tag, TS("small"), tcol or U.alpha(WHITE, 170), "right")
        cv:text(BX(x + 96), BY(y + 52), gift_text(g), TS("mini"), U.alpha(WHITE, 190), "left", BL(w - 112))
        cv:text(BX(x + 12), BY(y + 8), tostring(i), TS("tiny"), U.alpha(WHITE, 90), "left")
        if over then
            cv:claim()
            if inp.mouse_clicked then picked = i end
        end
    end
    -- what you carry
    local y = 160 + #G.choice * 108 + 6
    local x = BW / 2 - (#G.wl + #G.cl) * 19 + 2
    for _, id in ipairs(G.wl) do
        draw_icon(cv, id, BX(x + 16), BY(y + 16), BL(22))
        x = x + 38
    end
    for _, id in ipairs(G.cl) do
        draw_icon(cv, id, BX(x + 16), BY(y + 16), BL(22))
        x = x + 38
    end
    return picked
end

local function draw_chest(cv, inp)
    overlay(cv, 175)
    local ch = G.chest
    shadow_text(cv, BX(BW / 2), BY(96), ch.awoke and "Awakened!" or "A Warden's chest", TS("title"), GOLD, "center")
    local y = 180
    for _, l in ipairs(ch.lines) do
        card(cv, 34, y, BW - 68, 70, rgb(40, 30, 70, 235))
        draw_icon(cv, l.id, BX(76), BY(y + 35), BL(32))
        cv:text(BX(112), BY(y + 14), l.text, TS("small"), WHITE, "left", BL(BW - 160))
        if l.sub ~= "" then cv:text(BX(112), BY(y + 40), l.sub, TS("mini"), U.alpha(WHITE, 170), "left", BL(BW - 160)) end
        y = y + 80
    end
    local go = ch.t > 0.6 and button(cv, inp, "Go on", BW / 2, y + 20, 180, 50, true)
    return go
end

local function draw_over(cv, inp)
    overlay(cv, 165)
    local r = G.result
    local s = score_now()
    shadow_text(cv, BX(BW / 2), BY(40), G.won and "Dawn broke!" or "The night took you", TS("title"),
        G.won and GOLD or WHITE, "center")
    shadow_text(cv, BX(BW / 2), BY(96), fmt(s), TS("display"), GOLD, "center")
    local secs = floor(min(G.t, DAWN))
    local sub = U.fmt_clock(secs) .. "  ·  " .. fmt(G.kills) .. " felled  ·  level " .. G.lvl
    shadow_text(cv, BX(BW / 2), BY(166), sub, TS("small"), U.alpha(WHITE, 210), "center")
    ember_count(cv, BX(BW / 2), BY(196), r and r.earned or 0, "center")
    if r and r.new_best then
        cv:rect(BX(BW / 2 - 60), BY(226), BL(120), BL(26), GOLD, BL(13))
        cv:text(BX(BW / 2), BY(229), "New best!", TS("small"), rgb(60, 30, 10), "center")
    end
    card(cv, 30, 264, BW - 60, 190)
    cv:text(BX(50), BY(278), "Community best", TS("mini"), U.alpha(WHITE, 150))
    draw_board_list(cv, BX(50), BY(302), BL(BW - 100), 6, BL(24))
    local again = button(cv, inp, "Play again", BW / 2, 478, 220, 54, true)
    local menu = button(cv, inp, "Menu", BW / 2, 548, 140, 40, false)
    return again, menu
end

local function draw_hud(cv, inp)
    local w = V.w
    -- the level bar
    local need_now = need(G.lvl)
    cv:rect(0, 0, w, 8, rgb(10, 10, 30, 200), 0)
    cv:rect(0, 0, w * U.clamp(G.xp / need_now, 0, 1), 8, XP_COL, 0)
    shadow_text(cv, w - 14, 14, "Lv " .. G.lvl, "small", WHITE, "right")
    -- the time
    local left = DAWN - G.t
    shadow_text(cv, w / 2, 14, U.fmt_clock(min(G.t, DAWN)), "large", WHITE, "center")
    if left > 0 and left < 60 then
        shadow_text(cv, w / 2, 46, "Dawn in " .. math.ceil(left) .. " s", "mini", GOLD, "center")
    end
    -- felled, embers, what you carry
    shadow_text(cv, 14, 14, fmt(G.kills) .. " felled", "small", WHITE, "left")
    local ex = 14 + cv:measure(fmt(G.kills) .. " felled", "small") + 16
    draw_icon(cv, "ember", ex + 7, 24, 14, EMBER)
    shadow_text(cv, ex + 18, 14, tostring(G.embers), "small", rgb(255, 200, 150), "left")
    local x = 14
    for _, id in ipairs(G.wl) do
        cv:rect(x, 40, 30, 30, G.aw[id] and U.alpha(GOLD, 70) or rgb(0, 0, 0, 90), 8)
        draw_icon(cv, id, x + 15, 55, 20)
        cv:text(x + 28, 58, tostring(lv(id)), "tiny", WHITE, "right")
        x = x + 34
    end
    x = 14
    for _, id in ipairs(G.cl) do
        cv:rect(x, 74, 24, 24, rgb(0, 0, 0, 80), 7)
        draw_icon(cv, id, x + 12, 86, 16)
        x = x + 28
    end
    -- the Wardens' health
    local by = 64
    for _, e in ipairs(G.foes) do
        if e.k == "warden" and not e.burn then
            local bw = min(320, w - 40)
            cv:rect(w / 2 - bw / 2, by, bw, 8, rgb(20, 10, 30, 200), 4)
            cv:rect(w / 2 - bw / 2, by, bw * U.clamp(e.hp / e.max, 0, 1), 8, CROWN, 4)
            by = by + 12
        end
    end
    -- pause
    local bx, byy = w - 30, 52
    local over = (inp.pointer == "mouse" or inp.mouse_down) and U.inside(inp, bx - 20, byy - 20, 40, 40)
    cv:circle(bx, byy, 17, rgb(0, 0, 0, over and 90 or 50))
    cv:icon(G.paused and "play" or "pause", floor(bx - 10), floor(byy - 10), 20, WHITE)
    if over then cv:claim() end
    -- the stick under the finger
    if stick then
        cv:circle(stick.x, stick.y, 46, rgb(255, 255, 255, 26))
        cv:ring(stick.x, stick.y, 44, 46, 0, 360, rgb(255, 255, 255, 70))
        cv:circle(stick.kx, stick.ky, 20, rgb(255, 220, 170, 120))
    end
    return over and inp.mouse_clicked
end

local function draw_play(cv, inp)
    local shx, shy = 0, 0
    if G.shake > 0 and not hooks.frozen then
        local a = G.shake * 14
        shx, shy = (random() - 0.5) * a, (random() - 0.5) * a
    end
    SS = V.s
    SX0 = V.w / 2 - G.px * SS + shx
    SY0 = V.h / 2 - (G.py - 10) * SS + shy
    G.view_hw, G.view_hh = V.w / 2 / SS, V.h / 2 / SS
    G.spawn_r = sqrt(G.view_hw * G.view_hw + G.view_hh * G.view_hh) + 40
    draw_ground(cv, G.t)
    draw_world(cv)
    if mode == "over" then
        local again, menu = draw_over(cv, inp)
        if again then new_game() elseif menu then
            mode = "menu"
            G = nil
        end
        return
    end
    local pause_hit = draw_hud(cv, inp)
    if G.banner and not G.paused and not G.choice then
        local b = G.banner
        local a = floor(255 * U.clamp(min(b.t, 2.6 - b.t) * 3, 0, 1))
        shadow_text(cv, V.w / 2, V.h * 0.24, b.title, "title", b.col, "center", a)
        if b.sub ~= "" then shadow_text(cv, V.w / 2, V.h * 0.24 + 50, b.sub, "small", WHITE, "center", floor(a * 0.8)) end
    end
    if G.choice then
        local i = draw_choice(cv, inp)
        if i then choose(i) end
        return
    end
    if G.chest then
        if draw_chest(cv, inp) then G.chest = nil end
        return
    end
    if G.paused then
        overlay(cv, 150)
        shadow_text(cv, BX(BW / 2), BY(200), "Paused", TS("title"), WHITE, "center")
        if button(cv, inp, "Resume", BW / 2, 270, 200, 52, true) then G.paused = false end
        if button(cv, inp, "Give up", BW / 2, 340, 160, 40, false) then
            G.paused = false
            G.hp = 0
            G.dying = 1.2
        end
    end
    if pause_hit then G.paused = not G.paused end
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
            best = { s = U.int_or(v.s, 0, 1 << 40, 0), t = U.int_or(v.t, 0, 1 << 20, 0), f = U.int_or(v.f, 0, 1 << 30, 0) }
        end
        ok, v = pcall(store.get, "meta")
        if ok and type(v) == "table" then
            meta.e = U.int_or(v.e, 0, 1 << 40, 0)
            if type(v.r) == "table" then
                for _, p in ipairs(PERKS) do meta.r[p.id] = U.int_or(v.r[p.id], 0, p.max, 0) end
            end
            if type(v.u) == "table" then
                for _, id in ipairs(W_ORDER) do meta.u[id] = v.u[id] == true or nil end
            end
            meta.u.sparks = true
            if type(v.start) == "string" and meta.u[v.start] then meta.start = v.start end
        end
    end
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then
        demo.install({
            state = function() return G end,
            mode = function(m) if m then mode = m end return mode end,
            new_game = new_game, step = step, effects = effects, spawn = spawn, hit = hit, kill = kill,
            hurt = hurt, offer = offer, choose = choose, take_gift = take_gift, open_chest = open_chest,
            add_mote = add_mote, burst = burst, add_num = add_num, run_event = run_event, restat = restat,
            need = need, score = score_now, hooks = hooks, input = input, meta = meta, events = EVENTS,
            weapons = WEAPONS, charms = CHARMS, perks = PERKS, foes = FOES,
            set_best = function(b) best = b end, get_best = function() return best end,
            consts = { DAWN = DAWN, MAX_FOES = MAX_FOES, MAX_MOTES = MAX_MOTES, HERO_R = HERO_R },
        })
    end
end

-- Opened again after the app suspended it: the night is where it was, paused; the board's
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

local function running()
    return G and mode == "play" and not G.paused and not G.choice and not G.chest
end

function on_tick(dt)
    dt = min(dt, 1 / 20)
    clock = clock + dt
    local seen = clock - last_ui < 0.4
    if hooks.autopause and G and mode == "play" and not G.paused and not seen then G.paused = true end
    if G and not hooks.frozen then
        if running() then step(dt) end
        if G.choice then G.choice_t = G.choice_t + dt end
        if G.chest then G.chest.t = G.chest.t + dt end
        effects(dt)
    end
    F.tick(dt)
    if running() or (G and #G.parts > 0) then app.set_tick_hz(60)
    elseif seen then app.set_tick_hz(30)
    else app.set_tick_hz(F.busy() and 40 or 10) end
    S.tick(dt)
end

local MOVE_KEYS = { { "left", -1, 0 }, { "a", -1, 0 }, { "right", 1, 0 }, { "d", 1, 0 },
                    { "up", 0, -1 }, { "w", 0, -1 }, { "down", 0, 1 }, { "s", 0, 1 } }

function on_ui(ui, w, h)
    K.begin_frame(ui)
    last_ui = clock
    local ch = max(380, floor(h - 8))
    local cv = ui.canvas(ch, { bare = true })
    local inp = cv:input()
    V.w, V.h = inp.w, ch
    V.s = U.clamp(min(inp.w, ch) / VIEW, 0.5, 2.4)
    V.u = min(inp.w / BW, ch / BH, 1.35)
    V.bx = floor((inp.w - BW * V.u) / 2)
    V.by = floor((ch - BH * V.u) / 2)
    -- walking: the keys, or the stick under a finger (or a held mouse button)
    local kx, ky = 0, 0
    for _, k in ipairs(MOVE_KEYS) do
        if cv:key_down(k[1]) then kx, ky = kx + k[2], ky + k[3] end
    end
    local play = G and mode == "play" and not G.paused and not G.choice and not G.chest
    if play and inp.mouse_down and inp.hovered then
        if not stick then
            -- not on the pause button
            if not (inp.mouse_x > inp.w - 56 and inp.mouse_y < 80) then stick = { x = inp.mouse_x, y = inp.mouse_y } end
        end
    elseif not inp.mouse_down then
        stick = nil
    end
    if not play then stick = nil end
    if stick then
        local dx, dy = inp.mouse_x - stick.x, inp.mouse_y - stick.y
        local d = sqrt(dx * dx + dy * dy)
        if d > 46 then
            -- the stick follows a finger that goes past its edge
            stick.x, stick.y = inp.mouse_x - dx / d * 46, inp.mouse_y - dy / d * 46
            dx, dy, d = dx / d * 46, dy / d * 46, 46
        end
        stick.kx, stick.ky = stick.x + dx, stick.y + dy
        if d > 6 then kx, ky = dx / 36, dy / 36 end
        cv:claim()
    end
    local km = sqrt(kx * kx + ky * ky)
    if km > 1 then kx, ky = kx / km, ky / km end
    input.x, input.y = kx, ky
    if G and mode == "play" and not G.choice and not G.chest and (cv:key_pressed("p") or cv:key_pressed("escape")) then
        G.paused = not G.paused
    end
    if G and G.choice then
        for i = 1, 3 do if cv:key_pressed(tostring(i)) then choose(i) end end
    end
    if G and G.chest and G.chest.t > 0.6 and (cv:key_pressed("space") or cv:key_pressed("enter")) then G.chest = nil end
    if (mode == "menu" or mode == "over") and (cv:key_pressed("space") or cv:key_pressed("enter")) then new_game() end
    -- draw
    cv:clip(0, 0, inp.w, ch)
    if mode == "menu" or not G then
        local go, shop = draw_menu(cv, inp)
        if go then new_game() elseif shop then mode = "shop" end
    elseif mode == "shop" then
        if draw_shop(cv, inp) then mode = "menu" end
    else
        draw_play(cv, inp)
    end
    cv:unclip()
    cv:done()
    -- the night, the menu's circling and the particles move; a paused night does not
    if not hooks.frozen and not (G and mode == "play" and G.paused and #G.parts == 0) then ui.request_frame() end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    draw_wick(cv, 22, h - 6, 0.85, 0, 0, 0, 255, 1)
    local s
    if G and mode ~= "menu" and mode ~= "shop" then
        s = U.fmt_clock(min(G.t, DAWN)) .. " · Lv " .. G.lvl .. " · " .. fmt(G.kills) .. " felled" .. (G.paused and " · paused" or "")
    else
        local top = S.doc.best[1]
        s = top and ("Best: " .. (top.id == net.me() and "You" or top.n) .. " · " .. fmt(top.s)) or "Nightwick"
    end
    cv:text(44, h * 0.5 - 9, s, "small", "text", "left", inp.w - 50)
    cv:done()
end

function on_leave() S.flush_save() end
