-- Chess: two seats at each table, and up to three tables at once.
--
-- Sit as White or Black; when a game is going, start your own at another table, and watch
-- any of them. With nobody in the other seat, play the computer (Easy, Normal or
-- Hard) and switch sides before the first move. Tap a piece, then where it goes (or drag
-- it); the board turns round for Black. Every rule is checked on every device: checks,
-- castling, en passant, promotion, and the end of the game by checkmate, stalemate,
-- resignation, an agreed draw, the fifty-move rule, a threefold repetition or too little
-- material to mate. "Play again" swaps colours. A player who leaves mid-game (or opens another
-- program) keeps the seat and carries on on coming back; after two minutes away their opponent
-- may claim the game. The computer thinks on the program's host, a
-- little each tick, so it never holds up the app.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")
local E = require("lib.engine")
local Tables = require("lib.tables")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M33 81C32 70 36 63 43.5 57.5C38 59.5 31 61 26.5 59.5C21.5 58 19 54 21.5 49.5C25 43 30.5 36.5 35.5 31C39 27 42 21 44.5 14.5L52 22C65 25 75.5 37 76 53C76.5 65 72.5 73 70 81Z", nil, false },
    { "M26.5 84H73.5C75.4 84 77 85.6 77 87.5V89.5C77 91.4 75.4 93 73.5 93H26.5C24.6 93 23 91.4 23 89.5V87.5C23 85.6 24.6 84 26.5 84Z", nil, false },
    icon = "crown",
}

local CPU = -1
local MAX_LOG = 160
local STEP = 60           -- search work per tick (about 26k instructions)
local MIN_THINK = 0.6     -- seconds the computer takes at least
local FIRST_WAIT = 2.5    -- before its first move as White: time to switch sides
local SLIDE_S = 0.18
local LEVELS = {
    { name = "Easy", depth = 1, noise = 120 },
    { name = "Normal", depth = 2, noise = 20, cap = 9000 },
    { name = "Hard", depth = 3, noise = 6, cap = 24000 },
}
local WHY = { mate = true, stalemate = true, resign = true, agreed = true, fifty = true, repetition = true,
    material = true, left = true, [""] = true }
local COLOUR = { "White", "Black" }

local START_HASH = E.hash(E.parse(E.START, 1, 15, -1, 0, 1))

---------------------------------------------------------------------------------------------
-- Document
--   board (64 characters, a1 first), side (1 White, 2 Black to move), castle, ep, half, fm,
--   n (moves played: a move names it, so a doubled tap or a stale move is refused),
--   seats { White, Black } (0 empty, -1 the computer), lvl, winner (0 playing, 1, 2, 3 draw),
--   why, lf / lt (the last move, -1 none), log (moves in notation, from ply log0),
--   reps (positions since the last capture or pawn move), offer (seat offering a draw),
--   score { White's seat, Black's seat }

local function new_doc()
    return { board = E.START, side = 1, castle = 15, ep = -1, half = 0, fm = 1, n = 0, seats = { 0, 0 }, lvl = 2,
        winner = 0, why = "", lf = -1, lt = -1, log = {}, log0 = 0, reps = { START_HASH }, offer = 0, score = { 0, 0 } }
end

local function seat_of(doc, id)
    if doc.seats[1] == id then return 1 end
    if doc.seats[2] == id then return 2 end
    return nil
end

local function pos_of(doc)
    return E.parse(doc.board, doc.side, doc.castle, doc.ep, doc.half, doc.fm)
end

local function new_game(doc)
    doc.board, doc.side, doc.castle, doc.ep, doc.half, doc.fm, doc.n = E.START, 1, 15, -1, 0, 1, 0
    doc.winner, doc.why, doc.lf, doc.lt, doc.log, doc.log0 = 0, "", -1, -1, {}, 0
    doc.reps, doc.offer = { START_HASH }, 0
end

local function swap_sides(doc)
    doc.seats[1], doc.seats[2] = doc.seats[2], doc.seats[1]
    doc.score[1], doc.score[2] = doc.score[2], doc.score[1]
end

local function win(doc, s, why)
    doc.winner = s
    doc.why = why
    if s == 1 or s == 2 then doc.score[s] = doc.score[s] + 1 end
end

local function leave_seat(doc, s)
    local other = doc.seats[3 - s]
    doc.seats[s] = 0
    if other == CPU then doc.seats[3 - s] = 0 end
    if doc.winner == 0 and doc.n > 0 then
        if other > 0 then
            win(doc, 3 - s, "left")
        else
            new_game(doc)
        end
    end
    doc.offer = 0
end

local hosts_seen = {}

local function play_move(doc, op, from)
    local m = U.int(op.m, 0, 32767)
    if not m or op.n ~= doc.n or doc.winner ~= 0 or doc.seats[1] == 0 or doc.seats[2] == 0 then return false end
    local who = doc.seats[doc.side]
    if who ~= from and not (who == CPU and op.cpu == true and hosts_seen[from]) then return false end
    local pos = pos_of(doc)
    local mv = E.find_legal(pos, m)
    if not mv then return false end
    local san = E.san(pos, mv)
    E.make(pos, mv)
    doc.board, doc.side, doc.castle, doc.ep, doc.half, doc.fm = E.board(pos), pos.side, pos.castle, pos.ep, pos.half, pos.fm
    doc.n = doc.n + 1
    doc.lf, doc.lt = mv & 63, (mv >> 6) & 63
    doc.log[#doc.log + 1] = san
    if #doc.log > MAX_LOG then
        table.remove(doc.log, 1)
        doc.log0 = doc.log0 + 1
    end
    doc.offer = 0
    local h = E.hash(pos)
    if pos.half == 0 then
        doc.reps = { h }
    else
        doc.reps[#doc.reps + 1] = h
        if #doc.reps > 101 then table.remove(doc.reps, 1) end
    end
    local seen = 0
    for _, r in ipairs(doc.reps) do if r == h then seen = seen + 1 end end
    if not E.has_legal(pos) then
        if E.in_check(pos) then win(doc, 3 - pos.side, "mate") else win(doc, 3, "stalemate") end
    elseif pos.half >= 100 then
        win(doc, 3, "fifty")
    elseif seen >= 3 then
        win(doc, 3, "repetition")
    elseif E.insufficient(pos) then
        win(doc, 3, "material")
    end
    return true
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "move" then return play_move(doc, op, from) end
    if k == "free" then
        local id = U.int(op.id, 1, 1 << 52)
        local s = id and seat_of(doc, id)
        if not hosts_seen[from] or not s then return false end
        leave_seat(doc, s)
        return true
    elseif k == "sit" then
        local s = U.int(op.s, 1, 2)
        if not s or doc.seats[s] ~= 0 or seat_of(doc, from) then return false end
        doc.seats[s] = from
        return true
    end
    local mine = seat_of(doc, from)
    if not mine then
        -- with nobody seated, anyone may set the board up again after a game
        if k == "again" and doc.winner ~= 0 and doc.seats[1] <= 0 and doc.seats[2] <= 0 then
            new_game(doc)
            return true
        end
        return false
    end
    local other = doc.seats[3 - mine]
    if k == "stand" then
        leave_seat(doc, mine)
        return true
    elseif k == "cpu" then
        if other ~= 0 then return false end
        doc.seats[3 - mine] = CPU
        doc.lvl = U.int_or(op.lvl, 1, #LEVELS, doc.lvl)
        doc.offer = 0
        return true
    elseif k == "lvl" then
        local l = U.int(op.lvl, 1, #LEVELS)
        if not l or other ~= CPU then return false end
        doc.lvl = l
        return true
    elseif k == "swap" then
        if other > 0 or (doc.n > 0 and doc.winner == 0) then return false end
        swap_sides(doc)
        if doc.winner ~= 0 then new_game(doc) end
        return true
    elseif k == "claim" then
        -- the other player left and did not come back (the page offers it after a while):
        -- their seat is freed, and a game going on is won as if they had left it
        if other <= 0 then return false end
        leave_seat(doc, 3 - mine)
        return true
    elseif k == "resign" then
        if doc.winner ~= 0 or other == 0 then return false end
        win(doc, 3 - mine, "resign")
        return true
    elseif k == "draw" then
        if doc.winner ~= 0 or other <= 0 then return false end
        if doc.offer == 3 - mine then
            win(doc, 3, "agreed")
        elseif doc.offer == 0 then
            doc.offer = mine
        else
            return false
        end
        return true
    elseif k == "again" then
        -- a game against a person is only restarted once it is over
        if doc.winner == 0 and (doc.n == 0 or other > 0) then return false end
        local finished = doc.winner ~= 0
        new_game(doc)
        if finished then swap_sides(doc) end
        return true
    elseif k == "zero" then
        doc.score = { 0, 0 }
        return true
    end
    return false
end

local SAN_CHARS = "^[a-hKQRBNO1-8x=+#%-]+$"

local function check(d)
    local out = new_doc()
    if type(d.seats) == "table" then
        for s = 1, 2 do out.seats[s] = U.int_or(d.seats[s], CPU, 1 << 52, 0) end
    end
    if type(d.score) == "table" then
        for s = 1, 2 do out.score[s] = U.int_or(d.score[s], 0, 1 << 30, 0) end
    end
    out.lvl = U.int_or(d.lvl, 1, #LEVELS, 2)
    local b = d.board
    if type(b) ~= "string" or #b ~= 64 or b:find("[^PNBRQKpnbrqk%.]") then return out end
    local _, wk = b:gsub("K", "")
    local _, bk = b:gsub("k", "")
    if wk ~= 1 or bk ~= 1 or b:sub(1, 8):find("[Pp]") or b:sub(57, 64):find("[Pp]") then return out end
    out.board = b
    out.side = U.int_or(d.side, 1, 2, 1)
    out.castle = U.int_or(d.castle, 0, 15, 0)
    out.ep = U.int_or(d.ep, -1, 63, -1)
    out.half = U.int_or(d.half, 0, 150, 0)
    out.fm = U.int_or(d.fm, 1, 100000, 1)
    out.n = U.int_or(d.n, 0, 1 << 30, 0)
    out.winner = U.int_or(d.winner, 0, 3, 0)
    out.why = (type(d.why) == "string" and WHY[d.why]) and d.why or ""
    out.lf = U.int_or(d.lf, -1, 63, -1)
    out.lt = U.int_or(d.lt, -1, 63, -1)
    out.offer = U.int_or(d.offer, 0, 2, 0)
    out.log0 = U.int_or(d.log0, 0, 1 << 30, 0)
    if type(d.log) == "table" then
        for i = 1, math.min(#d.log, MAX_LOG) do
            local s = d.log[i]
            if type(s) ~= "string" or #s > 8 or not s:find(SAN_CHARS) then break end
            out.log[i] = s
        end
    end
    out.reps = {}
    if type(d.reps) == "table" then
        for i = 1, math.min(#d.reps, 101) do
            local h = U.int(d.reps[i], 0, 0x3FFFFFFF)
            if not h then break end
            out.reps[i] = h
        end
    end
    return out
end

-- Several tables share the 4 KiB snapshot: with n open, each keeps the last 160 / n moves
-- of its list and the last 100 / n positions for repetitions (a threefold repetition
-- further back than that goes unnoticed; the fifty-move rule counts on regardless).
local function fit(doc, n)
    local keep_log, keep_reps = MAX_LOG // n, 101 // n
    while #doc.log > keep_log do
        table.remove(doc.log, 1)
        doc.log0 = doc.log0 + 1
    end
    while #doc.reps > keep_reps do table.remove(doc.reps, 1) end
end

-- a game going on: a player who leaves it keeps the seat (lib/tables.lua, "Held seats")
local function in_play(doc) return doc.winner == 0 and doc.seats[1] ~= 0 and doc.seats[2] ~= 0 end

local T = Tables.wrap({ new = new_doc, apply = apply, check = check, max = 3, fit = fit, in_play = in_play })
S.setup({ empty = T.new_doc, apply = T.apply, check = T.check })

-- The table in view, and a game op on it.
local function D() return T.view(S.doc) end
local function op(o)
    o.t = D().id
    return S.op(o)
end

---------------------------------------------------------------------------------------------
-- The computer (on the host only)

local think = nil   -- { key, st, t }

local function cpu_tick(dt)
    -- one table thinks at a time: the one it already thinks for while it is due, else the first
    local d = nil
    if net.is_host() then
        for _, g in ipairs(S.doc.tables) do
            -- not while its player is away: the game waits for them
            local who = g.seats[3 - g.side]
            if g.winner == 0 and g.seats[g.side] == CPU and who > 0 and T.present(who) then
                if not d or (think and think.id == g.id) then d = g end
            end
        end
    end
    if not d then
        think = nil
        return false
    end
    local key = d.id .. ":" .. d.n .. d.board
    if not think or think.key ~= key then
        local lv = LEVELS[d.lvl] or LEVELS[2]
        local avoid = {}
        for _, h in ipairs(d.reps) do avoid[h] = true end
        think = { key = key, id = d.id, t = 0,
            st = E.search_new(pos_of(d), { depth = lv.depth, noise = lv.noise, cap = lv.cap, avoid = avoid }) }
        return true
    end
    think.t = think.t + dt
    local st = think.st
    if not st.done then E.search_step(st, STEP) end
    if st.done and think.t >= (d.n == 0 and FIRST_WAIT or MIN_THINK) and st.best and not think.sent then
        think.sent = true
        S.op({ k = "move", m = st.best & 32767, n = d.n, cpu = true, t = d.id })
    end
    return true
end

---------------------------------------------------------------------------------------------
-- Pieces: layers of SVG path data in a 100-unit square, drawn with cv:path ("s" filled and
-- outlined, "l" a detail line, "d" a detail dot), one cached picture per piece and size.

local BASE_D = "M26.5 80H73.5C75.43 80 77 81.57 77 83.5V85.5C77 87.43 75.43 89 73.5 89H26.5C24.57 89 23 87.43 23 85.5V83.5C23 81.57 24.57 80 26.5 80Z"
local PIECE_D = {
    [E.P] = {
        { "M32 81C34 72 41 67 42.5 61H57.5C59 67 66 72 68 81Z", "s" },
        { "M39.5 55H60.5C62.43 55 64 56.57 64 58.5V58.5C64 60.43 62.43 62 60.5 62H39.5C37.57 62 36 60.43 36 58.5V58.5C36 56.57 37.57 55 39.5 55Z", "s" },
        { "M62 42C62 48.63 56.63 54 50 54C43.37 54 38 48.63 38 42C38 35.37 43.37 30 50 30C56.63 30 62 35.37 62 42Z", "s" },
        { BASE_D, "s" },
    },
    [E.N] = {
        { "M33 81C32 70 36 63 43.5 57.5C38 59.5 31 61 26.5 59.5C21.5 58 19 54 21.5 49.5C25 43 30.5 36.5 35.5 31C39 27 42 21 44.5 14.5L52 22C65 25 75.5 37 76 53C76.5 65 72.5 73 70 81Z", "s" },
        { "M51.5 27C61 31.5 68 41 69.5 54", "l" },
        { "M43.8 35C43.8 36.55 42.55 37.8 41 37.8C39.45 37.8 38.2 36.55 38.2 35C38.2 33.45 39.45 32.2 41 32.2C42.55 32.2 43.8 33.45 43.8 35Z", "d" },
        { "M27.6 52.5C27.6 53.38 26.88 54.1 26 54.1C25.12 54.1 24.4 53.38 24.4 52.5C24.4 51.62 25.12 50.9 26 50.9C26.88 50.9 27.6 51.62 27.6 52.5Z", "d" },
        { BASE_D, "s" },
    },
    [E.B] = {
        { "M33 81C37 73 42.5 69 43.5 63H56.5C57.5 69 63 73 67 81Z", "s" },
        { "M39.5 57H60.5C62.43 57 64 58.57 64 60.5V60.5C64 62.43 62.43 64 60.5 64H39.5C37.57 64 36 62.43 36 60.5V60.5C36 58.57 37.57 57 39.5 57Z", "s" },
        { "M50 23C59.5 30 66 38.5 64.8 47C63.5 54 57 57.5 50 57.5C43 57.5 36.5 54 35.2 47C34 38.5 40.5 30 50 23Z", "s" },
        { "M57 34.5L49 44.5", "l" },
        { "M54.6 19.5C54.6 22.04 52.54 24.1 50 24.1C47.46 24.1 45.4 22.04 45.4 19.5C45.4 16.96 47.46 14.9 50 14.9C52.54 14.9 54.6 16.96 54.6 19.5Z", "s" },
        { BASE_D, "s" },
    },
    [E.R] = {
        { "M34.5 78L36.5 48H63.5L65.5 78Z", "s" },
        { "M34 72H66C67.66 72 69 73.34 69 75V77C69 78.66 67.66 80 66 80H34C32.34 80 31 78.66 31 77V75C31 73.34 32.34 72 34 72Z", "s" },
        { "M29 49V25.5H38.5V32H45.2V25.5H54.8V32H61.5V25.5H71V49Z", "s" },
        { "M33 43H67", "l" },
        { BASE_D, "s" },
    },
    [E.Q] = {
        { "M34.5 78L24 38.5L36.5 55.5L37.5 31.5L46 52.5L50 27L54 52.5L62.5 31.5L63.5 55.5L76 38.5L65.5 78Z", "s" },
        { "M28.6 35C28.6 37.54 26.54 39.6 24 39.6C21.46 39.6 19.4 37.54 19.4 35C19.4 32.46 21.46 30.4 24 30.4C26.54 30.4 28.6 32.46 28.6 35Z", "s" },
        { "M42.1 28C42.1 30.54 40.04 32.6 37.5 32.6C34.96 32.6 32.9 30.54 32.9 28C32.9 25.46 34.96 23.4 37.5 23.4C40.04 23.4 42.1 25.46 42.1 28Z", "s" },
        { "M54.8 23.5C54.8 26.15 52.65 28.3 50 28.3C47.35 28.3 45.2 26.15 45.2 23.5C45.2 20.85 47.35 18.7 50 18.7C52.65 18.7 54.8 20.85 54.8 23.5Z", "s" },
        { "M67.1 28C67.1 30.54 65.04 32.6 62.5 32.6C59.96 32.6 57.9 30.54 57.9 28C57.9 25.46 59.96 23.4 62.5 23.4C65.04 23.4 67.1 25.46 67.1 28Z", "s" },
        { "M80.6 35C80.6 37.54 78.54 39.6 76 39.6C73.46 39.6 71.4 37.54 71.4 35C71.4 32.46 73.46 30.4 76 30.4C78.54 30.4 80.6 32.46 80.6 35Z", "s" },
        { "M34 71H66C67.66 71 69 72.34 69 74V77C69 78.66 67.66 80 66 80H34C32.34 80 31 78.66 31 77V74C31 72.34 32.34 71 34 71Z", "s" },
        { "M36 65C45 62 55 62 64 65", "l" },
        { BASE_D, "s" },
    },
    [E.K] = {
        { "M34.5 78C33 67 26.5 59 28.5 48.5C30.5 39.5 41 37.5 50 46C59 37.5 69.5 39.5 71.5 48.5C73.5 59 67 67 65.5 78Z", "s" },
        { "M46.5 9.5H53.5V16H60V23H53.5V36.5H46.5V23H40V16H46.5Z", "s" },
        { "M40.5 45C40.5 37 44.5 33 50 33C55.5 33 59.5 37 59.5 45Z", "s" },
        { "M34 71H66C67.66 71 69 72.34 69 74V77C69 78.66 67.66 80 66 80H34C32.34 80 31 78.66 31 77V74C31 72.34 32.34 71 34 71Z", "s" },
        { "M36 65C45 62 55 62 64 65", "l" },
        { BASE_D, "s" },
    },
}

local SW = 3.4              -- outline width in path units
local layer_cache = {}      -- [code * 64 + width step] = cv:path layers

local function piece_layers(code, size)
    local sw = math.max(SW, 100 / size)   -- at least a pixel wide
    local step = math.floor(sw * 4 + 0.5)
    local key = code * 64 + math.min(step, 63)
    local l = layer_cache[key]
    if l then return l end
    sw = step / 4
    local pal = code < 8 and { { 250, 248, 242 }, { 40, 40, 46 }, { 40, 40, 46 } }
        or { { 58, 60, 68 }, { 14, 14, 18 }, { 205, 205, 212 } }
    l = {}
    for i, layer in ipairs(PIECE_D[code & 7]) do
        local kind = layer[2]
        if kind == "s" then l[i] = { layer[1], pal[1], pal[2], sw }
        elseif kind == "l" then l[i] = { layer[1], false, pal[3], sw * 0.8 }
        else l[i] = { layer[1], pal[3], false, 0 } end
    end
    layer_cache[key] = l
    return l
end

-- Apps before cv:path draw the pieces from shapes in a unit square: { "r", x, y, w, h, radius } rectangles,
-- { "c", x, y, r } circles, { "t", x1, y1, x2, y2, x3, y3 } triangles, and one detail
-- ({ "l", ... } a line or { "d", x, y, r } a dot) in the outline colour.

local BASE = { "r", 0.20, 0.80, 0.60, 0.09, 0.03 }
local SHAPES = {
    [E.P] = { BASE, { "r", 0.33, 0.72, 0.34, 0.09, 0.03 }, { "t", 0.30, 0.80, 0.70, 0.80, 0.50, 0.40 },
        { "c", 0.50, 0.37, 0.13 } },
    [E.N] = { BASE, { "r", 0.30, 0.72, 0.42, 0.09, 0.02 },
        { "t", 0.30, 0.76, 0.72, 0.76, 0.70, 0.36 }, { "t", 0.30, 0.76, 0.70, 0.36, 0.42, 0.52 },
        { "t", 0.70, 0.36, 0.58, 0.16, 0.42, 0.52 }, { "t", 0.58, 0.16, 0.26, 0.36, 0.42, 0.52 },
        { "t", 0.26, 0.36, 0.20, 0.50, 0.42, 0.52 }, { "t", 0.50, 0.22, 0.58, 0.08, 0.64, 0.22 },
        { "t", 0.64, 0.18, 0.78, 0.46, 0.70, 0.62 }, { "d", 0.46, 0.30, 0.035 } },
    [E.B] = { BASE, { "r", 0.32, 0.72, 0.36, 0.09, 0.02 }, { "r", 0.41, 0.58, 0.18, 0.16, 0 },
        { "r", 0.34, 0.60, 0.32, 0.06, 0.03 }, { "c", 0.50, 0.46, 0.15 }, { "t", 0.36, 0.44, 0.64, 0.44, 0.50, 0.20 },
        { "c", 0.50, 0.17, 0.05 }, { "l", 0.56, 0.33, 0.47, 0.45 } },
    [E.R] = { BASE, { "r", 0.30, 0.72, 0.40, 0.09, 0.02 }, { "r", 0.34, 0.38, 0.32, 0.36, 0 },
        { "r", 0.28, 0.30, 0.44, 0.10, 0.02 }, { "r", 0.28, 0.19, 0.11, 0.13, 0.01 },
        { "r", 0.445, 0.19, 0.11, 0.13, 0.01 }, { "r", 0.61, 0.19, 0.11, 0.13, 0.01 } },
    [E.Q] = { BASE, { "r", 0.28, 0.72, 0.44, 0.09, 0.02 },
        { "t", 0.36, 0.74, 0.64, 0.74, 0.78, 0.32 }, { "t", 0.36, 0.74, 0.78, 0.32, 0.22, 0.32 },
        { "t", 0.15, 0.36, 0.29, 0.36, 0.22, 0.24 }, { "t", 0.29, 0.36, 0.43, 0.36, 0.36, 0.19 },
        { "t", 0.43, 0.36, 0.57, 0.36, 0.50, 0.15 }, { "t", 0.57, 0.36, 0.71, 0.36, 0.64, 0.19 },
        { "t", 0.71, 0.36, 0.85, 0.36, 0.78, 0.24 },
        { "c", 0.22, 0.23, 0.05 }, { "c", 0.36, 0.18, 0.05 }, { "c", 0.50, 0.14, 0.055 }, { "c", 0.64, 0.18, 0.05 },
        { "c", 0.78, 0.23, 0.05 } },
    [E.K] = { BASE, { "r", 0.28, 0.72, 0.44, 0.09, 0.02 },
        { "t", 0.36, 0.74, 0.64, 0.74, 0.72, 0.36 }, { "t", 0.36, 0.74, 0.72, 0.36, 0.28, 0.36 },
        { "r", 0.30, 0.27, 0.40, 0.13, 0.06 }, { "r", 0.465, 0.05, 0.07, 0.25, 0.01 },
        { "r", 0.39, 0.11, 0.22, 0.07, 0.01 } },
}

local PAL = {
    { fill = { 250, 248, 242 }, line = { 40, 40, 46 } },
    { fill = { 58, 60, 68 }, line = { 14, 14, 18 }, detail = { 205, 205, 212 } },
}

local function draw_piece(cv, code, x, y, size)
    local t = code & 7
    if cv.path then
        if PIECE_D[t] then cv:path(piece_layers(code, size), x, y, size) end
        return
    end
    local shapes = SHAPES[t]
    if not shapes then return end
    local pal = PAL[code < 8 and 1 or 2]
    local o = math.max(1, size * 0.035)
    local function at(u, v) return x + u * size, y + v * size end
    for pass = 1, 2 do
        local col = pass == 1 and pal.line or pal.fill
        local g = pass == 1 and o or 0
        for _, s in ipairs(shapes) do
            local kind = s[1]
            if kind == "r" then
                local px, py = at(s[2], s[3])
                cv:rect(px - g, py - g, s[4] * size + 2 * g, s[5] * size + 2 * g, col, s[6] * size + g)
            elseif kind == "c" then
                local px, py = at(s[2], s[3])
                cv:circle(px, py, s[4] * size + g, col)
            elseif kind == "t" then
                local x1, y1 = at(s[2], s[3])
                local x2, y2 = at(s[4], s[5])
                local x3, y3 = at(s[6], s[7])
                -- fills grow a little too, so neighbouring triangles leave no seam
                local gt = pass == 1 and g or 0.6
                if gt > 0 then
                    local cx, cy = (x1 + x2 + x3) / 3, (y1 + y2 + y3) / 3
                    local function out(px, py)
                        local dx, dy = px - cx, py - cy
                        local l = math.sqrt(dx * dx + dy * dy)
                        if l < 0.001 then return px, py end
                        return px + dx / l * gt * 1.8, py + dy / l * gt * 1.8
                    end
                    x1, y1 = out(x1, y1)
                    x2, y2 = out(x2, y2)
                    x3, y3 = out(x3, y3)
                end
                cv:tri(x1, y1, x2, y2, x3, y3, col)
            elseif pass == 2 and kind == "d" then
                local px, py = at(s[2], s[3])
                cv:circle(px, py, s[4] * size, pal.detail or pal.line)
            elseif pass == 2 and kind == "l" then
                local x1, y1 = at(s[2], s[3])
                local x2, y2 = at(s[4], s[5])
                cv:line(x1, y1, x2, y2, math.max(1, size * 0.045), pal.detail or pal.line)
            end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Local state: selection, dragging, the promotion picker, the legal moves of this position

local sel = nil            -- selected square
local drag = false         -- the selected piece follows the pointer
local was_down = false
local promo = nil          -- { from, to } waiting for a piece
local legal_cache = { key = nil, by_from = {} }
local anim = nil           -- { from, to, code, t0 }
local seen = { n = 0, board = E.START, winner = 0 }
local clock_s = 0
local confirm_resign = -10
local skip_slide = nil

local function my_seat() return seat_of(D(), net.me()) end

local function my_turn()
    local d = D()
    local s = my_seat()
    return s and d.side == s and d.winner == 0 and d.seats[3 - s] ~= 0
end

-- The legal moves from each square, for the side to move (worked out once per position).
local function legal_from()
    local d = D()
    local key = d.id .. ":" .. d.n .. d.board .. d.side
    if legal_cache.key ~= key then
        local by = {}
        if d.winner == 0 then
            for _, m in ipairs(E.legal(pos_of(d))) do
                local f = m & 63
                by[f] = by[f] or {}
                by[f][#by[f] + 1] = m
            end
        end
        legal_cache = { key = key, by_from = by, check = d.winner == 0 and E.in_check(pos_of(d)) }
    end
    return legal_cache
end

local function send_move(m)
    local d = D()
    sel, drag, promo = nil, false, nil
    op({ k = "move", m = m & 32767, n = d.n })
end

-- A move from one square to another by this member: asks for the piece when it promotes.
local function try_move(from, to)
    local moves = legal_from().by_from[from]
    if not moves then return false end
    local found = nil
    for _, m in ipairs(moves) do
        if (m >> 6) & 63 == to then
            if (m >> 12) & 7 ~= 0 then
                promo = { from = from, to = to }
                sel, drag = nil, false
                return true
            end
            found = m
        end
    end
    if not found then return false end
    send_move(found)
    return true
end

---------------------------------------------------------------------------------------------
-- Sound

local function watch()
    local d = D()
    if d.id ~= seen.id then
        seen.id, seen.n, seen.board, seen.winner = d.id, d.n, d.board, d.winner
        anim, sel, drag, promo = nil, nil, false, nil
    end
    if d.n ~= seen.n or d.board ~= seen.board then
        if d.n == seen.n + 1 and d.lf >= 0 then
            local code = E.CODE[d.board:sub(d.lt + 1, d.lt + 1)] or 0
            anim = skip_slide ~= d.n and { from = d.lf, to = d.lt, code = code, t0 = clock_s } or nil
            local before, after = 0, 0
            for i = 1, 64 do
                if seen.board:byte(i) ~= 46 then before = before + 1 end
                if d.board:byte(i) ~= 46 then after = after + 1 end
            end
            local last = d.log[#d.log] or ""
            if last:find("[+#]") then
                F.seq({ { 880, 60, "triangle" }, { 660, 90, "triangle" } }, 0.07, "triangle", 0.16)
            elseif after < before then
                F.at(0, 220, 40, "noise", 0.18)
                F.at(0.01, 180, 60, "triangle", 0.2)
            else
                F.at(0, 300, 28, "triangle", 0.2)
                F.at(0.02, 150, 30, "sine", 0.12)
            end
        else
            anim = nil
        end
        sel, drag, promo = nil, false, nil
        seen.n, seen.board = d.n, d.board
    end
    if d.winner ~= seen.winner then
        if d.winner ~= 0 then
            local mine = my_seat()
            if d.winner == 3 then
                F.seq({ 523, { 523, 300 } }, 0.16, "triangle", 0.16)
            elseif mine == d.winner then
                F.seq({ 523, 659, 784, { 1047, 320 } }, 0.12, "triangle", 0.2)
            elseif mine then
                F.seq({ 392, 330, { 262, 360 } }, 0.16, "triangle", 0.18)
            else
                F.seq({ 659, { 784, 260 } }, 0.12, "triangle", 0.16)
            end
        end
        seen.winner = d.winner
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local LIGHT = { 238, 216, 180 }
local DARK = { 180, 134, 98 }

local function player_name(id)
    if id == CPU then return "Computer" end
    if id == 0 then return "Open seat" end
    if id == net.me() then return "You" end
    return U.name(id)
end

-- Pieces each side has taken (from what is missing on the board) and the material lead.
local FULL = { [E.P] = 8, [E.N] = 2, [E.B] = 2, [E.R] = 2, [E.Q] = 1 }
local POINTS = { [E.P] = 1, [E.N] = 3, [E.B] = 3, [E.R] = 5, [E.Q] = 9 }
local function taken(board)
    local have = { {}, {} }
    for i = 1, 64 do
        local c = E.CODE[board:sub(i, i)]
        if c and c ~= 0 then
            local s = c < 8 and 1 or 2
            have[s][c & 7] = (have[s][c & 7] or 0) + 1
        end
    end
    local out = { {}, {} }   -- out[s]: pieces of the other side that s took
    local mat = { 0, 0 }
    for s = 1, 2 do
        for _, t in ipairs({ E.Q, E.R, E.B, E.N, E.P }) do
            mat[s] = mat[s] + (have[s][t] or 0) * POINTS[t]
            local gone = math.max(0, FULL[t] - (have[3 - s][t] or 0))
            for _ = 1, gone do out[s][#out[s] + 1] = t end
        end
    end
    return out, mat
end

local function seat_height(s)
    local d = D()
    local mine = my_seat()
    if d.seats[s] == CPU and mine then return 104 end
    return 64
end

local function draw_seat(cv, inp, s, x, y, w, h, caps, mat)
    local d = D()
    local id = d.seats[s]
    local mine = my_seat()
    local turn = d.winner == 0 and d.side == s and id ~= 0 and d.seats[3 - s] ~= 0
    local won = d.winner == s
    K.card(cv, x, y, w, h, { r = 14, border = (turn or won) and "accent" or nil })
    cv:rect(x + 10, y + 12, 40, 40, s == 1 and { 226, 222, 212 } or { 44, 46, 54 }, 10)
    draw_piece(cv, s == 1 and E.K or E.K + 8, x + 12, y + 13, 36)
    local name = player_name(id)
    cv:text(x + 60, y + 11, name, "small", id == 0 and "muted" or "text", "left", w - 170)
    local sub
    if won then
        sub = "Wins"
    elseif id > 0 and T.away_s(id) then
        sub = "Away · seat held"
    elseif id == CPU and turn and net.is_host() and think then
        sub = (LEVELS[d.lvl] or LEVELS[2]).name .. " · thinking…"
    elseif id == CPU then
        sub = (LEVELS[d.lvl] or LEVELS[2]).name
    elseif turn then
        sub = legal_from().check and "In check!" or (id == net.me() and "Your move" or "To move")
    else
        sub = COLOUR[s]
    end
    local sw = cv:text(x + 60, y + 33, sub, "mini", won and "success" or (turn and "accent" or "dim"), "left", 120)
    -- the pieces this side took, and its lead
    local cx = x + 60 + sw + 10
    local lim = x + w - 60
    for i, t in ipairs(caps[s]) do
        if cx + 12 > lim then break end
        draw_piece(cv, t + (s == 1 and 8 or 0), cx, y + 30, 18)
        cx = cx + ((caps[s][i + 1] == t) and 9 or 14)
    end
    local lead = mat[s] - mat[3 - s]
    if lead > 0 and cx + 24 <= lim then cv:text(cx + 6, y + 34, "+" .. lead, "mini", "dim") end
    cv:text(x + w - 16, y + 14, tostring(d.score[s]), "large", "text", "right")
    if id == 0 and not mine then
        local _, sit = K.pill(cv, inp, "Sit here", x + w - 48, y + 15, 32, { primary = true, align_right = true })
        if sit then op({ k = "sit", s = s }) end
    elseif id == 0 and mine then
        local _, cpu = K.pill(cv, inp, "Play the computer", x + w - 48, y + 15, 32, { align_right = true })
        if cpu then op({ k = "cpu", lvl = d.lvl }) end
    elseif id == CPU and mine then
        local names = {}
        for i, l in ipairs(LEVELS) do names[i] = l.name end
        local segw = math.min(230, w - 20 - ((d.n == 0 or d.winner ~= 0) and 120 or 0))
        local p = K.segmented(cv, inp, names, d.lvl, x + 10, y + 62, segw, 32)
        if p and p ~= d.lvl then op({ k = "lvl", lvl = p }) end
        if d.n == 0 or d.winner ~= 0 then
            local _, sw2 = K.pill(cv, inp, "Switch sides", x + w - 10, y + 63, 30, { align_right = true })
            if sw2 then op({ k = "swap" }) end
        end
    end
end

local function draw_board(ui, cv, inp, bx, by, cell)
    local d = D()
    local mine = my_seat()
    local flip = mine == 2
    local bw = cell * 8
    local lc = legal_from()
    local mt = my_turn()
    local function xy(sq)
        local f, r = sq % 8, sq // 8
        local col, row = flip and 7 - f or f, flip and r or 7 - r
        return bx + col * cell, by + row * cell
    end
    local function sq_at(mx, my)
        if mx < bx or my < by or mx >= bx + bw or my >= by + bw then return nil end
        local col, row = (mx - bx) // cell, (my - by) // cell
        local f, r = flip and 7 - col or col, flip and row or 7 - row
        return math.floor(r * 8 + f)
    end
    -- frame and squares
    cv:rect(bx - 6, by - 6 + 4, bw + 12, bw + 12, U.alpha({ 0, 0, 0 }, K.dark and 90 or 40), 10)
    cv:rect(bx - 6, by - 6, bw + 12, bw + 12, U.mix(DARK, { 0, 0, 0 }, 0.45), 10)
    for sq = 0, 63 do
        local x, y = xy(sq)
        local light = (sq % 8 + sq // 8) % 2 == 1
        local col = light and LIGHT or DARK
        if sq == d.lf or sq == d.lt then col = U.mix(col, { 236, 200, 60 }, 0.45) end
        if sq == sel then col = U.mix(col, { 120, 180, 90 }, 0.55) end
        cv:rect(x, y, cell, cell, col, 0)
    end
    -- coordinates on the edge squares
    local function on(sq) return (sq % 8 + sq // 8) % 2 == 1 and DARK or LIGHT end
    for i = 0, 7 do
        local f = flip and 7 - i or i
        local fsq = (flip and 56 or 0) + f                -- the bottom row
        local x, y = xy(fsq)
        cv:text(x + cell - 3, y + cell - 13, ("abcdefgh"):sub(f + 1, f + 1), "tiny", on(fsq), "right")
        local r = flip and i or 7 - i
        local rsq = r * 8 + (flip and 7 or 0)            -- the left column
        local rx, ry = xy(rsq)
        cv:text(rx + 3, ry + 2, tostring(r + 1), "tiny", on(rsq))
    end
    -- the king in check
    if lc.check then
        local kx, ky = xy(d.board:find(d.side == 1 and "K" or "k", 1, true) - 1)
        cv:circle(kx + cell * 0.5, ky + cell * 0.5, cell * 0.48, U.alpha({ 230, 40, 40 }, 150))
    end
    -- pointer
    local hover = inp.hovered and sq_at(inp.mouse_x, inp.mouse_y) or nil
    local targets = {}
    if sel and lc.by_from[sel] then
        for _, m in ipairs(lc.by_from[sel]) do targets[(m >> 6) & 63] = true end
    end
    -- pieces
    local anim_on = anim and clock_s - anim.t0 < SLIDE_S
    for sq = 0, 63 do
        local ch = d.board:sub(sq + 1, sq + 1)
        local code = E.CODE[ch] or 0
        if code ~= 0 and not (drag and sq == sel and inp.mouse_down) and not (anim_on and sq == anim.to) then
            local x, y = xy(sq)
            draw_piece(cv, code, x, y, cell)
        end
    end
    -- move targets
    for sq in pairs(targets) do
        local x, y = xy(sq)
        local occupied = d.board:sub(sq + 1, sq + 1) ~= "."
        if occupied then
            cv:ring(x + cell * 0.5, y + cell * 0.5, cell * 0.40, cell * 0.48, 0, 360, U.alpha({ 20, 60, 20 }, 110))
        else
            cv:circle(x + cell * 0.5, y + cell * 0.5, cell * (hover == sq and 0.2 or 0.15), U.alpha({ 20, 60, 20 }, 110))
        end
    end
    if anim_on then
        local f = (clock_s - anim.t0) / SLIDE_S
        f = 1 - (1 - f) * (1 - f)
        local x0, y0 = xy(anim.from)
        local x1, y1 = xy(anim.to)
        draw_piece(cv, anim.code, math.floor(x0 + (x1 - x0) * f), math.floor(y0 + (y1 - y0) * f), cell)
        K.step(ui, 16)
    end
    -- the dragged piece
    if drag and sel and inp.mouse_down then
        local code = E.CODE[d.board:sub(sel + 1, sel + 1)] or 0
        draw_piece(cv, code, inp.mouse_x - cell * 0.5, inp.mouse_y - cell * 0.6, cell)
        ui.request_frame()
    end
    -- the promotion picker: four pieces down the column from the square
    local picker = {}
    if promo then
        local x, y = xy(promo.to)
        local down = y < by + bw * 0.5
        cv:rect(bx, by, bw, bw, U.alpha({ 0, 0, 0 }, 90), 0)
        for i, t in ipairs({ E.Q, E.N, E.R, E.B }) do
            local py = down and (y + (i - 1) * cell) or (y - (i - 1) * cell)
            cv:rect(x + 2, py + 2, cell - 4, cell - 4, K.T.surface, cell * 0.5)
            draw_piece(cv, t + (mine == 2 and 8 or 0), x, py, cell)
            picker[i] = { t = t, x = x, y = py }
        end
    end
    -- input
    local sq = inp.mouse_clicked and sq_at(inp.mouse_x, inp.mouse_y) or nil
    if sq then cv:claim() end
    if inp.mouse_clicked then
        if promo then
            local chosen = nil
            for _, p in ipairs(picker) do
                if U.inside(inp, p.x, p.y, cell, cell) then chosen = p.t end
            end
            if chosen then
                for _, m in ipairs(lc.by_from[promo.from] or {}) do
                    if (m >> 6) & 63 == promo.to and (m >> 12) & 7 == chosen then send_move(m) end
                end
            end
            promo = nil
        elseif sq and sel and targets[sq] then
            try_move(sel, sq)
        elseif sq and mt and lc.by_from[sq] then
            sel = sq
            drag = true
        else
            sel, drag = nil, false
        end
    end
    -- a drag let go over a square
    if was_down and not inp.mouse_down and drag and sel then
        local sq = sq_at(inp.mouse_x, inp.mouse_y)
        if sq and sq ~= sel and targets[sq] then
            skip_slide = D().n + 1   -- the piece is already where it was let go
            try_move(sel, sq)
        end
        drag = false
    end
    was_down = inp.mouse_down
end

local function draw_moves(cv, x, y, w, h)
    local d = D()
    K.card(cv, x, y, w, h, { r = 14 })
    cv:text(x + 14, y + 10, "Moves", "mini", "dim")
    local rows = {}
    local first = d.log0
    for i, s in ipairs(d.log) do
        local ply = first + i - 1
        local num = ply // 2 + 1
        if ply % 2 == 0 or #rows == 0 then rows[#rows + 1] = { num = num } end
        local r = rows[#rows]
        if ply % 2 == 0 then r.w = s else r.b = s end
    end
    if #rows == 0 then
        cv:text(x + 14, y + 32, "No moves yet", "mini", "muted")
        return
    end
    local lh = 22
    local fit = math.max(1, (h - 36) // lh)
    local start = math.max(1, #rows - fit + 1)
    local cw = (w - 60) // 2
    for i = start, #rows do
        local r = rows[i]
        local ry = y + 32 + (i - start) * lh
        cv:text(x + 14, ry, r.num .. ".", "mini", "muted")
        if r.w then cv:text(x + 48, ry, r.w, "small", "text", "left", cw) end
        if r.b then cv:text(x + 48 + cw, ry, r.b, "small", "text", "left", cw) end
    end
end

local function status_text()
    local d = D()
    local mine = my_seat()
    if d.winner ~= 0 then
        local how = ({ mate = "checkmate", stalemate = "stalemate", resign = "resigned", agreed = "draw agreed",
            fifty = "fifty moves without a capture or pawn move", repetition = "the same position three times",
            material = "not enough pieces to mate", left = "the other player left" })[d.why] or ""
        if d.winner == 3 then return "Draw · " .. how end
        local who = d.seats[d.winner] == net.me() and "You win" or
            (COLOUR[d.winner] .. " wins" .. (d.seats[d.winner] == CPU and " (computer)" or ""))
        if d.why == "resign" then how = COLOUR[3 - d.winner] .. " resigned" end
        return who .. " · " .. how
    end
    if d.seats[1] == 0 or d.seats[2] == 0 then
        return mine and "Waiting for someone to sit, or play the computer" or "Take a seat to play, or watch"
    end
    local check = legal_from().check and "Check! " or ""
    if d.seats[d.side] == net.me() then return check .. "Your move" end
    if not mine and not T.seat(S.doc, net.me()) then
        return "Watching · " .. check .. COLOUR[d.side] .. " to move" .. (d.seats[d.side] == CPU and " (computer)" or "")
    end
    if d.offer ~= 0 and d.offer ~= mine and mine then return COLOUR[d.offer] .. " offers a draw" end
    local gone = mine and d.seats[3 - mine] > 0 and T.away_s(d.seats[3 - mine])
    if gone then
        local wait = math.ceil(T.HOLD_S - gone)
        return player_name(d.seats[3 - mine]) .. " stepped away · " ..
            (wait > 0 and ("seat held for " .. U.fmt_clock(wait)) or "you may claim the game")
    end
    return check .. COLOUR[d.side] .. " to move" .. (d.seats[d.side] == CPU and " (computer)" or "")
end

local function draw_actions(ui)
    local d = D()
    local mine = my_seat()
    local list = {}
    if mine then
        local other = d.seats[3 - mine]
        if d.winner == 0 and other ~= 0 then
            if d.n > 0 or other == CPU then
                list[#list + 1] = { clock_s - confirm_resign < 3 and "Really resign?" or "Resign", "resign" }
            end
            if other > 0 then
                if d.offer == 3 - mine then list[#list + 1] = { "Accept draw", "draw", true }
                elseif d.offer == 0 then list[#list + 1] = { "Offer draw", "draw" }
                else list[#list + 1] = { "Draw offered", nil } end
            elseif d.n > 0 then
                list[#list + 1] = { "New game", "again" }
            end
        elseif d.winner ~= 0 then
            list[#list + 1] = { "Play again", "again", true }
        end
        local gone = other > 0 and T.away_s(other)
        if gone then
            if gone >= T.HOLD_S then
                table.insert(list, 1, { d.winner == 0 and d.n > 0 and "Claim the game" or "Free their seat", "claim", true })
            else
                ui.wake_in(1000)   -- the countdown in the header
            end
        end
        list[#list + 1] = { "Leave seat", "stand" }
        if d.score[1] + d.score[2] > 0 then list[#list + 1] = { "Reset score", "zero" } end
    elseif d.winner ~= 0 and d.seats[1] <= 0 and d.seats[2] <= 0 then
        list[#list + 1] = { "Set up the board", "again" }
    end
    if #list == 0 then return end
    local cv, inp = K.block(ui, 44)
    local x = 0
    for _, a in ipairs(list) do
        local bw, hit = K.pill(cv, inp, a[1], x, 4, 34, { primary = a[3], disabled = a[2] == nil })
        if hit and a[2] then
            if a[2] == "resign" and clock_s - confirm_resign >= 3 then
                confirm_resign = clock_s
            else
                if a[2] == "resign" then confirm_resign = -10 end
                op({ k = a[2] })
            end
        end
        x = x + bw + 8
        if x > inp.w - 60 then break end
    end
    if clock_s - confirm_resign < 3 then ui.wake_in(500) end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ (net.me() << 16))
    hosts_seen[net.host_id()] = true
    S.on_init(ctx)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, hosts_seen, E) end
end

-- Opened again after the app suspended it (another program was opened): everything here is
-- where it was; what this member made meanwhile is offered to the new session.
function on_resume(ctx)
    hosts_seen[net.host_id()] = true
    S.on_resume(ctx)
end

function on_suspend() S.flush_save() end

function on_peer_join(peer) U.remember_name(peer) end
function on_snapshot(payload, rev) S.on_snapshot(payload, rev) end
function on_net(sender, msg) S.on_net(sender, msg) end

function on_host_change(new_host)
    hosts_seen[new_host] = true
    S.on_host_change()
    -- players who left with the old host: the new host frees their seats, but not in a game
    -- going on (held until they come back, or their opponent claims it)
    T.free_absent(S)
end

function on_peer_leave(id)
    if T.seat(S.doc, id) then T.free_absent(S) end
end

function on_tick(dt)
    clock_s = clock_s + dt
    T.tick(dt, S.doc)
    watch()
    local thinking = cpu_tick(dt)
    F.tick(dt)
    app.set_tick_hz(thinking and 60 or (F.busy() and 40 or 10))
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = D()
    K.header(ui, ICON, "Chess", status_text(), nil, { 180, 134, 98 })
    T.strip(ui, S.doc, player_name, S)
    local mine = my_seat()
    local bottom = mine or 1
    local top = 3 - bottom
    local caps, mat = taken(d.board)
    local W = ui.viewport().w
    if W >= 720 then
        -- the board as big as the height allows, the side column next to it, both centred
        local side = W >= 1100 and 300 or 270
        local gap = 24
        local cell = math.floor(U.clamp(math.min((W - side - gap - 28) / 8, (h - 190) / 8), 34, 128))
        local bw = cell * 8
        local cv, inp = K.block(ui, bw + 20)
        local bx = math.max(8, math.floor((inp.w - (bw + 12 + gap + side)) * 0.5) + 6)
        draw_board(ui, cv, inp, bx, 8, cell)
        local sx = bx + bw + 6 + gap
        local th, bh = seat_height(top), seat_height(bottom)
        draw_seat(cv, inp, top, sx, 2, side, th, caps, mat)
        draw_seat(cv, inp, bottom, sx, bw + 14 - bh, side, bh, caps, mat)
        draw_moves(cv, sx, th + 12, side, bw + 2 - th - bh - 20)
        cv:done()
        draw_actions(ui)
    else
        local th, bh = seat_height(top), seat_height(bottom)
        local cv, inp = K.block(ui, th + 8)
        draw_seat(cv, inp, top, 0, 0, inp.w, th, caps, mat)
        cv:done()
        local cell = math.floor(math.min((W - 16) / 8, 72))
        cv, inp = K.block(ui, cell * 8 + 16)
        draw_board(ui, cv, inp, math.floor((inp.w - cell * 8) * 0.5), 6, cell)
        cv:done()
        cv, inp = K.block(ui, bh + 8)
        draw_seat(cv, inp, bottom, 0, 0, inp.w, bh, caps, mat)
        cv:done()
        draw_actions(ui)
        local rows = math.min(6, (#d.log + 1) // 2)
        if rows > 0 then
            cv, inp = K.block(ui, 44 + rows * 22)
            draw_moves(cv, 0, 0, inp.w, 40 + rows * 22)
            cv:done()
        end
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = D()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    draw_piece(cv, d.side == 1 and E.K or E.K + 8, 2, h * 0.5 - 14, 28)
    local s = status_text()
    local last = d.log[#d.log]
    if d.winner == 0 and last then s = s .. " · " .. ((d.log0 + #d.log - 1) // 2 + 1) .. (d.side == 2 and ". " or "… ") .. last end
    cv:text(36, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end
