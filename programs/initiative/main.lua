-- Initiative: turn order, hit points and conditions for a tabletop fight, shared with the
-- whole table.
--
-- Add the heroes and the monsters with their initiative (or roll it), start the fight, and
-- pass the turn with Next: everyone sees whose turn it is and the round. Tap a row to change
-- its hit points, initiative or conditions. Damage and healing are added up, so two people
-- hitting the same monster at once both count. Monsters at 0 HP are skipped. Pairs well
-- with the Dice Tray.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M17 16H55C58.9 16 62 19.1 62 23V23C62 26.9 58.9 30 55 30H17C13.1 30 10 26.9 10 23V23C10 19.1 13.1 16 17 16Z", nil, false },
    { "M17 43H43C46.9 43 50 46.1 50 50V50C50 53.9 46.9 57 43 57H17C13.1 57 10 53.9 10 50V50C10 46.1 13.1 43 17 43Z", nil, false },
    { "M17 70H31C34.9 70 38 73.1 38 77V77C38 80.9 34.9 84 31 84H17C13.1 84 10 80.9 10 77V77C10 73.1 13.1 70 17 70Z", nil, false },
    { "M78 16V82", false, nil, 8 },
    { "M66 70L78 83L90 70", false, nil, 8 },
    icon = "group",
}

local MAX = 20
local NAME_BYTES = 28
local CONDS = { "Blinded", "Charmed", "Deafened", "Frightened", "Grappled", "Incapacitated", "Invisible",
    "Paralyzed", "Poisoned", "Prone", "Restrained", "Stunned", "Unconscious", "Concentrating" }

---------------------------------------------------------------------------------------------
-- Document
--   list = { { id, n, init, hp, max, foe, cond (bits) } }, turn (id, 0 = not fighting), round

local function new_doc()
    return { list = {}, turn = 0, round = 0 }
end

local function find(doc, id)
    for i, c in ipairs(doc.list) do
        if c.id == id then return c, i end
    end
    return nil
end

-- Highest initiative first; the same initiative keeps the order they were added in.
local function order(doc)
    local o = {}
    for i, c in ipairs(doc.list) do o[i] = c end
    table.sort(o, function(a, b)
        if a.init ~= b.init then return a.init > b.init end
        return a.id < b.id
    end)
    return o
end

local function alive(c) return not c.foe or c.hp > 0 end

-- The next one to act after `id` (dir 1) or before it (-1); wraps tell a new round.
local function step(doc, id, dir)
    local o = order(doc)
    if #o == 0 then return 0, false end
    local at = 0
    for i, c in ipairs(o) do if c.id == id then at = i end end
    local wrapped = false
    for _ = 1, #o do
        at = at + dir
        if at > #o then at, wrapped = 1, true end
        if at < 1 then at, wrapped = #o, true end
        if alive(o[at]) then return o[at].id, wrapped end
    end
    return o[at].id, wrapped
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "add" then
        local id = U.int(op.id, 1, 1 << 60)
        local n = U.clean(op.n, NAME_BYTES)
        local init = U.int(op.init, -10, 99)
        local hp = U.int(op.hp, 0, 9999)
        if not id or n == "" or not init or not hp or #doc.list >= MAX or find(doc, id) then return false end
        doc.list[#doc.list + 1] = { id = id, n = n, init = init, hp = hp, max = hp, foe = op.foe == true, cond = 0 }
        return true
    end
    if k == "start" then
        if #doc.list == 0 then return false end
        local o = order(doc)
        local first = nil
        for _, c in ipairs(o) do if alive(c) then first = c break end end
        doc.turn = (first or o[1]).id
        doc.round = 1
        return true
    elseif k == "stop" then
        if doc.turn == 0 then return false end
        doc.turn = 0
        doc.round = 0
        return true
    elseif k == "next" or k == "prev" then
        -- names the turn it moves from: two presses at once move it once
        if doc.turn == 0 or op.from ~= doc.turn then return false end
        local id, wrapped = step(doc, doc.turn, k == "next" and 1 or -1)
        doc.turn = id
        if wrapped then doc.round = math.max(1, doc.round + (k == "next" and 1 or -1)) end
        return true
    elseif k == "foes_out" then
        local keep = {}
        for _, c in ipairs(doc.list) do if not c.foe then keep[#keep + 1] = c end end
        if #keep == #doc.list then return false end
        doc.list = keep
        if doc.turn ~= 0 and not find(doc, doc.turn) then doc.turn = #keep > 0 and order(doc)[1].id or 0 end
        return true
    end
    local c, idx = find(doc, op.id)
    if not c then return false end
    if k == "dmg" then
        -- damage (positive) or healing (negative): added, so blows at once all count
        local d = U.int(op.d, -9999, 9999)
        if not d or d == 0 then return false end
        c.hp = U.clamp(c.hp - d, -c.max, math.max(c.max, c.hp))
        if d < 0 then c.hp = math.min(c.hp, c.max) end
        return true
    elseif k == "set" then
        local f = op.f
        if f == "n" then
            local n = U.clean(op.v, NAME_BYTES)
            if n == "" then return false end
            c.n = n
        elseif f == "init" then
            local v = U.int(op.v, -10, 99)
            if not v then return false end
            c.init = v
        elseif f == "max" then
            local v = U.int(op.v, 0, 9999)
            if not v then return false end
            c.max = v
            c.hp = math.min(c.hp, v)
        elseif f == "hp" then
            local v = U.int(op.v, -9999, 9999)
            if not v then return false end
            c.hp = v
        elseif f == "foe" then
            c.foe = op.v == true
        else
            return false
        end
        return true
    elseif k == "cond" then
        local b = U.int(op.b, 1, #CONDS)
        if not b then return false end
        local bit = 1 << (b - 1)
        local was = c.cond & bit ~= 0
        if was == (op.on == true) then return false end
        c.cond = op.on == true and (c.cond | bit) or (c.cond & ~bit)
        return true
    elseif k == "del" then
        if doc.turn == c.id then
            local nx = step(doc, c.id, 1)
            doc.turn = nx ~= c.id and nx or 0
        end
        table.remove(doc.list, idx)
        if #doc.list == 0 then doc.turn, doc.round = 0, 0 end
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    if type(d.list) == "table" then
        for _, c in ipairs(d.list) do
            if #out.list >= MAX then break end
            if type(c) == "table" then
                local id = U.int(c.id, 1, 1 << 60)
                local n = U.str(c.n, NAME_BYTES)
                if id and n ~= "" and not find(out, id) then
                    local max = U.int_or(c.max, 0, 9999, 0)
                    out.list[#out.list + 1] = { id = id, n = n, init = U.int_or(c.init, -10, 99, 0),
                        hp = U.int_or(c.hp, -9999, 9999, 0), max = max, foe = U.bool(c.foe),
                        cond = U.int_or(c.cond, 0, (1 << #CONDS) - 1, 0) }
                end
            end
        end
    end
    local t = U.int(d.turn, 1, 1 << 60)
    if t and find(out, t) then
        out.turn = t
        out.round = U.int_or(d.round, 1, 9999, 1)
    end
    return out
end

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "fight" })

---------------------------------------------------------------------------------------------
-- Local state

local sel = nil            -- the row open for editing
local amount = "5"         -- damage / healing amount for the open row
local edit = {}            -- field text for the open row
local form = { n = "", init = "", hp = "", foe = true }
local counter = 0
local seen_turn = 0

local function uid()
    counter = counter + 1
    return net.server_time() * 4096 + (net.me() % 64) * 64 + counter % 64
end

local function num(s, lo, hi)
    local v = math.tointeger(tonumber((s or ""):match("^%s*(-?%d+)%s*$") or ""))
    if not v then return nil end
    return U.clamp(v, lo, hi)
end

local function open_row(c)
    if sel == c.id then
        sel = nil
        return
    end
    sel = c.id
    edit = { n = c.n, init = tostring(c.init), max = tostring(c.max) }
end

---------------------------------------------------------------------------------------------
-- Drawing

local FOE = { 222, 72, 72 }

local function cond_names(bits)
    local out = {}
    for i, n in ipairs(CONDS) do
        if bits & (1 << (i - 1)) ~= 0 then out[#out + 1] = n end
    end
    return out
end

local function draw_row(ui, c, now)
    local d = S.doc
    local active = d.turn == c.id
    local open = sel == c.id
    local conds = cond_names(c.cond)
    local H = 66 + (#conds > 0 and 26 or 0)
    local cv, inp = K.block(ui, H)
    local W = inp.w
    local down = c.foe and c.hp <= 0
    local hov = U.hovered(inp, 0, 0, W, H - 6)
    K.card(cv, 0, 0, W, H - 6, { r = 14, hover = hov or open, border = active and "accent" or (open and K.line or nil) })
    if c.foe then cv:rect(0, 10, 4, H - 26, U.alpha(FOE, 200), 2) end
    -- initiative badge
    local bx = 14
    cv:rect(bx, 12, 40, 36, active and "accent" or K.well, 10)
    cv:text(bx + 20, 19, tostring(c.init), "medium", active and "on_accent" or "text", "center")
    -- name and status
    local nx = 68
    if active then
        cv:icon("play", nx - 2, 10, 16, "accent")
        nx = nx + 16
    end
    local hp_w = math.min(200, math.floor(W * 0.32))
    cv:text(nx, 10, c.n, "small", down and "dim" or "text", "left", W - nx - hp_w - 30)
    local tag = c.foe and (down and "Down" or "Foe") or "Hero"
    cv:text(68, 32, tag, "tiny", c.foe and (down and "muted" or "danger") or "success")
    -- hp bar
    local hx = W - hp_w - 16
    local frac = c.max > 0 and U.clamp(c.hp / c.max, 0, 1) or 0
    local col = frac > 0.5 and { 60, 190, 110 } or (frac > 0.25 and { 230, 170, 40 } or FOE)
    cv:text(W - 16, 10, c.hp .. " / " .. c.max, "small", c.hp <= 0 and "danger" or "text", "right")
    cv:text(hx, 12, "HP", "tiny", "dim")
    cv:rect(hx, 36, hp_w, 8, K.well, 4)
    if frac > 0 then cv:rect(hx, 36, math.max(6, math.floor(hp_w * frac)), 8, col, 4) end
    -- conditions
    if #conds > 0 then
        local x = 68
        for _, n in ipairs(conds) do
            local w = cv:measure(n, "tiny") + 16
            if x + w > W - 12 then break end
            cv:rect(x, 54, w, 20, U.alpha(K.T.accent, 40), 10)
            cv:text(x + 8, 57, n, "tiny", "text")
            x = x + w + 6
        end
    end
    if U.clicked(inp, 0, 0, W, H - 6) then open_row(c) end
    cv:done()
end

local function draw_editor(ui, c)
    -- damage / healing
    ui.row(38, { 70, -1, -1, -1 })
    local v = ui.textbox("amt", amount, "5")
    amount = U.cut(v, 5)
    local n = num(amount, 0, 9999) or 0
    if ui.button("Damage " .. n) and n > 0 then
        S.op({ k = "dmg", id = c.id, d = n })
        F.at(0, 140, 90, "noise", 0.15)
    end
    if ui.button("Heal " .. n) and n > 0 then
        S.op({ k = "dmg", id = c.id, d = -n })
        F.seq({ 660, 880 }, 0.07, "sine", 0.12)
    end
    if ui.button("Full HP") then S.op({ k = "set", id = c.id, f = "hp", v = c.max }) end
    -- name, initiative, max hp
    ui.row(38, { -1, 70, 80, 90 })
    local nv = ui.textbox("en", edit.n or c.n, "Name")
    edit.n = U.cut(nv, NAME_BYTES)
    local iv = ui.textbox("ei", edit.init or "", "Init")
    edit.init = U.cut(iv, 3)
    local mv = ui.textbox("em", edit.max or "", "Max HP")
    edit.max = U.cut(mv, 4)
    if ui.button("Save", { primary = true }) then
        local nm = U.clean(edit.n, NAME_BYTES)
        if nm ~= "" and nm ~= c.n then S.op({ k = "set", id = c.id, f = "n", v = nm }) end
        local i = num(edit.init, -10, 99)
        if i and i ~= c.init then S.op({ k = "set", id = c.id, f = "init", v = i }) end
        local m = num(edit.max, 0, 9999)
        if m and m ~= c.max then S.op({ k = "set", id = c.id, f = "max", v = m }) end
        sel = nil
    end
    -- conditions as chips
    local W = ui.viewport().w
    local x, y, rows = 0, 0, {}
    local cw = {}
    for i, name in ipairs(CONDS) do
        cw[i] = #name * 7 + 26
        if x + cw[i] > W and x > 0 then
            x = 0
            y = y + 34
        end
        rows[i] = { x = x, y = y }
        x = x + cw[i] + 6
    end
    local cv2, inp2 = K.block(ui, y + 34)
    local toggle = nil
    for i, name in ipairs(CONDS) do
        local on = c.cond & (1 << (i - 1)) ~= 0
        local _, hit = K.pill(cv2, inp2, name, rows[i].x, rows[i].y, 28, { active = on, w = cw[i] })
        if hit then toggle = { i, not on } end
    end
    cv2:done()
    if toggle then S.op({ k = "cond", id = c.id, b = toggle[1], on = toggle[2] }) end
    local cv3, inp3 = K.block(ui, 40)
    local bw, foe = K.pill(cv3, inp3, c.foe and "Make it a hero" or "Make it a foe", 0, 4, 30, {})
    if foe then S.op({ k = "set", id = c.id, f = "foe", v = not c.foe }) end
    local _, del = K.pill(cv3, inp3, "Remove", bw + 8, 4, 30, { danger = true, icon = "delete" })
    if del then
        S.op({ k = "del", id = c.id })
        sel = nil
    end
    local _, cl = K.pill(cv3, inp3, "Done", inp3.w, 4, 30, { align_right = true })
    if cl then sel = nil end
    cv3:done()
    ui.spacer(8)
end

local function draw_add(ui)
    K.section(ui, "Add to the fight")
    local narrow = K.compact(ui.viewport().w)
    ui.row(38, narrow and { -1, 64, 70 } or { -1, 64, 70, 100 })
    local nv, enter = ui.textbox("an", form.n, "Name (Goblin 1, Aria…)")
    form.n = U.cut(nv, NAME_BYTES)
    local iv = ui.textbox("ai", form.init, "Init")
    form.init = U.cut(iv, 3)
    local hv = ui.textbox("ah", form.hp, "HP")
    form.hp = U.cut(hv, 4)
    if narrow then ui.row(38, { 100, -1, 90 }) end
    if ui.button("Roll d20") then form.init = tostring(math.random(1, 20)) end
    if not narrow then ui.row(38, { -1, 120 }) end
    form.foe = ui.toggle("A foe (skipped at 0 HP)", form.foe)
    if (ui.button("Add", { primary = true }) or enter) then
        local n = U.clean(form.n, NAME_BYTES)
        if n ~= "" then
            local init = num(form.init, -10, 99) or math.random(1, 20)
            local hp = num(form.hp, 0, 9999) or 10
            S.op({ k = "add", id = uid(), n = n, init = init, hp = hp, foe = form.foe })
            -- "Goblin 1" -> "Goblin 2" for the next one
            local base, k = n:match("^(.-)%s*(%d+)$")
            form.n = base and (base .. " " .. (tonumber(k) + 1)) or ""
            form.init = ""
        end
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    math.randomseed(net.server_time() ~ (net.me() << 12))
    S.on_init(ctx)
    seen_turn = S.doc.turn
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then
        demo.install(S, U, function(id) local c = find(S.doc, id) if c then open_row(c) end end)
    end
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
    if S.doc.turn ~= seen_turn then
        if S.doc.turn ~= 0 then F.at(0, 523, 90, "triangle", 0.14) end
        seen_turn = S.doc.turn
    end
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local cur = find(d, d.turn)
    local sub = d.turn ~= 0 and ("Round " .. d.round .. " · " .. (cur and cur.n or "?") .. "'s turn")
        or (#d.list > 0 and "Ready: start when everyone rolled" or "Add the heroes and the monsters")
    K.header(ui, ICON, "Initiative", sub, function(cv, inp, rx)
        local x = rx
        if d.turn ~= 0 then
            local bw, nx = K.pill(cv, inp, "Next turn", x, 16, 34, { primary = true, align_right = true, icon = "skip_next" })
            if nx or cv:key_pressed("n") then S.op({ k = "next", from = d.turn }) end
            x = x - bw - 8
            local bw2, pv = K.pill(cv, inp, "", x, 16, 34, { align_right = true, icon = "skip_previous", w = 42 })
            if pv then S.op({ k = "prev", from = d.turn }) end
            x = x - bw2 - 8
        elseif #d.list > 0 then
            local bw, st = K.pill(cv, inp, "Start the fight", x, 16, 34, { primary = true, align_right = true, icon = "play" })
            if st then S.op({ k = "start" }) end
            x = x - bw - 8
        end
        return x
    end, FOE)
    if #d.list == 0 then
        K.empty(ui, "group", "Nobody in the fight yet", "Add each hero and monster with their initiative and hit points.")
    else
        for _, c in ipairs(order(d)) do
            draw_row(ui, c, now)
            if sel == c.id then draw_editor(ui, c) end
        end
        if sel and not find(d, sel) then sel = nil end
    end
    ui.spacer(6)
    if #d.list < MAX then draw_add(ui) end
    if #d.list > 0 then
        local cv, inp = K.block(ui, 40)
        local x = 0
        if d.turn ~= 0 then
            local bw, e = K.pill(cv, inp, "End the fight", x, 4, 30, { icon = "close" })
            if e then S.op({ k = "stop" }) end
            x = x + bw + 8
        end
        local _, fo = K.pill(cv, inp, "Remove the foes", x, 4, 30, { danger = true, icon = "delete" })
        if fo then S.op({ k = "foes_out" }) end
        cv:done()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("group", 6, h * 0.5 - 10, 20, d.turn ~= 0 and FOE or "dim")
    local cur = find(d, d.turn)
    local s = cur and ("Round " .. d.round .. " · " .. cur.n .. "'s turn") or "Initiative · no fight"
    local bw = 0
    if cur then
        bw = 70
        local _, nx = K.pill(cv, inp, "Next", inp.w - 4, h * 0.5 - 14, 28, { align_right = true, primary = true, w = bw })
        if nx then S.op({ k = "next", from = d.turn }) end
    end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 44 - bw)
    cv:done()
end

function on_leave() S.flush_save() end
