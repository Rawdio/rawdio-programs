-- Reversi: place a disc so it traps a line of the other colour, and they all turn yours.
--
-- Take a seat to play; if nobody takes the other one, play the computer. When a game is
-- going, start your own at another table: several games run at once, and anyone can watch
-- any of them. The dots show
-- where you can play; with no move you pass. The game ends when neither side can move,
-- and the most discs wins. A move names the move number it follows, so a doubled tap or a
-- move out of turn is refused everywhere. The score of the session stays until reset.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")
local Tables = require("lib.tables")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M60 62C60 75.3 49.3 86 36 86C22.7 86 12 75.3 12 62C12 48.7 22.7 38 36 38C49.3 38 60 48.7 60 62Z", nil, false },
    { "M87 38C87 50.7 76.7 61 64 61C51.3 61 41 50.7 41 38C41 25.3 51.3 15 64 15C76.7 15 87 25.3 87 38Z", false, nil, 8.5 },
    icon = "group",
}

local N = 8
local CPU = -1
local FLIP_MS = 260
local STAGGER_MS = 45

local function start_board()
    local b = {}
    for i = 1, N * N do b[i] = "0" end
    b[3 * N + 4] = "2"; b[4 * N + 5] = "2"
    b[3 * N + 5] = "1"; b[4 * N + 4] = "1"
    return table.concat(b)
end
local START = start_board()

---------------------------------------------------------------------------------------------
-- Rules (shared with the computer)

local function at(board, c) return board:byte(c + 1) - 48 end

-- RAYS[c]: for each of the 8 directions, the cells from c to the edge. The computer weighs
-- every move with these, and a tick has 100k instructions: no bounds checks, no lists.
local RAYS = {}
for c = 0, N * N - 1 do
    local rays = {}
    for _, d in ipairs({ { -1, -1 }, { -1, 0 }, { -1, 1 }, { 0, -1 }, { 0, 1 }, { 1, -1 }, { 1, 0 }, { 1, 1 } }) do
        local ray = {}
        local r, cc = c // N + d[1], c % N + d[2]
        while r >= 0 and r < N and cc >= 0 and cc < N do
            ray[#ray + 1] = r * N + cc
            r, cc = r + d[1], cc + d[2]
        end
        if #ray >= 2 then rays[#rays + 1] = ray end
    end
    RAYS[c] = rays
end

-- Whether p can play at c on the board's bytes b (48 empty, 49 / 50 the players).
local function can_play(b, c, p, q)
    if b[c + 1] ~= 48 then return false end
    for _, ray in ipairs(RAYS[c]) do
        local k = 1
        local v = b[ray[1] + 1]
        while v == q do
            k = k + 1
            local x = ray[k]
            if not x then break end
            v = b[x + 1]
        end
        if k > 1 and v == p and ray[k] then return true end
    end
    return false
end

-- The discs a move by p at c turns over (empty when it is not a move).
local function flips(board, c, p)
    if at(board, c) ~= 0 then return {} end
    local pb, qb = 48 + p, 51 - p
    local out = {}
    for _, ray in ipairs(RAYS[c]) do
        local k = 1
        while ray[k] and board:byte(ray[k] + 1) == qb do k = k + 1 end
        if k > 1 and ray[k] and board:byte(ray[k] + 1) == pb then
            for i = 1, k - 1 do out[#out + 1] = ray[i] end
        end
    end
    return out
end

-- How many moves p has.
local function mobility(board, p)
    local b = { board:byte(1, -1) }
    local pb, qb = 48 + p, 51 - p
    local n = 0
    for c = 0, N * N - 1 do
        if can_play(b, c, pb, qb) then n = n + 1 end
    end
    return n
end

-- Whether p has any move (stops at the first).
local function has_move(board, p)
    local b = { board:byte(1, -1) }
    local pb, qb = 48 + p, 51 - p
    for c = 0, N * N - 1 do
        if can_play(b, c, pb, qb) then return true end
    end
    return false
end

local function moves_for(board, p)
    local b = { board:byte(1, -1) }
    local pb, qb = 48 + p, 51 - p
    local out = {}
    for c = 0, N * N - 1 do
        if can_play(b, c, pb, qb) then out[#out + 1] = c end
    end
    return out
end

local function play(board, c, p, fl)
    local b = { board:byte(1, -1) }
    local v = 48 + p
    b[c + 1] = v
    for _, x in ipairs(fl) do b[x + 1] = v end
    return string.char(table.unpack(b))
end

local function count(board)
    local a, b = 0, 0
    for i = 1, #board do
        local v = board:byte(i)
        if v == 49 then a = a + 1 elseif v == 50 then b = b + 1 end
    end
    return a, b
end

---------------------------------------------------------------------------------------------
-- Document: board (64 digits), turn, seats { id, id } (0 empty, -1 the computer), moves,
-- winner (0 playing, 1, 2, 3 draw), last (cell + 1), passed (the last turn was a pass),
-- score { a, b }, starter

local function new_doc()
    return { board = START, turn = 1, seats = { 0, 0 }, moves = 0, winner = 0, last = 0, passed = false,
        score = { 0, 0 }, starter = 1 }
end

local function seat_of(doc, id)
    if doc.seats[1] == id then return 1 end
    if doc.seats[2] == id then return 2 end
    return nil
end

local function new_round(doc)
    doc.board = START
    doc.starter = 3 - (doc.starter or 1)
    doc.turn = doc.starter
    doc.moves = 0
    doc.winner = 0
    doc.last = 0
    doc.passed = false
end

local hosts_seen = {}

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "free" then
        local id = U.int(op.id, 1, 1 << 52)
        local s = id and seat_of(doc, id)
        if not hosts_seen[from] or not s then return false end
        doc.seats[s] = 0
        if doc.seats[3 - s] == CPU then doc.seats[3 - s] = 0 end
        if doc.winner == 0 and doc.moves > 0 then new_round(doc) end
        return true
    elseif k == "sit" then
        local s = U.int(op.s, 1, 2)
        if not s or doc.seats[s] ~= 0 or seat_of(doc, from) then return false end
        doc.seats[s] = from
        return true
    elseif k == "cpu" then
        local mine = seat_of(doc, from)
        if not mine or doc.seats[3 - mine] ~= 0 then return false end
        doc.seats[3 - mine] = CPU
        return true
    elseif k == "claim" then
        -- the other player left and did not come back (the page offers it after a while)
        local s = seat_of(doc, from)
        if not s or doc.seats[3 - s] <= 0 then return false end
        doc.seats[3 - s] = 0
        if doc.winner == 0 and doc.moves > 0 then new_round(doc) end
        return true
    elseif k == "stand" then
        local s = seat_of(doc, from)
        if not s then return false end
        doc.seats[s] = 0
        if doc.seats[3 - s] == CPU then doc.seats[3 - s] = 0 end
        if doc.winner == 0 and doc.moves > 0 then new_round(doc) end
        return true
    elseif k == "move" then
        local c = U.int(op.c, 0, N * N - 1)
        if not c or op.n ~= doc.moves or doc.winner ~= 0 then return false end
        local who = doc.seats[doc.turn]
        if who ~= from and not (who == CPU and op.cpu == true and hosts_seen[from]) then return false end
        local fl = flips(doc.board, c, doc.turn)
        if #fl == 0 then return false end
        doc.board = play(doc.board, c, doc.turn, fl)
        doc.moves = doc.moves + 1
        doc.last = c + 1
        doc.passed = false
        local other = 3 - doc.turn
        if has_move(doc.board, other) then
            doc.turn = other
        elseif has_move(doc.board, doc.turn) then
            doc.passed = true   -- the other side cannot move: the same player again
        else
            local a, b = count(doc.board)
            doc.winner = a > b and 1 or (b > a and 2 or 3)
            if doc.winner < 3 then doc.score[doc.winner] = doc.score[doc.winner] + 1 end
        end
        return true
    elseif k == "again" then
        if doc.moves == 0 then return false end
        -- the players start again; anyone, when nobody sits there
        if not seat_of(doc, from) and (doc.winner == 0 or doc.seats[1] > 0 or doc.seats[2] > 0) then return false end
        new_round(doc)
        return true
    elseif k == "zero" then
        if not seat_of(doc, from) then return false end
        doc.score = { 0, 0 }
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    if type(d.board) ~= "string" or #d.board ~= N * N or d.board:find("[^012]") then return out end
    out.board = d.board
    out.moves = U.int_or(d.moves, 0, N * N, 0)
    out.turn = U.int_or(d.turn, 1, 2, 1)
    out.starter = U.int_or(d.starter, 1, 2, 1)
    out.winner = U.int_or(d.winner, 0, 3, 0)
    out.last = U.int_or(d.last, 0, N * N, 0)
    out.passed = U.bool(d.passed)
    if type(d.seats) == "table" then
        for s = 1, 2 do out.seats[s] = U.int_or(d.seats[s], CPU, 1 << 52, 0) end
    end
    if type(d.score) == "table" then
        for s = 1, 2 do out.score[s] = U.int_or(d.score[s], 0, 1 << 30, 0) end
    end
    return out
end

-- a game going on: a player who leaves it keeps the seat (lib/tables.lua, "Held seats")
local function in_play(doc) return doc.winner == 0 and doc.seats[1] ~= 0 and doc.seats[2] ~= 0 end

local T = Tables.wrap({ new = new_doc, apply = apply, check = check, max = 6, in_play = in_play })
S.setup({ empty = T.new_doc, apply = T.apply, check = T.check })

-- The table in view, and a game op on it.
local function D() return T.view(S.doc) end
local function op(o)
    o.t = D().id
    return S.op(o)
end

---------------------------------------------------------------------------------------------
-- The computer: corners, then edges, few moves left for the other side, a little random

local WEIGHT = {
    100, -20, 10, 5, 5, 10, -20, 100,
    -20, -40, -2, -2, -2, -2, -40, -20,
    10, -2, 1, 1, 1, 1, -2, 10,
    5, -2, 1, 0, 0, 1, -2, 5,
    5, -2, 1, 0, 0, 1, -2, 5,
    10, -2, 1, 1, 1, 1, -2, 10,
    -20, -40, -2, -2, -2, -2, -40, -20,
    100, -20, 10, 5, 5, 10, -20, 100,
}

local function cpu_move(board, me)
    local best, best_s = nil, -1e9
    for _, c in ipairs(moves_for(board, me)) do
        local fl = flips(board, c, me)
        local b2 = play(board, c, me, fl)
        local s = WEIGHT[c + 1] + #fl * 0.6 - mobility(b2, 3 - me) * 1.5 + math.random() * 3
        if s > best_s then best, best_s = c, s end
    end
    return best
end

---------------------------------------------------------------------------------------------
-- Animation and sound

local anim = {}          -- [cell] = { from colour, start s, delay s }
local seen_board = START
local seen_winner = 0
local clock_s = 0
local cpu_wait = 0

local seen_table = nil

local function watch()
    local d = D()
    if d.id ~= seen_table then
        seen_table, seen_board, seen_winner, anim = d.id, d.board, d.winner, {}
    end
    if d.board ~= seen_board then
        local n = 0
        anim = {}
        local last = d.last - 1
        for c = 0, N * N - 1 do
            local was, now = at(seen_board, c), at(d.board, c)
            if was ~= 0 and now ~= 0 and was ~= now then
                -- turned over: in order of distance from the move
                local dist = last >= 0 and math.max(math.abs(c // N - last // N), math.abs(c % N - last % N)) or 1
                anim[c] = { from = was, t0 = clock_s + dist * STAGGER_MS / 1000 }
                n = n + 1
            end
        end
        if n > 0 and n < 20 then
            F.at(0, 330, 50, "triangle", 0.18)
            for i = 1, math.min(n, 6) do F.at(i * STAGGER_MS / 1000, 700 + i * 60, 20, "square", 0.05) end
        end
        seen_board = d.board
    end
    if d.winner ~= seen_winner then
        if d.winner == 1 or d.winner == 2 then
            local mine = seat_of(d, net.me()) == d.winner
            F.seq(mine and { 523, 659, 784, { 1047, 300 } } or { 392, { 330, 300 } }, 0.13, "triangle", 0.2)
        end
        seen_winner = d.winner
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local function disc(cv, cx, cy, r, p, sx)
    sx = sx or 1
    local col = p == 1 and { 34, 36, 42 } or { 244, 244, 240 }
    local rim = p == 1 and { 10, 10, 14 } or { 190, 190, 186 }
    if sx >= 0.98 then
        cv:circle(cx, cy + 2, r, U.alpha({ 0, 0, 0 }, 80))
        cv:circle(cx, cy, r, rim)
        cv:circle(cx, cy, r - 2, col)
        cv:circle(cx - r * 0.25, cy - r * 0.25, r * 0.35, U.alpha({ 255, 255, 255 }, p == 1 and 26 or 90))
    else
        -- an edge-on disc mid-flip: a narrowing ellipse drawn as a rounded rectangle
        local w = math.max(3, math.floor(r * 2 * sx))
        cv:rect(cx - w * 0.5, cy - r, w, r * 2, rim, math.min(w * 0.5, r))
        if w > 4 then cv:rect(cx - w * 0.5 + 1, cy - r + 1, w - 2, r * 2 - 2, col, math.min(w * 0.5 - 1, r)) end
    end
end

local function player_name(id)
    if id == CPU then return "Computer" end
    if id == 0 then return "Open seat" end
    return U.name(id)
end

local function draw_seat(cv, inp, s, x, y, w, h)
    local d = D()
    local id = d.seats[s]
    local turn = d.winner == 0 and d.turn == s and id ~= 0
    local won = d.winner == s
    K.card(cv, x, y, w, h, { r = 14, border = (turn or won) and "accent" or nil })
    disc(cv, x + 28, y + h * 0.5, 13, s)
    local name = player_name(id)
    if id == net.me() and name ~= "You" then name = name .. " (you)" end
    cv:text(x + 52, y + 12, name, "small", id == 0 and "muted" or "text", "left", w - 110)
    local a, b = count(d.board)
    local discs = s == 1 and a or b
    local sub = won and "Wins!" or ((id > 0 and T.away_s(id)) and "Away · seat held")
        or (turn and (id == net.me() and "Your turn" or "Their turn") or "")
    cv:text(x + 52, y + 33, (id ~= 0 and (discs .. " discs" .. (sub ~= "" and " · " or "")) or "") .. sub, "mini",
        won and "success" or "dim", "left", w - 110)
    cv:text(x + w - 16, y + h * 0.5 - 16, tostring(d.score[s]), "large", "text", "right")
    local mine = seat_of(d, net.me())
    if id == 0 and not mine then
        local _, sit = K.pill(cv, inp, "Sit here", x + w - 50, y + h * 0.5 - 15, 30, { primary = true, align_right = true })
        if sit then op({ k = "sit", s = s }) end
    elseif id == 0 and mine then
        local _, cpu = K.pill(cv, inp, "Play the computer", x + w - 50, y + h * 0.5 - 15, 30, { align_right = true })
        if cpu then op({ k = "cpu" }) end
    end
end

local function draw_board(ui, cv, inp, bx, by, cell)
    local d = D()
    local bw = cell * N
    local felt = K.dark and { 30, 110, 72 } or { 46, 140, 92 }
    local mine = seat_of(d, net.me())
    local my_turn = mine and d.turn == mine and d.winner == 0 and d.seats[3 - mine] ~= 0
    local legal = {}
    if my_turn then
        for _, c in ipairs(moves_for(d.board, mine)) do legal[c] = true end
    end
    cv:rect(bx - 8, by - 8 + 5, bw + 16, bw + 16, U.alpha({ 0, 0, 0 }, K.dark and 90 or 40), 14)
    cv:rect(bx - 8, by - 8, bw + 16, bw + 16, U.mix(felt, { 0, 0, 0 }, 0.35), 14)
    cv:rect(bx, by, bw, bw, felt, 4)
    for i = 1, N - 1 do
        cv:line(bx + i * cell, by, bx + i * cell, by + bw, 1, U.mix(felt, { 0, 0, 0 }, 0.3))
        cv:line(bx, by + i * cell, bx + bw, by + i * cell, 1, U.mix(felt, { 0, 0, 0 }, 0.3))
    end
    for _, p in ipairs({ { 2, 2 }, { 2, 6 }, { 6, 2 }, { 6, 6 } }) do
        cv:circle(bx + p[1] * cell, by + p[2] * cell, 3, U.mix(felt, { 0, 0, 0 }, 0.4))
    end
    local hc = nil
    if inp.hovered and inp.mouse_x >= bx and inp.mouse_x < bx + bw and inp.mouse_y >= by and inp.mouse_y < by + bw then
        hc = math.floor((inp.mouse_y - by) / cell) * N + math.floor((inp.mouse_x - bx) / cell)
    end
    local r = cell * 0.4
    local busy = false
    for c = 0, N * N - 1 do
        local cx, cy = bx + (c % N + 0.5) * cell, by + (c // N + 0.5) * cell
        local p = at(d.board, c)
        local a = anim[c]
        if p ~= 0 then
            if a and clock_s < a.t0 + FLIP_MS / 1000 then
                busy = true
                local f = math.max(0, clock_s - a.t0) / (FLIP_MS / 1000)
                local sx = math.abs(1 - 2 * f)
                disc(cv, cx, cy, r, f < 0.5 and a.from or p, sx)
            else
                disc(cv, cx, cy, r, p)
            end
            if d.last - 1 == c then cv:circle(cx, cy, 3, "danger") end
        elseif legal[c] then
            local on = hc == c and inp.pointer == "mouse"
            if on then
                disc(cv, cx, cy, r, mine)
            else
                cv:circle(cx, cy, cell * 0.1, U.alpha(mine == 1 and { 0, 0, 0 } or { 255, 255, 255 }, 120))
            end
        end
    end
    if busy then K.step(ui, 33) end
    if my_turn and hc and legal[hc] and inp.mouse_clicked then
        cv:claim()
        op({ k = "move", c = hc, n = d.moves })
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ (net.me() << 16))
    hosts_seen[net.host_id()] = true
    S.on_init(ctx)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, hosts_seen) end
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
function on_host_change(new_host)
    hosts_seen[new_host] = true
    S.on_host_change()
    -- players who left with the old host: the new host frees their seats, but not in a game
    -- going on (held until they come back, or their opponent claims it)
    T.free_absent(S)
end
function on_net(sender, msg) S.on_net(sender, msg) end

function on_peer_leave(id)
    if T.seat(S.doc, id) then T.free_absent(S) end
end

function on_tick(dt)
    clock_s = clock_s + dt
    T.tick(dt, S.doc)
    watch()
    -- the computer, from the host: one table a tick, so a tick stays small
    local due = nil
    if net.is_host() then
        for _, g in ipairs(S.doc.tables) do
            -- not while its player is away: the game waits for them
            local who = g.seats[3 - g.turn]
            if not due and g.winner == 0 and g.seats[g.turn] == CPU and who > 0 and T.present(who) then due = g end
        end
    end
    if due then
        cpu_wait = cpu_wait + dt
        if cpu_wait >= 0.8 then
            cpu_wait = 0.5   -- the next table's computer follows soon after
            local c = cpu_move(due.board, due.turn)
            if c then S.op({ k = "move", c = c, n = due.moves, cpu = true, t = due.id }) end
        end
    else
        cpu_wait = 0
    end
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = D()
    local mine = seat_of(d, net.me())
    local a, b = count(d.board)
    local status
    if d.winner == 3 then
        status = "A draw, " .. a .. " to " .. b
    elseif d.winner > 0 then
        status = (d.seats[d.winner] == net.me() and "You win" or (player_name(d.seats[d.winner]) .. " wins")) ..
            ", " .. math.max(a, b) .. " to " .. math.min(a, b)
    elseif d.seats[1] == 0 or d.seats[2] == 0 then
        status = mine and "Waiting for someone to sit, or play the computer" or "Take a seat to play"
    elseif not mine and not T.seat(S.doc, net.me()) then
        status = "Watching · " .. player_name(d.seats[d.turn]) .. " to play"
    else
        status = d.seats[d.turn] == net.me() and "Your turn: tap a dot" or (player_name(d.seats[d.turn]) .. " is thinking…")
        if d.passed then status = player_name(d.seats[3 - d.turn]) .. " had no move · " .. status end
    end
    local other = mine and d.seats[3 - mine] or 0
    local gone = other > 0 and T.away_s(other)
    if gone then
        local wait = math.ceil(T.HOLD_S - gone)
        status = player_name(other) .. " stepped away · " ..
            (wait > 0 and ("seat held for " .. U.fmt_clock(wait)) or "you may free their seat")
        if wait > 0 then ui.wake_in(1000) end
    end
    K.header(ui, ICON, "Reversi", status, function(cv, inp, rx)
        local x = rx
        if gone and gone >= T.HOLD_S then
            local bw, cl = K.pill(cv, inp, "Free their seat", x, 16, 34, { primary = true, align_right = true })
            if cl then op({ k = "claim" }) end
            x = x - bw - 8
        end
        if mine then
            local bw, st = K.pill(cv, inp, "Leave seat", x, 16, 34, { align_right = true })
            if st then op({ k = "stand" }) end
            x = x - bw - 8
        end
        if d.winner ~= 0 and (mine or d.seats[1] <= 0 or d.seats[2] <= 0) then
            local bw, again = K.pill(cv, inp, "Play again", x, 16, 34, { primary = true, align_right = true })
            if again then op({ k = "again" }) end
            x = x - bw - 8
        end
        return x
    end, { 46, 140, 92 })
    T.strip(ui, S.doc, player_name, S)

    local W = ui.viewport().w
    local seat_h = 64
    if W >= 700 then
        local side = 250
        local cell = math.floor(U.clamp(math.min((W - side - 60) / N, (h - 170) / N), 34, 76))
        local cv, inp = K.block(ui, cell * N + 30)
        local bx = math.floor((W - side - 24 - cell * N) * 0.5) + 10
        draw_board(ui, cv, inp, bx, 12, cell)
        local sx = W - side
        draw_seat(cv, inp, 1, sx, 12, side, seat_h)
        draw_seat(cv, inp, 2, sx, 12 + seat_h + 12, side, seat_h)
        cv:done()
    else
        local cv, inp = K.block(ui, seat_h * 2 + 12)
        draw_seat(cv, inp, 1, 0, 0, inp.w, seat_h)
        draw_seat(cv, inp, 2, 0, seat_h + 12, inp.w, seat_h)
        cv:done()
        local cell = math.floor(math.min((W - 24) / N, 64))
        cv, inp = K.block(ui, cell * N + 30)
        draw_board(ui, cv, inp, math.floor((inp.w - cell * N) * 0.5), 12, cell)
        cv:done()
    end
    if mine and (d.score[1] > 0 or d.score[2] > 0) then
        local cv, inp = K.block(ui, 40)
        local _, z = K.pill(cv, inp, "Reset score", 0, 4, 30, {})
        if z then op({ k = "zero" }) end
        cv:done()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = T.seat(S.doc, net.me()) or D()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local a, b = count(d.board)
    disc(cv, 14, h * 0.5, 8, 1)
    disc(cv, 32, h * 0.5, 8, 2)
    local s = a .. " – " .. b
    if d.winner == 0 and d.seats[d.turn] == net.me() then s = "Your turn · " .. s end
    cv:text(50, h * 0.5 - 9, s, "small", "text", "left", inp.w - 56)
    cv:done()
end
