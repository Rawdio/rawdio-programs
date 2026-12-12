-- Quiz Blitz: a live multiple-choice quiz game, in the style of Kahoot!.
--
-- Anyone writes a quiz (questions with two to four answers, one right, 10 to 30 seconds
-- each); quizzes are kept on the device that wrote them, and a sample one is built in.
-- Whoever runs a quiz is its quizmaster: they show one question at a time, everyone else
-- answers on their own screen against the clock, and a faster right answer scores more
-- (500 to 1000 points, plus a bonus for a streak). After each question: what everyone
-- picked, then the leaderboard; at the end, the podium.
--
-- The right answer stays on the quizmaster's device until the reveal: questions go out one
-- by one, answers go to the quizmaster only, and the quizmaster sends the results. Answer
-- times are each member's clock synced with the server; the quizmaster refuses a time more
-- than 0.4 s before the answer reached them.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M92 50C92 73.2 73.2 92 50 92C26.8 92 8 73.2 8 50C8 26.8 26.8 8 50 8C73.2 8 92 26.8 92 50Z", false, nil, 8.5 },
    { "M37 38C37 24 63 22 63 38C63 49 50 50 50 62", false, nil, 9.5 },
    { "M56.5 76C56.5 79.6 53.6 82.5 50 82.5C46.4 82.5 43.5 79.6 43.5 76C43.5 72.4 46.4 69.5 50 69.5C53.6 69.5 56.5 72.4 56.5 76Z", nil, false },
    icon = "chat",
}

local MAX_QS = 12
local Q_BYTES = 100
local A_BYTES = 40
local T_BYTES = 48
local MAX_PLAYERS = 31   -- with the quizmaster, the manifest's 32; keeps the snapshot under 4 KiB
local MAX_SAVED = 8
local READY_MS = 2500
local SLACK_MS = 400
local LIMITS = { 10, 20, 30 }

local TILE = {
    { 232, 88, 78 },   -- A coral
    { 30, 158, 148 },  -- B teal
    { 226, 164, 30 },  -- C amber
    { 128, 94, 218 },  -- D violet
}
local LETTER = { "A", "B", "C", "D" }

local SAMPLE = {
    title = "Sample: around the world",
    qs = {
        { t = "Which is the largest ocean on Earth?", a = { "Atlantic", "Indian", "Pacific", "Arctic" }, r = 3, lim = 20 },
        { t = "How many continents are there?", a = { "5", "6", "7", "8" }, r = 3, lim = 10 },
        { t = "Which planet is known as the Red Planet?", a = { "Venus", "Mars", "Jupiter" }, r = 2, lim = 10 },
        { t = "The Great Barrier Reef lies off the coast of…", a = { "Australia", "Brazil", "Japan", "Kenya" }, r = 1, lim = 20 },
        { t = "Water boils at 100 °C at sea level.", a = { "True", "False" }, r = 1, lim = 10 },
        { t = "Which is the longest river?", a = { "Amazon", "Nile", "Yangtze", "Danube" }, r = 2, lim = 20 },
    },
}

---------------------------------------------------------------------------------------------
-- A quiz (from the editor or the store), cleaned: { title, qs = { { t, a = {…}, r, lim } } }

local function clean_question(q)
    if type(q) ~= "table" then return nil end
    local t = U.str(q.t, Q_BYTES)
    if t == "" or type(q.a) ~= "table" then return nil end
    local a = {}
    for i = 1, math.min(#q.a, 4) do
        local s = U.str(q.a[i], A_BYTES)
        if s == "" then return nil end
        a[i] = s
    end
    if #a < 2 then return nil end
    local lim = U.int(q.lim, 5, 60) or 20
    return { t = t, a = a, r = U.int(q.r, 1, #a) or 1, lim = lim }
end

local function clean_quiz(z)
    if type(z) ~= "table" then return nil end
    local out = { title = U.str(z.title, T_BYTES), qs = {} }
    if type(z.qs) == "table" then
        for i = 1, math.min(#z.qs, MAX_QS) do
            local q = clean_question(z.qs[i])
            if q then out.qs[#out.qs + 1] = q end
        end
    end
    if out.title == "" then out.title = "Untitled quiz" end
    return out
end

---------------------------------------------------------------------------------------------
-- Document (only the quizmaster writes it, but for taking or freeing the seat)
--   gm (quizmaster, 0 = none), title, n (questions), qi (current, 0 in the lobby),
--   phase ("idle" | "lobby" | "q" | "reveal" | "board" | "end"),
--   q = { t, a, lim, st (answers open at) }, ans = { [id] = true } (answered this question),
--   right, dist = { n per answer }, gain = { [id] = points this question },
--   scores, streak, names = { [id] = … }

local hosts_seen = {}

local function new_doc()
    return { gm = 0, title = "", n = 0, qi = 0, phase = "idle", ans = {}, right = 0, dist = {}, gain = {},
        scores = {}, streak = {}, names = {} }
end

local function reset_game(doc)
    doc.qi = 0
    doc.phase = "lobby"
    doc.q = nil
    doc.ans, doc.right, doc.dist, doc.gain = {}, 0, {}, {}
    doc.scores, doc.streak, doc.names = {}, {}, {}
end

-- Back to no quiz at all (what check makes of a document without a quizmaster).
local function clear(doc)
    for key in pairs(doc) do doc[key] = nil end
    for key, v in pairs(new_doc()) do doc[key] = v end
end

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "host" then
        if doc.gm ~= 0 and doc.gm ~= from then return false end
        local n = U.int(op.n, 1, MAX_QS)
        if not n then return false end
        doc.gm = from
        doc.title = U.clean(op.title, T_BYTES)
        doc.n = n
        reset_game(doc)
        return true
    elseif k == "free" then
        -- the quizmaster left: a host frees the seat
        if not hosts_seen[from] or doc.gm == 0 or op.id ~= doc.gm then return false end
        clear(doc)
        return true
    end
    if doc.gm == 0 or from ~= doc.gm then return false end
    if k == "quit" then
        clear(doc)
        return true
    elseif k == "ask" then
        local qi = U.int(op.qi, 1, doc.n)
        local q = clean_question(op.q)
        local st = U.int(op.st, 0, 1 << 52)
        if not qi or not q or not st or qi ~= doc.qi + 1 then return false end
        if doc.phase ~= "lobby" and doc.phase ~= "reveal" and doc.phase ~= "board" then return false end
        q.r = nil   -- never in the document before the reveal
        q.st = st
        doc.q = q
        doc.qi = qi
        doc.phase = "q"
        doc.ans, doc.right, doc.dist, doc.gain = {}, 0, {}, {}
        return true
    elseif k == "got" then
        local id = U.int(op.id, 1, 1 << 52)
        if not id or doc.phase ~= "q" or op.qi ~= doc.qi or doc.ans[id] or id == doc.gm then return false end
        if not doc.scores[id] and count(doc.scores) >= MAX_PLAYERS then return false end
        doc.ans[id] = true
        doc.scores[id] = doc.scores[id] or 0
        local nm = U.clean(op.n, 24)
        if nm ~= "" then doc.names[id] = nm end
        return true
    elseif k == "reveal" then
        if doc.phase ~= "q" or op.qi ~= doc.qi or not doc.q then return false end
        local right = U.int(op.right, 1, #doc.q.a)
        if not right or type(op.dist) ~= "table" or type(op.gain) ~= "table" then return false end
        doc.right = right
        doc.dist = {}
        for i = 1, #doc.q.a do doc.dist[i] = U.int_or(op.dist[i], 0, MAX_PLAYERS, 0) end
        doc.gain = {}
        for id in pairs(doc.scores) do
            local g = doc.ans[id] and U.int_or(op.gain[id], 0, 2000, 0) or 0
            doc.gain[id] = g
            doc.scores[id] = doc.scores[id] + g
            doc.streak[id] = g > 0 and (doc.streak[id] or 0) + 1 or 0
        end
        doc.phase = "reveal"
        return true
    elseif k == "board" then
        if doc.phase ~= "reveal" or op.qi ~= doc.qi then return false end
        doc.phase = "board"
        return true
    elseif k == "finish" then
        if doc.phase ~= "reveal" and doc.phase ~= "board" then return false end
        doc.phase = "end"
        return true
    elseif k == "again" then
        local n = U.int(op.n, 1, MAX_QS)
        if not n or doc.phase ~= "end" then return false end
        doc.title = U.clean(op.title, T_BYTES)
        doc.n = n
        reset_game(doc)
        return true
    end
    return false
end

local PHASES = { idle = true, lobby = true, q = true, reveal = true, board = true, ["end"] = true }

local function check(d)
    local out = new_doc()
    out.gm = U.int_or(d.gm, 0, 1 << 52, 0)
    if out.gm == 0 then return out end
    out.title = U.str(d.title, T_BYTES)
    out.n = U.int_or(d.n, 1, MAX_QS, 1)
    out.qi = U.int_or(d.qi, 0, out.n, 0)
    out.phase = PHASES[d.phase] and d.phase or "lobby"
    if out.phase == "idle" then out.phase = "lobby" end
    local q = clean_question(d.q)
    if q and type(d.q) == "table" then
        q.r = nil
        q.st = U.int_or(d.q.st, 0, 1 << 52, 0)
        out.q = q
    elseif out.phase == "q" or out.phase == "reveal" then
        out.phase = "lobby"
    end
    local function ids(t, lo, hi)
        local o = {}
        if type(t) ~= "table" then return o end
        local n = 0
        for id, v in pairs(t) do
            if n >= MAX_PLAYERS then break end
            if U.int(id, 1, 1 << 52) and U.int(v, lo, hi) then
                o[id] = v
                n = n + 1
            end
        end
        return o
    end
    out.scores = ids(d.scores, 0, 1 << 30)
    out.streak = ids(d.streak, 0, 1000)
    local gain = ids(d.gain, 0, 2000)
    for id, v in pairs(gain) do if out.scores[id] then out.gain[id] = v end end
    if type(d.ans) == "table" then
        for id, v in pairs(d.ans) do
            if v == true and out.scores[id] then out.ans[id] = true end
        end
    end
    if type(d.names) == "table" then
        for id, v in pairs(d.names) do
            if out.scores[id] then
                local s = U.str(v, 24)
                if s ~= "" then out.names[id] = s end
            end
        end
    end
    if out.q then
        out.right = U.int_or(d.right, 0, #out.q.a, 0)
        if type(d.dist) == "table" then
            for i = 1, #out.q.a do out.dist[i] = U.int_or(d.dist[i], 0, MAX_PLAYERS, 0) end
        end
    end
    if out.phase == "reveal" and out.right == 0 then out.phase = "board" end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check })

---------------------------------------------------------------------------------------------
-- Quizzes on this device (store keys "quiz1".."quiz8")

local saved = {}   -- { key, quiz }

local function load_saved()
    saved = {}
    if not store then return end
    local ok, keys = pcall(store.keys)
    if not ok or type(keys) ~= "table" then return end
    table.sort(keys)
    for _, k in ipairs(keys) do
        if type(k) == "string" and k:match("^quiz%d+$") then
            local ok2, v = pcall(store.get, k)
            local z = ok2 and clean_quiz(v) or nil
            if z then saved[#saved + 1] = { key = k, quiz = z } end
        end
    end
end

local function save_quiz(key, z)
    if not store then return false, "This program can't save on this device" end
    if not key then
        local used = {}
        for _, s in ipairs(saved) do used[s.key] = true end
        for i = 1, MAX_SAVED do
            if not used["quiz" .. i] then
                key = "quiz" .. i
                break
            end
        end
        if not key then return false, "Eight quizzes is the most: delete one first" end
    end
    local ok, err = pcall(store.set, key, z)
    if not ok then return false, "Could not save: " .. tostring(err) end
    load_saved()
    return true
end

local function delete_quiz(key)
    if store then pcall(store.del, key) end
    load_saved()
end

---------------------------------------------------------------------------------------------
-- The quizmaster's side: the quiz being played and the answers that came in

local playing = nil   -- the quiz (with right answers), on the quizmaster's device only
local got = {}        -- [id] = { a, t } for the current question

local function gm_me() return S.doc.gm ~= 0 and S.doc.gm == net.me() end

local function players()
    local out = {}
    for _, id in ipairs(net.peers()) do
        if id ~= S.doc.gm then out[#out + 1] = id end
    end
    return out
end

local function start_quiz(z)
    if #z.qs == 0 then return end
    playing = z
    got = {}
    if S.doc.gm == net.me() and S.doc.phase == "end" then
        S.op({ k = "again", title = z.title, n = #z.qs })
    else
        S.op({ k = "host", title = z.title, n = #z.qs })
    end
end

local function ask_next()
    local d = S.doc
    if not playing then return end
    local qi = d.qi + 1
    local q = playing.qs[qi]
    if not q then return end
    got = {}
    S.op({ k = "ask", qi = qi, q = { t = q.t, a = q.a, lim = q.lim }, st = net.server_time() + READY_MS })
end

local function reveal()
    local d = S.doc
    if not playing or d.phase ~= "q" then return end
    local q = playing.qs[d.qi]
    if not q then return end
    local dist, gain = {}, {}
    for i = 1, #q.a do dist[i] = 0 end
    local lim_ms = q.lim * 1000
    for id, g in pairs(got) do
        dist[g.a] = (dist[g.a] or 0) + 1
        if g.a == q.r then
            local e = U.clamp(g.t - d.q.st, 0, lim_ms)
            local pts = math.floor(1000 - 500 * e / lim_ms + 0.5)
            local st = d.streak[id] or 0
            gain[id] = pts + math.min(st, 5) * 100
        else
            gain[id] = 0
        end
    end
    S.op({ k = "reveal", qi = d.qi, right = q.r, dist = dist, gain = gain })
end

-- An answer reached the quizmaster.
local function take_answer(id, qi, a, t)
    local d = S.doc
    if d.phase ~= "q" or qi ~= d.qi or got[id] or id == d.gm or not d.q then return end
    if not d.scores[id] and count(d.scores) >= MAX_PLAYERS then return end   -- the room is full
    a = U.int(a, 1, #d.q.a)
    t = U.int(t, 0, 1 << 52)
    if not a or not t then return end
    local now = net.server_time()
    if now < d.q.st or now > d.q.st + d.q.lim * 1000 + 600 then return end
    got[id] = { a = a, t = U.clamp(t, math.max(d.q.st, now - SLACK_MS), now) }
    S.op({ k = "got", qi = qi, id = id, n = U.name(id) })
end

---------------------------------------------------------------------------------------------
-- The player's side

local my_answer = {}   -- [qi] = answer index this member picked

local function answer(i)
    local d = S.doc
    if d.phase ~= "q" or my_answer[d.qi] or gm_me() then return end
    local now = net.server_time()
    if now < d.q.st or now > d.q.st + d.q.lim * 1000 then return end
    my_answer[d.qi] = i
    F.at(0, 660, 40, "triangle", 0.14)
    if d.gm == net.me() then return end
    S.send({ qz = 1, qi = d.qi, a = i, t = now }, d.gm)
end

local function name_of(id)
    if id == net.me() or (net.name and net.name(id)) then return U.name(id) end
    return S.doc.names[id] or U.name(id)
end

local function ranking(doc)
    local rows = {}
    for id, s in pairs(doc.scores) do rows[#rows + 1] = { id = id, s = s, g = doc.gain[id] or 0 } end
    table.sort(rows, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return a.id < b.id
    end)
    return rows
end

---------------------------------------------------------------------------------------------
-- The editor

local edit = nil   -- { key, quiz, sel (question), err }

local function blank_question()
    return { t = "", a = { "", "", "", "" }, r = 1, lim = 20 }
end

local function open_editor(entry)
    if entry then
        local z = clean_quiz(entry.quiz)
        for _, q in ipairs(z.qs) do
            while #q.a < 4 do q.a[#q.a + 1] = "" end
        end
        edit = { key = entry.key, quiz = z, sel = 1 }
    else
        edit = { key = nil, quiz = { title = "", qs = { blank_question() } }, sel = 1 }
    end
    if #edit.quiz.qs == 0 then edit.quiz.qs[1] = blank_question() end
end

-- The quiz as it will be saved: empty answers dropped; nil and a reason when it can't be.
local function edited_quiz()
    local z = { title = U.clean(edit.quiz.title, T_BYTES), qs = {} }
    if z.title == "" then return nil, "Give the quiz a title" end
    for i, q in ipairs(edit.quiz.qs) do
        local t = U.clean(q.t, Q_BYTES)
        local a, r = {}, nil
        for j = 1, 4 do
            local s = U.clean(q.a[j], A_BYTES)
            if s ~= "" then
                a[#a + 1] = s
                if j == q.r then r = #a end
            end
        end
        if t ~= "" or #a > 0 then
            if t == "" then return nil, "Question " .. i .. " has no question", i end
            if #a < 2 then return nil, "Question " .. i .. " needs two answers or more", i end
            if not r then return nil, "Question " .. i .. ": the right answer is empty", i end
            z.qs[#z.qs + 1] = { t = t, a = a, r = r, lim = q.lim }
        end
    end
    if #z.qs == 0 then return nil, "Write a question first", 1 end
    return z
end

local function draw_editor(ui)
    local z = edit.quiz
    K.section(ui, edit.key and "Edit quiz" or "New quiz")
    local tv = ui.textbox("title", z.title, "Quiz title")
    z.title = U.cut(tv, T_BYTES)
    -- the questions as numbered chips
    local cv, inp = K.block(ui, 44)
    local x = 0
    local pick = nil
    for i = 1, #z.qs do
        local w, hit = K.pill(cv, inp, tostring(i), x, 4, 34, { active = i == edit.sel, w = 40 })
        if hit then pick = i end
        x = x + w + 6
    end
    if #z.qs < MAX_QS and x + 40 <= inp.w then
        local _, add = K.pill(cv, inp, "", x, 4, 34, { icon = "add", w = 40 })
        if add then
            z.qs[#z.qs + 1] = blank_question()
            pick = #z.qs
        end
    end
    cv:done()
    if pick then edit.sel = pick end
    local q = z.qs[edit.sel]
    local qv = ui.textbox("q" .. edit.sel, q.t, "Question " .. edit.sel)
    q.t = U.cut(qv, Q_BYTES)
    for j = 1, 4 do
        ui.row(38, { 52, -1 })
        if ui.button(LETTER[j], { primary = q.r == j }) then q.r = j end
        local av = ui.textbox("a" .. edit.sel .. "_" .. j, q.a[j], j <= 2 and ("Answer " .. LETTER[j]) or
            ("Answer " .. LETTER[j] .. " (optional)"))
        q.a[j] = U.cut(av, A_BYTES)
    end
    local cv2, inp2 = K.block(ui, 44)
    cv2:text(0, 12, "The right answer is " .. LETTER[q.r] .. " · time", "mini", "dim")
    local labels = {}
    local li = 2
    for i, l in ipairs(LIMITS) do
        labels[i] = l .. " s"
        if l == q.lim then li = i end
    end
    local tw = math.min(220, inp2.w - 200)
    local p = K.segmented(cv2, inp2, labels, li, inp2.w - tw, 4, tw, 34)
    if p then q.lim = LIMITS[p] end
    cv2:done()
    if edit.err then K.note(ui, edit.err, "danger") end
    ui.row(38, { -1, 150, 90, 90 })
    ui.label("")
    local rm = ui.button("Delete question")
    local cancel = ui.button("Cancel")
    local save = ui.button("Save", { primary = true })
    if rm then
        if #z.qs > 1 then
            table.remove(z.qs, edit.sel)
            edit.sel = math.min(edit.sel, #z.qs)
        else
            z.qs[1] = blank_question()
        end
    elseif cancel then
        edit = nil
    elseif save then
        local quiz, why, at = edited_quiz()
        if not quiz then
            edit.err = why
            if at then edit.sel = at end
        else
            local ok, err = save_quiz(edit.key, quiz)
            if ok then edit = nil else edit.err = err end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing the game

local function tiles(ui, q, opts)
    -- opts: { pick (my answer), right, dist, click, total }
    local W = ui.viewport().w
    local n = #q.a
    local cols = (W >= 560 and n > 2) and 2 or (W >= 560 and n or 1)
    if n == 2 and W >= 560 then cols = 2 end
    local gap = 10
    local tw = math.floor((W - (cols - 1) * gap) / cols)
    local th = W >= 560 and 92 or 64
    local rows = (n + cols - 1) // cols
    local cv, inp = K.block(ui, rows * (th + gap))
    local clicked = nil
    local maxd = 0
    if opts.dist then for i = 1, n do maxd = math.max(maxd, opts.dist[i] or 0) end end
    for i = 1, n do
        local x = ((i - 1) % cols) * (tw + gap)
        local y = ((i - 1) // cols) * (th + gap)
        local base = TILE[i]
        local dim = (opts.right and opts.right > 0 and i ~= opts.right) or (opts.pick and opts.pick ~= i)
        local hit = opts.click and U.inside(inp, x, y, tw, th)
        if hit then cv:claim() end
        local col = dim and U.mix(base, K.T.surface, 0.7) or (hit and inp.pointer == "mouse" and U.mix(base, { 255, 255, 255 }, 0.12) or base)
        cv:rect(x, y + 4, tw, th - 4, U.mix(base, { 0, 0, 0 }, dim and 0.6 or 0.35), 14)
        cv:rect(x, y, tw, th - 4, col, 14)
        cv:circle(x + 30, y + (th - 4) * 0.5, 17, U.alpha({ 255, 255, 255 }, dim and 40 or 70))
        cv:text(x + 30, y + (th - 4) * 0.5 - 10, LETTER[i], "medium", "white", "center")
        local rx = x + tw - 16
        if opts.dist then
            local c = opts.dist[i] or 0
            cv:text(rx, y + (th - 4) * 0.5 - 10, tostring(c), "medium", "white", "right")
            rx = rx - 44
        end
        if opts.right and opts.right == i then
            cv:icon("check", rx - 24, math.floor(y + (th - 4) * 0.5 - 12), 24, "white")
            rx = rx - 30
        end
        cv:text(x + 58, y + (th - 4) * 0.5 - 10, q.a[i], W >= 560 and "medium" or "small", "white", "left", rx - x - 66)
        if hit and inp.mouse_clicked then clicked = i end
    end
    cv:done()
    return clicked
end

-- text cut into lines of at most maxw (a word too long for a line is cut with an ellipsis).
local function wrap(cv, text, size, maxw)
    local lines, cur = {}, ""
    for word in text:gmatch("%S+") do
        local try = cur == "" and word or (cur .. " " .. word)
        if cur ~= "" and cv:measure(try, size) > maxw then
            lines[#lines + 1] = cur
            cur = word
        else
            cur = try
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    return lines
end

local head_h = 112   -- the question card's height, from the last frame (it depends on the lines)

local function draw_question_head(ui, d, now)
    local cv, inp = K.block(ui, head_h + 8)
    local tw = inp.w - 180
    local size = inp.w >= 560 and "large" or "medium"
    local lines = wrap(cv, d.q.t, size, tw)
    if #lines > 2 and size == "large" then
        size = "medium"
        lines = wrap(cv, d.q.t, size, tw)
    end
    local _, lh = cv:measure("Ag", size)
    lh = math.ceil(lh * 1.15)
    local want = math.max(112, 40 + #lines * lh + 18)
    if want ~= head_h then
        head_h = want
        ui.request_frame()
    end
    K.card(cv, 0, 0, inp.w, head_h, { r = 18 })
    cv:text(20, 14, "Question " .. d.qi .. " of " .. d.n, "mini", "dim")
    local ty = math.floor(40 + (head_h - 58 - #lines * lh) * 0.5)
    for i, l in ipairs(lines) do
        cv:text(inp.w * 0.5, ty + (i - 1) * lh, l, size, "text", "center", tw)
    end
    -- the clock
    local lim_ms = d.q.lim * 1000
    local left = d.q.st + lim_ms - now
    local cx, cy = inp.w - 50, math.floor(head_h * 0.5 + 2)
    if d.phase == "q" then
        if now < d.q.st then
            cv:text(cx, cy - 12, "Ready", "small", "dim", "center")
        else
            local frac = U.clamp(left / lim_ms, 0, 1)
            cv:ring(cx, cy, 24, 30, 0, 360, K.well)
            if frac > 0 then
                cv:ring(cx, cy, 24, 30, -90, -90 + 360 * frac, frac < 0.25 and "danger" or "accent")
            end
            cv:text(cx, cy - 12, tostring(math.max(0, math.ceil(left / 1000))), "medium", "text", "center")
        end
    end
    cv:done()
end

local function draw_lobby(ui, d)
    local ps = players()
    local cv, inp = K.block(ui, 190)
    K.card(cv, 0, 0, inp.w, 182, { r = 18, color = U.mix(K.panel, K.T.accent, 0.12) })
    cv:text(inp.w * 0.5, 24, d.title ~= "" and d.title or "Quiz", "title", "text", "center", inp.w - 40)
    cv:text(inp.w * 0.5, 68, U.plural(d.n, "question") .. " · hosted by " .. (d.gm == net.me() and "you" or name_of(d.gm)),
        "small", "dim", "center", inp.w - 40)
    if #ps > 0 then
        local w = math.min(#ps, 12) * 26
        K.avatar_stack(cv, math.floor((inp.w - w) * 0.5), 120, 16, ps, 12)
    end
    cv:text(inp.w * 0.5, 148, #ps == 0 and "Waiting for players…" or (U.plural(#ps, "player") .. " ready"), "small",
        "text", "center")
    cv:done()
    if gm_me() then
        local cv2, inp2 = K.block(ui, 52)
        local _, go = K.pill(cv2, inp2, "Start the quiz", inp2.w * 0.5 + 80, 6, 40,
            { primary = true, icon = "play", align_right = true, w = 160, disabled = #ps == 0 })
        if go then ask_next() end
        cv2:done()
    else
        K.note(ui, "The quiz starts when " .. name_of(d.gm) .. " says. Get your fingers ready!", "dim")
    end
end

local function draw_q(ui, d, now)
    draw_question_head(ui, d, now)
    local mine = my_answer[d.qi]
    if now < d.q.st then
        ui.wake_in(d.q.st - now + 5)
        K.note(ui, "Read the question… the answers come up in a moment", "dim")
        return
    end
    local picked = tiles(ui, d.q, { pick = mine, click = not mine and not gm_me() })
    if picked then answer(picked) end
    -- everyone who answered, and everyone here who could still
    local all, n = {}, 0
    for id in pairs(d.ans) do all[id] = true end
    for _, id in ipairs(players()) do all[id] = true end
    local total = count(all)
    n = count(d.ans)
    local line = n .. " of " .. total .. " answered"
    if mine then line = "Locked in: " .. LETTER[mine] .. " · " .. line end
    if gm_me() then line = line .. " · results show when time is up or everyone answered" end
    K.note(ui, line, mine and "accent" or "dim")
    if gm_me() then
        local cv, inp = K.block(ui, 44)
        local _, r = K.pill(cv, inp, "Show the answer now", 0, 4, 34, { icon = "skip_next" })
        if r then reveal() end
        cv:done()
    end
    -- keys 1-4 / a-d
    if not mine and not gm_me() then
        local cvk = ui.canvas(1, { bare = true })
        for i = 1, #d.q.a do
            if cvk:key_pressed(tostring(i)) or cvk:key_pressed(LETTER[i]:lower()) then answer(i) end
        end
        cvk:done()
    end
end

local function my_result_banner(ui, d)
    if gm_me() or d.scores[net.me()] == nil and not my_answer[d.qi] then return end
    local g = d.gain[net.me()] or 0
    local mine = my_answer[d.qi]
    local cv, inp = K.block(ui, 70)
    local ok = g > 0
    local col = ok and { 46, 170, 100 } or (mine and { 210, 70, 70 } or { 120, 120, 130 })
    K.card(cv, 0, 0, inp.w, 62, { r = 16, color = col })
    local title = ok and ("Correct!  +" .. g) or (mine and "Not this time" or "Too slow!")
    cv:text(20, 10, title, "large", "white", "left", inp.w - 200)
    local st = d.streak[net.me()] or 0
    local sub = ok and (st >= 2 and ("Answer streak: " .. st) or "Nice one") or "Next one's yours"
    cv:text(20, 40, sub, "mini", "white", "left", inp.w - 200)
    -- rank
    local rank = 0
    for i, r in ipairs(ranking(d)) do if r.id == net.me() then rank = i end end
    if rank > 0 then cv:text(inp.w - 20, 18, "#" .. rank .. " · " .. (d.scores[net.me()] or 0), "medium", "white", "right") end
    cv:done()
end

local function draw_reveal(ui, d, now)
    draw_question_head(ui, d, now)
    my_result_banner(ui, d)
    tiles(ui, d.q, { right = d.right, dist = d.dist })
    if gm_me() then
        local cv, inp = K.block(ui, 52)
        local last = d.qi >= d.n
        local _, nx = K.pill(cv, inp, last and "Final results" or "Leaderboard", inp.w, 6, 40,
            { primary = true, align_right = true, icon = "chevron_right" })
        if nx then S.op(last and { k = "finish" } or { k = "board", qi = d.qi }) end
        cv:done()
    end
end

local function draw_rows(ui, rows, first, last, show_gain)
    if last < first then return end
    local cv, inp = K.block(ui, (last - first + 1) * 52)
    for i = first, last do
        local r = rows[i]
        local y = (i - first) * 52
        local me = r.id == net.me()
        K.card(cv, 0, y, inp.w, 46, { r = 12, border = me and "accent" or nil })
        cv:text(18, y + 12, tostring(i), "medium", i <= 3 and "warning" or "dim")
        K.avatar(cv, 66, y + 23, 14, r.id, name_of(r.id))
        cv:text(90, y + 13, me and "You" or name_of(r.id), "small", "text", "left", inp.w - 280)
        if show_gain and r.g > 0 then cv:text(inp.w - 110, y + 15, "+" .. r.g, "mini", "success", "right") end
        local st = S.doc.streak[r.id] or 0
        if st >= 3 then cv:text(inp.w - 170, y + 15, st .. " in a row", "mini", "warning", "right") end
        cv:text(inp.w - 18, y + 12, tostring(r.s), "medium", "text", "right")
    end
    cv:done()
end

local function draw_board(ui, d)
    K.section(ui, "Leaderboard", "after question " .. d.qi .. " of " .. d.n)
    local rows = ranking(d)
    local n = math.min(#rows, 5)
    draw_rows(ui, rows, 1, n, true)
    -- me, when I'm not in the top five
    for i = n + 1, #rows do
        if rows[i].id == net.me() then draw_rows(ui, rows, i, i, true) end
    end
    if gm_me() then
        local cv, inp = K.block(ui, 52)
        local _, nx = K.pill(cv, inp, "Next question", inp.w, 6, 40, { primary = true, align_right = true, icon = "play" })
        if nx then ask_next() end
        cv:done()
    end
end

local function draw_end(ui, d, now)
    local rows = ranking(d)
    -- the podium
    local cv, inp = K.block(ui, 250)
    local W = inp.w
    local pw = math.min(170, math.floor((W - 40) / 3))
    local cx = W * 0.5
    local spots = { { 2, cx - pw * 1.5 - 10, 120 }, { 1, cx - pw * 0.5, 160 }, { 3, cx + pw * 0.5 + 10, 90 } }
    for _, s in ipairs(spots) do
        local r = rows[s[1]]
        local x, ph = math.floor(s[2]), s[3]
        local y = 240 - ph
        local col = s[1] == 1 and { 232, 182, 40 } or (s[1] == 2 and { 170, 176, 190 } or { 196, 126, 70 })
        cv:rect(x, y, pw, ph, col, 10)
        cv:text(x + pw * 0.5, y + 10, tostring(s[1]), "title", "white", "center")
        if r then
            K.avatar(cv, x + pw * 0.5, y - 46, 18, r.id, name_of(r.id))
            if s[1] == 1 then cv:icon("crown", math.floor(x + pw * 0.5 - 12), y - 92, 24, "warning") end
            cv:text(x + pw * 0.5, y - 24, r.id == net.me() and "You" or name_of(r.id), "small", "text", "center", pw)
            cv:text(x + pw * 0.5, y + 50, tostring(r.s), "small", "white", "center", pw)
        end
    end
    cv:done()
    if #rows > 3 then
        K.section(ui, "Everyone")
        draw_rows(ui, rows, 4, math.min(#rows, 12), false)
    end
    if gm_me() then
        local cv2, inp2 = K.block(ui, 52)
        local bw, again = K.pill(cv2, inp2, "Play again", inp2.w, 6, 40, { primary = true, align_right = true, icon = "shuffle" })
        if again and playing then start_quiz(playing) end
        local _, done = K.pill(cv2, inp2, "Close the quiz", inp2.w - bw - 8, 6, 40, { align_right = true })
        if done then S.op({ k = "quit" }) end
        cv2:done()
    end
end

local function draw_home(ui)
    if edit then
        draw_editor(ui)
        return
    end
    -- the quizzes to run
    K.section(ui, "Run a quiz", "you'll be the quizmaster")
    local list = { { key = nil, quiz = SAMPLE, sample = true } }
    for _, s in ipairs(saved) do list[#list + 1] = s end
    local cv, inp = K.block(ui, #list * 66)
    local act = nil
    for i, e in ipairs(list) do
        local y = (i - 1) * 66
        K.card(cv, 0, y, inp.w, 58, { r = 14 })
        cv:rect(14, y + 12, 34, 34, TILE[(i - 1) % 4 + 1], 10)
        cv:text(31, y + 20, tostring(#e.quiz.qs), "small", "white", "center")
        local rx = inp.w - 14
        local bw, play = K.pill(cv, inp, "Play", rx, y + 13, 32, { primary = true, align_right = true, icon = "play" })
        if play then act = { "play", e } end
        rx = rx - bw - 8
        if not e.sample then
            if K.icon_button(cv, inp, "edit", rx - 16, y + 29, { size = 18, r = 16 }) then act = { "edit", e } end
            if K.icon_button(cv, inp, "delete", rx - 52, y + 29, { size = 18, r = 16 }) then act = { "del", e } end
            rx = rx - 72
        end
        cv:text(60, y + 10, e.quiz.title, "small", "text", "left", rx - 70)
        cv:text(60, y + 32, U.plural(#e.quiz.qs, "question") .. (e.sample and " · built in" or " · on this device"), "mini",
            "dim", "left", rx - 70)
    end
    cv:done()
    if act then
        if act[1] == "play" then start_quiz(act[2].quiz)
        elseif act[1] == "edit" then open_editor(act[2])
        else delete_quiz(act[2].key) end
    end
    local cv2, inp2 = K.block(ui, 48)
    local _, new = K.pill(cv2, inp2, "Write a quiz", 0, 6, 36, { icon = "add", disabled = #saved >= MAX_SAVED })
    if new then open_editor(nil) end
    if not store then cv2:text(inp2.w, 16, "Saving needs the storage permission", "mini", "muted", "right") end
    cv2:done()
    K.note(ui, "How it plays: you show one question at a time and everyone else answers on their own screen. "
        .. "A right answer scores 500 to 1000 points (the quicker, the more), plus a bonus for a streak.", "dim")
end

---------------------------------------------------------------------------------------------
-- Sound: watch the phases

local seen = { phase = "idle", qi = 0, tick = -1 }

local function watch(now)
    local d = S.doc
    if d.phase ~= seen.phase or d.qi ~= seen.qi then
        if d.phase == "q" then
            F.seq({ 523, 784 }, 0.09, "triangle", 0.16)
        elseif d.phase == "reveal" and not gm_me() then
            local g = d.gain[net.me()] or 0
            if g > 0 then F.seq({ 784, 988, { 1319, 260 } }, 0.09, "sine", 0.2)
            elseif my_answer[d.qi] then F.at(0, 150, 380, "square", 0.14) end
        elseif d.phase == "end" then
            F.seq({ 523, 659, 784, 1047, 0, 784, { 1047, 500 } }, 0.12, "triangle", 0.2)
        end
        seen.phase, seen.qi = d.phase, d.qi
    end
    -- the last five seconds tick
    if d.phase == "q" and d.q and now >= d.q.st then
        local left = (d.q.st + d.q.lim * 1000 - now) // 1000
        if left ~= seen.tick and left >= 0 and left < 5 then F.at(0, 1200, 18, "square", 0.06) end
        seen.tick = left
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    hosts_seen[net.host_id()] = true
    load_saved()
    S.on_init(ctx)
    seen.phase, seen.qi = S.doc.phase, S.doc.qi
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, hosts_seen, my_answer, open_editor) end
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
-- Whether id is in the program now.
local function present(id)
    for _, p in ipairs(net.peers()) do if p == id then return true end end
    return false
end

function on_host_change(new_host)
    hosts_seen[new_host] = true
    S.on_host_change()
    -- the quizmaster left with the old host: the new host frees the seat
    if net.is_host() and S.doc.gm ~= 0 and not present(S.doc.gm) then S.op({ k = "free", id = S.doc.gm }) end
end

function on_peer_leave(id)
    if net.is_host() and S.doc.gm == id then S.op({ k = "free", id = id }) end
end

function on_net(sender, msg)
    if S.on_net(sender, msg) then return end
    if type(msg) == "table" and msg.qz == 1 and gm_me() then take_answer(sender, msg.qi, msg.a, msg.t) end
end

function on_tick(dt)
    local d = S.doc
    local now = net.server_time()
    -- a quizmaster whose program restarted has lost the quiz: give the seat back
    if gm_me() and not playing and d.phase ~= "idle" then S.op({ k = "quit" }) end
    -- time is up, or everyone answered: show the answer
    if gm_me() and d.phase == "q" and d.q then
        local everyone = #players() > 0 and count(got) >= #players()
        if now >= d.q.st + d.q.lim * 1000 + 300 or (everyone and now >= d.q.st) then reveal() end
    end
    watch(now)
    F.tick(dt)
    app.set_tick_hz((F.busy() or d.phase == "q") and 30 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    if d.phase == "q" and d.q then K.step(ui, 100) end
    local sub
    if d.phase == "idle" then
        sub = "A live quiz: everyone answers on their own screen, quick right answers score most"
    else
        sub = (d.title ~= "" and d.title or "Quiz") .. " · " .. (gm_me() and "you're the quizmaster" or
            ("quizmaster " .. name_of(d.gm)))
    end
    K.header(ui, ICON, "Quiz Blitz", sub, nil, TILE[4])
    if d.phase == "idle" then
        draw_home(ui)
    elseif d.phase == "lobby" then
        draw_lobby(ui, d)
    elseif d.phase == "q" and d.q then
        draw_q(ui, d, now)
    elseif d.phase == "reveal" and d.q then
        draw_reveal(ui, d, now)
    elseif d.phase == "board" then
        draw_board(ui, d)
    elseif d.phase == "end" then
        draw_end(ui, d, now)
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("chat", 6, h * 0.5 - 10, 20, TILE[4])
    local s = "Quiz Blitz"
    if d.phase == "lobby" then s = "Quiz Blitz · " .. d.title .. " starts soon"
    elseif d.phase == "q" and d.q then
        local left = math.max(0, math.ceil((d.q.st + d.q.lim * 1000 - now) / 1000))
        s = "Q" .. d.qi .. " · " .. left .. " s left" .. (my_answer[d.qi] and " · answered" or " · answer now!")
        K.step(ui, 500)
    elseif d.phase == "reveal" or d.phase == "board" then
        s = "Q" .. d.qi .. " · you have " .. (d.scores[net.me()] or 0)
    elseif d.phase == "end" then
        local r = ranking(d)[1]
        s = r and ("Quiz over · " .. name_of(r.id) .. " wins") or "Quiz over"
    end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave() S.flush_save() end
