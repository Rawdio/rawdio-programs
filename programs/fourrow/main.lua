-- Four in a Row: drop discs, get four in a line.
--
-- Take a seat to play; if nobody takes the other one, play the computer. When a game is
-- going, start your own at another table: several games run at once, and anyone can watch
-- any of them. A move names the move number it follows, so a doubled tap or a move out of
-- turn is refused everywhere. Each table keeps its score until someone resets it.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local Tables = require("lib.tables")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M30 82C30 88.6 24.6 94 18 94C11.4 94 6 88.6 6 82C6 75.4 11.4 70 18 70C24.6 70 30 75.4 30 82Z", nil, false },
    { "M51 61C51 67.6 45.6 73 39 73C32.4 73 27 67.6 27 61C27 54.4 32.4 49 39 49C45.6 49 51 54.4 51 61Z", nil, false },
    { "M73 39C73 45.6 67.6 51 61 51C54.4 51 49 45.6 49 39C49 32.4 54.4 27 61 27C67.6 27 73 32.4 73 39Z", nil, false },
    { "M94 18C94 24.6 88.6 30 82 30C75.4 30 70 24.6 70 18C70 11.4 75.4 6 82 6C88.6 6 94 11.4 94 18Z", nil, false },
    icon = "group",
}

local COLS, ROWS = 7, 6
local CPU = -1
local EMPTY = string.rep("0", COLS * ROWS)
local DROP_MS = 380

---------------------------------------------------------------------------------------------
-- Rules (shared with the computer player)

local function at(board, r, c)
    return board:byte((r - 1) * COLS + c) - 48
end

local function put(board, r, c, p)
    local i = (r - 1) * COLS + c
    return board:sub(1, i - 1) .. tostring(p) .. board:sub(i + 1)
end

-- The row a disc dropped in column c lands on, or nil when the column is full.
local function landing(board, c)
    for r = ROWS, 1, -1 do
        if at(board, r, c) == 0 then return r end
    end
    return nil
end

local DIRS = { { 0, 1 }, { 1, 0 }, { 1, 1 }, { 1, -1 } }

-- Four in a line through (r, c): the cells, or nil.
local function line_through(board, r, c)
    local p = at(board, r, c)
    if p == 0 then return nil end
    for _, d in ipairs(DIRS) do
        local cells = { { r, c } }
        for _, sgn in ipairs({ 1, -1 }) do
            local rr, cc = r + d[1] * sgn, c + d[2] * sgn
            while rr >= 1 and rr <= ROWS and cc >= 1 and cc <= COLS and at(board, rr, cc) == p do
                cells[#cells + 1] = { rr, cc }
                rr, cc = rr + d[1] * sgn, cc + d[2] * sgn
            end
        end
        if #cells >= 4 then return cells end
    end
    return nil
end

---------------------------------------------------------------------------------------------
-- Document: board (42 digits), turn (1 or 2), seats { id, id } (0 empty, -1 the computer),
-- moves, winner (0 playing, 1, 2, 3 = draw), line (winning cells), last { r, c }, score { a, b }

local function new_doc()
    return { board = EMPTY, turn = 1, seats = { 0, 0 }, moves = 0, winner = 0, line = {}, score = { 0, 0 },
        starter = 1 }
end

local function seat_of(doc, id)
    if doc.seats[1] == id then return 1 end
    if doc.seats[2] == id then return 2 end
    return nil
end

local function new_round(doc)
    doc.board = EMPTY
    doc.starter = 3 - (doc.starter or 1)
    doc.turn = doc.starter
    doc.moves = 0
    doc.winner = 0
    doc.line = {}
    doc.last = nil
end

local hosts_seen = {}

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "free" then
        -- a player left: the host frees their seat
        local id = U.int(op.id, 1, 1 << 52)
        local s = id and seat_of(doc, id)
        if not hosts_seen[from] or not s then return false end
        doc.seats[s] = 0
        if doc.seats[3 - s] == CPU then doc.seats[3 - s] = 0 end
        if doc.winner == 0 and doc.moves > 0 then new_round(doc) end
        return true
    end
    if k == "sit" then
        local s = U.int(op.s, 1, 2)
        if not s or doc.seats[s] > 0 or seat_of(doc, from) then return false end
        doc.seats[s] = from
        return true
    elseif k == "cpu" then
        -- the seated player asks for the computer in the empty seat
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
    elseif k == "drop" then
        local c = U.int(op.c, 1, COLS)
        if not c or op.n ~= doc.moves or doc.winner ~= 0 then return false end
        local who = doc.seats[doc.turn]
        -- the player whose turn it is; for the computer, its host
        if who ~= from and not (who == CPU and op.cpu == true and hosts_seen[from]) then return false end
        local r = landing(doc.board, c)
        if not r then return false end
        doc.board = put(doc.board, r, c, doc.turn)
        doc.moves = doc.moves + 1
        doc.last = { r, c }
        local line = line_through(doc.board, r, c)
        if line then
            doc.winner = doc.turn
            doc.line = line
            doc.score[doc.turn] = doc.score[doc.turn] + 1
        elseif doc.moves >= COLS * ROWS then
            doc.winner = 3
        else
            doc.turn = 3 - doc.turn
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
    if type(d.board) ~= "string" or #d.board ~= COLS * ROWS or d.board:find("[^012]") then return out end
    out.board = d.board
    local n = 0
    for i = 1, #d.board do if d.board:byte(i) ~= 48 then n = n + 1 end end
    out.moves = n
    out.turn = U.int_or(d.turn, 1, 2, 1)
    out.starter = U.int_or(d.starter, 1, 2, 1)
    out.winner = U.int_or(d.winner, 0, 3, 0)
    if type(d.seats) == "table" then
        for s = 1, 2 do out.seats[s] = U.int_or(d.seats[s], CPU, 1 << 52, 0) end
    end
    if type(d.score) == "table" then
        for s = 1, 2 do out.score[s] = U.int_or(d.score[s], 0, 1 << 30, 0) end
    end
    local function cell(rc)
        if type(rc) ~= "table" then return nil end
        local r, c = U.int(rc[1], 1, ROWS), U.int(rc[2], 1, COLS)
        if r and c then return { r, c } end
        return nil
    end
    out.last = cell(d.last)
    if type(d.line) == "table" then
        for i = 1, math.min(#d.line, 7) do
            local rc = cell(d.line[i])
            if rc then out.line[#out.line + 1] = rc end
        end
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
-- The computer: win, block, don't hand over a win, prefer the middle; a little random.

local function would_win(board, c, p)
    local r = landing(board, c)
    if not r then return false end
    return line_through(put(board, r, c, p), r, c) ~= nil
end

local function cpu_move(board, me)
    local them = 3 - me
    local open = {}
    for c = 1, COLS do if landing(board, c) then open[#open + 1] = c end end
    for _, c in ipairs(open) do if would_win(board, c, me) then return c end end
    for _, c in ipairs(open) do if would_win(board, c, them) then return c end end
    local best, best_s = nil, -1e9
    for _, c in ipairs(open) do
        local r = landing(board, c)
        local b2 = put(board, r, c, me)
        local s = 4 - math.abs(c - 4) + math.random() * 1.6
        -- the cell above becomes playable: does it give them four?
        if r > 1 then
            local above = put(b2, r - 1, c, them)
            if line_through(above, r - 1, c) then s = s - 50 end
        end
        -- lines of three it makes
        for _, d in ipairs(DIRS) do
            local n = 1
            for _, sgn in ipairs({ 1, -1 }) do
                local rr, cc = r + d[1] * sgn, c + d[2] * sgn
                while rr >= 1 and rr <= ROWS and cc >= 1 and cc <= COLS and at(b2, rr, cc) == me do
                    n = n + 1
                    rr, cc = rr + d[1] * sgn, cc + d[2] * sgn
                end
            end
            if n >= 3 then s = s + 3 elseif n == 2 then s = s + 1 end
        end
        if s > best_s then best, best_s = c, s end
    end
    return best
end

---------------------------------------------------------------------------------------------
-- Animation and sound

local anim = nil       -- { r, c, p, t0 }: the last disc, falling
local seen_moves = 0
local seen_winner = 0
local clock_s = 0
local tones = {}
local cpu_wait = 0

local function sfx_drop()
    tones[#tones + 1] = { at = clock_s + DROP_MS / 1000 * 0.8, f = 180, d = 70, g = 0.35, w = "triangle" }
end

local function sfx_win(mine)
    local notes = mine and { 523, 659, 784, 1047 } or { 392, 330 }
    for i, f in ipairs(notes) do
        tones[#tones + 1] = { at = clock_s + 0.45 + (i - 1) * 0.13, f = f, d = 160, g = 0.22, w = "sine" }
    end
end

local seen_table = nil

local function watch()
    local d = D()
    if d.id ~= seen_table then
        seen_table, seen_moves, seen_winner, anim = d.id, d.moves, d.winner, nil
    end
    if d.moves ~= seen_moves then
        if d.moves == seen_moves + 1 and d.last then
            anim = { r = d.last[1], c = d.last[2], p = at(d.board, d.last[1], d.last[2]), t0 = clock_s }
            sfx_drop()
        else
            anim = nil
        end
        seen_moves = d.moves
    end
    if d.winner ~= seen_winner then
        if d.winner == 1 or d.winner == 2 then sfx_win(seat_of(d, net.me()) == d.winner) end
        seen_winner = d.winner
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local function disc_color(p)
    if p == 1 then return U.hsl(354, 0.78, K.dark and 0.6 or 0.55) end
    return U.hsl(44, 0.95, K.dark and 0.6 or 0.52)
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
    K.card(cv, x, y, w, h, { r = 14, border = (turn or won) and disc_color(s) or nil })
    cv:circle(x + 28, y + h * 0.5, 13, disc_color(s))
    cv:circle(x + 28, y + h * 0.5, 7, U.alpha({ 255, 255, 255 }, 60))
    local name = player_name(id)
    if id == net.me() and name ~= "You" then name = name .. " (you)" end
    cv:text(x + 52, y + 12, name, "small", id == 0 and "muted" or "text", "left", w - 110)
    local sub = won and "Wins!" or ((id > 0 and T.away_s(id)) and "Away · seat held")
        or (turn and (id == net.me() and "Your turn" or "Their turn") or "")
    if id == 0 then sub = "" end
    cv:text(x + 52, y + 33, sub, "mini", won and "success" or "dim", "left", w - 110)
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

local function draw_board(ui, cv, inp, bx, by, cell, now_s)
    local d = D()
    local bw, bh = cell * COLS, cell * ROWS
    local frame = K.dark and { 38, 64, 140 } or { 52, 98, 210 }
    local hole = K.dark and U.mix(K.T.app_bg, { 0, 0, 0 }, 0.2) or { 236, 240, 248 }
    local mine = seat_of(d, net.me())
    local my_turn = mine and d.turn == mine and d.winner == 0 and d.seats[3 - mine] ~= 0

    -- the column under the pointer, and its ghost disc
    local hc = nil
    if inp.hovered and inp.mouse_x >= bx and inp.mouse_x < bx + bw and inp.mouse_y >= by - cell and
       inp.mouse_y < by + bh then
        hc = math.floor((inp.mouse_x - bx) / cell) + 1
    end
    if my_turn and hc and landing(d.board, hc) and inp.pointer == "mouse" then
        cv:circle(bx + (hc - 0.5) * cell, by - cell * 0.5, cell * 0.38, U.alpha(disc_color(mine), 170))
    end

    -- discs (behind the frame's holes: draw them first, then the frame with holes punched as
    -- rings would need masks; so: frame, hole, disc)
    cv:rect(bx - 10, by - 10 + 6, bw + 20, bh + 20, U.alpha({ 0, 0, 0 }, K.dark and 90 or 40), 20)
    cv:rect(bx - 10, by - 10, bw + 20, bh + 20, frame, 20)
    if my_turn and hc then
        cv:rect(bx + (hc - 1) * cell + 2, by - 6, cell - 4, bh + 12, U.mix(frame, { 255, 255, 255 }, 0.08), 10)
    end
    local win = {}
    for _, cell_rc in ipairs(d.line or {}) do win[(cell_rc[1] - 1) * COLS + cell_rc[2]] = true end
    local falling = anim and (now_s - anim.t0) * 1000 < DROP_MS
    for r = 1, ROWS do
        for c = 1, COLS do
            local cx, cy = bx + (c - 0.5) * cell, by + (r - 0.5) * cell
            local p = at(d.board, r, c)
            cv:circle(cx, cy, cell * 0.38, hole)
            if p > 0 and not (falling and anim.r == r and anim.c == c) then
                local col = disc_color(p)
                cv:circle(cx, cy, cell * 0.38, col)
                cv:circle(cx, cy, cell * 0.26, U.mix(col, { 0, 0, 0 }, 0.12))
                if win[(r - 1) * COLS + c] then
                    cv:ring(cx, cy, cell * 0.38, cell * 0.38 + 4, 0, 360, { 255, 255, 255 })
                end
            end
        end
    end
    if falling then
        local f = (now_s - anim.t0) * 1000 / DROP_MS
        local e = f * f
        local cx = bx + (anim.c - 0.5) * cell
        local cy = by - cell * 0.5 + (anim.r * cell) * e
        cv:clip(bx - 10, by - cell, bw + 20, bh + cell + 10)
        local col = disc_color(anim.p)
        cv:circle(cx, cy, cell * 0.38, col)
        cv:circle(cx, cy, cell * 0.26, U.mix(col, { 0, 0, 0 }, 0.12))
        cv:unclip()
        ui.request_frame()
    end

    if my_turn and inp.mouse_clicked and hc and landing(d.board, hc) and not falling then
        op({ k = "drop", c = hc, n = d.moves })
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
    if has_demo and type(demo) == "table" then demo.install(S, U) end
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
    for i = #tones, 1, -1 do
        local t = tones[i]
        if clock_s >= t.at then
            audio.tone(t.f, t.d, t.w, t.g)
            table.remove(tones, i)
        end
    end
    -- the computer's moves, from the host, after a short think (every table where it plays)
    local waiting = false
    if net.is_host() then
        for _, d in ipairs(S.doc.tables) do
            if d.winner == 0 and d.seats[d.turn] == CPU and d.seats[3 - d.turn] > 0 and T.present(d.seats[3 - d.turn]) then waiting = true end
        end
    end
    if waiting then
        cpu_wait = cpu_wait + dt
        if cpu_wait >= 0.7 then
            cpu_wait = 0
            for _, d in ipairs(S.doc.tables) do
                if d.winner == 0 and d.seats[d.turn] == CPU and d.seats[3 - d.turn] > 0 and T.present(d.seats[3 - d.turn]) then
                    local c = cpu_move(d.board, d.turn)
                    if c then S.op({ k = "drop", c = c, n = d.moves, cpu = true, t = d.id }) end
                end
            end
        end
    else
        cpu_wait = 0
    end
    app.set_tick_hz(#tones > 0 and 30 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = D()
    local now_s = clock_s
    local mine = seat_of(d, net.me())
    local status
    if d.winner == 3 then
        status = "A draw: the board is full"
    elseif d.winner > 0 then
        status = (d.seats[d.winner] == net.me() and "You win!" or (player_name(d.seats[d.winner]) .. " wins"))
    elseif d.seats[1] == 0 or d.seats[2] == 0 then
        status = mine and "Waiting for someone to sit, or play the computer" or "Take a seat to play"
    elseif not mine and not T.seat(S.doc, net.me()) then
        status = "Watching · " .. (d.seats[d.turn] == CPU and "the computer" or player_name(d.seats[d.turn])) .. " to play"
    else
        status = d.seats[d.turn] == net.me() and "Your turn: tap a column" or (player_name(d.seats[d.turn]) .. " is thinking…")
    end
    local other = mine and d.seats[3 - mine] or 0
    local gone = other > 0 and T.away_s(other)
    if gone then
        local wait = math.ceil(T.HOLD_S - gone)
        status = player_name(other) .. " stepped away · " ..
            (wait > 0 and ("seat held for " .. U.fmt_clock(wait)) or "you may free their seat")
        if wait > 0 then ui.wake_in(1000) end
    end
    K.header(ui, ICON, "Four in a Row", status, function(cv, inp, rx)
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
    end)
    T.strip(ui, S.doc, player_name, S)

    local W = ui.viewport().w
    local wide = W >= 700
    local seat_h = 64
    if wide then
        local side = 250
        local cell = math.floor(math.min((W - side - 60) / COLS, (h - 190) / (ROWS + 1)))
        cell = U.clamp(cell, 36, 84)
        local H = cell * (ROWS + 1) + 30
        local cv, inp = K.block(ui, H)
        local bx = math.floor((W - side - 24 - cell * COLS) * 0.5) + 10
        draw_board(ui, cv, inp, bx, cell + 10, cell, now_s)
        local sx = W - side
        draw_seat(cv, inp, 1, sx, cell + 10, side, seat_h)
        draw_seat(cv, inp, 2, sx, cell + 10 + seat_h + 12, side, seat_h)
        local watching = 0
        for _, p in ipairs(net.peers()) do if not T.seat(S.doc, p) then watching = watching + 1 end end
        cv:text(sx, cell + 10 + 2 * (seat_h + 12) + 6, watching > 0 and (U.plural(watching, "person", "people") .. " watching") or "",
            "mini", "dim")
        cv:done()
    else
        local cv, inp = K.block(ui, seat_h * 2 + 12)
        draw_seat(cv, inp, 1, 0, 0, inp.w, seat_h)
        draw_seat(cv, inp, 2, 0, seat_h + 12, inp.w, seat_h)
        cv:done()
        local cell = math.floor(math.min((W - 24) / COLS, 72))
        cv, inp = K.block(ui, cell * (ROWS + 1) + 30)
        draw_board(ui, cv, inp, math.floor((inp.w - cell * COLS) * 0.5), cell + 10, cell, now_s)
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
    cv:circle(14, h * 0.5, 8, disc_color(1))
    cv:circle(30, h * 0.5, 8, disc_color(2))
    local s = player_name(d.seats[1]) .. " " .. d.score[1] .. " – " .. d.score[2] .. " " .. player_name(d.seats[2])
    if d.winner == 0 and d.seats[d.turn] == net.me() then s = "Your turn · " .. s end
    cv:text(48, h * 0.5 - 9, s, "small", "text", "left", inp.w - 56)
    cv:done()
end
