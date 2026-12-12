-- Find a Time: everyone paints when they are free this week; the grid shows when most can.
--
-- Drag (or tap) over the hours you can make; the grid behind your marks darkens where more
-- people are free, and the best times are listed with who can and can't come. Each person
-- sees the grid in their own time zone (chosen once, kept on this device), and the times are
-- stored in UTC, so people in different places mean the same hour. Start over moves the
-- week to today.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M26 20H74C80.6 20 86 25.4 86 32V76C86 82.6 80.6 88 74 88H26C19.4 88 14 82.6 14 76V32C14 25.4 19.4 20 26 20Z", false, nil, 8.5 },
    { "M24 20H76C81.5 20 86 24.5 86 30V32C86 37.5 81.5 42 76 42H24C18.5 42 14 37.5 14 32V30C14 24.5 18.5 20 24 20Z", nil, false },
    { "M33 10L33 24M67 10L67 24", false, nil, 8.5 },
    { "M29 54H37C38.7 54 40 55.3 40 57V63C40 64.7 38.7 66 37 66H29C27.3 66 26 64.7 26 63V57C26 55.3 27.3 54 29 54Z", nil, false },
    { "M46 54H54C55.7 54 57 55.3 57 57V63C57 64.7 55.7 66 54 66H46C44.3 66 43 64.7 43 63V57C43 55.3 44.3 54 46 54Z", nil, false },
    { "M63 54H71C72.7 54 74 55.3 74 57V63C74 64.7 72.7 66 71 66H63C61.3 66 60 64.7 60 63V57C60 55.3 61.3 54 63 54Z", nil, false },
    { "M29 71H37C38.7 71 40 72.3 40 74V80C40 81.7 38.7 83 37 83H29C27.3 83 26 81.7 26 80V74C26 72.3 27.3 71 29 71Z", nil, false },
    icon = "group",
}

local DAYS = 7
local SLOTS = (DAYS + 2) * 24     -- a day either side, so every time zone's week fits
local HEX = SLOTS // 4
local MAX_ROWS = 24
local TITLE_BYTES = 60
local EMPTY = string.rep("0", HEX)
local WDAY = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTH = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

---------------------------------------------------------------------------------------------
-- Dates (no os.date in programs: the day number is days since 1970-01-01 UTC)

local function civil(z)
    z = z + 719468
    local era = (z >= 0 and z or z - 146096) // 146097
    local doe = z - era * 146097
    local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    local mp = (5 * doy + 2) // 153
    local d = doy - (153 * mp + 2) // 5 + 1
    local m = mp < 10 and mp + 3 or mp - 9
    if m <= 2 then y = y + 1 end
    return y, m, d
end

local function day_label(day)
    local _, m, d = civil(day)
    return WDAY[(day + 4) % 7 + 1], d .. " " .. MONTH[m]
end

---------------------------------------------------------------------------------------------
-- Bits: a row is SLOTS bits as hex, slot 0 = 00:00 UTC the day before day0

local function get_bit(hex, i)
    local c = tonumber(hex:sub(i // 4 + 1, i // 4 + 1), 16) or 0
    return (c >> (3 - i % 4)) & 1 == 1
end

local function to_bits(hex)
    local t = {}
    for c = 0, HEX - 1 do
        local v = tonumber(hex:sub(c + 1, c + 1), 16) or 0
        t[c * 4] = v & 8 ~= 0
        t[c * 4 + 1] = v & 4 ~= 0
        t[c * 4 + 2] = v & 2 ~= 0
        t[c * 4 + 3] = v & 1 ~= 0
    end
    return t
end

local function to_hex(bits)
    local out = {}
    for c = 0, HEX - 1 do
        local v = 0
        for b = 0, 3 do
            if bits[c * 4 + b] then v = v | (1 << (3 - b)) end
        end
        out[#out + 1] = string.format("%x", v)
    end
    return table.concat(out)
end

local function valid_hex(v)
    return type(v) == "string" and #v == HEX and not v:find("[^0-9a-f]")
end

---------------------------------------------------------------------------------------------
-- Document: day0, title, rows = { [id] = { n = name, v = hex } }

local function today()
    return U.day(net.server_time())
end

local function new_doc()
    return { day0 = today(), title = "", rows = {} }
end

local function count_rows(doc)
    local n = 0
    for _ in pairs(doc.rows) do n = n + 1 end
    return n
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    if op.k == "row" then
        -- only your own row
        if not valid_hex(op.v) or op.d0 ~= doc.day0 then return false end
        if op.v == EMPTY then
            if not doc.rows[from] then return false end
            doc.rows[from] = nil
            return true
        end
        if not doc.rows[from] and count_rows(doc) >= MAX_ROWS then return false end
        doc.rows[from] = { n = U.clean(op.n, 40), v = op.v }
        return true
    elseif op.k == "title" then
        doc.title = U.clean(op.s, TITLE_BYTES)
        return true
    elseif op.k == "week" then
        local d0 = U.int(op.d0, 0, 1 << 30)
        if not d0 or d0 == doc.day0 then return false end
        doc.day0 = d0
        doc.rows = {}
        return true
    end
    return false
end

local function check(d)
    local out = { day0 = U.int_or(d.day0, 0, 1 << 30, today()), title = U.str(d.title, TITLE_BYTES), rows = {} }
    if type(d.rows) == "table" then
        local n = 0
        for id, r in pairs(d.rows) do
            if n >= MAX_ROWS then break end
            if U.int(id, 1, 1 << 52) and type(r) == "table" and valid_hex(r.v) and r.v ~= EMPTY then
                out.rows[id] = { n = U.str(r.n, 40), v = r.v }
                n = n + 1
            end
        end
    end
    return out
end

local ver = 0   -- bumps when the document or my painting changes: the counts are cached

S.setup({ empty = new_doc, apply = apply, check = check, store_key = "week",
    on_change = function() ver = ver + 1 end })

---------------------------------------------------------------------------------------------
-- This member's time zone (whole hours from UTC), kept on this device

local tz = nil       -- nil until chosen
local tz_open = false

local function load_tz()
    if not store then return end
    local ok, v = pcall(store.get, "tz")
    if ok then tz = U.int(v, -12, 14) end
end

local function set_tz(v)
    tz = v
    if store then pcall(store.set, "tz", v) end
end

local function offset() return tz or 0 end

local function tz_label(v)
    if v == 0 then return "UTC" end
    return string.format("UTC%s%d", v > 0 and "+" or "−", math.abs(v))
end

-- Local column c (0..6), local hour h -> slot index.
local function slot(c, h)
    return c * 24 + h - offset() + 24
end

---------------------------------------------------------------------------------------------
-- Painting

local mine = nil          -- my bits while painting (nil: from the document)
local paint = nil         -- { val, seen = {} } during a drag
local show_all = false
local focus_id = nil      -- a person whose hours are outlined
local title_edit = nil

local function my_bits()
    if mine then return mine end
    local r = S.doc.rows[net.me()]
    return to_bits(r and r.v or EMPTY)
end

local function commit()
    if not mine then return end
    local hex = to_hex(mine)
    local r = S.doc.rows[net.me()]
    if hex ~= (r and r.v or EMPTY) then
        S.op({ k = "row", v = hex, d0 = S.doc.day0, n = U.name(net.me()) })
    end
    mine = nil
    ver = ver + 1
end

---------------------------------------------------------------------------------------------
-- Counting

local function people(doc)
    local ids = {}
    for id in pairs(doc.rows) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

local function counts(doc, ids)
    local bits = {}
    for i, id in ipairs(ids) do
        bits[i] = to_bits(doc.rows[id].v)
    end
    local cnt = {}
    for s = 0, SLOTS - 1 do
        local n = 0
        for i = 1, #ids do if bits[i][s] then n = n + 1 end end
        cnt[s] = n
    end
    return cnt, bits
end

-- The best runs of hours (in this member's days): { c, h0, h1, n, who = { ids } }.
local function best_times(ids, cnt, bits)
    local runs = {}
    if #ids < 2 then return runs end
    local maxn = 0
    for c = 0, DAYS - 1 do
        for h = 0, 23 do maxn = math.max(maxn, cnt[slot(c, h)]) end
    end
    if maxn < 2 then return runs end
    for want = maxn, math.max(2, maxn - 1), -1 do
        for c = 0, DAYS - 1 do
            local h = 0
            while h < 24 do
                local s = slot(c, h)
                if cnt[s] == want then
                    -- the same people for the whole run
                    local h1 = h
                    while h1 + 1 < 24 and cnt[slot(c, h1 + 1)] == want do
                        local same = true
                        for i = 1, #ids do
                            if bits[i][slot(c, h1 + 1)] ~= bits[i][s] then same = false break end
                        end
                        if not same then break end
                        h1 = h1 + 1
                    end
                    local who = {}
                    for i, id in ipairs(ids) do if bits[i][s] then who[#who + 1] = id end end
                    runs[#runs + 1] = { c = c, h0 = h, h1 = h1, n = want, who = who }
                    h = h1 + 1
                else
                    h = h + 1
                end
            end
        end
        if #runs >= 3 then break end
    end
    table.sort(runs, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        if a.h1 - a.h0 ~= b.h1 - b.h0 then return a.h1 - a.h0 > b.h1 - b.h0 end
        if a.c ~= b.c then return a.c < b.c end
        return a.h0 < b.h0
    end)
    while #runs > 4 do table.remove(runs) end
    return runs
end

-- Who filled in, the count per slot and everyone's bits (mine as I paint them), cached.
local cache = nil

local function view()
    local d = S.doc
    local key = ver .. ":" .. offset()
    if cache and cache.key == key then return cache.ids, cache.cnt, cache.bits, cache.runs end
    local ids = people(d)
    local saved = d.rows[net.me()]
    if mine then
        -- me, while I paint (my first hours too)
        if not saved then
            ids[#ids + 1] = net.me()
            table.sort(ids)
        end
        d.rows[net.me()] = { n = "", v = to_hex(mine) }
    end
    local cnt, bits = counts(d, ids)
    d.rows[net.me()] = saved
    local runs = best_times(ids, cnt, bits)
    cache = { key = key, ids = ids, cnt = cnt, bits = bits, runs = runs }
    return ids, cnt, bits, runs
end

---------------------------------------------------------------------------------------------
-- Drawing

local function hour_label(h)
    return string.format("%02d:00", h % 24)
end

local function draw_grid(ui, ids, cnt, bits, total)
    local d = S.doc
    local W = ui.viewport().w
    local h0, h1 = 8, 23
    if show_all then h0, h1 = 0, 23 end
    local rows = h1 - h0 + 1
    local lw = 48
    local head = 40
    local cw = math.floor((W - lw) / DAYS)
    local rh = W < 560 and 26 or 24
    local cv, inp = K.block(ui, head + rows * rh + 6)
    local me = my_bits()
    local focus = nil
    if focus_id then
        for i, id in ipairs(ids) do if id == focus_id then focus = bits[i] end end
    end
    local accent = K.T.accent
    local today_c = today() - d.day0
    -- day heads
    for c = 0, DAYS - 1 do
        local wd, date = day_label(d.day0 + c)
        local x = lw + c * cw
        local is_today = c == today_c
        cv:text(x + cw * 0.5, 2, wd, "small", is_today and "accent" or "text", "center", cw - 2)
        cv:text(x + cw * 0.5, 21, date, "tiny", is_today and "accent" or "dim", "center", cw - 2)
    end
    -- cells
    local hov_c, hov_h = nil, nil
    if inp.hovered and inp.mouse_x >= lw and inp.mouse_y >= head then
        hov_c = math.floor((inp.mouse_x - lw) / cw)
        hov_h = h0 + math.floor((inp.mouse_y - head) / rh)
        if hov_c >= DAYS or hov_h > h1 then hov_c, hov_h = nil, nil end
    end
    for r = 0, rows - 1 do
        local h = h0 + r
        local y = head + r * rh
        if h % 2 == 0 or rows <= 16 then
            cv:text(lw - 8, y + rh * 0.5 - 7, hour_label(h), "tiny", "dim", "right")
        end
        for c = 0, DAYS - 1 do
            local s = slot(c, h)
            local x = lw + c * cw
            local n = cnt[s]
            local frac = total > 0 and n / total or 0
            local bg = n > 0 and U.mix(K.well, accent, 0.15 + 0.6 * frac) or K.well
            if n == total and total >= 2 then bg = U.mix(K.well, K.dark and { 60, 200, 120 } or { 40, 170, 100 }, 0.7) end
            cv:rect(x + 1, y + 1, cw - 2, rh - 2, bg, 4)
            if me[s] then
                cv:rect_lines(x + 2, y + 2, cw - 4, rh - 4, 2, K.dark and { 255, 255, 255 } or { 20, 30, 50 })
            end
            if focus and focus[s] then
                cv:rect(x + cw - 9, y + 4, 5, rh - 8, U.person_color(focus_id, K.dark), 2)
            end
            if hov_c == c and hov_h == h and inp.pointer == "mouse" then
                cv:rect(x + 1, y + 1, cw - 2, rh - 2, U.alpha(K.T.text, 26), 4)
                if n > 0 and cw >= 40 then cv:text(x + cw * 0.5, y + rh * 0.5 - 7, tostring(n), "tiny", "text", "center") end
            end
        end
    end
    -- painting: press on a cell, drag over others, lift to send
    if hov_c and inp.mouse_clicked and not paint then
        mine = my_bits()
        local s = slot(hov_c, hov_h)
        paint = { val = not mine[s], seen = {} }
    end
    if paint then
        if hov_c then
            local s = slot(hov_c, hov_h)
            if not paint.seen[s] then
                paint.seen[s] = true
                mine[s] = paint.val
                ver = ver + 1
            end
            cv:claim()
        end
        if not inp.pointer_down then
            paint = nil
            commit()
        else
            ui.request_frame()
        end
    end
    cv:done()
end

local function draw_people(ui, ids, bits)
    if #ids == 0 then return end
    K.section(ui, "Who filled it in", "tap a name to see their hours")
    local cv, inp = K.block(ui, 40)
    local x = 0
    local tapped = nil
    for i, id in ipairs(ids) do
        local nm = S.doc.rows[id].n ~= "" and S.doc.rows[id].n or U.name(id)
        if id == net.me() then nm = "You" end
        local hours = 0
        for s = 0, SLOTS - 1 do if bits[i][s] then hours = hours + 1 end end
        local txt = nm .. " · " .. hours .. " h"
        local w = math.min(cv:measure(txt, "mini") + 40, inp.w - x)
        if w < 50 then break end
        local on = focus_id == id
        cv:rect(x, 4, w, 30, on and U.alpha(U.person_color(id, K.dark), 70) or K.well, 15)
        cv:circle(x + 15, 19, 5, U.person_color(id, K.dark))
        cv:text(x + 26, 11, txt, "mini", on and "text" or "dim", "left", w - 32)
        if U.clicked(inp, x, 4, w, 30) then tapped = id end
        x = x + w + 6
    end
    cv:done()
    if tapped then focus_id = focus_id == tapped and nil or tapped end
end

local function draw_best(ui, ids, runs, total)
    K.section(ui, "Best times", total >= 2 and ("in your time, " .. tz_label(offset())) or nil)
    if #runs == 0 then
        K.note(ui, total < 2 and "Once two people have filled in their hours, the best times show here." or
            "No hour suits two people yet.", "dim")
        return
    end
    local cv, inp = K.block(ui, #runs * 62)
    for i, r in ipairs(runs) do
        local y = (i - 1) * 62
        K.card(cv, 0, y, inp.w, 54, { r = 12, border = i == 1 and "accent" or nil })
        local wd, date = day_label(S.doc.day0 + r.c)
        local when = wd .. " " .. date .. " · " .. hour_label(r.h0) .. "–" .. hour_label(r.h1 + 1)
        cv:text(16, y + 8, when, "small", "text", "left", inp.w - 140)
        cv:text(inp.w - 16, y + 8, r.n .. " of " .. total, "small", r.n == total and "success" or "accent", "right")
        local missing = {}
        local can = {}
        for _, id in ipairs(r.who) do can[id] = true end
        for _, id in ipairs(ids) do
            if not can[id] then missing[#missing + 1] = id == net.me() and "you" or (S.doc.rows[id].n ~= "" and S.doc.rows[id].n or U.name(id)) end
        end
        local sub = #missing == 0 and "Everyone can make it" or ("Not: " .. table.concat(missing, ", "))
        cv:text(16, y + 30, sub, "mini", "dim", "left", inp.w - 32)
    end
    cv:done()
end

local function draw_tz_picker(ui)
    K.section(ui, "Your time zone", "kept on this device")
    local cv, inp = K.block(ui, 116)
    local per = inp.w >= 560 and 14 or 7
    local bw = math.floor((inp.w - (per - 1) * 4) / per)
    local picked = nil
    for v = -12, 14 do
        local i = v + 12
        local x = (i % per) * (bw + 4)
        local y = (i // per) * 28
        local on = v == offset() and tz ~= nil
        local hit = U.inside(inp, x, y, bw, 24)
        cv:rect(x, y, bw, 24, on and "accent" or (hit and inp.pointer == "mouse" and K.card_hover or K.well), 6)
        cv:text(x + bw * 0.5, y + 4, (v > 0 and "+" or (v < 0 and "−" or "±")) .. math.abs(v), "tiny",
            on and "on_accent" or "text", "center", bw - 2)
        if hit and inp.mouse_clicked then picked = v end
    end
    cv:done()
    if picked then
        set_tz(picked)
        tz_open = false
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(5)
    load_tz()
    S.on_init(ctx)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, set_tz) end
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
    local d = S.doc
    local ids, cnt, bits, runs = view()
    local total = #ids
    local _, first = day_label(d.day0)
    local _, last = day_label(d.day0 + DAYS - 1)
    K.header(ui, ICON, d.title ~= "" and d.title or "Find a Time",
        first .. " – " .. last .. " · " .. U.plural(total, "person", "people") .. " filled in",
        function(cv, inp, rx)
            local bw, z = K.pill(cv, inp, tz_label(offset()), rx, 16, 34,
                { align_right = true, icon = "settings", active = tz == nil })
            if z then tz_open = not tz_open end
            return rx - bw - 12
        end)
    if tz == nil or tz_open then
        if tz == nil then K.note(ui, "Pick your time zone first, so your hours mean the right time for everyone.", "warning") end
        draw_tz_picker(ui)
    end
    draw_grid(ui, ids, cnt, bits, total)
    local cv, inp = K.block(ui, 40)
    local x = 0
    local bw, all = K.pill(cv, inp, show_all and "08:00 to midnight" or "All 24 hours", x, 4, 30, {})
    if all then show_all = not show_all end
    x = x + bw + 8
    if d.rows[net.me()] then
        local bw2, clr = K.pill(cv, inp, "Clear my hours", x, 4, 30, { icon = "close" })
        if clr then
            S.op({ k = "row", v = EMPTY, d0 = d.day0 })
            mine = nil
        end
        x = x + bw2 + 8
    end
    local hint = inp.pointer == "touch" and "Tap the hours you're free" or "Drag over the hours you're free"
    if cv:measure(hint, "mini") <= inp.w - x - 8 then cv:text(inp.w, 12, hint, "mini", "muted", "right") end
    cv:done()
    draw_best(ui, ids, runs, total)
    draw_people(ui, ids, bits)

    ui.spacer(8)
    K.section(ui, "This plan")
    ui.row(38, { -1, 110 })
    local tv, enter = ui.textbox("title", title_edit or d.title, "What is it for? (Game night, a call…)")
    title_edit = U.cut(tv, TITLE_BYTES)
    if (ui.button("Save") or enter) and U.clean(title_edit, TITLE_BYTES) ~= d.title then
        S.op({ k = "title", s = U.clean(title_edit, TITLE_BYTES) })
        title_edit = nil
    end
    local cv2, inp2 = K.block(ui, 40)
    local stale = today() ~= d.day0
    local _, wk = K.pill(cv2, inp2, "Start over from today", 0, 4, 30, { danger = true, icon = "delete" })
    if wk then S.op({ k = "week", d0 = today() }) end
    if stale then cv2:text(inp2.w, 12, "The week started " .. (today() - d.day0) .. " d ago", "mini", "muted", "right") end
    cv2:done()
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local ids, _, _, runs = view()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("group", 6, h * 0.5 - 10, 20, "accent")
    local s = (d.title ~= "" and d.title or "Find a Time") .. " · " .. U.plural(#ids, "person", "people")
    if #ids >= 2 then
        if runs[1] then
            local wd = day_label(d.day0 + runs[1].c)
            s = s .. " · best " .. wd .. " " .. hour_label(runs[1].h0) .. " (" .. runs[1].n .. ")"
        end
    end
    cv:text(34, h * 0.5 - 9, s, "small", "text", "left", inp.w - 40)
    cv:done()
end

function on_leave()
    commit()
    S.flush_save()
end
