-- Planning Poker: estimate a task together without anchoring on the first number said.
--
-- Everyone picks a card face down; when all have picked (or someone reveals early) the cards
-- turn over together and the program shows the spread: average, median, the most common
-- card and how close the room is. Talk it over, re-vote, or move to the next item. Three
-- decks: Fibonacci, T-shirt sizes and hours. The last few results stay listed.
--
-- Cards are face down on screen only: the program is for honest teams, and a member with
-- the inspector open could read a vote before the reveal.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M12 26L50 14L68 72L30 84Z", false, nil, 7.5 },
    { "M48 22L84 30L72 90L36 82Z", nil, nil, 7.5 },
    icon = "tag",
}

local TOPIC_BYTES = 120
local MAX_HIST = 6
local FLIP_MS = 420
local STAGGER_MS = 90

local DECKS = {
    { name = "Fibonacci", cards = { "0", "1", "2", "3", "5", "8", "13", "21", "40", "?", "Pass" } },
    { name = "T-shirt", cards = { "XS", "S", "M", "L", "XL", "XXL", "?", "Pass" } },
    { name = "Hours", cards = { "1", "2", "4", "8", "16", "24", "40", "?", "Pass" } },
}

---------------------------------------------------------------------------------------------
-- Document
--   deck, topic, round, votes = { [id] = card index }, shown, st (revealed at), auto,
--   hist = { { s = topic, r = result } }

local function new_doc()
    return { deck = 1, topic = "", round = 1, votes = {}, shown = false, st = 0, auto = true, hist = {} }
end

local function deck(doc) return DECKS[doc.deck] or DECKS[1] end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "vote" then
        local c = U.int(op.c, 0, #deck(doc).cards)
        if not c or op.r ~= doc.round or doc.shown then return false end
        doc.votes[from] = c ~= 0 and c or nil
        return true
    elseif k == "reveal" then
        local t = U.int(op.t, 0, 1 << 52)
        if doc.shown or not t or op.r ~= doc.round then return false end
        doc.shown = true
        doc.st = t
        return true
    elseif k == "revote" then
        if op.r ~= doc.round then return false end
        doc.round = doc.round + 1
        doc.votes = {}
        doc.shown = false
        return true
    elseif k == "next" then
        if op.r ~= doc.round then return false end
        if doc.shown and doc.topic ~= "" then
            local res = U.clean(op.res, 60)
            table.insert(doc.hist, 1, { s = doc.topic, r = res })
            while #doc.hist > MAX_HIST do table.remove(doc.hist) end
        end
        doc.round = doc.round + 1
        doc.topic = U.clean(op.s, TOPIC_BYTES)
        doc.votes = {}
        doc.shown = false
        return true
    elseif k == "topic" then
        doc.topic = U.clean(op.s, TOPIC_BYTES)
        return true
    elseif k == "deck" then
        local d = U.int(op.d, 1, #DECKS)
        if not d or d == doc.deck then return false end
        doc.deck = d
        doc.round = doc.round + 1
        doc.votes = {}
        doc.shown = false
        return true
    elseif k == "auto" then
        doc.auto = op.v == true
        return true
    elseif k == "clear" then
        if #doc.hist == 0 then return false end
        doc.hist = {}
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    out.deck = U.int_or(d.deck, 1, #DECKS, 1)
    out.topic = U.str(d.topic, TOPIC_BYTES)
    out.round = U.int_or(d.round, 1, 1 << 40, 1)
    out.shown = U.bool(d.shown)
    out.st = U.int_or(d.st, 0, 1 << 52, 0)
    out.auto = d.auto ~= false
    local n = #DECKS[out.deck].cards
    if type(d.votes) == "table" then
        local c = 0
        for id, v in pairs(d.votes) do
            if c >= 64 then break end
            if U.int(id, 1, 1 << 52) and U.int(v, 1, n) then
                out.votes[id] = v
                c = c + 1
            end
        end
    end
    if type(d.hist) == "table" then
        for _, h in ipairs(d.hist) do
            if #out.hist >= MAX_HIST then break end
            if type(h) == "table" then
                local s = U.str(h.s, TOPIC_BYTES)
                if s ~= "" then out.hist[#out.hist + 1] = { s = s, r = U.str(h.r, 60) } end
            end
        end
    end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "poker" })

---------------------------------------------------------------------------------------------
-- Results

local function voters(doc)
    local ids = {}
    for id in pairs(doc.votes) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

-- Everyone here and everyone who voted, those who voted first.
local function table_people(doc)
    local seen, out = {}, {}
    for _, id in ipairs(voters(doc)) do
        seen[id] = true
        out[#out + 1] = id
    end
    local rest = net.peers()
    table.sort(rest)
    for _, id in ipairs(rest) do
        if not seen[id] then out[#out + 1] = id end
    end
    return out
end

-- { counts = { [card] = n }, mode, mode_n, n (cards with a value), avg, median, agree }
local function stats(doc)
    local cards = deck(doc).cards
    local counts, nums, n, ord = {}, {}, 0, {}
    for _, c in pairs(doc.votes) do
        counts[c] = (counts[c] or 0) + 1
        local face = cards[c]
        if face ~= "?" and face ~= "Pass" then
            n = n + 1
            ord[#ord + 1] = c
            local v = tonumber(face)
            if v then nums[#nums + 1] = v end
        end
    end
    local mode, mode_n = nil, 0
    for c, k in pairs(counts) do
        local face = cards[c]
        if face ~= "?" and face ~= "Pass" and (k > mode_n or (k == mode_n and c > (mode or 0))) then
            mode, mode_n = c, k
        end
    end
    local r = { counts = counts, mode = mode, mode_n = mode_n, n = n }
    if #nums > 0 then
        local sum = 0
        for _, v in ipairs(nums) do sum = sum + v end
        r.avg = sum / #nums
    end
    if #ord > 0 then
        table.sort(ord)
        r.median = ord[(#ord + 1) // 2]
        r.lo, r.hi = ord[1], ord[#ord]
    end
    r.agree = n > 0 and mode_n / n or 0
    return r
end

local function fmt_num(v)
    if math.abs(v - math.floor(v + 0.5)) < 0.05 then return tostring(math.floor(v + 0.5)) end
    return string.format("%.1f", v)
end

local function result_text(doc)
    local st = stats(doc)
    local cards = deck(doc).cards
    if st.n == 0 then return "no estimate" end
    local s = cards[st.mode]
    if st.avg then s = s .. " (avg " .. fmt_num(st.avg) .. ")" end
    return s
end

---------------------------------------------------------------------------------------------
-- Drawing

local next_topic = ""
local seen_shown = false

local function card_face(cv, x, y, w, h, label, opts)
    opts = opts or {}
    local lift = opts.lift or 0
    y = y - lift
    if opts.shadow ~= false then cv:rect(x, y + 4, w, h, U.alpha({ 0, 0, 0 }, K.dark and 70 or 26), 10) end
    if opts.back then
        cv:rect(x, y, w, h, opts.mine and "accent" or U.mix(K.T.accent, K.T.surface, 0.35), 10)
        cv:rect(x + 5, y + 5, w - 10, h - 10, U.alpha({ 255, 255, 255 }, 40), 7)
        cv:icon("check", math.floor(x + w * 0.5 - 10), math.floor(y + h * 0.5 - 10), 20, "white")
        return
    end
    if opts.empty then
        cv:rect(x, y, w, h, K.line, 10)
        cv:rect(x + 1.5, y + 1.5, w - 3, h - 3, K.well, 8.5)
        return
    end
    local sel = opts.selected
    cv:rect(x, y, w, h, sel and "accent" or K.line, 10)
    cv:rect(x + 2, y + 2, w - 4, h - 4, sel and "accent_soft" or (opts.hover and K.card_hover or K.T.surface), 8)
    local size = #label <= 2 and (h >= 90 and "display" or "title") or (#label <= 3 and "large" or "small")
    if w < 46 and #label > 2 then size = "mini" end
    local _, th = cv:measure(label, size)
    cv:text(x + w * 0.5, y + (h - th) * 0.5, label, size, sel and "accent" or "text", "center", w - 6)
end

local function draw_table(ui, now)
    local d = S.doc
    local cards = deck(d).cards
    local people = table_people(d)
    local W = ui.viewport().w
    local cw, ch = 64, 92
    local gap = 14
    local per_row = math.max(1, math.floor((W + gap) / (cw + gap)))
    local rows = (#people + per_row - 1) // per_row
    local H = rows * (ch + 46)
    local cv, inp = K.block(ui, H)
    local animating = false
    for i, id in ipairs(people) do
        local row = (i - 1) // per_row
        local col = (i - 1) % per_row
        local in_row = math.min(per_row, #people - row * per_row)
        local x0 = math.floor((inp.w - (in_row * (cw + gap) - gap)) * 0.5)
        local x = x0 + col * (cw + gap)
        local y = row * (ch + 46) + 6
        local v = d.votes[id]
        if d.shown and v then
            -- a flip: the back narrows, the face widens
            local e = now - d.st - (i - 1) * STAGGER_MS
            if e < FLIP_MS then
                animating = true
                local f = math.max(0, e) / FLIP_MS
                local s = math.abs(1 - 2 * f)
                local fw = math.max(2, math.floor(cw * s))
                local fx = x + math.floor((cw - fw) * 0.5)
                if f < 0.5 then
                    card_face(cv, fx, y, fw, ch, "", { back = true, mine = id == net.me(), shadow = false })
                else
                    card_face(cv, fx, y, fw, ch, cards[v], { shadow = false })
                end
            else
                local st = stats(d)
                card_face(cv, x, y, cw, ch, cards[v], { selected = v == st.mode and st.mode_n > 1 })
            end
        elseif v then
            card_face(cv, x, y, cw, ch, "", { back = true, mine = id == net.me() })
        else
            card_face(cv, x, y, cw, ch, "", { empty = true })
            cv:text(x + cw * 0.5, y + ch * 0.5 - 8, "…", "medium", "muted", "center")
        end
        local nm = U.name(id)
        if id == net.me() and nm ~= "You" then nm = "You" end
        cv:text(x + cw * 0.5, y + ch + 10, nm, "mini", v and "text" or "dim", "center", cw + gap - 2)
    end
    cv:done()
    if animating then K.step(ui, 33) end
end

local function draw_stats(ui)
    local d = S.doc
    local st = stats(d)
    local cards = deck(d).cards
    if st.n == 0 then
        K.note(ui, "Nobody gave a number.", "dim")
        return
    end
    local cv, inp = K.block(ui, 150)
    K.card(cv, 0, 0, inp.w, 142, { r = 16 })
    local consensus = st.mode_n == st.n and st.n > 1
    -- tiles: the most common, average, median, agreement
    local tiles = {
        { "Most common", cards[st.mode] },
        { "Average", st.avg and fmt_num(st.avg) or "–" },
        { "Range", st.lo and (cards[st.lo] .. (st.hi ~= st.lo and ("–" .. cards[st.hi]) or "")) or "–" },
        { "Agreement", math.floor(st.agree * 100 + 0.5) .. "%" },
    }
    local narrow = inp.w < 520
    local n_t = narrow and 2 or 4
    local tw = (inp.w - 40) / n_t
    for i = 1, n_t do
        local t = tiles[i]
        local x = 20 + (i - 1) * tw
        cv:text(x, 18, t[1], "mini", "dim", "left", tw - 8)
        cv:text(x, 38, t[2], "title", (i == 1 and consensus) and "success" or "text", "left", tw - 8)
    end
    -- a histogram of the cards played
    local maxc = 0
    for _, k in pairs(st.counts) do maxc = math.max(maxc, k) end
    local used = {}
    for c = 1, #cards do if st.counts[c] then used[#used + 1] = c end end
    local bx, by, bh = 20, 96, 34
    local bw = math.min(64, (inp.w - 40) / math.max(1, #used) - 6)
    for i, c in ipairs(used) do
        local x = bx + (i - 1) * (bw + 6)
        local hh = math.max(4, math.floor(bh * st.counts[c] / maxc))
        cv:rect(x, by + bh - hh - 10, bw, hh, c == st.mode and "accent" or U.alpha(K.T.text, 50), 4)
        cv:text(x + bw * 0.5, by + bh - 8, cards[c] .. " ×" .. st.counts[c], "tiny", "dim", "center", bw + 4)
    end
    if consensus then cv:text(inp.w - 20, 20, "Consensus!", "small", "success", "right") end
    cv:done()
end

local function draw_hand(ui)
    local d = S.doc
    local cards = deck(d).cards
    local mine = d.votes[net.me()]
    local W = ui.viewport().w
    local n = #cards
    local gap = 8
    local cw = math.floor(U.clamp((W - (n - 1) * gap) / n, 40, 70))
    local per_row = math.max(1, math.floor((W + gap) / (cw + gap)))
    local rows = (n + per_row - 1) // per_row
    local ch = math.floor(cw * 1.4)
    local cv, inp = K.block(ui, rows * (ch + 14) + 10)
    local picked = nil
    for i, face in ipairs(cards) do
        local row = (i - 1) // per_row
        local col = (i - 1) % per_row
        local in_row = math.min(per_row, n - row * per_row)
        local x = math.floor((inp.w - (in_row * (cw + gap) - gap)) * 0.5) + col * (cw + gap)
        local y = row * (ch + 14) + 12
        local hov = U.hovered(inp, x, y - 8, cw, ch + 8)
        card_face(cv, x, y, cw, ch, face, { selected = mine == i, hover = hov, lift = (mine == i and 10) or (hov and 4 or 0) })
        if U.clicked(inp, x, y - 8, cw, ch + 8) then picked = i end
    end
    cv:done()
    if picked then
        S.op({ k = "vote", r = d.round, c = mine == picked and 0 or picked })
        F.at(0, 900, 25, "triangle", 0.1)
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    S.on_init(ctx)
    seen_shown = S.doc.shown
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

local auto_wait = 0

function on_tick(dt)
    local d = S.doc
    if d.shown and not seen_shown then
        for i = 0, 3 do F.at(i * STAGGER_MS / 1000, 1200 + i * 80, 14, "noise", 0.08) end
    end
    seen_shown = d.shown
    -- everyone here voted: the host turns the cards over after a breath
    if net.is_host() and d.auto and not d.shown then
        local all = true
        local peers = net.peers()
        for _, id in ipairs(peers) do if not d.votes[id] then all = false break end end
        if all and #peers > 1 then
            auto_wait = auto_wait + dt
            if auto_wait >= 0.8 then
                auto_wait = 0
                S.op({ k = "reveal", r = d.round, t = net.server_time() })
            end
        else
            auto_wait = 0
        end
    end
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local people = table_people(d)
    local n_votes = #voters(d)
    local sub = d.shown and "Cards are up" or
        (n_votes .. " of " .. #people .. " picked" .. (d.auto and " · cards turn when everyone has" or ""))
    K.header(ui, ICON, "Planning Poker", sub, function(cv, inp, rx)
        local x = rx
        if d.shown then
            local bw, rv = K.pill(cv, inp, "Vote again", x, 16, 34, { align_right = true, icon = "shuffle" })
            if rv then S.op({ k = "revote", r = d.round }) end
            x = x - bw - 8
        else
            local bw, go = K.pill(cv, inp, "Reveal", x, 16, 34,
                { primary = true, align_right = true, disabled = n_votes == 0 })
            if go then S.op({ k = "reveal", r = d.round, t = now }) end
            x = x - bw - 8
        end
        return x
    end)

    -- what we are estimating
    local cv, inp = K.block(ui, 64)
    K.card(cv, 0, 0, inp.w, 56, { r = 14 })
    cv:text(18, 8, "Estimating", "tiny", "dim")
    cv:text(18, 26, d.topic ~= "" and d.topic or "Say what you're estimating, or add it below", "small",
        d.topic ~= "" and "text" or "dim", "left", inp.w - 36)
    cv:done()

    draw_table(ui, now)
    if d.shown then
        draw_stats(ui)
    else
        K.section(ui, "Your card", d.votes[net.me()] and "Tap it again to take it back" or nil)
        draw_hand(ui)
    end

    ui.spacer(6)
    K.section(ui, "Next item")
    ui.row(38, { -1, 120 })
    local v, enter = ui.textbox("next", next_topic, "Ticket or task…")
    next_topic = U.cut(v, TOPIC_BYTES)
    if ui.button(d.shown and "Next" or "Start", { primary = d.shown }) or enter then
        S.op({ k = "next", r = d.round, s = U.clean(next_topic, TOPIC_BYTES), res = result_text(d) })
        next_topic = ""
    end
    local cv2, inp2 = K.block(ui, 44)
    local labels = {}
    for i, dk in ipairs(DECKS) do labels[i] = dk.name end
    local pick = K.segmented(cv2, inp2, labels, d.deck, 0, 4, math.min(inp2.w, 360), 34)
    if pick and pick ~= d.deck then S.op({ k = "deck", d = pick }) end
    cv2:done()
    local auto = ui.toggle("Turn the cards over when everyone has picked", d.auto)
    if auto ~= d.auto then S.op({ k = "auto", v = auto }) end

    if #d.hist > 0 then
        ui.spacer(6)
        K.section(ui, "Estimated")
        local cv3, inp3 = K.block(ui, #d.hist * 40)
        for i, hh in ipairs(d.hist) do
            local y = (i - 1) * 40
            K.card(cv3, 0, y, inp3.w, 34, { r = 10 })
            local rw = cv3:measure(hh.r, "small")
            cv3:text(inp3.w - 14, y + 8, hh.r, "small", "accent", "right")
            cv3:text(14, y + 8, hh.s, "small", "text", "left", inp3.w - rw - 44)
        end
        cv3:done()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("tag", 6, h * 0.5 - 10, 20, "accent")
    local s
    if d.shown then
        s = "Cards up: " .. result_text(d)
    else
        s = #voters(d) .. " of " .. #table_people(d) .. " picked" .. (d.votes[net.me()] and "" or " · pick a card")
    end
    if d.topic ~= "" then s = d.topic .. " · " .. s end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave() S.flush_save() end
