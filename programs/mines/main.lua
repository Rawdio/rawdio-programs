-- Minefield: clear a minefield together. One board for everyone in the program.
--
-- Tap a square to dig; a number says how many mines touch it. Switch to Flag (or hold
-- Shift) to mark a mine, and tap a number whose mines are all flagged to dig around it.
-- The first square anyone digs is never a mine. Everyone digs on the same board at once:
-- the squares each person dug last are ringed in their colour, and the end card says who
-- cleared what (and who stepped on the mine).
--
-- The mines are not sent anywhere: every member places them from the game's seed and the
-- first square dug, with the same generator, so all boards agree.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local F = require("lib.sfx")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M91 54L9 54M79 83L21 25M50 95L50 13M21 83L79 25", false, nil, 8 },
    { "M77 54C77 68.9 64.9 81 50 81C35.1 81 23 68.9 23 54C23 39.1 35.1 27 50 27C64.9 27 77 39.1 77 54Z", nil, false },
    icon = "search",
}

-- Cell pictures (cv:path): a flag, a mine in the colour drawn, a wrong flag's cross
local FLAG_D = {
    { "M36 16V80", false, "text", 7 },
    { "M40 15L77 31L40 47Z", { 230, 70, 70, 255 }, { 230, 70, 70, 255 }, 5 },
    { "M24 82H60", false, "text", 8 },
}
local MINE_D = {
    { "M90 50L10 50M78.3 78.3L21.7 21.7M50 90L50 10M21.7 78.3L78.3 21.7", false, nil, 8 },
    { "M77 50C77 64.9 64.9 77 50 77C35.1 77 23 64.9 23 50C23 35.1 35.1 23 50 23C64.9 23 77 35.1 77 50Z", nil, false },
    { "M48 41C48 44.9 44.9 48 41 48C37.1 48 34 44.9 34 41C34 37.1 37.1 34 41 34C44.9 34 48 37.1 48 41Z", { 255, 255, 255, 140 }, false },
}
local WRONG_D = {
    { "M22 22L78 78M78 22L22 78", false, "danger", 9 },
}

local LEVELS = {
    { name = "Easy", w = 9, h = 9, m = 10 },
    { name = "Medium", w = 16, h = 16, m = 40 },
    { name = "Hard", w = 30, h = 16, m = 99 },
}
local MAX_PEOPLE = 24

---------------------------------------------------------------------------------------------
-- Document
--   g (game id), lv, w, h, m, seed, first (0-based cell + 1, 0 before the first dig),
--   cells (one char a square: "0" hidden, "1" dug, "2" flagged), state (0 playing, 1 won,
--   2 lost), boom (cell + 1), boom_by, t0, t1, by = { [id] = squares dug }, last = { [id] = cell }

local function new_game(lv, g, seed)
    local L = LEVELS[lv] or LEVELS[1]
    return { g = g or 1, lv = lv, w = L.w, h = L.h, m = L.m, seed = seed or 12345, first = 0,
        cells = string.rep("0", L.w * L.h), state = 0, boom = 0, boom_by = 0, t0 = 0, t1 = 0, by = {}, last = {} }
end

-- The mines of a game: from the seed and the first square, the same on every member.
local mine_cache = { key = nil, set = nil, nums = nil }

local function mines_of(doc)
    if doc.first == 0 then return nil end
    local key = doc.g .. ":" .. doc.seed .. ":" .. doc.first .. ":" .. doc.w .. "x" .. doc.h .. ":" .. doc.m
    if mine_cache.key == key then return mine_cache.set end
    local w, h, n = doc.w, doc.h, doc.w * doc.h
    local fc = doc.first - 1
    local fx, fy = fc % w, fc // w
    -- xorshift32: Lua's math.random could differ between builds
    local x = (doc.seed ~ (doc.first * 2654435761)) & 0xffffffff
    if x == 0 then x = 0x9e3779b9 end
    local function rnd(k)
        x = x ~ ((x << 13) & 0xffffffff)
        x = x ~ (x >> 17)
        x = x ~ ((x << 5) & 0xffffffff)
        return x % k
    end
    local free = {}
    for c = 0, n - 1 do
        local cx, cy = c % w, c // w
        if math.abs(cx - fx) > 1 or math.abs(cy - fy) > 1 then free[#free + 1] = c end
    end
    local set = {}
    local m = math.min(doc.m, #free)
    for i = 1, m do
        local j = i + rnd(#free - i + 1)
        free[i], free[j] = free[j], free[i]
        set[free[i]] = true
    end
    -- the number on every square, counted once
    local nums = {}
    for c = 0, n - 1 do
        local cx, cy, k = c % w, c // w, 0
        for dy = -1, 1 do
            for dx = -1, 1 do
                local xx, yy = cx + dx, cy + dy
                if xx >= 0 and xx < w and yy >= 0 and yy < h and set[yy * w + xx] then k = k + 1 end
            end
        end
        nums[c] = k
    end
    mine_cache.key, mine_cache.set, mine_cache.nums = key, set, nums
    return set
end

local function around(doc, c)
    local w, h = doc.w, doc.h
    local cx, cy = c % w, c // w
    local out = {}
    for dy = -1, 1 do
        for dx = -1, 1 do
            if dx ~= 0 or dy ~= 0 then
                local x, y = cx + dx, cy + dy
                if x >= 0 and x < w and y >= 0 and y < h then out[#out + 1] = y * w + x end
            end
        end
    end
    return out
end

-- The number on square c (mines_of(doc) was called for this game).
local function count_mines(doc, set, c)
    return mine_cache.nums[c]
end

local function cell(doc, c) return doc.cells:byte(c + 1) - 48 end

local function people_count(doc)
    local n = 0
    for _ in pairs(doc.by) do n = n + 1 end
    return n
end

local function credit(doc, from, k, c)
    if doc.by[from] or people_count(doc) < MAX_PEOPLE then
        doc.by[from] = (doc.by[from] or 0) + k
        doc.last[from] = c
    end
end

-- Dig c (and the empty area around it). Returns true when the board changed.
local function dig(doc, set, c, from, t, arr)
    if arr[c + 1] ~= 0 then return false end
    if set[c] then
        arr[c + 1] = 1
        doc.state = 2
        doc.boom = c + 1
        doc.boom_by = from
        doc.t1 = t
        return true
    end
    local stack, n = { c }, 0
    while #stack > 0 do
        local x = table.remove(stack)
        if arr[x + 1] == 0 then
            arr[x + 1] = 1
            n = n + 1
            if count_mines(doc, set, x) == 0 then
                for _, a in ipairs(around(doc, x)) do
                    if arr[a + 1] == 0 and not set[a] then stack[#stack + 1] = a end
                end
            end
        end
    end
    credit(doc, from, n, c)
    return true
end

local function to_arr(s)
    local a = {}
    for i = 1, #s do a[i] = s:byte(i) - 48 end
    return a
end

local function to_str(a)
    local parts = {}
    for i = 1, #a do parts[i] = string.char(48 + a[i]) end
    return table.concat(parts)
end

local function finish_if_won(doc, arr, t)
    if doc.state ~= 0 then return end
    local dug = 0
    for i = 1, #arr do if arr[i] == 1 then dug = dug + 1 end end
    if dug == doc.w * doc.h - doc.m then
        doc.state = 1
        doc.t1 = t
    end
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "new" then
        local g = U.int(op.g, 1, 1 << 60)
        local lv = U.int(op.lv, 1, #LEVELS)
        local seed = U.int(op.seed, 1, 0x7fffffff)
        if not g or not lv or not seed or g == doc.g then return false end
        local nd = new_game(lv, g, seed)
        for key in pairs(doc) do doc[key] = nil end
        for key, v in pairs(nd) do doc[key] = v end
        return true
    end
    if op.g ~= doc.g or doc.state ~= 0 then return false end
    local c = U.int(op.c, 0, doc.w * doc.h - 1)
    local t = U.int(op.t, 0, 1 << 52)
    if not c or not t then return false end
    if k == "flag" then
        local v = cell(doc, c)
        if v == 1 then return false end
        local want = op.on == true and 2 or 0
        if v == want then return false end
        doc.cells = doc.cells:sub(1, c) .. tostring(want) .. doc.cells:sub(c + 2)
        doc.last[from] = doc.by[from] and c or doc.last[from]
        return true
    elseif k == "dig" then
        if cell(doc, c) ~= 0 then return false end
        if doc.first == 0 then
            doc.first = c + 1
            doc.t0 = t
        end
        local set = mines_of(doc)
        local arr = to_arr(doc.cells)
        if not dig(doc, set, c, from, t, arr) then return false end
        doc.cells = to_str(arr)
        finish_if_won(doc, arr, t)
        return true
    elseif k == "chord" then
        -- a number with all its mines flagged: dig the rest around it
        if cell(doc, c) ~= 1 or doc.first == 0 then return false end
        local set = mines_of(doc)
        local arr = to_arr(doc.cells)
        local flags, hidden = 0, {}
        for _, a in ipairs(around(doc, c)) do
            if arr[a + 1] == 2 then flags = flags + 1 elseif arr[a + 1] == 0 then hidden[#hidden + 1] = a end
        end
        if flags ~= count_mines(doc, set, c) or #hidden == 0 then return false end
        for _, a in ipairs(hidden) do
            dig(doc, set, a, from, t, arr)
            if doc.state == 2 then break end
        end
        doc.cells = to_str(arr)
        finish_if_won(doc, arr, t)
        return true
    end
    return false
end

local function check(d)
    local lv = U.int_or(d.lv, 1, #LEVELS, 1)
    local out = new_game(lv, U.int_or(d.g, 1, 1 << 60, 1), U.int_or(d.seed, 1, 0x7fffffff, 12345))
    local n = out.w * out.h
    if type(d.cells) ~= "string" or #d.cells ~= n or d.cells:find("[^012]") then return out end
    out.cells = d.cells
    out.first = U.int_or(d.first, 0, n, 0)
    if out.first == 0 then out.cells = string.rep("0", n) end
    out.state = U.int_or(d.state, 0, 2, 0)
    out.boom = U.int_or(d.boom, 0, n, 0)
    out.boom_by = U.int_or(d.boom_by, 0, 1 << 52, 0)
    out.t0 = U.int_or(d.t0, 0, 1 << 52, 0)
    out.t1 = U.int_or(d.t1, 0, 1 << 52, 0)
    if type(d.by) == "table" then
        local k = 0
        for id, v in pairs(d.by) do
            if k >= MAX_PEOPLE then break end
            if U.int(id, 1, 1 << 52) and U.int(v, 0, n) then
                out.by[id] = v
                k = k + 1
            end
        end
    end
    if type(d.last) == "table" then
        for id, v in pairs(d.last) do
            if out.by[id] and U.int(v, 0, n - 1) then out.last[id] = v end
        end
    end
    return out
end

S.setup({ empty = function() return new_game(1, 1, 12345) end, apply = apply, check = check })

---------------------------------------------------------------------------------------------
-- Local state

local flag_mode = false
local pick_lv = nil
local seen = { g = 0, state = 0, dug = 0 }

local function new_game_op(lv)
    local now = net.server_time()
    S.op({ k = "new", g = now * 64 + net.me() % 64, lv = lv,
        seed = (now ~ (net.me() * 40503)) % 0x7fffffff + 1 })
end

local function counts(doc)
    local dug, flags = 0, 0
    for i = 1, #doc.cells do
        local b = doc.cells:byte(i)
        if b == 49 then dug = dug + 1 elseif b == 50 then flags = flags + 1 end
    end
    return dug, flags
end

local function act(c, flagging)
    local d = S.doc
    local v = cell(d, c)
    local t = net.server_time()
    if flagging then
        if v ~= 1 then
            S.op({ k = "flag", g = d.g, c = c, on = v ~= 2, t = t })
            F.at(0, 1100, 30, "square", 0.06)
        end
    elseif v == 0 then
        S.op({ k = "dig", g = d.g, c = c, t = t })
    elseif v == 1 then
        S.op({ k = "chord", g = d.g, c = c, t = t })
    end
end

---------------------------------------------------------------------------------------------
-- Drawing

local NUM = {
    { 70, 130, 255 }, { 60, 170, 90 }, { 230, 70, 70 }, { 120, 90, 230 },
    { 200, 100, 40 }, { 40, 170, 180 }, { 200, 200, 200 }, { 150, 150, 150 },
}

local function draw_board(ui, now)
    local d = S.doc
    local W = ui.viewport().w
    -- a wide board on a narrow page lies on its side
    local turn = d.w > d.h and W / d.w < 20
    local cols, rows = d.w, d.h
    if turn then cols, rows = d.h, d.w end
    local size = math.floor(U.clamp(W / cols, 14, 38))
    local bw, bh = size * cols, size * rows
    local cv, inp = K.block(ui, bh + 12)
    local ox = math.floor((inp.w - bw) * 0.5)
    local set = (d.state ~= 0) and mines_of(d) or nil
    local live = d.first ~= 0 and mines_of(d) or nil
    -- who dug which square last
    local ring = {}
    for id, c in pairs(d.last) do
        if id ~= net.me() then ring[c] = id end
    end
    local hov = nil
    if inp.hovered then
        local gx, gy = math.floor((inp.mouse_x - ox) / size), math.floor((inp.mouse_y - 4) / size)
        if gx >= 0 and gx < cols and gy >= 0 and gy < rows then hov = { gx, gy } end
    end
    local hidden_col = K.dark and U.mix(K.T.surface, { 255, 255, 255 }, 0.16) or U.mix(K.T.surface, K.T.accent, 0.2)
    local open_col = K.dark and U.mix(K.T.app_bg, K.T.surface, 0.35) or { 252, 252, 254 }
    cv:rect(ox - 4, 0, bw + 8, bh + 8, K.dark and U.mix(K.T.app_bg, { 0, 0, 0 }, 0.45) or K.line, 8)
    for gy = 0, rows - 1 do
        for gx = 0, cols - 1 do
            local cx, cy = gx, gy
            if turn then cx, cy = gy, gx end
            local c = cy * d.w + cx
            local v = cell(d, c)
            local x, y = ox + gx * size, 4 + gy * size
            local h_on = hov and hov[1] == gx and hov[2] == gy and inp.pointer == "mouse" and d.state == 0
            if v == 1 then
                local boom = d.boom == c + 1
                cv:rect(x + 1, y + 1, size - 2, size - 2, boom and { 220, 60, 60 } or open_col, 3)
                if boom and cv.path then
                    cv:path(MINE_D, x, y, size, { 30, 30, 30 }, { 30, 30, 30 })
                elseif boom then
                    cv:circle(x + size * 0.5, y + size * 0.5, size * 0.25, { 30, 30, 30 })
                elseif live then
                    local n = count_mines(d, live, c)
                    if n > 0 then
                        local sz = size >= 28 and "medium" or (size >= 20 and "small" or "tiny")
                        local _, th = cv:measure(tostring(n), sz)
                        cv:text(x + size * 0.5, y + (size - th) * 0.5, tostring(n), sz, NUM[n], "center")
                    end
                end
            else
                cv:rect(x + 1, y + 1, size - 2, size - 2, h_on and U.mix(hidden_col, K.T.accent, 0.3) or hidden_col, 3)
                if v == 2 and cv.path then
                    cv:path(FLAG_D, x, y, size)
                    if set and not set[c] then cv:path(WRONG_D, x, y, size) end
                elseif v == 2 then
                    local fx, fy = x + size * 0.32, y + size * 0.2
                    cv:rect(fx, fy, 2, size * 0.6, "text", 1)
                    cv:tri(fx + 2, fy, fx + 2, fy + size * 0.32, fx + size * 0.42, fy + size * 0.16, { 230, 70, 70 })
                    if set and not set[c] then
                        cv:line(x + 4, y + 4, x + size - 4, y + size - 4, 2, "danger")
                    end
                elseif set and set[c] then
                    local mc = d.state == 1 and "success" or "text"
                    if cv.path then cv:path(MINE_D, x, y, size, mc, mc)
                    else cv:circle(x + size * 0.5, y + size * 0.5, size * 0.24, mc) end
                end
            end
            local who = ring[c]
            if who then
                cv:rect_lines(x + 1, y + 1, size - 2, size - 2, 2, U.person_color(who, K.dark))
            end
        end
    end
    if hov and d.state == 0 then
        cv:claim()
        if inp.mouse_clicked then
            local cx, cy = hov[1], hov[2]
            if turn then cx, cy = hov[2], hov[1] end
            act(cy * d.w + cx, flag_mode or cv:key_down("shift"))
        end
    end
    cv:done()
end

local function draw_status(ui, now)
    local d = S.doc
    local dug, flags = counts(d)
    local cv, inp = K.block(ui, 56)
    local t = d.first == 0 and 0 or ((d.state ~= 0 and d.t1 or now) - d.t0) // 1000
    if d.first ~= 0 and d.state == 0 then ui.wake_in(1000 - (now - d.t0) % 1000 + 5) end
    -- mines left, time, progress
    local narrow = inp.w < 600
    local cw = narrow and 84 or 120
    K.card(cv, 0, 4, cw, 44, { r = 12 })
    if cv.path then cv:path(MINE_D, 8, 14, 24, "text", "text") else cv:circle(20, 26, 7, "text") end
    cv:text(34, 14, tostring(d.m - flags), "medium", "text", "left", cw - 40)
    K.card(cv, cw + 8, 4, cw, 44, { r = 12 })
    cv:text(cw + 22, 14, U.fmt_clock(t), "medium", "text", "left", cw - 20)
    -- dig / flag
    local sw = narrow and math.max(120, inp.w - 2 * cw - 24) or 170
    local seg = K.segmented(cv, inp, { "Dig", "Flag" }, flag_mode and 2 or 1, inp.w - sw, 8, sw, 36)
    if seg then flag_mode = seg == 2 end
    local free = d.w * d.h - d.m
    if inp.w >= 600 then
        local pw = inp.w - 170 - 260
        cv:rect(250, 24, pw, 6, K.well, 3)
        if dug > 0 then cv:rect(250, 24, math.max(6, math.floor(pw * dug / free)), 6, "accent", 3) end
        cv:text(250, 4, math.floor(dug * 100 / free) .. "% cleared", "tiny", "dim")
    end
    cv:done()
end

local function draw_end(ui, now)
    local d = S.doc
    if d.state == 0 then return end
    local rows = {}
    for id, n in pairs(d.by) do rows[#rows + 1] = { id = id, n = n } end
    table.sort(rows, function(a, b) return a.n > b.n end)
    local H = 74 + math.min(#rows, 6) * 30
    local cv, inp = K.block(ui, H)
    local won = d.state == 1
    K.card(cv, 0, 0, inp.w, H - 8, { r = 16, border = won and "success" or "danger" })
    local title = won and ("Cleared in " .. U.fmt_clock((d.t1 - d.t0) // 1000) .. "!")
        or ((d.boom_by == net.me() and "You" or U.name(d.boom_by)) .. " found a mine")
    cv:text(20, 14, title, "large", won and "success" or "danger", "left", inp.w - 200)
    cv:text(20, 44, won and "Every safe square dug, together." or "The board shows where the mines were.", "mini", "dim")
    local _, again = K.pill(cv, inp, "Play again", inp.w - 20, 16, 34, { primary = true, align_right = true })
    if again then new_game_op(d.lv) end
    for i = 1, math.min(#rows, 6) do
        local r = rows[i]
        local y = 66 + (i - 1) * 30
        K.avatar(cv, 32, y + 12, 10, r.id, U.name(r.id))
        local nm = r.id == net.me() and "You" or U.name(r.id)
        cv:text(52, y + 4, nm, "small", "text", "left", inp.w - 200)
        cv:text(inp.w - 20, y + 4, U.plural(r.n, "square") .. (r.id == d.boom_by and " · boom" or ""), "small", "dim", "right")
    end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    S.on_init(ctx)
    seen.g, seen.state = S.doc.g, S.doc.state
    seen.dug = counts(S.doc)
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
    local d = S.doc
    local dug = counts(d)
    if d.g == seen.g then
        if d.state ~= seen.state then
            if d.state == 2 then
                F.at(0, 70, 700, "noise", 0.35)
                F.at(0, 55, 500, "square", 0.18)
            elseif d.state == 1 then
                F.seq({ 523, 659, 784, 1047, 1319 }, 0.1, "triangle", 0.2)
            end
        elseif dug > seen.dug then
            if dug - seen.dug > 6 then
                F.at(0, 600, 120, "noise", 0.08)
            else
                F.at(0, 760, 18, "triangle", 0.1)
            end
        end
    end
    seen.g, seen.state, seen.dug = d.g, d.state, dug
    F.tick(dt)
    app.set_tick_hz(F.busy() and 40 or 10)
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local L = LEVELS[d.lv]
    local diggers = people_count(d)
    K.header(ui, ICON, "Minefield",
        L.name .. " · " .. d.w .. "×" .. d.h .. ", " .. d.m .. " mines" ..
        (diggers > 1 and (" · " .. diggers .. " digging") or " · dig together"),
        function(cv, inp, rx)
            local bw, n = K.pill(cv, inp, "New game", rx, 16, 34, { align_right = true, icon = "add" })
            if n then pick_lv = pick_lv and nil or d.lv end
            return rx - bw - 12
        end, { 120, 140, 160 })
    if pick_lv then
        local cv, inp = K.block(ui, 52)
        local labels = {}
        for i, l in ipairs(LEVELS) do labels[i] = l.name .. " · " .. l.w .. "×" .. l.h end
        local p = K.segmented(cv, inp, labels, pick_lv, 0, 6, math.min(inp.w, 480), 38)
        if p then
            new_game_op(p)
            pick_lv = nil
        end
        cv:done()
    end
    draw_end(ui, now)
    draw_status(ui, now)
    draw_board(ui, now)
    if d.first == 0 then
        K.note(ui, "Dig anywhere to start: the first square is always safe.", "dim")
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local dug, flags = counts(d)
    local s
    if d.state == 1 then s = "Minefield cleared!"
    elseif d.state == 2 then s = "Minefield · boom"
    elseif d.first == 0 then s = "Minefield · new board"
    else
        s = string.format("Minefield · %d%% · %d mines left", dug * 100 // (d.w * d.h - d.m), d.m - flags)
    end
    local mc = d.state == 2 and "danger" or "text"
    if cv.path then cv:path(MINE_D, 4, h * 0.5 - 12, 24, mc, mc) else cv:circle(16, h * 0.5, 7, mc) end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave() S.flush_save() end
