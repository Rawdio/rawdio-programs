-- Quiz Buzzer: a game-show buzzer for quiz nights in voice.
--
-- One person takes the quizmaster's seat: they read a question out loud (or type it), open
-- the buzzers, and judge answers. Everyone else gets a big button (or the space bar). Who
-- pressed first is decided by when they pressed, on the clock every member shares with the
-- server, not by whose packet arrived first; the program's host records each press and
-- refuses one claiming to be more than 0.4 s older than when it reached the host. A right
-- answer scores; a wrong one passes the turn to the next in line.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M19 66H81C84.9 66 88 69.1 88 73V77C88 80.9 84.9 84 81 84H19C15.1 84 12 80.9 12 77V73C12 69.1 15.1 66 19 66Z", nil, false },
    { "M22 58C22 30 78 30 78 58Z", nil, false },
    { "M50 6L50 17M20 14L27 23M80 14L73 23", false, nil, 7.5 },
    icon = "mic",
}

local Q_BYTES = 160
local MAX_BUZZ = 16
local MAX_SCORES = 40
local SLACK_MS = 400

---------------------------------------------------------------------------------------------
-- Document
--   qm (quizmaster id, 0 = nobody), round, q (question), open, ot (opened at),
--   buzz = { { id, t, r = 0 | 1 right | -1 wrong } } in press order,
--   scores = { [id] = points }, names = { [id] = name } (for people who left), pts, pen

local hosts_seen = {}

local function new_doc()
    return { qm = 0, round = 0, q = "", open = false, ot = 0, buzz = {}, scores = {}, names = {}, pts = 1, pen = 0 }
end

local function buzzed(doc, id)
    for i, b in ipairs(doc.buzz) do
        if b.id == id then return i end
    end
    return nil
end

-- The one answering now: the first press not judged yet (after no right answer).
local function answering(doc)
    for i, b in ipairs(doc.buzz) do
        if b.r == 1 then return nil end
        if b.r == 0 then return i end
    end
    return nil
end

local function solved(doc)
    for _, b in ipairs(doc.buzz) do if b.r == 1 then return b end end
    return nil
end

local function count_scores(doc)
    local n = 0
    for _ in pairs(doc.scores) do n = n + 1 end
    return n
end

local function add_points(doc, id, d, name)
    if not doc.scores[id] and count_scores(doc) >= MAX_SCORES then return end
    doc.scores[id] = U.clamp((doc.scores[id] or 0) + d, -9999, 9999)
    if name and name ~= "" then doc.names[id] = name end
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    local is_qm = doc.qm ~= 0 and from == doc.qm
    if k == "seat" then
        -- take the empty seat, or leave it
        if doc.qm == 0 then
            doc.qm = from
            doc.open = false
            return true
        elseif doc.qm == from then
            doc.qm = 0
            doc.open = false
            return true
        end
        return false
    elseif k == "free" then
        -- the quizmaster left: a host frees the seat
        if not hosts_seen[from] or doc.qm == 0 or op.id ~= doc.qm then return false end
        doc.qm = 0
        doc.open = false
        return true
    elseif k == "buzz" then
        if not hosts_seen[from] then return false end
        local id, t, r = U.int(op.id, 1, 1 << 52), U.int(op.t, 0, 1 << 52), U.int(op.r, 0, 1 << 30)
        if not id or not t or r ~= doc.round or not doc.open or id == doc.qm then return false end
        if buzzed(doc, id) or #doc.buzz >= MAX_BUZZ or solved(doc) then return false end
        t = math.max(t, doc.ot)
        local at = #doc.buzz + 1
        for i, b in ipairs(doc.buzz) do
            -- an unjudged press made earlier goes ahead; a judged one keeps its place
            if b.r == 0 and (t < b.t or (t == b.t and id < b.id)) then
                at = i
                break
            end
        end
        table.insert(doc.buzz, at, { id = id, t = t, r = 0 })
        local nm = U.clean(op.n, 40)
        if nm ~= "" then doc.names[id] = nm end
        return true
    end
    if not is_qm then return false end
    if k == "next" then
        doc.round = doc.round + 1
        doc.q = U.clean(op.q, Q_BYTES)
        doc.open = false
        doc.buzz = {}
        return true
    elseif k == "open" then
        local t = U.int(op.t, 0, 1 << 52)
        if not t or doc.open or solved(doc) then return false end
        doc.open = true
        -- reopening after wrong answers keeps the queue
        if #doc.buzz == 0 then doc.ot = t end
        return true
    elseif k == "close" then
        if not doc.open then return false end
        doc.open = false
        return true
    elseif k == "judge" then
        local i = U.int(op.i, 1, #doc.buzz)
        local v = op.v == 1 and 1 or (op.v == -1 and -1 or nil)
        if not i or not v or answering(doc) ~= i then return false end
        local b = doc.buzz[i]
        b.r = v
        if v == 1 then
            add_points(doc, b.id, doc.pts)
            doc.open = false
        elseif doc.pen > 0 then
            add_points(doc, b.id, -doc.pen)
        end
        return true
    elseif k == "adj" then
        local id = U.int(op.id, 1, 1 << 52)
        local d = U.int(op.d, -100, 100)
        if not id or not d or d == 0 then return false end
        add_points(doc, id, d, U.clean(op.n, 40))
        return true
    elseif k == "rules" then
        local pts, pen = U.int(op.pts, 1, 10), U.int(op.pen, 0, 10)
        if not pts or not pen then return false end
        doc.pts, doc.pen = pts, pen
        return true
    elseif k == "reset" then
        doc.scores = {}
        doc.names = {}
        doc.round = 0
        doc.q = ""
        doc.buzz = {}
        doc.open = false
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    out.qm = U.int_or(d.qm, 0, 1 << 52, 0)
    out.round = U.int_or(d.round, 0, 1 << 30, 0)
    out.q = U.str(d.q, Q_BYTES)
    out.open = U.bool(d.open)
    out.ot = U.int_or(d.ot, 0, 1 << 52, 0)
    out.pts = U.int_or(d.pts, 1, 10, 1)
    out.pen = U.int_or(d.pen, 0, 10, 0)
    if type(d.buzz) == "table" then
        local seen = {}
        for _, b in ipairs(d.buzz) do
            if #out.buzz >= MAX_BUZZ then break end
            if type(b) == "table" then
                local id, t, r = U.int(b.id, 1, 1 << 52), U.int(b.t, 0, 1 << 52), U.int(b.r, -1, 1)
                if id and t and r and not seen[id] then
                    seen[id] = true
                    out.buzz[#out.buzz + 1] = { id = id, t = t, r = r }
                end
            end
        end
    end
    if type(d.scores) == "table" then
        local n = 0
        for id, v in pairs(d.scores) do
            if n >= MAX_SCORES then break end
            if U.int(id, 1, 1 << 52) and U.int(v, -9999, 9999) then
                out.scores[id] = v
                n = n + 1
            end
        end
    end
    if type(d.names) == "table" then
        for id, v in pairs(d.names) do
            if out.scores[id] or buzzed(out, id) then
                local s = U.str(v, 40)
                if s ~= "" then out.names[id] = s end
            end
        end
    end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check })

---------------------------------------------------------------------------------------------
-- Pressing

local q_text = ""
local pressed_round = -1   -- this device already sent a press this round
local pressed_at = 0
local press_flash = 0

local function host_buzz(id, t, round)
    local now = net.server_time()
    -- a press claiming a time long before it reached us, or one from the future, moves up
    t = U.clamp(t, now - SLACK_MS, now)
    local nm = U.name(id)
    S.op({ k = "buzz", id = id, t = t, r = round, n = nm })
end

local function press()
    local d = S.doc
    if d.qm == net.me() or pressed_round == d.round and buzzed(d, net.me()) then return end
    local t = net.server_time()
    press_flash = t
    if not d.open then return end
    pressed_round = d.round
    pressed_at = t
    if net.is_host() then
        host_buzz(net.me(), t, d.round)
    else
        S.send({ bz = 1, r = d.round, t = t }, net.host_id())
    end
end

-- The live name of someone here; the saved one of someone who left.
local function name_of(id)
    if id == net.me() or (net.name and net.name(id)) then return U.name(id) end
    return S.doc.names[id] or U.name(id)
end

---------------------------------------------------------------------------------------------
-- Sound: watch what changed

local seen = { round = -1, open = false, n = 0, judged = 0 }

local function judged_count(d)
    local n = 0
    for _, b in ipairs(d.buzz) do if b.r ~= 0 then n = n + 1 end end
    return n
end

local function watch()
    local d = S.doc
    if d.round ~= seen.round then
        seen.round = d.round
        seen.n = #d.buzz
        seen.judged = judged_count(d)
        seen.open = d.open
        return
    end
    if d.open and not seen.open then F.seq({ 660, 880 }, 0.07, "sine", 0.18) end
    seen.open = d.open
    if #d.buzz > seen.n then
        if seen.n == 0 then
            F.at(0, 196, 380, "square", 0.22)
            F.at(0, 147, 380, "square", 0.16)
        else
            F.at(0, 330, 60, "triangle", 0.15)
        end
    end
    seen.n = #d.buzz
    local j = judged_count(d)
    if j > seen.judged then
        local last = nil
        for _, b in ipairs(d.buzz) do if b.r ~= 0 then last = b end end
        if solved(d) then
            F.seq({ 784, 988, { 1319, 260 } }, 0.1, "sine", 0.22)
        elseif last then
            F.at(0, 110, 420, "square", 0.18)
        end
    end
    seen.judged = j
end

---------------------------------------------------------------------------------------------
-- Drawing

local RED = { 226, 60, 64 }

local function ordinal(n)
    local s = "th"
    if n % 100 < 11 or n % 100 > 13 then
        s = ({ "st", "nd", "rd" })[n % 10] or "th"
    end
    return n .. s
end

local function draw_question(ui, W)
    local d = S.doc
    local cv, inp = K.block(ui, 96)
    K.card(cv, 0, 0, inp.w, 88, { r = 16 })
    local label = d.round > 0 and ("Question " .. d.round) or "Waiting for the first question"
    local status, scol
    if solved(d) then
        status, scol = "Answered", "success"
    elseif d.open then
        status, scol = "Buzzers open", "danger"
    elseif #d.buzz > 0 then
        status, scol = "Buzzers closed", "dim"
    else
        status, scol = d.round > 0 and "Get ready…" or "", "dim"
    end
    cv:text(20, 14, label, "mini", "dim", "left", inp.w - 200)
    if status ~= "" then
        local sw = cv:measure(status, "tiny") + 26
        cv:rect(inp.w - 20 - sw, 12, sw, 22, U.alpha(d.open and RED or K.T.text, d.open and 50 or 22), 11)
        cv:circle(inp.w - 20 - sw + 11, 23, 3.5, scol)
        cv:text(inp.w - 20 - sw + 19, 16, status, "tiny", scol)
    end
    local q = d.q ~= "" and d.q or (d.round > 0 and "Listen to the quizmaster" or "")
    if d.qm == 0 then q = "Nobody is the quizmaster yet" end
    cv:text(20, 42, q, "medium", d.q ~= "" and "text" or "dim", "left", inp.w - 40)
    cv:done()
end

local function draw_button(ui, W, now)
    local d = S.doc
    local me = net.me()
    local my_i = buzzed(d, me)
    local first = my_i == 1
    local ans = answering(d)
    local R = math.floor(U.clamp(W * 0.22, 78, 112))
    local H = R * 2 + 70
    local cv, inp = K.block(ui, H)
    local cx, cy = math.floor(inp.w * 0.5), R + 14
    local can = d.open and not my_i
    local hit = U.inside(inp, cx - R, cy - R, R * 2, R * 2)
    if hit then cv:claim() end
    local down = hit and inp.mouse_down and can
    local base = can and RED or (my_i and (d.buzz[my_i].r == 1 and { 52, 180, 110 } or
        (d.buzz[my_i].r == -1 and { 120, 120, 130 } or { 240, 160, 40 })) or U.mix(K.T.surface, K.T.text, 0.18))
    cv:circle(cx, cy + 8, R + 6, U.alpha({ 0, 0, 0 }, K.dark and 110 or 50))
    cv:circle(cx, cy, R + 6, K.dark and { 30, 31, 36 } or { 70, 74, 86 })
    local push = down and 5 or 0
    cv:circle(cx, cy + 6, R, U.mix(base, { 0, 0, 0 }, 0.35))
    cv:circle(cx, cy + push, R, base)
    cv:circle(cx, cy + push - R * 0.18, R * 0.62, U.alpha({ 255, 255, 255 }, can and 34 or 18))
    local label = "BUZZ"
    if my_i then
        local b = d.buzz[my_i]
        label = b.r == 1 and "RIGHT" or (b.r == -1 and "WRONG" or ordinal(my_i))
    elseif not d.open then
        label = solved(d) and "DONE" or "WAIT"
    end
    local _, th = cv:measure(label, "display")
    cv:text(cx, cy + push - th * 0.5, label, "display", can and "white" or (my_i and "white" or "dim"), "center")
    -- the line under it
    local sub
    if my_i and ans == my_i then
        sub = "Your turn to answer!"
    elseif my_i then
        local b = d.buzz[my_i]
        sub = my_i == 1 and "You were first" or string.format("+%.2f s after the first", (b.t - d.buzz[1].t) / 1000)
        if b.r == 1 then sub = "You got it" elseif b.r == -1 then sub = "Not this time" end
    elseif d.open then
        sub = inp.pointer == "touch" and "Tap to buzz" or "Click or press space to buzz"
    elseif d.qm == 0 then
        sub = "Someone needs to be the quizmaster"
    else
        sub = "Buzzers open when the quizmaster says"
        if now - press_flash < 900 then sub = "Too early: wait for the buzzers to open" end
    end
    cv:text(cx, cy + R + 22, sub, "small", first and "success" or "dim", "center", inp.w - 20)
    if (hit and inp.mouse_clicked) or cv:key_pressed("space") then press() end
    cv:done()
end

local function draw_queue(ui, qm, now)
    local d = S.doc
    if #d.buzz == 0 then return end
    K.section(ui, "Who buzzed")
    local ans = answering(d)
    local cv, inp = K.block(ui, #d.buzz * 50)
    local t0 = d.buzz[1].t
    for i, b in ipairs(d.buzz) do
        local y = (i - 1) * 50
        local active = ans == i
        K.card(cv, 0, y, inp.w, 44, { r = 12, border = active and "accent" or nil })
        cv:text(16, y + 12, tostring(i), "small", "dim")
        K.avatar(cv, 52, y + 22, 13, b.id, name_of(b.id))
        local nm = name_of(b.id)
        if b.id == net.me() and nm ~= "You" then nm = nm .. " (you)" end
        local delta = i == 1 and "first" or string.format("+%.2f s", (b.t - t0) / 1000)
        local rx = inp.w - 14
        if qm and active then
            local _, ok = K.pill(cv, inp, "Right", rx, y + 7, 30, { primary = true, icon = "check", align_right = true })
            if ok then S.op({ k = "judge", i = i, v = 1 }) end
            local _, bad = K.pill(cv, inp, "Wrong", rx - 96, y + 7, 30, { danger = true, icon = "close", align_right = true })
            if bad then S.op({ k = "judge", i = i, v = -1 }) end
            rx = rx - 200
        elseif b.r ~= 0 then
            cv:icon(b.r == 1 and "check" or "close", rx - 20, y + 12, 20, b.r == 1 and "success" or "danger")
            rx = rx - 30
        elseif active then
            cv:text(rx, y + 14, "answering…", "mini", "accent", "right")
            rx = rx - 90
        end
        cv:text(rx, y + 14, delta, "mini", "dim", "right")
        cv:text(74, y + 12, nm, "small", b.r == -1 and "dim" or "text", "left", rx - 74 - 60)
    end
    cv:done()
end

local function draw_scores(ui, qm)
    local d = S.doc
    local rows = {}
    for id, v in pairs(d.scores) do rows[#rows + 1] = { id = id, v = v } end
    -- quizmasters see everyone here, to give points by hand
    if qm then
        for _, id in ipairs(net.peers()) do
            if id ~= d.qm and not d.scores[id] then rows[#rows + 1] = { id = id, v = 0 } end
        end
    end
    if #rows == 0 then return end
    table.sort(rows, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        return a.id < b.id
    end)
    K.section(ui, "Scores", d.pen > 0 and ("+" .. d.pts .. " right · −" .. d.pen .. " wrong") or ("+" .. d.pts .. " a right answer"))
    local cv, inp = K.block(ui, #rows * 46)
    local top = rows[1].v
    for i, r in ipairs(rows) do
        local y = (i - 1) * 46
        K.card(cv, 0, y, inp.w, 40, { r = 10 })
        K.avatar(cv, 26, y + 20, 12, r.id, name_of(r.id))
        if r.v == top and top > 0 then cv:icon("crown", 44, y + 10, 18, "warning") end
        local nm = name_of(r.id)
        local rx = inp.w - 14
        if qm then
            if K.icon_button(cv, inp, "add", rx - 14, y + 20, { size = 16, r = 14 }) then
                S.op({ k = "adj", id = r.id, d = 1, n = nm })
            end
            local _, m = K.pill(cv, inp, "−", rx - 34, y + 6, 28, { align_right = true, w = 28 })
            if m then S.op({ k = "adj", id = r.id, d = -1, n = nm }) end
            rx = rx - 72
        end
        cv:text(rx, y + 10, tostring(r.v), "medium", "text", "right")
        cv:text(r.v == top and top > 0 and 68 or 46, y + 11, nm, "small", "text", "left", rx - 120)
    end
    cv:done()
end

local function draw_qm_controls(ui)
    local d = S.doc
    K.section(ui, "Quizmaster")
    ui.row(38, { -1, 150 })
    local v, enter = ui.textbox("q", q_text, "Next question (optional)…")
    q_text = U.cut(v, Q_BYTES)
    if ui.button(d.round == 0 and "First question" or "Next question", { primary = d.round == 0 or solved(d) ~= nil })
       or enter then
        S.op({ k = "next", q = U.clean(q_text, Q_BYTES) })
        q_text = ""
    end
    local cv, inp = K.block(ui, 44)
    local x = 0
    if d.round > 0 then
        if d.open then
            local bw, c = K.pill(cv, inp, "Close buzzers", x, 4, 34, { icon = "lock" })
            if c then S.op({ k = "close" }) end
            x = x + bw + 8
        elseif not solved(d) then
            local bw, o = K.pill(cv, inp, #d.buzz > 0 and "Reopen buzzers" or "Open buzzers", x, 4, 34,
                { primary = true, icon = "play" })
            if o then S.op({ k = "open", t = net.server_time() }) end
            x = x + bw + 8
        end
    end
    local pts_lbl = "Points: " .. d.pts
    local bw, p = K.pill(cv, inp, pts_lbl, x, 4, 34, {})
    if p then S.op({ k = "rules", pts = d.pts % 5 + 1, pen = d.pen }) end
    x = x + bw + 8
    local bw2, pn = K.pill(cv, inp, d.pen > 0 and ("Wrong: −" .. d.pen) or "Wrong: no penalty", x, 4, 34, {})
    if pn then S.op({ k = "rules", pts = d.pts, pen = (d.pen + 1) % 4 }) end
    x = x + bw2 + 8
    cv:done()
    local cv2, inp2 = K.block(ui, 40)
    local _, r = K.pill(cv2, inp2, "Reset the game", 0, 2, 30, { danger = true, icon = "delete" })
    if r then S.op({ k = "reset" }) end
    cv2:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    hosts_seen[net.host_id()] = true
    S.on_init(ctx)
    seen.round = S.doc.round
    seen.n = #S.doc.buzz
    seen.judged = judged_count(S.doc)
    seen.open = S.doc.open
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
-- Whether id is in the program now.
local function present(id)
    for _, p in ipairs(net.peers()) do if p == id then return true end end
    return false
end

function on_host_change(new_host)
    hosts_seen[new_host] = true
    S.on_host_change()
    -- the quizmaster left with the old host: the new host frees the seat
    if net.is_host() and S.doc.qm ~= 0 and not present(S.doc.qm) then S.op({ k = "free", id = S.doc.qm }) end
end

function on_peer_leave(id)
    if net.is_host() and S.doc.qm == id then S.op({ k = "free", id = id }) end
end

function on_net(sender, msg)
    if S.on_net(sender, msg) then return end
    if type(msg) == "table" and msg.bz == 1 and net.is_host() then
        local r, t = U.int(msg.r, 0, 1 << 30), U.int(msg.t, 0, 1 << 52)
        if r and t and r == S.doc.round and S.doc.open and not buzzed(S.doc, sender) then
            host_buzz(sender, t, r)
        end
    end
end

function on_tick(dt)
    watch()
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    if now - press_flash < 900 then ui.wake_in(900 - (now - press_flash) + 5) end
    local qm = d.qm ~= 0 and d.qm == net.me()
    local sub
    if d.qm == 0 then
        sub = "Take the quizmaster's seat to run the quiz"
    elseif qm then
        sub = "You are the quizmaster"
    else
        sub = name_of(d.qm) .. " is the quizmaster"
    end
    K.header(ui, ICON, "Quiz Buzzer", sub, function(cv, inp, rx)
        if d.qm == 0 or qm then
            local bw, s = K.pill(cv, inp, qm and "Leave the seat" or "Be the quizmaster", rx, 16, 34,
                { primary = not qm, align_right = true, icon = qm and "leave" or "crown" })
            if s then S.op({ k = "seat" }) end
            return rx - bw - 12
        end
        return rx
    end, RED)
    ui.spacer(4)
    local W = ui.viewport().w
    draw_question(ui, W)
    if qm then
        draw_qm_controls(ui)
    else
        draw_button(ui, W, now)
    end
    draw_queue(ui, qm, now)
    draw_scores(ui, qm)
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local can = d.open and not buzzed(d, net.me()) and d.qm ~= net.me()
    -- the bar's own buzz button: buzz without opening the program
    local bw = 0
    if can then
        bw = 76
        local hit = U.inside(inp, inp.w - bw - 4, 4, bw, h - 8)
        if hit then cv:claim() end
        cv:rect(inp.w - bw - 4, 6, bw, h - 12, RED, (h - 12) * 0.5)
        cv:text(inp.w - bw * 0.5 - 4, h * 0.5 - 8, "BUZZ", "small", "white", "center")
        if hit and inp.mouse_clicked then press() end
    end
    cv:icon("mic", 6, h * 0.5 - 10, 20, d.open and RED or "dim")
    local s = d.round > 0 and ("Q" .. d.round .. " · " .. (d.open and "buzzers open" or (solved(d) and "answered" or "waiting")))
        or "Quiz Buzzer"
    local i = buzzed(d, net.me())
    if i then s = s .. " · you're " .. ordinal(i) end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 44 - bw)
    cv:done()
end

function on_leave() S.flush_save() end
