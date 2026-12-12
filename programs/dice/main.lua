-- Dice Tray: roll dice for the table, or privately for yourself.
--
-- Tap dice to build a roll (or type one: 2d20kh1+5, 4d6dl1, 3d6!, d%), then Roll. A roll for
-- the table is made by the program's host and added to everyone's history, so nobody can
-- make up their own result; a private roll is made on this device and only you see it.
-- Favourite rolls are kept on this device.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local D = require("lib.dice")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M50 6L88.1 28L88.1 72L50 94L11.9 72L11.9 28Z", false, nil, 8.5 },
    { "M50 24L72.5 63L27.5 63Z", false, nil, 6.5 },
    { "M50 24L11.9 28M50 24L50 6M50 24L88.1 28M72.5 63L88.1 28M72.5 63L88.1 72M72.5 63L50 94M27.5 63L50 94M27.5 63L11.9 72M27.5 63L11.9 28", false, nil, 6.5 },
    icon = "graphic_eq",
}

local MAX_LOG = 12
local MAX_FAVS = 8
local ANIM_MS = 650
local DICE = { 4, 6, 8, 10, 12, 20, 100 }

---------------------------------------------------------------------------------------------
-- Document: { log = { { id, by, e, parts, total, t } } }, newest first. Entries come from a
-- host: a member could otherwise send any result.

local hosts_seen = {}

local function apply(doc, op, from)
    if type(op) ~= "table" or op.k ~= "roll" then return false end
    if not hosts_seen[from] then return false end
    local by = U.int(op.by, 1, 1 << 52)
    local id = U.int(op.id, 1, 1 << 52)
    local t = U.int(op.t, 0, 1 << 52)
    if not by or not id or not t then return false end
    local parts, total = D.check(op.parts)
    if not parts then return false end
    for _, e in ipairs(doc.log) do if e.id == id then return false end end
    table.insert(doc.log, 1, { id = id, by = by, e = U.clean(op.e, 60), parts = parts, total = total, t = t })
    while #doc.log > MAX_LOG do table.remove(doc.log) end
    return true
end

local function check(d)
    local out = { log = {} }
    if type(d.log) ~= "table" then return out end
    for _, e in ipairs(d.log) do
        if #out.log >= MAX_LOG then break end
        if type(e) == "table" then
            local parts, total = D.check(e.parts)
            local id, by, t = U.int(e.id, 1, 1 << 52), U.int(e.by, 1, 1 << 52), U.int(e.t, 0, 1 << 52)
            if parts and id and by and t then
                out.log[#out.log + 1] = { id = id, by = by, e = U.str(e.e, 60), parts = parts, total = total, t = t }
            end
        end
    end
    return out
end

S.setup({ empty = function() return { log = {} } end, apply = apply, check = check })

---------------------------------------------------------------------------------------------
-- Rolling

local expr = ""
local private = false
local err = nil
local mine_private = {} -- private rolls, newest first: same shape as log entries
local next_id = 0
local favs = {}
local tones = {}
local clock_s = 0
local seen_top = nil

local function rnd(n) return math.random(n) end

local function clatter()
    if not audio then return end
    for i = 0, 3 do
        tones[#tones + 1] = { at = clock_s + i * 0.055, f = 1800 + i * 300, d = 18 + i * 4, g = 0.12 }
    end
end

local function new_id()
    next_id = next_id + 1
    return (net.server_time() % 100000000) * 100 + next_id % 100
end

-- The host rolls for `by` (itself or a member who asked).
local function host_roll(by, e)
    local terms = D.parse(e)
    if not terms then return end
    local parts, total = D.roll(terms, rnd)
    S.op({ k = "roll", id = new_id(), by = by, e = D.format(terms), parts = parts, total = total,
        t = net.server_time() })
end

-- Per-member request budget on the host: 2 a second, bursts of 4.
local budget = {}

local function allow(id)
    local now = net.server_time()
    local b = budget[id] or { tokens = 4, at = now }
    b.tokens = math.min(4, b.tokens + (now - b.at) / 500)
    b.at = now
    budget[id] = b
    if b.tokens < 1 then return false end
    b.tokens = b.tokens - 1
    return true
end

local function roll_now()
    local terms, why = D.parse(expr)
    if not terms then
        err = why
        return
    end
    err = nil
    local e = D.format(terms)
    if private then
        local parts, total = D.roll(terms, rnd)
        table.insert(mine_private, 1, { id = new_id(), by = net.me(), e = e, parts = parts, total = total,
            t = net.server_time(), private = true })
        while #mine_private > MAX_LOG do table.remove(mine_private) end
        clatter()
    elseif net.is_host() then
        host_roll(net.me(), e)
    else
        S.send({ dice = 1, e = e }, net.host_id())
    end
end

-- Tapping a die: "d6" -> "2d6", or "+ d8" after something else.
local function add_die(sides)
    local s = expr:gsub("%s+", "")
    local tag = sides == 100 and "%%" or tostring(sides)
    local head, n = s:match("^(.-)(%d*)d" .. tag .. "$")
    if head then
        expr = head .. ((tonumber(n) or 1) + 1) .. "d" .. (sides == 100 and "%" or sides)
    else
        expr = (s == "" and "" or s .. "+") .. "d" .. (sides == 100 and "%" or sides)
    end
    err = nil
end

local function add_mod(delta)
    local s = expr:gsub("%s+", "")
    local head, sign, n = s:match("^(.-)([%+%-])(%d+)$")
    local v = 0
    if head and head ~= "" then
        v = tonumber(n) * (sign == "-" and -1 or 1)
        s = head
    end
    v = v + delta
    if v > 0 then s = s .. "+" .. v elseif v < 0 then s = s .. "-" .. (-v) end
    expr = s
    err = nil
end

local function load_favs()
    if not store then return end
    local ok, v = pcall(store.get, "favs")
    favs = {}
    if ok and type(v) == "table" then
        for _, f in ipairs(v) do
            if type(f) == "string" and D.parse(f) and #favs < MAX_FAVS then favs[#favs + 1] = f end
        end
    end
end

local function save_favs()
    if store then pcall(store.set, "favs", favs) end
end

---------------------------------------------------------------------------------------------
-- Drawing

-- Dice as path data on a 100-unit square (cv:path): the body in the die's colour (outlined in
-- it too, for round corners), lit and shaded faces and edges over it. Other sizes are d20s.
local DIE_D = {
    [4] = {
        { "M50 6L93 80L7 80Z", nil, nil, 8 },
        { "M50 6L93 80L50 80Z", { 0, 0, 0, 38 }, false },
    },
    [6] = {
        { "M29 11H71C80.9 11 89 19.1 89 29V71C89 80.9 80.9 89 71 89H29C19.1 89 11 80.9 11 71V29C11 19.1 19.1 11 29 11Z", nil, false },
    },
    [8] = {
        { "M50 4L95 50L50 96L5 50Z", nil, nil, 6 },
        { "M50 4L95 50L5 50Z", { 255, 255, 255, 48 }, false },
        { "M5 50L95 50L50 96Z", { 0, 0, 0, 38 }, false },
    },
    [10] = {
        { "M50 3L93 44L50 97L7 44Z", nil, nil, 6 },
        { "M50 3L78 54L50 70L22 54Z", { 255, 255, 255, 48 }, false },
        { "M22 54L7 44M78 54L93 44M50 70L50 97", false, { 0, 0, 0, 89 }, 2.5 },
    },
    [12] = {
        { "M50 3L77.6 12L94.7 35.5L94.7 64.5L77.6 88L50 97L22.4 88L5.3 64.5L5.3 35.5L22.4 12Z", nil, nil, 6 },
        { "M50 19L79.5 40.4L68.2 75.1L31.8 75.1L20.5 40.4Z", { 255, 255, 255, 48 }, false },
        { "M50 19L50 3M79.5 40.4L94.7 35.5M68.2 75.1L77.6 88M31.8 75.1L22.4 88M20.5 40.4L5.3 35.5", false, { 0, 0, 0, 89 }, 2.5 },
    },
    [20] = {
        { "M50 3L90.7 26.5L90.7 73.5L50 97L9.3 73.5L9.3 26.5Z", nil, nil, 6 },
        { "M50 13L82 68.5L18 68.5Z", { 255, 255, 255, 48 }, false },
        { "M50 13L9.3 26.5M50 13L50 3M50 13L90.7 26.5M82 68.5L90.7 26.5M82 68.5L90.7 73.5M82 68.5L50 97M18 68.5L50 97M18 68.5L9.3 73.5M18 68.5L9.3 26.5", false, { 0, 0, 0, 89 }, 2.5 },
    },
}

-- Older apps: a die's outline as a filled polygon (a fan of triangles).
local function poly(cv, cx, cy, r, n, rot, col)
    local px, py
    for i = 0, n do
        local a = math.rad(rot + i * 360 / n)
        local x, y = cx + math.cos(a) * r, cy + math.sin(a) * r
        if px then cv:tri(cx, cy, px, py, x, y, col) end
        px, py = x, y
    end
end

local function die_shape(cv, sides, cx, cy, r, col)
    if cv.path then
        local size = r * 2.2
        cv:path(DIE_D[sides == 100 and 6 or sides] or DIE_D[20], cx - size * 0.5, cy - size * 0.5, size, col, col, 0)
        return
    end
    if sides == 4 then
        poly(cv, cx, cy + r * 0.15, r * 1.1, 3, -90, col)
    elseif sides == 6 or sides == 100 then
        cv:rect(cx - r * 0.82, cy - r * 0.82, r * 1.64, r * 1.64, col, r * 0.3)
    elseif sides == 8 then
        poly(cv, cx, cy, r * 1.05, 4, -90, col)
    elseif sides == 10 then
        poly(cv, cx, cy, r * 1.05, 5, -90, col)
    elseif sides == 12 then
        poly(cv, cx, cy, r, 10, -90, col)
    else
        poly(cv, cx, cy, r * 1.02, 6, -90, col)
    end
end

local function die_tile(cv, inp, sides, x, y, s)
    local hit = U.inside(inp, x, y, s, s + 18)
    local hov = hit and inp.pointer == "mouse"
    K.card(cv, x, y, s, s + 18, { hover = hov, r = 12 })
    local col = hov and K.T.accent or U.mix(K.T.accent, K.T.text, K.dark and 0.15 or 0.05)
    die_shape(cv, sides, x + s * 0.5, y + s * 0.5 + 2, s * 0.28, col)
    local label = sides == 100 and "%" or tostring(sides)
    local _, th = cv:measure(label, "mini")
    cv:text(x + s * 0.5, y + s * 0.5 + 2 - th * 0.5, label, "mini", "on_accent", "center")
    cv:text(x + s * 0.5, y + s + 0, "d" .. (sides == 100 and "%" or sides), "tiny", "dim", "center")
    return hit and inp.mouse_clicked
end

local function draw_builder(ui, w)
    local n = #DICE
    local gap = 10
    local W = ui.viewport().w
    local s = math.min(76, math.floor((W - gap * (n - 1)) / n))
    local cv, inp = K.block(ui, s + 22)
    local x0 = math.floor((W - (s * n + gap * (n - 1))) * 0.5)
    for i, sides in ipairs(DICE) do
        if die_tile(cv, inp, sides, x0 + (i - 1) * (s + gap), 0, s) then add_die(sides) end
    end
    cv:done()

    ui.spacer(4)
    ui.row(38, { -1, 110 })
    local v, enter = ui.textbox("expr", expr, "Tap dice above, or type 2d20kh1+5")
    if v ~= expr then
        expr = U.cut(v, 60)
        err = nil
    end
    if ui.button(private and "Roll privately" or "Roll", { primary = true }) or enter then roll_now() end

    cv, inp = K.block(ui, 40)
    local x = 0
    local bw, c
    bw, c = K.pill(cv, inp, "−1", x, 4, 30, { w = 44 }); if c then add_mod(-1) end
    x = x + bw + 6
    bw, c = K.pill(cv, inp, "+1", x, 4, 30, { w = 44 }); if c then add_mod(1) end
    x = x + bw + 6
    bw, c = K.pill(cv, inp, "Clear", x, 4, 30, { disabled = expr == "" }); if c then expr = ""; err = nil end
    x = x + bw + 6
    local is_fav = false
    for _, f in ipairs(favs) do if f == D.format(D.parse(expr) or {}) then is_fav = true end end
    bw, c = K.pill(cv, inp, is_fav and "Saved" or "Save", x, 4, 30,
        { icon = is_fav and "check" or "add", disabled = not D.parse(expr) or (not is_fav and #favs >= MAX_FAVS) })
    if c and not is_fav then
        favs[#favs + 1] = D.format(D.parse(expr))
        save_favs()
    end
    local _, pv = K.pill(cv, inp, "Private", inp.w, 4, 30, { icon = "lock", active = private, align_right = true })
    if pv then private = not private end
    cv:done()
    if err then K.note(ui, err, "danger") end

    if #favs > 0 then
        cv, inp = K.block(ui, 40)
        local fx = 0
        local remove = nil
        for i, f in ipairs(favs) do
            local fw = cv:measure(f, "mini") + 46
            if fx + fw > inp.w then break end
            local hit = U.inside(inp, fx, 4, fw, 30)
            cv:rect(fx, 4, fw, 30, hit and inp.pointer == "mouse" and K.card_hover or K.panel, 15)
            cv:icon("tag", fx + 9, 11, 16, "accent")
            cv:text(fx + 30, 11, f, "mini", "text")
            local xh = U.inside(inp, fx + fw - 18, 4, 18, 30)
            if hit and inp.pointer == "mouse" then cv:icon("close", fx + fw - 16, 12, 12, xh and "text" or "muted") end
            if hit and inp.mouse_clicked then
                if xh and inp.pointer == "mouse" then
                    remove = i
                else
                    expr = f
                    err = nil
                    roll_now()
                end
            end
            fx = fx + fw + 8
        end
        cv:done()
        if remove then
            table.remove(favs, remove)
            save_favs()
        end
    end
end

-- The dice of a roll as small chips; returns the height used.
local function draw_parts(cv, parts, x, y, w, size, tumble, seed)
    local cx, cy = x, y
    local ch = size
    for pi, p in ipairs(parts) do
        if pi > 1 or p.neg then
            local sign = p.neg and "−" or "+"
            if cx + 20 > x + w then cx, cy = x, cy + ch + 6 end
            cv:text(cx + 6, cy + ch * 0.5 - 8, sign, "small", "dim", "center")
            cx = cx + 16
        end
        if p.c then
            local label = tostring(p.c)
            local lw = cv:measure(label, "small") + 16
            if cx + lw > x + w then cx, cy = x, cy + ch + 6 end
            cv:rect(cx, cy, lw, ch, K.well, 8)
            cv:text(cx + lw * 0.5, cy + ch * 0.5 - 9, label, "small", "text", "center")
            cx = cx + lw + 6
        else
            for vi, v in ipairs(p.v) do
                if cx + ch > x + w then cx, cy = x, cy + ch + 6 end
                local dropped = v < 0
                local val = math.abs(v)
                if tumble then val = (U.hash(seed .. ":" .. pi .. ":" .. vi) % p.s) + 1 end
                local top = not tumble and val == p.s and not dropped
                local one = not tumble and val == 1 and not dropped and p.s >= 6
                local col = dropped and K.well or (top and "accent" or (one and U.mix(K.panel, { 230, 72, 72 }, 0.24) or K.panel))
                die_shape(cv, p.s, cx + ch * 0.5, cy + ch * 0.5, ch * 0.48, col)
                local label = tostring(val)
                local _, th = cv:measure(label, "mini")
                cv:text(cx + ch * 0.5, cy + ch * 0.5 - th * 0.5, label, "mini",
                    dropped and "muted" or (top and "on_accent" or "text"), "center")
                if dropped then cv:line(cx + 6, cy + ch * 0.5, cx + ch - 6, cy + ch * 0.5, 1.5, K.T.muted) end
                cx = cx + ch + 6
            end
        end
    end
    return cy + ch - y
end

local function all_entries()
    local out = {}
    local i, j = 1, 1
    local log = S.doc.log
    while i <= #log or j <= #mine_private do
        local a, b = log[i], mine_private[j]
        if b and (not a or b.t > a.t) then
            out[#out + 1] = b
            j = j + 1
        else
            out[#out + 1] = a
            i = i + 1
        end
        if #out >= MAX_LOG then break end
    end
    return out
end

local function draw_hero(ui, e, now)
    local age = now - e.t
    local tumble = age >= 0 and age < ANIM_MS
    local step = tumble and K.step(ui, 60) or 0
    local W = ui.viewport().w
    -- measure: dice wrap at the width
    local ch = 40
    local count = 0
    for _, p in ipairs(e.parts) do count = count + (p.v and #p.v or 1) end
    local per_row = math.max(1, math.floor((W - 200) / (ch + 6)))
    local rows = math.max(1, math.ceil(count / per_row))
    local H = 64 + rows * (ch + 6) + 24
    local cv, inp = K.block(ui, H)
    W = inp.w
    local border = e.private and K.line or "accent"
    K.card(cv, 0, 0, W, H - 8, { r = 16, border = border })
    K.avatar(cv, 30, 32, 14, e.by, U.name(e.by))
    local who = U.name(e.by) .. (e.private and "  ·  private" or "")
    cv:text(54, 15, who, "small", "text", "left", W - 260)
    cv:text(54, 36, e.e, "mini", "dim", "left", W - 260)
    local total = tumble and ((U.hash(tostring(step)) % 20) + 1) or e.total
    cv:text(W - 24, 12, tostring(total), "display", tumble and "dim" or "text", "right")
    draw_parts(cv, e.parts, 20, 64, W - 160, ch, tumble, tostring(step))
    cv:done()
end

local function draw_history(ui, list, now)
    if #list <= 1 then return end
    K.section(ui, "Earlier rolls")
    local ROW = 52
    local cv, inp = K.block(ui, (#list - 1) * (ROW + 6))
    local W = inp.w
    for i = 2, #list do
        local e = list[i]
        local y = (i - 2) * (ROW + 6)
        K.card(cv, 0, y, W, ROW, { r = 12 })
        K.avatar(cv, 26, y + ROW * 0.5, 12, e.by, U.name(e.by))
        cv:text(48, y + 8, U.name(e.by) .. (e.private and " · private" or ""), "mini", "text", "left", W * 0.4)
        cv:text(48, y + 27, e.e .. " · " .. U.ago(e.t, now), "tiny", "dim", "left", W * 0.5)
        -- a compact detail: the dice values
        local vals = {}
        for _, p in ipairs(e.parts) do
            if p.c then
                vals[#vals + 1] = (p.neg and "− " or "+ ") .. p.c
            else
                for _, v in ipairs(p.v) do vals[#vals + 1] = v < 0 and ("(" .. -v .. ")") or tostring(v) end
            end
        end
        local detail = table.concat(vals, " ")
        cv:text(W - 76, y + 18, detail, "mini", "muted", "right", W * 0.35)
        cv:text(W - 18, y + 12, tostring(e.total), "large", "text", "right")
    end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(4)
    math.randomseed(net.server_time() ~ (net.me() << 20))
    hosts_seen[net.host_id()] = true
    load_favs()
    S.on_init(ctx)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, hosts_seen, mine_private) end
    seen_top = S.doc.log[1] and S.doc.log[1].id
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
end

function on_net(sender, msg)
    if S.on_net(sender, msg) then return end
    if type(msg) == "table" and msg.dice == 1 and net.is_host() and type(msg.e) == "string" and allow(sender) then
        host_roll(sender, msg.e)
    end
end

function on_tick(dt)
    clock_s = clock_s + dt
    for i = #tones, 1, -1 do
        local t = tones[i]
        if clock_s >= t.at then
            audio.tone(t.f, t.d, "noise", t.g)
            table.remove(tones, i)
        end
    end
    -- a new roll for the table: the sound of dice
    local top = S.doc.log[1]
    if top and top.id ~= seen_top then
        seen_top = top.id
        if net.server_time() - top.t < 3000 then clatter() end
    end
    app.set_tick_hz(#tones > 0 and 60 or 4)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local n = #net.peers()
    local sub = n > 1 and ("Table rolls are made by " .. U.name(net.host_id()) .. ", so nobody can fake theirs")
        or "Roll for the table, or privately for yourself"
    K.header(ui, ICON, "Dice Tray", sub)
    ui.spacer(4)
    draw_builder(ui, w)
    ui.spacer(8)
    local list = all_entries()
    if #list == 0 then
        K.empty(ui, "graphic_eq", "No rolls yet", "Tap a die and press Roll. Everyone here sees table rolls.")
        return
    end
    draw_hero(ui, list[1], now)
    draw_history(ui, list, now)
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local e = all_entries()[1]
    if e then
        cv:text(8, h * 0.5 - 9, U.name(e.by) .. " rolled " .. e.e, "small", "dim", "left", inp.w - 80)
        cv:text(inp.w - 8, h * 0.5 - 12, tostring(e.total), "medium", "text", "right")
    else
        cv:text(8, h * 0.5 - 9, "Dice Tray", "small", "dim")
    end
    cv:done()
end
