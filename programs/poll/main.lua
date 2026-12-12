-- Quick Poll: ask the people in the program a question and watch the answers come in.
--
-- Anyone can start a poll (2 to 6 answers, one or several choices, names shown or hidden).
-- Votes update live for everyone; the person who asked can close it, reopen it, or let the
-- program pick one answer at random (a short spin everyone sees). The last three polls stay.
--
-- State is a replicated document (lib/shared.lua): every vote is an op applied at once
-- everywhere and committed by the host to the late-join snapshot.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M20 16H80C84.4 16 88 19.6 88 24V26C88 30.4 84.4 34 80 34H20C15.6 34 12 30.4 12 26V24C12 19.6 15.6 16 20 16Z", nil, false },
    { "M20 41H54C58.4 41 62 44.6 62 49V51C62 55.4 58.4 59 54 59H20C15.6 59 12 55.4 12 51V49C12 44.6 15.6 41 20 41Z", nil, false },
    { "M20 66H68C72.4 66 76 69.6 76 74V76C76 80.4 72.4 84 68 84H20C15.6 84 12 80.4 12 76V74C12 69.6 15.6 66 20 66Z", nil, false },
    icon = "graphic_eq",
}

local MAX_POLLS = 3
local MAX_OPTS = 6
local Q_BYTES = 140
local OPT_BYTES = 60
local SPIN_MS = 2600

local scroll_top = false

---------------------------------------------------------------------------------------------
-- Document

local function find(doc, id)
    for i, p in ipairs(doc.polls) do
        if p.id == id then return p, i end
    end
    return nil
end

local function popcount(v)
    local n = 0
    while v ~= 0 do
        n = n + (v & 1)
        v = v >> 1
    end
    return n
end

local function can_manage(p, who)
    return who == p.by or who == net.host_id()
end

local function apply(doc, op, from)
    if type(op) ~= "table" or type(op.k) ~= "string" then return false end
    if op.k == "new" then
        local id = U.int(op.id, 1, 1 << 52)
        local q = U.clean(op.q, Q_BYTES)
        if not id or q == "" or find(doc, id) or type(op.o) ~= "table" then return false end
        local opts = {}
        for i = 1, math.min(#op.o, MAX_OPTS) do
            local s = U.clean(op.o[i], OPT_BYTES)
            if s ~= "" then opts[#opts + 1] = s end
        end
        if #opts < 2 then return false end
        table.insert(doc.polls, 1, {
            id = id, q = q, o = opts, by = from, t = U.int(op.t, 0, 1 << 52) or 0,
            multi = op.multi == true, hide = op.hide == true, closed = false, votes = {},
        })
        while #doc.polls > MAX_POLLS do table.remove(doc.polls) end
        return true
    end
    local p = find(doc, op.p)
    if not p then return false end
    if op.k == "vote" then
        local v = U.int(op.v, 0, (1 << #p.o) - 1)
        if not v or p.closed then return false end
        if not p.multi and popcount(v) > 1 then return false end
        p.votes[from] = v ~= 0 and v or nil
        return true
    elseif op.k == "close" or op.k == "reopen" then
        if not can_manage(p, from) then return false end
        p.closed = op.k == "close"
        return true
    elseif op.k == "pick" then
        local i = U.int(op.i, 1, #p.o)
        if not i or not can_manage(p, from) then return false end
        p.pick = i
        p.pick_t = U.int(op.t, 0, 1 << 52) or 0
        p.closed = true
        return true
    elseif op.k == "del" then
        if not can_manage(p, from) then return false end
        local _, idx = find(doc, p.id)
        table.remove(doc.polls, idx)
        return true
    end
    return false
end

-- A whole document (a snapshot or a saved copy): rebuilt from its valid parts.
local function check(d)
    local out = { polls = {} }
    if type(d.polls) ~= "table" then return out end
    for _, p in ipairs(d.polls) do
        if #out.polls >= MAX_POLLS then break end
        if type(p) == "table" and U.int(p.id, 1, 1 << 52) and type(p.o) == "table" then
            local opts = {}
            for i = 1, math.min(#p.o, MAX_OPTS) do
                local s = U.str(p.o[i], OPT_BYTES)
                if s ~= "" then opts[#opts + 1] = s end
            end
            local q = U.str(p.q, Q_BYTES)
            if #opts >= 2 and q ~= "" then
                local votes = {}
                if type(p.votes) == "table" then
                    for id, v in pairs(p.votes) do
                        if U.int(id, 1, 1 << 52) and U.int(v, 1, (1 << #opts) - 1) then votes[id] = v end
                    end
                end
                out.polls[#out.polls + 1] = {
                    id = p.id, q = q, o = opts, by = U.int_or(p.by, 0, 1 << 52, 0), t = U.int_or(p.t, 0, 1 << 52, 0),
                    multi = U.bool(p.multi), hide = U.bool(p.hide), closed = U.bool(p.closed), votes = votes,
                    pick = U.int(p.pick, 1, #opts), pick_t = U.int(p.pick_t, 0, 1 << 52),
                }
            end
        end
    end
    return out
end

S.setup({
    empty = function() return { polls = {} } end,
    apply = apply,
    check = check,
})

---------------------------------------------------------------------------------------------
-- Composer

local compose = nil -- { q, opts = {...}, multi, hide, err }

local function start_compose()
    compose = { q = "", opts = { "", "" }, multi = false, hide = false, err = nil }
end

local function submit_compose()
    local q = U.clean(compose.q, Q_BYTES)
    local opts = {}
    for _, s in ipairs(compose.opts) do
        s = U.clean(s, OPT_BYTES)
        if s ~= "" then opts[#opts + 1] = s end
    end
    if q == "" then
        compose.err = "Write a question first."
        return
    end
    if #opts < 2 then
        compose.err = "A poll needs at least two answers."
        return
    end
    local now = net.server_time()
    S.op({ k = "new", id = now, t = now, q = q, o = opts, multi = compose.multi, hide = compose.hide })
    compose = nil
    scroll_top = true
end

local function draw_compose(ui, w)
    local c = compose
    K.section(ui, "New poll")
    local q, enter = ui.textbox("q", c.q, "What should we ask?")
    c.q = U.cut(q, Q_BYTES)
    ui.spacer(4)
    for i = 1, #c.opts do
        if #c.opts > 2 then
            ui.row(36, { -1, 36 })
        else
            ui.row(36, { -1 })
        end
        local v, ent = ui.textbox("o" .. i, c.opts[i], "Answer " .. i)
        c.opts[i] = U.cut(v, OPT_BYTES)
        if #c.opts > 2 then
            if ui.button("×") then
                table.remove(c.opts, i)
                break
            end
        end
        if ent then enter = true end
    end
    ui.spacer(2)
    local cv, inp = K.block(ui, 40)
    if #c.opts < MAX_OPTS then
        local _, add = K.pill(cv, inp, "Add answer", 0, 4, 32, { icon = "add" })
        if add then c.opts[#c.opts + 1] = "" end
    else
        cv:text(0, 12, "Up to six answers", "mini", "muted")
    end
    cv:done()
    c.multi = ui.toggle("People can pick several", c.multi)
    c.hide = ui.toggle("Hide who voted for what", c.hide)
    if c.err then K.note(ui, c.err, "danger") end
    ui.spacer(6)
    ui.row(38, { -1, 120, 140 })
    ui.label("")
    if ui.button("Cancel") then compose = nil end
    if ui.button("Start poll", { primary = true }) or enter then
        if compose then submit_compose() end
    end
end

---------------------------------------------------------------------------------------------
-- Poll card

local function totals(p)
    local counts, voters, by_opt = {}, 0, {}
    for i = 1, #p.o do
        counts[i] = 0
        by_opt[i] = {}
    end
    for id, v in pairs(p.votes) do
        if math.type(v) == "integer" and v > 0 then
            voters = voters + 1
            for i = 1, #p.o do
                if v & (1 << (i - 1)) ~= 0 then
                    counts[i] = counts[i] + 1
                    local list = by_opt[i]
                    list[#list + 1] = id
                end
            end
        end
    end
    return counts, voters, by_opt
end

local function spin_index(p, now)
    if not p.pick or not p.pick_t then return nil, false end
    local e = now - p.pick_t
    if e < 0 or e >= SPIN_MS then return p.pick, false end
    local n = #p.o
    local total = n * 3 + (p.pick - 1)
    local f = e / SPIN_MS
    local eased = 1 - (1 - f) ^ 3
    return math.floor(eased * total) % n + 1, true
end

local ROW = 52

local function draw_poll(ui, p, featured)
    local now = net.server_time()
    local counts, voters, by_opt = totals(p)
    local maxc = 0
    for i = 1, #counts do maxc = math.max(maxc, counts[i]) end
    local mine = p.votes[net.me()] or 0
    local spin_i, spinning = spin_index(p, now)
    if spinning then K.step(ui, 50) end
    local manage = can_manage(p, net.me())

    local head_h = featured and 86 or 70
    local h = head_h + #p.o * (ROW + 8) + 56
    local cv, inp = K.block(ui, h)
    local W = inp.w
    K.card(cv, 0, 0, W, h - 8, { r = 16 })
    local x0, iw = 20, W - 40

    -- head: status chip, question, who asked
    local live = not p.closed
    local chip = live and "Live" or (p.pick and "Picked" or "Closed")
    local chip_col = live and "success" or (p.pick and "accent" or "muted")
    local cw = cv:measure(chip, "tiny") + 26
    cv:rect(x0, 18, cw, 22, U.alpha(live and { 60, 190, 120 } or K.T.text, live and 40 or 22), 11)
    cv:circle(x0 + 11, 29, 3.5, chip_col)
    cv:text(x0 + 19, 22, chip, "tiny", live and "success" or "dim")
    local meta = (p.multi and "Several answers · " or "") .. (p.hide and "Names hidden · " or "") ..
        U.name(p.by) .. " · " .. U.ago(p.t, now)
    cv:text(x0 + cw + 10, 22, meta, "mini", "dim", "left", iw - cw - 10)
    cv:text(x0, 46, p.q, featured and "medium" or "small", "text", "left", iw)

    -- answers
    local y = head_h
    for i, label in ipairs(p.o) do
        local bit = 1 << (i - 1)
        local picked = mine & bit ~= 0
        local hov = live and U.hovered(inp, x0, y, iw, ROW)
        local winner = (not live and counts[i] == maxc and maxc > 0) or (p.pick == i and not spinning)
        local lit = spin_i == i
        local bg = lit and U.mix(K.well, K.T.accent, 0.35) or (hov and K.card_hover or K.well)
        local inset = 0
        if picked then
            cv:rect(x0, y, iw, ROW, "accent", 12)
            inset = 2
        end
        cv:rect(x0 + inset, y + inset, iw - inset * 2, ROW - inset * 2, bg, 12 - inset)
        local frac = voters > 0 and counts[i] / voters or 0
        if frac > 0 then
            local fw = math.max(24, math.floor((iw - inset * 2) * frac))
            cv:rect(x0 + inset, y + inset, fw, ROW - inset * 2, U.alpha(K.T.accent, picked and 80 or 44), 12 - inset)
        end
        -- a radio (one answer) or a box (several)
        local bx, by = x0 + 26, y + ROW * 0.5
        if p.multi then
            cv:rect(bx - 9, by - 9, 18, 18, picked and "accent" or K.line, 5)
            if not picked then cv:rect(bx - 7.5, by - 7.5, 15, 15, K.T.surface, 4) end
            if picked then cv:icon("check", bx - 8, by - 8, 16, "on_accent") end
        else
            cv:circle(bx, by, 9, picked and "accent" or K.line)
            cv:circle(bx, by, picked and 4 or 7.5, picked and "on_accent" or K.T.surface)
        end
        local pct = voters > 0 and math.floor(frac * 100 + 0.5) or 0
        local right = string.format("%d%%", pct)
        local rw = cv:measure(right, "small")
        cv:text(x0 + iw - 16, y + 9, right, "small", winner and "text" or "dim", "right")
        cv:text(x0 + iw - 16, y + 30, U.plural(counts[i], "vote"), "tiny", "muted", "right")
        local ax = x0 + iw - 16 - math.max(rw, 44) - 12
        if not p.hide and #by_opt[i] > 0 and not K.compact(W) then
            local sw = math.min(#by_opt[i], 4) * 13 + 14
            K.avatar_stack(cv, ax - sw, y + ROW * 0.5, 10, by_opt[i], 4)
            ax = ax - sw - 10
        end
        local tx = x0 + 48
        if winner then
            cv:icon("crown", tx, y + ROW * 0.5 - 9, 18, "warning")
            tx = tx + 24
        end
        cv:text(tx, y + (ROW - 18) * 0.5, label, "small", "text", "left", ax - tx - 8)
        if live and U.clicked(inp, x0, y, iw, ROW) then
            local v = p.multi and (mine ~ bit) or (picked and 0 or bit)
            S.op({ k = "vote", p = p.id, v = v })
        end
        y = y + ROW + 8
    end

    -- foot: totals and the asker's controls
    local fy = y + 6
    local status = U.plural(voters, "person", "people") .. " voted"
    if p.pick and not spinning then status = status .. " · picked at random: " .. p.o[p.pick] end
    if spinning then status = "Picking…" end
    local bx = x0 + iw
    if manage then
        local _, del = K.pill(cv, inp, "", bx, fy, 30, { icon = "delete", align_right = true, w = 38 })
        if del then S.op({ k = "del", p = p.id }) end
        bx = bx - 46
        if not spinning then
            local narrow = K.compact(W)
            local bw, pick = K.pill(cv, inp, narrow and "" or "Pick one", bx, fy, 30,
                { icon = "shuffle", align_right = true, w = narrow and 38 or nil })
            if pick then
                S.op({ k = "pick", p = p.id, i = math.random(#p.o), t = net.server_time() })
            end
            bx = bx - bw - 8
            local label = live and "Close" or "Reopen"
            local cw2, tog = K.pill(cv, inp, narrow and "" or label, bx, fy, 30,
                { icon = live and "lock" or "edit", align_right = true, w = narrow and 38 or nil })
            if tog then S.op({ k = live and "close" or "reopen", p = p.id }) end
            bx = bx - cw2 - 8
        end
    end
    cv:text(x0, fy + 7, status, "mini", "dim", "left", bx - x0 - 12)
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ net.me())
    S.on_init(ctx)
    -- screenshot fixtures (lib/demo.lua is never part of a bundle)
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
function on_tick(dt) S.tick(dt) end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    if scroll_top then
        ui.scroll_to(0)
        scroll_top = false
    end
    local polls = S.doc.polls
    local n = #net.peers()
    K.header(ui, ICON, "Quick Poll",
        n > 1 and (U.plural(n, "person", "people") .. " here · votes update live") or "Ask a question, see answers live",
        function(cv, inp, rx)
            if compose then return rx end
            local bw, new = K.pill(cv, inp, "New poll", rx, 16, 34, { primary = true, icon = "add", align_right = true })
            if new then start_compose() end
            return rx - bw - 12
        end)
    ui.spacer(8)
    if compose then
        draw_compose(ui, w)
        ui.spacer(16)
    end
    if #polls == 0 and not compose then
        K.empty(ui, "graphic_eq", "No polls yet", "Start one: everyone here can vote, and results show as they come in.")
        return
    end
    for i, p in ipairs(polls) do
        if i == 2 then K.section(ui, "Earlier") end
        draw_poll(ui, p, i == 1)
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local p = S.doc.polls[1]
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    if p then
        local _, voters = totals(p)
        cv:icon("graphic_eq", 6, h * 0.5 - 10, 20, p.closed and "dim" or "accent")
        cv:text(34, h * 0.5 - 9, p.q, "small", "text", "left", inp.w - 140)
        cv:text(inp.w - 8, h * 0.5 - 8, U.plural(voters, "vote"), "mini", "dim", "right")
    else
        cv:text(8, h * 0.5 - 9, "Quick Poll · no poll yet", "small", "dim")
    end
    cv:done()
end

function on_leave() S.flush_save() end
