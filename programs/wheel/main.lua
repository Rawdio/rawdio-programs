-- Spin the Wheel: let chance decide who goes first, what to play or who pays.
--
-- The wheel holds a list anyone can edit, or the people in the program. Spin it and a needle
-- whirls round, ticking past every slice, and stops on one: everyone sees the same spin at
-- the same moment. The program's host draws the result (like the Dice Tray's table rolls),
-- so nobody can pick their own; it can drop each winner from the list for draws without
-- repeats. The last few results stay underneath.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M87 54C87 74.4 70.4 91 50 91C29.6 91 13 74.4 13 54C13 33.6 29.6 17 50 17C70.4 17 87 33.6 87 54Z", false, nil, 8.5 },
    { "M50 17L50 91M18 35.5L82 72.5M82 35.5L18 72.5", false, nil, 5.5 },
    { "M59 54C59 59 55 63 50 63C45 63 41 59 41 54C41 49 45 45 50 45C55 45 59 49 59 54Z", nil, false },
    { "M38 2H62L50 20Z", nil, nil, 5 },
    icon = "shuffle",
}

local MAX_ITEMS = 24
local ITEM_BYTES = 32
local MAX_HIST = 8
local SPIN_MS = 4600
local TURNS = 5
local HOLD_MS = 6000

---------------------------------------------------------------------------------------------
-- Document
--   items = { "label", ... }, people (spin the people here), drop (remove each winner),
--   spin = { id, l = labels spun, i = winner, t = start, by }, hist = { { w, by, t } }

local hosts_seen = {}

local function new_doc()
    return { items = { "Pizza", "Sushi", "Tacos", "Burgers", "Noodles", "Salad" }, people = false, drop = false,
        hist = {} }
end

local function labels_ok(l)
    if type(l) ~= "table" or #l < 2 or #l > MAX_ITEMS then return nil end
    local out = {}
    for i = 1, #l do
        local s = U.clean(l[i], ITEM_BYTES)
        if s == "" then return nil end
        out[i] = s
    end
    return out
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "add" then
        local s = U.clean(op.s, ITEM_BYTES)
        if s == "" or #doc.items >= MAX_ITEMS then return false end
        doc.items[#doc.items + 1] = s
        return true
    elseif k == "del" then
        -- by index and text, so two people removing the same row remove it once
        local i = U.int(op.i, 1, #doc.items)
        if not i or doc.items[i] ~= op.s then return false end
        table.remove(doc.items, i)
        return true
    elseif k == "clear" then
        if #doc.items == 0 then return false end
        doc.items = {}
        return true
    elseif k == "people" or k == "drop" then
        doc[k] = op.v == true
        return true
    elseif k == "spin" then
        -- only a host draws
        if not hosts_seen[from] then return false end
        local l = labels_ok(op.l)
        local id, t, by = U.int(op.id, 1, 1 << 52), U.int(op.t, 0, 1 << 52), U.int(op.by, 1, 1 << 52)
        local i = l and U.int(op.i, 1, #l)
        if not l or not id or not t or not by or not i then return false end
        if doc.spin and doc.spin.id == id then return false end
        doc.spin = { id = id, l = l, i = i, t = t, by = by }
        table.insert(doc.hist, 1, { w = l[i], by = by, t = t })
        while #doc.hist > MAX_HIST do table.remove(doc.hist) end
        if doc.drop and not doc.people then
            for j, s in ipairs(doc.items) do
                if s == l[i] then
                    table.remove(doc.items, j)
                    break
                end
            end
        end
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    out.items = {}
    if type(d.items) == "table" then
        for i = 1, math.min(#d.items, MAX_ITEMS) do
            local s = U.str(d.items[i], ITEM_BYTES)
            if s ~= "" then out.items[#out.items + 1] = s end
        end
    end
    out.people = U.bool(d.people)
    out.drop = U.bool(d.drop)
    if type(d.spin) == "table" then
        local sp = d.spin
        local l = labels_ok(sp.l)
        local i = l and U.int(sp.i, 1, #l)
        local id, t, by = U.int(sp.id, 1, 1 << 52), U.int(sp.t, 0, 1 << 52), U.int(sp.by, 1, 1 << 52)
        if l and i and id and t and by then out.spin = { id = id, l = l, i = i, t = t, by = by } end
    end
    if type(d.hist) == "table" then
        for _, h in ipairs(d.hist) do
            if #out.hist >= MAX_HIST then break end
            if type(h) == "table" then
                local w = U.str(h.w, ITEM_BYTES)
                local by, t = U.int(h.by, 1, 1 << 52), U.int(h.t, 0, 1 << 52)
                if w ~= "" and by and t then out.hist[#out.hist + 1] = { w = w, by = by, t = t } end
            end
        end
    end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "wheel" })

---------------------------------------------------------------------------------------------
-- Spinning

local next_id = 0

local function people_labels()
    local ids = net.peers()
    table.sort(ids)
    local out = {}
    for _, id in ipairs(ids) do
        if #out >= MAX_ITEMS then break end
        out[#out + 1] = U.cut(U.name(id), ITEM_BYTES)
    end
    return out
end

-- What the wheel shows when it is not showing a spin.
local function current_labels()
    if S.doc.people then return people_labels() end
    return S.doc.items
end

local function same_list(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end

local function spin_running(now)
    local sp = S.doc.spin
    return sp ~= nil and now - sp.t >= 0 and now - sp.t < SPIN_MS
end

-- The host spins for `by` (itself or a member who asked).
local function host_spin(by)
    local now = net.server_time()
    if spin_running(now) then return end
    local l = current_labels()
    if #l < 2 then return end
    next_id = next_id + 1
    local labels = {}
    for i, s in ipairs(l) do labels[i] = s end
    S.op({ k = "spin", id = (now % 100000000) * 100 + next_id % 100, l = labels, i = math.random(#labels),
        t = now, by = by })
end

-- Spin requests at the host: one every 2 s from each member.
local last_ask = {}

local function request_spin()
    if net.is_host() then
        host_spin(net.me())
    else
        S.send({ wh = 1 }, net.host_id())
    end
end

-- Where the needle points (degrees, -90 = up) at `now` for spin sp, and whether it moves.
local function needle(sp, now)
    if not sp then return -90, false end
    local n = #sp.l
    local seg = 360 / n
    -- a stable place inside the winning slice, from the spin's id
    local jitter = ((sp.id * 2654435761) % 1000 / 1000 - 0.5) * 0.7 * seg
    local off = (sp.i - 0.5) * seg + jitter
    local total = TURNS * 360 + off
    local e = now - sp.t
    if e < 0 then return -90, true end
    if e >= SPIN_MS then return -90 + off, false end
    local f = e / SPIN_MS
    local eased = 1 - (1 - f) ^ 4
    return -90 + total * eased, true
end

---------------------------------------------------------------------------------------------
-- Sound: a tick per slice the needle passes, a fanfare at the end

local last_slice = nil
local landed_id = nil

local function sound_tick(now)
    local sp = S.doc.spin
    if not sp then return end
    local a, moving = needle(sp, now)
    if moving then
        local slice = math.floor((a + 90) / (360 / #sp.l))
        if last_slice and slice ~= last_slice then F.at(0, 1500, 10, "square", 0.07) end
        last_slice = slice
    elseif landed_id ~= sp.id then
        landed_id = sp.id
        last_slice = nil
        -- only a spin that just ended: not one that ended before we joined
        if now - sp.t < SPIN_MS + 1500 then
            F.seq({ 523, 659, 784, { 1047, 320 } }, 0.11, "triangle", 0.2)
        end
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local add_text = ""

local function slice_color(k, n, lit, dim)
    local c = U.hsl((k - 1) * 360 / n + 8, 0.66, K.dark and 0.52 or 0.6)
    if lit then return U.hsl((k - 1) * 360 / n + 8, 0.8, K.dark and 0.64 or 0.5) end
    if dim then return U.mix(c, K.T.surface, 0.55) end
    return c
end

local function draw_wheel(ui, cv, inp, cx, cy, R, now)
    local sp = S.doc.spin
    local a, moving = needle(sp, now)
    local labels, done = current_labels(), false
    if sp and (moving or now - sp.t < SPIN_MS + HOLD_MS or same_list(labels, sp.l)) then
        -- the spun wheel, until a while after it stopped or as long as the list is the same
        labels = sp.l
        done = not moving
    end
    local n = #labels

    cv:circle(cx, cy + 5, R + 8, U.alpha({ 0, 0, 0 }, K.dark and 80 or 30))
    cv:circle(cx, cy, R + 8, K.dark and U.mix(K.T.surface, { 255, 255, 255 }, 0.08) or K.T.surface)
    if n < 2 then
        cv:circle(cx, cy, R, K.well)
        cv:text(cx, cy - 30, n == 0 and "Add a few things" or "Add one more", "small", "dim", "center", R * 1.6)
        cv:text(cx, cy - 8, "to spin", "small", "dim", "center", R * 1.6)
        return n
    end
    local seg = 360 / n
    local under = math.floor(((a + 90) % 360) / seg) + 1
    for k = 1, n do
        local a0 = -90 + (k - 1) * seg
        local lit = (moving and k == under) or (done and k == sp.i)
        local dim = done and k ~= sp.i
        cv:ring(cx, cy, 0, R, a0, a0 + seg, slice_color(k, n, lit, dim))
    end
    -- slice edges
    if n <= 32 then
        for k = 1, n do
            local ang = math.rad(-90 + (k - 1) * seg)
            cv:line(cx, cy, cx + math.cos(ang) * R, cy + math.sin(ang) * R, 1.5, U.alpha(K.T.surface, 200))
        end
    end
    -- labels along the middle of each slice
    local show = n <= 16 and R >= 90
    for k = 1, n do
        local mid = math.rad(-90 + (k - 0.5) * seg)
        local rr = R * (n <= 6 and 0.6 or 0.66)
        local tx, ty = cx + math.cos(mid) * rr, cy + math.sin(mid) * rr
        local chord = 2 * rr * math.sin(math.rad(seg) * 0.5)
        local maxw = math.max(24, math.min(R * 0.62, chord * 0.92))
        local col = done and k ~= sp.i and "dim" or "white"
        if show then
            cv:text(math.floor(tx), math.floor(ty - 8), labels[k], n <= 8 and "small" or "mini", col, "center", maxw)
        else
            cv:text(math.floor(tx), math.floor(ty - 7), tostring(k), "mini", col, "center", 30)
        end
    end
    -- the needle
    local ang = math.rad(a)
    local tipx, tipy = cx + math.cos(ang) * (R - 10), cy + math.sin(ang) * (R - 10)
    local px, py = -math.sin(ang), math.cos(ang)
    local bx, by = cx + math.cos(ang) * (R * 0.2), cy + math.sin(ang) * (R * 0.2)
    local nc = K.dark and { 245, 245, 250 } or { 40, 44, 56 }
    cv:tri(math.floor(tipx), math.floor(tipy), math.floor(bx + px * 9), math.floor(by + py * 9),
        math.floor(bx - px * 9), math.floor(by - py * 9), nc)
    cv:circle(cx, cy, R * 0.2, nc)
    cv:circle(cx, cy, R * 0.2 - 4, K.T.surface)
    -- the hub is the spin button
    local hub = R * 0.2 - 4
    local hit = not moving and U.inside(inp, cx - hub, cy - hub, hub * 2, hub * 2)
    if hit then
        cv:claim()
        if inp.pointer == "mouse" then cv:circle(cx, cy, hub, K.card_hover) end
    end
    cv:icon(moving and "graphic_eq" or "play", math.floor(cx - 12), math.floor(cy - 12), 24, moving and "dim" or "accent")
    if hit and inp.mouse_clicked then request_spin() end
    return n
end

local function draw_result(cv, x, y, w, now)
    local sp = S.doc.spin
    local _, moving = needle(sp, now)
    if not sp then
        cv:text(x + w * 0.5, y + 8, "Tap Spin, or the middle of the wheel", "small", "dim", "center", w)
        return
    end
    if moving then
        cv:text(x + w * 0.5, y + 2, "Spinning…", "large", "dim", "center", w)
        cv:text(x + w * 0.5, y + 40, "for " .. U.name(sp.by), "mini", "muted", "center", w)
        return
    end
    local label = sp.l[sp.i]
    local tw = math.min(cv:measure(label, "title"), w - 40)
    cv:icon("crown", math.floor(x + (w - tw) * 0.5 - 30), y + 6, 24, "warning")
    cv:text(x + w * 0.5, y, label, "title", "text", "center", w - 40)
    cv:text(x + w * 0.5, y + 44, "Spun by " .. U.name(sp.by) .. " · " .. U.ago(sp.t + SPIN_MS, now), "mini", "dim",
        "center", w)
end

local function draw_list(ui, w)
    local d = S.doc
    local now = net.server_time()
    local moving = spin_running(now)
    K.section(ui, d.people and "On the wheel: the people here" or "On the wheel",
        d.people and U.plural(#people_labels(), "person", "people") or (#d.items .. " of " .. MAX_ITEMS))
    if not d.people then
        ui.row(38, { -1, 90 })
        local v, enter = ui.textbox("add", add_text, #d.items >= MAX_ITEMS and "The wheel is full" or "Add to the wheel…")
        add_text = U.cut(v, ITEM_BYTES)
        if (ui.button("Add") or enter) and U.clean(add_text, ITEM_BYTES) ~= "" then
            if S.op({ k = "add", s = U.clean(add_text, ITEM_BYTES) }) then add_text = "" end
        end
        ui.spacer(4)
        -- the items in a grid of chips
        local cv0 = nil
        if #d.items > 0 then
            local W = ui.viewport().w
            local cols = W >= 560 and 3 or 2
            local cw = math.floor((W - (cols - 1) * 8) / cols)
            local rows = (#d.items + cols - 1) // cols
            local cv, inp = K.block(ui, rows * 42)
            cv0 = cv
            local gone = nil
            for i, s in ipairs(d.items) do
                local x = ((i - 1) % cols) * (cw + 8)
                local y = ((i - 1) // cols) * 42
                K.card(cv, x, y, cw, 36, { r = 18 })
                cv:circle(x + 18, y + 18, 6, slice_color(i, math.max(2, #d.items), false, false))
                cv:text(x + 32, y + 9, s, "small", "text", "left", cw - 64)
                local del = not moving and K.icon_button(cv, inp, "close", x + cw - 18, y + 18, { size = 14, r = 12 })
                if del then gone = { k = "del", i = i, s = s } end
            end
            cv:done()
            if gone then S.op(gone) end
        end
        if not cv0 then K.note(ui, "The wheel is empty: add at least two things.", "dim") end
    else
        local cv, inp = K.block(ui, 40)
        local ids = net.peers()
        table.sort(ids)
        K.avatar_stack(cv, 0, 20, 14, ids, 12)
        cv:done()
    end
    ui.spacer(6)
    local p = ui.toggle("Spin the people here", d.people)
    if p ~= d.people then S.op({ k = "people", v = p }) end
    if not d.people then
        local dr = ui.toggle("Take each winner off the wheel", d.drop)
        if dr ~= d.drop then S.op({ k = "drop", v = dr }) end
        if #d.items > 0 then
            local cv, inp = K.block(ui, 40)
            local _, clr = K.pill(cv, inp, "Clear the wheel", 0, 4, 30, { icon = "delete", danger = true })
            if clr and not moving then S.op({ k = "clear" }) end
            cv:done()
        end
    end
end

local function draw_history(ui, now)
    local d = S.doc
    local list = {}
    for i, h in ipairs(d.hist) do
        -- the running spin's result shows when the needle stops
        if not (i == 1 and spin_running(now)) then list[#list + 1] = h end
    end
    if #list == 0 then return end
    K.section(ui, "Earlier spins")
    local cv, inp = K.block(ui, #list * 40)
    for i, h in ipairs(list) do
        local y = (i - 1) * 40
        K.card(cv, 0, y, inp.w, 34, { r = 10 })
        cv:text(14, y + 8, h.w, "small", i == 1 and "text" or "dim", "left", inp.w - 200)
        cv:text(inp.w - 14, y + 10, U.name(h.by) .. " · " .. U.ago(h.t + SPIN_MS, now), "mini", "muted", "right", 180)
    end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ (net.me() << 20))
    hosts_seen[net.host_id()] = true
    S.on_init(ctx)
    if S.doc.spin then landed_id = S.doc.spin.id end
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
end

function on_net(sender, msg)
    if S.on_net(sender, msg) then return end
    if type(msg) == "table" and msg.wh == 1 and net.is_host() then
        local now = net.server_time()
        if not last_ask[sender] or now - last_ask[sender] >= 2000 then
            last_ask[sender] = now
            host_spin(sender)
        end
    end
end

function on_tick(dt)
    local now = net.server_time()
    sound_tick(now)
    F.tick(dt)
    app.set_tick_hz((spin_running(now) or F.busy()) and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local moving = spin_running(now)
    if moving then K.step(ui, 33) end
    local d = S.doc
    local n = #current_labels()
    K.header(ui, ICON, "Spin the Wheel",
        d.people and "Spinning the people here" or (U.plural(#d.items, "choice") .. " on the wheel"),
        function(cv, inp, rx)
            local bw, go = K.pill(cv, inp, "Spin", rx, 16, 34,
                { primary = true, icon = "shuffle", align_right = true, disabled = moving or n < 2 })
            if go then request_spin() end
            if not moving and n >= 2 and cv:key_pressed("space") then request_spin() end
            return rx - bw - 12
        end)
    local W = ui.viewport().w
    local wide = W >= 760
    if wide then
        local side = math.min(340, math.floor(W * 0.4))
        local R = math.floor(U.clamp(math.min((W - side - 40) * 0.5, (h - 220) * 0.5), 110, 230))
        local H = R * 2 + 110
        local cv, inp = K.block(ui, H)
        local cx = math.floor((W - side - 24) * 0.5)
        draw_result(cv, 0, 6, W - side - 24, now)
        draw_wheel(ui, cv, inp, cx, 90 + R, R, now)
        cv:done()
    else
        local R = math.floor(U.clamp((W - 40) * 0.5, 100, 200))
        local cv, inp = K.block(ui, R * 2 + 110)
        draw_result(cv, 0, 6, W, now)
        draw_wheel(ui, cv, inp, math.floor(W * 0.5), 90 + R, R, now)
        cv:done()
    end
    ui.spacer(8)
    draw_list(ui, w)
    ui.spacer(8)
    draw_history(ui, now)
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local sp = S.doc.spin
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("shuffle", 6, h * 0.5 - 10, 20, "accent")
    local text = "Spin the Wheel"
    if sp then
        if spin_running(now) then
            K.step(ui, 250)
            text = "Spinning…"
        else
            text = sp.l[sp.i] .. " · " .. U.name(sp.by) .. "'s spin"
        end
    end
    cv:text(34, h * 0.5 - 9, text, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave() S.flush_save() end
