-- Focus Room: one focus timer for everyone in the program (Pomodoro style), alone or together.
--
-- Focus, then a short break, and a long break every fourth round. Anyone can start, pause,
-- skip or reset it; everyone sees the same second, because the timer is "started at this
-- server time with this much left". Each person can say what they are working on and tick
-- it off. A soft chime ends each phase. Today's focus time is counted on this device.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")

local PRESETS = {
    { label = "25 / 5", focus = 25, brk = 5, long = 15 },
    { label = "50 / 10", focus = 50, brk = 10, long = 20 },
    { label = "90 / 20", focus = 90, brk = 20, long = 30 },
}
local EVERY = 4
local TASK_BYTES = 80
local MAX_PEOPLE = 24

local MODES = {
    focus = { label = "Focus", color = "accent" },
    brk = { label = "Short break", color = "success" },
    long = { label = "Long break", color = "warning" },
}

---------------------------------------------------------------------------------------------
-- Document
--   preset, mode, ph (phase number), round (focus rounds done), run, start (server ms when
--   it last started), left (ms left at `start`), auto, people = { [id] = { task, done, t } }

local function phase_len(doc, mode)
    local p = PRESETS[doc.preset] or PRESETS[1]
    return (mode == "focus" and p.focus or (mode == "long" and p.long or p.brk)) * 60000
end

local function remaining(doc, now)
    if doc.run then return doc.left - (now - doc.start) end
    return doc.left
end

local function new_doc()
    local d = { preset = 1, mode = "focus", ph = 1, round = 0, run = false, start = 0, auto = true, people = {} }
    d.left = phase_len(d, "focus")
    return d
end

local function goto_mode(doc, mode, t, run)
    doc.mode = mode
    doc.ph = doc.ph + 1
    doc.left = phase_len(doc, mode)
    doc.start = t
    doc.run = run
end

local function next_mode(doc)
    if doc.mode == "focus" then
        return (doc.round % EVERY == 0) and "long" or "brk"
    end
    return "focus"
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local t = U.int(op.t, 0, 1 << 52)
    if not t then return false end
    local k = op.k
    if k == "start" then
        if doc.run then return false end
        doc.run = true
        doc.start = t
        return true
    elseif k == "pause" then
        if not doc.run then return false end
        doc.left = math.max(0, remaining(doc, t))
        doc.run = false
        return true
    elseif k == "reset" then
        doc.left = phase_len(doc, doc.mode)
        doc.run = false
        doc.start = t
        doc.ph = doc.ph + 1
        return true
    elseif k == "skip" or k == "adv" then
        -- adv: the phase ran out (the host says so, once: ph must match)
        if k == "adv" and op.ph ~= doc.ph then return false end
        local was_focus = doc.mode == "focus"
        if was_focus and k == "adv" then doc.round = doc.round + 1 end
        local m = next_mode(doc)
        local run = k == "adv" and doc.auto
        -- a phase that ran out starts the next one at the moment it ended
        local at = k == "adv" and (doc.start + doc.left) or t
        -- noticed late (nobody was here when it ended): the next phase starts now
        if t - at > 5000 then at = t end
        goto_mode(doc, m, at, run)
        return true
    elseif k == "mode" then
        local m = op.m
        if not MODES[m] or m == doc.mode then return false end
        goto_mode(doc, m, t, false)
        return true
    elseif k == "preset" then
        local p = U.int(op.p, 1, #PRESETS)
        if not p or p == doc.preset then return false end
        doc.preset = p
        if not doc.run then doc.left = phase_len(doc, doc.mode) end
        return true
    elseif k == "auto" then
        doc.auto = op.v == true
        return true
    elseif k == "task" then
        local p = doc.people[from] or { task = "", done = false }
        p.task = U.clean(op.task, TASK_BYTES)
        p.done = op.done == true and p.task ~= ""
        p.t = t
        doc.people[from] = p
        -- keep the most recent ones
        local n, oldest, oid = 0, nil, nil
        for id, q in pairs(doc.people) do
            n = n + 1
            if not oldest or (q.t or 0) < oldest then oldest, oid = q.t or 0, id end
        end
        if n > MAX_PEOPLE and oid then doc.people[oid] = nil end
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    out.preset = U.int_or(d.preset, 1, #PRESETS, 1)
    out.mode = MODES[d.mode] and d.mode or "focus"
    out.ph = U.int_or(d.ph, 0, 1 << 40, 1)
    out.round = U.int_or(d.round, 0, 1 << 30, 0)
    out.run = U.bool(d.run)
    out.start = U.int_or(d.start, 0, 1 << 52, 0)
    out.left = U.int_or(d.left, 0, phase_len(out, out.mode), phase_len(out, out.mode))
    out.auto = d.auto ~= false
    if type(d.people) == "table" then
        local n = 0
        for id, p in pairs(d.people) do
            if n >= MAX_PEOPLE then break end
            if U.int(id, 1, 1 << 52) and type(p) == "table" then
                out.people[id] = { task = U.str(p.task, TASK_BYTES), done = U.bool(p.done), t = U.int_or(p.t, 0, 1 << 52, 0) }
                n = n + 1
            end
        end
    end
    return out
end

S.setup({
    empty = new_doc,
    apply = apply,
    check = check,
    -- a timer that ran out while nobody was here comes back stopped
    restore = function(d)
        if d.run and d.start + d.left < net.server_time() then
            d.run = false
            d.left = phase_len(d, d.mode)
        end
        return d
    end,
    store_key = "room",
})

---------------------------------------------------------------------------------------------
-- Sound, stats, the host's phase change

local tones = {}  -- { at = seconds from now, f, d, g }
local clock_s = 0

local function chime(kind)
    if not audio then return end
    local notes = kind == "focus" and { 659, 784, 988 } or { 988, 784, 659 }
    for i, f in ipairs(notes) do
        tones[#tones + 1] = { at = clock_s + (i - 1) * 0.18, f = f, d = 260, g = 0.22 }
    end
end

local chimed_ph = 0
local stats = { day = 0, sec = 0, rounds = 0 }

local function load_stats()
    if not store then return end
    local ok, v = pcall(store.get, "stats")
    if ok and type(v) == "table" and math.type(v.day) == "integer" then
        stats.day, stats.sec, stats.rounds = v.day, U.int(v.sec, 0, 86400) or 0, U.int(v.rounds, 0, 1000) or 0
    end
end

local function credit_focus(sec)
    local today = U.day(net.server_time())
    if stats.day ~= today then stats = { day = today, sec = 0, rounds = 0 } end
    stats.sec = math.min(86400, stats.sec + sec)
    stats.rounds = stats.rounds + 1
    if store then pcall(store.set, "stats", stats) end
end

local adv_sent_ph = 0
local last_round = nil

local function watch(now)
    local d = S.doc
    local left = remaining(d, now)
    -- the phase ran out: everyone chimes once; the host moves the timer on
    if d.run and left <= 0 and chimed_ph ~= d.ph then
        chimed_ph = d.ph
        chime(d.mode == "focus" and "break" or "focus")
    end
    if d.run and left <= 0 and net.is_host() and adv_sent_ph ~= d.ph then
        adv_sent_ph = d.ph
        S.op({ k = "adv", ph = d.ph, t = now })
    end
    -- a focus round finished while I was here
    if last_round and d.round > last_round then
        credit_focus(phase_len(d, "focus") // 1000)
    end
    last_round = d.round
end

---------------------------------------------------------------------------------------------
-- Drawing

local task_text = nil -- what my textbox holds (nil: take it from the document)

local function my_entry()
    return S.doc.people[net.me()]
end

local function draw_timer(ui, w, now)
    local d = S.doc
    local left = math.max(0, remaining(d, now))
    local len = phase_len(d, d.mode)
    local frac = len > 0 and U.clamp(1 - left / len, 0, 1) or 0
    local mode = MODES[d.mode]
    if d.run then K.step(ui, 1000) end

    local R = math.floor(math.min(130, w * 0.5 - 40))
    local cy = 52 + R
    local by = cy + R + 44
    local H = by + 40
    local cv, inp = K.block(ui, H)
    local W = inp.w
    local cx = W * 0.5
    local col = mode.color

    -- mode tabs
    local labels = { "Focus", "Short break", "Long break" }
    local keys = { "focus", "brk", "long" }
    local sel = 1
    for i, k in ipairs(keys) do if k == d.mode then sel = i end end
    local tw = math.min(360, W)
    local pick = K.segmented(cv, inp, labels, sel, (W - tw) * 0.5, 0, tw, 32)
    if pick and keys[pick] ~= d.mode then S.op({ k = "mode", m = keys[pick], t = now }) end

    -- the ring: a full track, the elapsed part in the mode's colour
    cv:ring(cx, cy, R - 10, R, 0, 360, K.well)
    if frac > 0.002 then cv:ring(cx, cy, R - 10, R, -90, -90 + 360 * frac, col) end
    local tip = math.rad(-90 + 360 * frac)
    cv:circle(cx + math.cos(tip) * (R - 5), cy + math.sin(tip) * (R - 5), 8, col)
    cv:circle(cx + math.cos(tip) * (R - 5), cy + math.sin(tip) * (R - 5), 3.5, K.T.surface)

    local ts = U.fmt_clock(math.ceil(left / 1000))
    local _, th = cv:measure(ts, "display")
    cv:text(cx, cy - th * 0.5 - 8, ts, "display", "text", "center")
    local sub = d.run and mode.label or (left < len and "Paused" or "Ready")
    cv:text(cx, cy + th * 0.5 - 4, sub, "small", d.run and col or "dim", "center")
    -- round dots
    local done_in_set = d.round % EVERY
    if d.mode == "long" and d.round > 0 then done_in_set = EVERY end
    for i = 1, EVERY do
        local dx = cx + (i - (EVERY + 1) * 0.5) * 16
        cv:circle(dx, cy + th * 0.5 + 26, 4, i <= done_in_set and col or K.line)
    end

    -- controls: reset, play/pause, skip
    local pr = 30
    local hov = U.hovered(inp, cx - pr, by - pr, pr * 2, pr * 2)
    cv:circle(cx, by, hov and pr + 1.5 or pr, hov and "accent_hover" or "accent")
    cv:icon(d.run and "pause" or "play", cx - 15, by - 15, 30, "on_accent")
    if U.clicked(inp, cx - pr, by - pr, pr * 2, pr * 2) then
        S.op({ k = d.run and "pause" or "start", t = now })
    end
    if K.icon_button(cv, inp, "skip_previous", cx - 74, by, { size = 22, bg = K.panel, r = 20 }) then
        S.op({ k = "reset", t = now })
    end
    if K.icon_button(cv, inp, "skip_next", cx + 74, by, { size = 22, bg = K.panel, r = 20 }) then
        S.op({ k = "skip", t = now })
    end
    cv:done()
end

local function draw_settings(ui, now)
    local d = S.doc
    local cv, inp = K.block(ui, 44)
    local W = inp.w
    local labels = {}
    for i, p in ipairs(PRESETS) do labels[i] = p.label end
    local sw = math.min(300, W - 150)
    local x0 = math.floor((W - sw - 140) * 0.5)
    local pick = K.segmented(cv, inp, labels, d.preset, x0, 6, sw, 30)
    if pick then S.op({ k = "preset", p = pick, t = now }) end
    local _, a = K.pill(cv, inp, d.auto and "Auto-continue" or "Stop after each", x0 + sw + 10, 6, 30,
        { active = d.auto, w = 130 })
    if a then S.op({ k = "auto", v = not d.auto, t = now }) end
    cv:done()
end

local function draw_me(ui, now)
    local mine = my_entry()
    K.section(ui, "What are you working on?")
    if task_text == nil then task_text = mine and mine.task or "" end
    ui.row(36, { -1, 96 })
    local v, enter = ui.textbox("task", task_text, "One thing, for this round")
    task_text = U.cut(v, TASK_BYTES)
    local changed = mine == nil and task_text ~= "" or (mine and mine.task ~= U.clean(task_text, TASK_BYTES))
    if ui.button(changed and "Share" or "Shared", { primary = changed, disabled = not changed }) or (enter and changed) then
        S.op({ k = "task", task = task_text, done = false, t = now })
        task_text = U.clean(task_text, TASK_BYTES)
    end
end

local function draw_people(ui, now)
    local here = {}
    for _, id in ipairs(net.peers()) do here[#here + 1] = id end
    table.sort(here, function(a, b)
        if a == net.me() then return true end
        if b == net.me() then return false end
        return a < b
    end)
    K.section(ui, #here > 1 and "In the room" or "Just you for now",
        #here > 1 and U.plural(#here, "person", "people") or "invite someone to focus together")
    local ROW = 56
    local cv, inp = K.block(ui, #here * (ROW + 6))
    local W = inp.w
    for i, id in ipairs(here) do
        local y = (i - 1) * (ROW + 6)
        local p = S.doc.people[id]
        K.card(cv, 0, y, W, ROW, { r = 12 })
        K.avatar(cv, 30, y + ROW * 0.5, 16, id, U.name(id))
        local name = U.name(id)
        if id == net.me() and name ~= "You" then name = name .. " (you)" end
        cv:text(58, y + 9, name, "small", "text", "left", W - 120)
        local task = p and p.task ~= "" and p.task or "No task shared"
        cv:text(58, y + 30, task, "mini", p and p.done and "muted" or (p and p.task ~= "" and "dim" or "muted"), "left", W - 120)
        if p and p.done then
            local tw = math.min(cv:measure(task, "mini"), W - 120)
            cv:line(58, y + 38, 58 + tw, y + 38, 1, K.T.muted)
        end
        if p and p.task ~= "" then
            local bx, byy = W - 30, y + ROW * 0.5
            local r = 12
            if id == net.me() then
                local hit = U.inside(inp, bx - 18, byy - 18, 36, 36)
                cv:circle(bx, byy, r, p.done and "success" or (hit and inp.pointer == "mouse" and "dim" or K.line))
                if not p.done then cv:circle(bx, byy, r - 2, K.panel) end
                if p.done then cv:icon("check", bx - 9, byy - 9, 18, "white") end
                if hit and inp.mouse_clicked then S.op({ k = "task", task = p.task, done = not p.done, t = now }) end
            elseif p.done then
                cv:circle(bx, byy, r, "success")
                cv:icon("check", bx - 9, byy - 9, 18, "white")
            end
        end
    end
    cv:done()
end

local function draw_stats(ui)
    local today = U.day(net.server_time())
    local sec = stats.day == today and stats.sec or 0
    local rounds = stats.day == today and stats.rounds or 0
    local cv, inp = K.block(ui, 30)
    local s = rounds > 0 and ("Today on this device: " .. U.fmt_minutes(sec) .. " focused · " .. U.plural(rounds, "round"))
        or "Finished rounds count toward today's focus time on this device."
    cv:text(inp.w * 0.5, 8, s, "mini", "muted", "center", inp.w)
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(4)
    load_stats()
    S.on_init(ctx)
    last_round = S.doc.round
    chimed_ph = S.doc.ph
    if remaining(S.doc, net.server_time()) > 0 then chimed_ph = 0 end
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
    clock_s = clock_s + dt
    for i = #tones, 1, -1 do
        local t = tones[i]
        if clock_s >= t.at then
            audio.tone(t.f, t.d, "sine", t.g)
            table.remove(tones, i)
        end
    end
    app.set_tick_hz(#tones > 0 and 30 or 4)
    S.tick(dt)
    watch(net.server_time())
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local d = S.doc
    local mode = MODES[d.mode]
    K.header(ui, "headphones", "Focus Room",
        d.run and (mode.label .. " · round " .. (d.round % EVERY + 1) .. " of " .. EVERY) or "One timer for everyone here")
    draw_timer(ui, w, now)
    draw_settings(ui, now)
    ui.spacer(10)
    draw_me(ui, now)
    ui.spacer(6)
    draw_people(ui, now)
    ui.spacer(4)
    draw_stats(ui)
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local d = S.doc
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local left = math.max(0, remaining(d, now))
    local col = MODES[d.mode].color
    if d.run then K.step(ui, 1000) end
    local len = phase_len(d, d.mode)
    local r = math.min(16, h * 0.5 - 4)
    local cx, cy = r + 6, h * 0.5
    cv:ring(cx, cy, r - 3, r, 0, 360, K.well)
    if len > 0 and left < len then cv:ring(cx, cy, r - 3, r, -90, -90 + 360 * (1 - left / len), col) end
    cv:text(cx * 2 + 6, cy - 9, U.fmt_clock(math.ceil(left / 1000)) .. "  " .. MODES[d.mode].label, "small", "text",
        "left", inp.w - cx * 2 - 60)
    if K.icon_button(cv, inp, d.run and "pause" or "play", inp.w - 20, cy, { size = 20 }) then
        S.op({ k = d.run and "pause" or "start", t = now })
    end
    cv:done()
end

function on_leave() S.flush_save() end
