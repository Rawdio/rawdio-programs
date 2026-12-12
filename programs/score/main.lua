-- Scoreboard: keep score for a board game, a quiz or a tournament night.
--
-- Add players or teams (or everyone here at once), then tap + and − to score; the step can
-- be 1, 2, 5 or 10. Anyone can score, and every change is listed with who made it and can
-- be undone. Set a target and the first to reach it wins, with a fanfare. The board is
-- saved, so a game can carry on another evening.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

local MAX_ROWS = 12
local NAME_BYTES = 28
local MAX_LOG = 14
local STEPS = { 1, 2, 5, 10 }
local TARGETS = { 0, 10, 21, 50, 100, 500 }
local MAX_SCORE = 999999

---------------------------------------------------------------------------------------------
-- Document
--   rows = { { id, n = name, s = score, c = colour } }, target (0: none), round,
--   log = { { u, r = row id, d = delta, by, t } } newest first

local function new_doc()
    return { rows = {}, target = 0, round = 1, log = {} }
end

local function row(doc, id)
    for i, r in ipairs(doc.rows) do
        if r.id == id then return r, i end
    end
    return nil
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "add" then
        local n = U.clean(op.n, NAME_BYTES)
        if n == "" or #doc.rows >= MAX_ROWS then return false end
        -- the id comes with the op, so a score sent right after it means the same row everywhere
        local id = U.int(op.id, 1, 1 << 60)
        if not id or row(doc, id) then return false end
        for _, r in ipairs(doc.rows) do if r.n == n then return false end end
        local used = {}
        for _, r in ipairs(doc.rows) do used[r.c] = true end
        local c = 1
        while used[c] and c < 12 do c = c + 1 end
        doc.rows[#doc.rows + 1] = { id = id, n = n, s = 0, c = c }
        return true
    elseif k == "ren" then
        local r = row(doc, op.r)
        local n = U.clean(op.n, NAME_BYTES)
        if not r or n == "" or r.n == n then return false end
        r.n = n
        return true
    elseif k == "del" then
        local _, i = row(doc, op.r)
        if not i then return false end
        table.remove(doc.rows, i)
        return true
    elseif k == "pts" then
        local r = row(doc, op.r)
        local d = U.int(op.d, -1000, 1000)
        local u = U.int(op.u, 1, 1 << 60)
        local t = U.int(op.t, 0, 1 << 52)
        if not r or not d or d == 0 or not u or not t then return false end
        for _, e in ipairs(doc.log) do if e.u == u then return false end end
        r.s = U.clamp(r.s + d, -MAX_SCORE, MAX_SCORE)
        table.insert(doc.log, 1, { u = u, r = r.id, d = d, by = from, t = t })
        while #doc.log > MAX_LOG do table.remove(doc.log) end
        return true
    elseif k == "undo" then
        for i, e in ipairs(doc.log) do
            if e.u == op.u then
                local r = row(doc, e.r)
                if r then r.s = U.clamp(r.s - e.d, -MAX_SCORE, MAX_SCORE) end
                table.remove(doc.log, i)
                return true
            end
        end
        return false
    elseif k == "target" then
        local v = U.int(op.v, 0, MAX_SCORE)
        if not v or v == doc.target then return false end
        doc.target = v
        return true
    elseif k == "round" then
        local d = U.int(op.d, -1, 1)
        if not d or d == 0 or doc.round + d < 1 or op.from_r ~= doc.round then return false end
        doc.round = doc.round + d
        return true
    elseif k == "reset" then
        for _, r in ipairs(doc.rows) do r.s = 0 end
        doc.log = {}
        doc.round = 1
        return true
    elseif k == "wipe" then
        doc.rows = {}
        doc.log = {}
        doc.round = 1
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    out.target = U.int_or(d.target, 0, MAX_SCORE, 0)
    out.round = U.int_or(d.round, 1, 1 << 30, 1)
    local ids = {}
    if type(d.rows) == "table" then
        for _, r in ipairs(d.rows) do
            if #out.rows >= MAX_ROWS then break end
            if type(r) == "table" then
                local id = U.int(r.id, 1, 1 << 60)
                local n = U.str(r.n, NAME_BYTES)
                if id and n ~= "" and not ids[id] then
                    ids[id] = true
                    out.rows[#out.rows + 1] = { id = id, n = n, s = U.int_or(r.s, -MAX_SCORE, MAX_SCORE, 0),
                        c = U.int_or(r.c, 1, 12, 1) }
                end
            end
        end
    end
    if type(d.log) == "table" then
        for _, e in ipairs(d.log) do
            if #out.log >= MAX_LOG then break end
            if type(e) == "table" then
                local u, r, dd = U.int(e.u, 1, 1 << 60), U.int(e.r, 1, 1 << 60), U.int(e.d, -1000, 1000)
                local by, t = U.int(e.by, 1, 1 << 52), U.int(e.t, 0, 1 << 52)
                if u and r and dd and dd ~= 0 and by and t then
                    out.log[#out.log + 1] = { u = u, r = r, d = dd, by = by, t = t }
                end
            end
        end
    end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "board" })

---------------------------------------------------------------------------------------------
-- Actions

local step_i = 1
local new_name = ""
local editing = nil   -- { id, text }
local counter = 0

-- An id nobody else makes at the same time: the clock, this member and a counter.
local function uid()
    counter = counter + 1
    return net.server_time() * 4096 + (net.me() % 64) * 64 + counter % 64
end

local function add_row(n)
    return S.op({ k = "add", n = n, id = uid() })
end

local function score(r, d)
    local u = uid()
    S.op({ k = "pts", r = r.id, d = d, u = u, t = net.server_time() })
    F.at(0, d > 0 and 880 or 440, 40, "triangle", 0.12)
    if d > 0 then F.at(0.05, 1320, 50, "triangle", 0.1) end
end

local function add_everyone()
    local ids = net.peers()
    table.sort(ids)
    for _, id in ipairs(ids) do
        local n = U.cut(U.name(id), NAME_BYTES)
        if id == net.me() and n == "You" then n = "Me" end
        add_row(n)
    end
end

local function winner(doc)
    if doc.target <= 0 then return nil end
    local best = nil
    for _, r in ipairs(doc.rows) do
        if r.s >= doc.target and (not best or r.s > best.s) then best = r end
    end
    return best
end

local function ranks(doc)
    local sorted = {}
    for _, r in ipairs(doc.rows) do sorted[#sorted + 1] = r end
    table.sort(sorted, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
    local rank = {}
    for i, r in ipairs(sorted) do
        if i > 1 and r.s == sorted[i - 1].s then rank[r.id] = rank[sorted[i - 1].id] else rank[r.id] = i end
    end
    return sorted, rank
end

---------------------------------------------------------------------------------------------
-- Drawing

local function row_color(c)
    return U.hsl((c - 1) * 30 + 200, 0.62, K.dark and 0.6 or 0.5)
end

local function fmt_score(v)
    local s = tostring(math.abs(v))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return (v < 0 and "−" or "") .. out
end

local function draw_standings(ui, now)
    local d = S.doc
    if #d.rows < 2 then return end
    local sorted, rank = ranks(d)
    local win = winner(d)
    local cv, inp = K.block(ui, win and 96 or 40)
    local y = 0
    if win then
        K.card(cv, 0, 0, inp.w, 50, { r = 14, color = U.mix(K.panel, row_color(win.c), 0.25) })
        cv:icon("crown", 18, 13, 24, "warning")
        cv:text(52, 14, win.n .. " wins with " .. fmt_score(win.s) .. "!", "medium", "text", "left", inp.w - 70)
        y = 58
    end
    -- the top three as a podium line
    local x = 0
    for i = 1, math.min(#sorted, K.compact(inp.w) and 2 or 4) do
        local r = sorted[i]
        local label = (rank[r.id] == 1 and "1st" or (rank[r.id] == 2 and "2nd" or (rank[r.id] == 3 and "3rd" or rank[r.id] .. "th")))
        local txt = label .. "  " .. r.n .. "  " .. fmt_score(r.s)
        local tw = math.min(cv:measure(txt, "small") + 28, inp.w - x)
        if tw < 60 then break end
        cv:rect(x, y + 2, tw, 34, rank[r.id] == 1 and U.alpha(K.T.accent, 50) or K.well, 17)
        cv:text(x + 14, y + 10, txt, "small", rank[r.id] == 1 and "text" or "dim", "left", tw - 24)
        x = x + tw + 8
    end
    cv:done()
end

local function draw_rows(ui)
    local d = S.doc
    local _, rank = ranks(d)
    local W = ui.viewport().w
    local cols = W >= 820 and 2 or 1
    local gap = 12
    local cw = math.floor((W - (cols - 1) * gap) / cols)
    local rh = 92
    local nrows = (#d.rows + cols - 1) // cols
    local cv, inp = K.block(ui, nrows * (rh + gap))
    local step = STEPS[step_i]
    local action = nil
    local top = nil
    for _, r in ipairs(d.rows) do if not top or r.s > top.s then top = r end end
    for i, r in ipairs(d.rows) do
        local x = ((i - 1) % cols) * (cw + gap)
        local y = ((i - 1) // cols) * (rh + gap)
        local col = row_color(r.c)
        K.card(cv, x, y, cw, rh, { r = 16 })
        cv:rect(x, y, 8, rh, col, 4)
        cv:rect(x + 4, y, 6, rh, U.mix(K.panel, col, 0.0), 0)
        -- name (tap to rename)
        local nx = x + 24
        if rank[r.id] == 1 and r.s > 0 and #d.rows > 1 then
            cv:icon("crown", nx, y + 14, 18, "warning")
            nx = nx + 24
        end
        local btn_w = K.compact(cw) and 136 or 166
        local name_w = cw - (nx - x) - btn_w - 16
        cv:text(nx, y + 14, r.n, "small", "text", "left", math.max(40, name_w))
        if U.clicked(inp, x + 20, y + 8, math.max(40, name_w) + (nx - x - 20), 28) then
            editing = { id = r.id, text = r.n }
        end
        -- the score
        cv:text(x + 24, y + 38, fmt_score(r.s), "title", "text", "left", cw - btn_w - 40)
        if d.target > 0 then
            local frac = U.clamp(r.s / d.target, 0, 1)
            local bw = cw - btn_w - 40
            cv:rect(x + 24, y + rh - 14, bw, 4, K.well, 2)
            if frac > 0 then cv:rect(x + 24, y + rh - 14, math.max(4, math.floor(bw * frac)), 4, col, 2) end
        end
        -- − and +
        local by = y + (rh - 52) * 0.5
        local bx = x + cw - 16 - 52
        local plus_hit = U.inside(inp, bx, by, 52, 52)
        if plus_hit then cv:claim() end
        cv:rect(bx, by, 52, 52, plus_hit and inp.pointer == "mouse" and "accent_hover" or "accent", 14)
        cv:text(bx + 26, by + 13, "+" .. step, "medium", "on_accent", "center")
        if plus_hit and inp.mouse_clicked then action = { r, step } end
        bx = bx - 60
        local minus_hit = U.inside(inp, bx, by, 52, 52)
        if minus_hit then cv:claim() end
        cv:rect(bx, by, 52, 52, K.line, 14)
        cv:rect(bx + 1, by + 1, 50, 50, minus_hit and inp.pointer == "mouse" and K.card_hover or K.T.surface, 13)
        cv:text(bx + 26, by + 13, "−" .. step, "medium", "text", "center")
        if minus_hit and inp.mouse_clicked then action = { r, -step } end
        if not K.compact(cw) then
            if K.icon_button(cv, inp, "close", bx - 22, y + 20, { size = 14, r = 12 }) then
                action = { r, "del" }
            end
        end
    end
    cv:done()
    if action then
        if action[2] == "del" then
            S.op({ k = "del", r = action[1].id })
        else
            score(action[1], action[2])
        end
    end
end

local function draw_editor(ui)
    local r = row(S.doc, editing.id)
    if not r then
        editing = nil
        return
    end
    K.section(ui, "Rename")
    ui.row(38, { -1, 90, 90, 90 })
    local v, enter = ui.textbox("ren", editing.text, "Name")
    editing.text = U.cut(v, NAME_BYTES)
    local save = ui.button("Save", { primary = true }) or enter
    local del = ui.button("Remove")
    local cancel = ui.button("Cancel")
    if save then
        S.op({ k = "ren", r = r.id, n = U.clean(editing.text, NAME_BYTES) })
        editing = nil
    elseif del then
        S.op({ k = "del", r = r.id })
        editing = nil
    elseif cancel then
        editing = nil
    end
end

local function draw_log(ui, now)
    local d = S.doc
    if #d.log == 0 then return end
    K.section(ui, "Changes", "newest first")
    local n = math.min(#d.log, 8)
    local cv, inp = K.block(ui, n * 36)
    local undo = nil
    for i = 1, n do
        local e = d.log[i]
        local r = row(d, e.r)
        local y = (i - 1) * 36
        local dtxt = (e.d > 0 and "+" or "−") .. math.abs(e.d)
        cv:text(0, y + 8, dtxt, "small", e.d > 0 and "success" or "danger", "left", 48)
        local txt = (r and r.n or "(removed)") .. " · by " .. U.name(e.by) .. " · " .. U.ago(e.t, now)
        cv:text(52, y + 8, txt, "small", i == 1 and "text" or "dim", "left", inp.w - 52 - 80)
        if r then
            local _, u = K.pill(cv, inp, "Undo", inp.w, y + 3, 28, { align_right = true })
            if u then undo = e.u end
        end
    end
    cv:done()
    if undo then S.op({ k = "undo", u = undo }) end
end

---------------------------------------------------------------------------------------------
-- Callbacks

local seen_win = nil

function on_init(ctx)
    app.set_tick_hz(10)
    S.on_init(ctx)
    local w = winner(S.doc)
    seen_win = w and w.id or nil
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U) end
end

-- Opened again after the app suspended it (another program was opened): everything here is
-- where it was; what this member made meanwhile is offered to the new session.
function on_resume(ctx)
    S.on_resume(ctx)
end

function on_suspend() S.flush_save() end

function on_peer_join(peer) U.remember_name(peer) end
function on_snapshot(payload, rev) S.on_snapshot(payload, rev) end
function on_host_change() S.on_host_change() end
function on_net(sender, msg) S.on_net(sender, msg) end

function on_tick(dt)
    local w = winner(S.doc)
    local wid = w and w.id or nil
    if wid and wid ~= seen_win then
        F.seq({ 523, 659, 784, 1047, 0, 784, { 1047, 400 } }, 0.12, "triangle", 0.2)
    end
    seen_win = wid
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local sub = #d.rows == 0 and "Add players or teams to start" or
        ("Round " .. d.round .. (d.target > 0 and (" · first to " .. fmt_score(d.target) .. " wins") or ""))
    K.header(ui, "crown", "Scoreboard", sub, function(cv, inp, rx)
        if #d.rows == 0 then return rx end
        local bw, nx = K.pill(cv, inp, "Next round", rx, 16, 34, { align_right = true, icon = "chevron_right" })
        if nx then S.op({ k = "round", d = 1, from_r = d.round }) end
        return rx - bw - 12
    end, { 240, 170, 40 })

    draw_standings(ui, now)
    if editing then draw_editor(ui) end
    if #d.rows == 0 then
        K.empty(ui, "crown", "No players yet", "Add a name below, or everyone here at once.")
    else
        draw_rows(ui)
    end

    -- add players, the step, the target
    ui.spacer(4)
    local narrow = K.compact(ui.viewport().w)
    if #d.rows < MAX_ROWS then
        ui.row(38, narrow and { -1, 80 } or { -1, 90, 150 })
        local v, enter = ui.textbox("add", new_name, "Player or team name…")
        new_name = U.cut(v, NAME_BYTES)
        if (ui.button("Add") or enter) and U.clean(new_name, NAME_BYTES) ~= "" then
            if add_row(U.clean(new_name, NAME_BYTES)) then new_name = "" end
        end
        if narrow then ui.row(38, { -1 }) end
        if ui.button("Add everyone here") then add_everyone() end
    end
    local cv, inp = K.block(ui, narrow and 130 or 64)
    cv:text(0, 4, "Step", "mini", "dim")
    local labels = {}
    for i, s in ipairs(STEPS) do labels[i] = tostring(s) end
    local sw = narrow and inp.w or math.min(220, inp.w * 0.4)
    local pick = K.segmented(cv, inp, labels, step_i, 0, 24, sw, 32)
    if pick then step_i = pick end
    local tx = narrow and 0 or sw + 20
    local ty = narrow and 66 or 0
    cv:text(tx, ty + 4, "Play to", "mini", "dim")
    local tl, ti = {}, 1
    for i, t in ipairs(TARGETS) do
        tl[i] = t == 0 and "–" or tostring(t)
        if t == d.target then ti = i end
    end
    local tp = K.segmented(cv, inp, tl, ti, tx, ty + 24, math.min(inp.w - tx, 360), 32)
    if tp and TARGETS[tp] ~= d.target then S.op({ k = "target", v = TARGETS[tp] }) end
    cv:done()

    draw_log(ui, now)

    if #d.rows > 0 then
        ui.spacer(4)
        local cv2, inp2 = K.block(ui, 40)
        local bw, r = K.pill(cv2, inp2, "Scores to zero", 0, 2, 30, { icon = "shuffle" })
        if r then S.op({ k = "reset" }) end
        local _, wpe = K.pill(cv2, inp2, "New game", bw + 8, 2, 30, { danger = true, icon = "delete" })
        if wpe then S.op({ k = "wipe" }) end
        cv2:done()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("crown", 6, h * 0.5 - 10, 20, "warning")
    local sorted = ranks(d)
    local parts = {}
    for i = 1, math.min(3, #sorted) do parts[#parts + 1] = sorted[i].n .. " " .. fmt_score(sorted[i].s) end
    local s = #parts > 0 and table.concat(parts, " · ") or "Scoreboard"
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave() S.flush_save() end
