-- Beat Grid: a 16-step beat everyone here edits and hears together.
--
-- Four drum rows, a five-note melody (a pentatonic scale, so any combination sounds good) and
-- a bass line. Tap or drag across cells to switch them; tempo, key and the melody's sound are
-- shared too. Playback is anchored to server time, so every device plays the same step at the
-- same moment, and the groove is kept for the next session.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")

local STEPS = 16
local ROWS = {
    { id = "kick", label = "Kick", hue = 8 },
    { id = "snare", label = "Snare", hue = 32 },
    { id = "hat", label = "Hat", hue = 52 },
    { id = "clap", label = "Clap", hue = 330 },
    { id = "n5", label = "A", note = 9, hue = 280 },
    { id = "n4", label = "G", note = 7, hue = 250 },
    { id = "n3", label = "E", note = 4, hue = 220 },
    { id = "n2", label = "D", note = 2, hue = 195 },
    { id = "n1", label = "C", note = 0, hue = 170 },
    { id = "bass", label = "Bass", hue = 140 },
}
local NROWS = #ROWS
local KEYS = { "C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B" }
local WAVES = { "triangle", "sine", "square" }
local WAVE_LABELS = { "Soft", "Pure", "Retro" }

local PRESETS = {
    { name = "Four on the floor", bpm = 118, rows = { 0x8888, 0x0808, 0x2222, 0x0000, 0x0000, 0x0040, 0x0200, 0x0000, 0x8000, 0x8080 } },
    { name = "Laid back", bpm = 86, rows = { 0x8024, 0x0808, 0xAAAA, 0x0001, 0x0000, 0x2000, 0x0080, 0x0800, 0x8000, 0x8020 } },
    { name = "Bounce", bpm = 104, rows = { 0x8420, 0x0808, 0x2222, 0x0102, 0x0800, 0x0020, 0x2002, 0x0000, 0x8000, 0x8840 } },
    { name = "Empty", bpm = 110, rows = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } },
}

---------------------------------------------------------------------------------------------
-- Document: rows (16-bit masks, step 1 = the top bit), bpm, key, wave, playing, start

local function new_doc()
    local p = PRESETS[1]
    local rows = {}
    for i = 1, NROWS do rows[i] = p.rows[i] end
    return { rows = rows, bpm = p.bpm, key = 0, wave = 1, playing = false, start = 0 }
end

local function step_ms(doc)
    return 60000 / doc.bpm / 4
end

local function bit(c) return 1 << (STEPS - c) end

local function apply(doc, op)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "set" then
        local v = op.v == true
        if type(op.c) ~= "table" or #op.c > STEPS * NROWS then return false end
        local any = false
        for _, idx in ipairs(op.c) do
            local i = U.int(idx, 0, STEPS * NROWS - 1)
            if not i then return false end
            local r, c = i // STEPS + 1, i % STEPS + 1
            local old = doc.rows[r]
            local new = v and (old | bit(c)) or (old & ~bit(c))
            if new ~= old then
                doc.rows[r] = new
                any = true
            end
        end
        return any
    elseif k == "play" then
        local t = U.int(op.t, 0, 1 << 52)
        if not t or (op.v == true) == doc.playing then return false end
        doc.playing = op.v == true
        if doc.playing then doc.start = t end
        return true
    elseif k == "bpm" then
        local v = U.int(op.v, 60, 180)
        local t = U.int(op.t, 0, 1 << 52)
        if not v or not t or v == doc.bpm then return false end
        -- keep the playhead where it is
        if doc.playing then
            local pos = (t - doc.start) / step_ms(doc)
            doc.bpm = v
            doc.start = t - math.floor(pos * step_ms(doc))
        else
            doc.bpm = v
        end
        return true
    elseif k == "key" then
        local v = U.int(op.v, 0, 11)
        if not v or v == doc.key then return false end
        doc.key = v
        return true
    elseif k == "wave" then
        local v = U.int(op.v, 1, #WAVES)
        if not v or v == doc.wave then return false end
        doc.wave = v
        return true
    elseif k == "preset" then
        local p = PRESETS[U.int(op.v, 1, #PRESETS) or 0]
        if not p then return false end
        for i = 1, NROWS do doc.rows[i] = p.rows[i] end
        doc.bpm = p.bpm
        return true
    end
    return false
end

local function check(d)
    local out = new_doc()
    if type(d.rows) == "table" then
        for i = 1, NROWS do out.rows[i] = U.int_or(d.rows[i], 0, 0xFFFF, 0) end
    end
    out.bpm = U.int_or(d.bpm, 60, 180, out.bpm)
    out.key = U.int_or(d.key, 0, 11, 0)
    out.wave = U.int_or(d.wave, 1, #WAVES, 1)
    out.playing = U.bool(d.playing)
    out.start = U.int_or(d.start, 0, 1 << 52, 0)
    return out
end

S.setup({
    empty = new_doc,
    apply = apply,
    check = check,
    -- a new session starts quiet
    restore = function(d)
        d.playing = false
        return d
    end,
    store_key = "groove",
})

---------------------------------------------------------------------------------------------
-- Sound

local function freq(semis)
    return 261.63 * 2 ^ (semis / 12)
end

-- The sound of one row.
local function sound(r)
    local d = S.doc
    if not audio then return end
    local dur = math.floor(step_ms(d) * 0.9)
    if r == 1 then
        audio.tone(58, 140, "sine", 0.9)
        audio.tone(110, 30, "sine", 0.35)
    elseif r == 2 then
        audio.tone(185, 70, "triangle", 0.3)
        audio.tone(1000, 110, "noise", 0.28)
    elseif r == 3 then
        audio.tone(1000, 22, "noise", 0.11)
    elseif r == 4 then
        audio.tone(1000, 45, "noise", 0.24)
    elseif r <= 9 then
        local wave = WAVES[d.wave] or "triangle"
        audio.tone(freq(ROWS[r].note + d.key), dur, wave, wave == "square" and 0.09 or 0.2)
    else
        audio.tone(freq(d.key - 24), dur, "square", 0.12)
    end
end

local function play_step(c)
    local b = bit(c)
    for r = 1, NROWS do
        if S.doc.rows[r] & b ~= 0 then sound(r) end
    end
end

local last_step = -1

local function current_step(now)
    local d = S.doc
    if not d.playing then return nil end
    local pos = (now - d.start) // step_ms(d)
    return math.floor(pos)
end

---------------------------------------------------------------------------------------------
-- Editing: a drag paints the value of the first cell it touched

local pending = {}      -- [index] = value
local pending_n = 0
local paint_val = nil
local flush_wait = 0
local touched = {}

local function cell_on(r, c)
    local i = (r - 1) * STEPS + (c - 1)
    if pending[i] ~= nil then return pending[i] end
    return S.doc.rows[r] & bit(c) ~= 0
end

local function flush()
    if pending_n == 0 then return end
    local on, off = {}, {}
    for i, v in pairs(pending) do
        if v then on[#on + 1] = i else off[#off + 1] = i end
    end
    pending, pending_n = {}, 0
    if #on > 0 then S.op({ k = "set", c = on, v = true }) end
    if #off > 0 then S.op({ k = "set", c = off, v = false }) end
end

---------------------------------------------------------------------------------------------
-- Drawing

local function row_color(r, on, lit)
    local row = ROWS[r]
    local l = K.dark and (lit and 0.72 or 0.58) or (lit and 0.62 or 0.5)
    if not on then return nil end
    return U.hsl(row.hue, 0.68, l)
end

local function draw_transport(ui, now)
    local d = S.doc
    local cv, inp = K.block(ui, 64)
    local W = inp.w
    -- play
    local pr = 24
    local hov = U.hovered(inp, 0, 8, pr * 2, pr * 2)
    cv:circle(pr, 8 + pr, pr, hov and "accent_hover" or "accent")
    cv:icon(d.playing and "pause" or "play", pr - 12, 8 + pr - 12, 24, "on_accent")
    if U.clicked(inp, 0, 8, pr * 2, pr * 2) then
        flush()
        S.op({ k = "play", v = not d.playing, t = now })
    end
    local x = pr * 2 + 16
    cv:text(x, 10, "Beat Grid", "medium", "text")
    local n = #net.peers()
    cv:text(x, 36, n > 1 and (U.plural(n, "person", "people") .. " jamming") or "Tap cells to build a beat",
        "mini", "dim", "left", W - x - 260)
    -- tempo
    local bx = W
    local _, plus = K.pill(cv, inp, "", bx, 14, 34, { icon = "add", w = 34, align_right = true })
    bx = bx - 34 - 6
    local bpm_label = d.bpm .. " BPM"
    local lw = 76
    cv:rect(bx - lw, 14, lw, 34, K.well, 17)
    cv:text(bx - lw * 0.5, 22, bpm_label, "mini", "text", "center")
    bx = bx - lw - 6
    local _, minus = K.pill(cv, inp, "−", bx, 14, 34, { w = 34, align_right = true })
    if plus then S.op({ k = "bpm", v = math.min(180, d.bpm + 4), t = now }) end
    if minus then S.op({ k = "bpm", v = math.max(60, d.bpm - 4), t = now }) end
    cv:done()
end

local function draw_grid(ui, now, step)
    local d = S.doc
    local W = ui.viewport().w
    local label_w = W < 520 and 44 or 64
    local gap = W < 520 and 3 or 5
    local cw = math.floor((W - label_w - gap * (STEPS - 1) - 6) / STEPS)
    local chh = math.max(18, math.min(cw, 34))
    local section_gap = 14
    local H = NROWS * (chh + gap) + section_gap * 2 + 4
    local cv, inp = K.block(ui, H)
    local playing_c = step and (step % STEPS + 1) or nil

    local over_r, over_c = nil, nil
    local function row_y(r)
        local y = (r - 1) * (chh + gap)
        if r >= 5 then y = y + section_gap end
        if r >= 10 then y = y + section_gap end
        return y
    end
    for r = 1, NROWS do
        local y = row_y(r)
        local row = ROWS[r]
        cv:text(0, y + (chh - 14) * 0.5, row.label, row.note and "small" or "mini",
            row.note and U.hsl(row.hue, 0.6, K.dark and 0.7 or 0.42) or "dim", "left", label_w - 6)
        for c = 1, STEPS do
            local x = label_w + (c - 1) * (cw + gap)
            local on = cell_on(r, c)
            local lit = playing_c == c
            local beat = (c - 1) // 4 % 2 == 0
            local base = beat and U.mix(K.panel, K.T.text, K.dark and 0.08 or 0.06) or K.panel
            if lit then base = U.mix(base, K.T.text, 0.12) end
            local col = row_color(r, on, lit) or base
            local rad = math.min(8, chh * 0.3)
            if on and lit then
                cv:rect(x - 2, y - 2, cw + 4, chh + 4, U.alpha(col, 110), rad + 2)
            end
            cv:rect(x, y, cw, chh, col, rad)
            if U.inside(inp, x, y, cw, chh) then over_r, over_c = r, c end
        end
    end
    -- the playhead under the grid
    if playing_c then
        local x = label_w + (playing_c - 1) * (cw + gap)
        cv:rect(x, H - 4, cw, 3, "accent", 1.5)
    end

    -- tap / drag
    if inp.mouse_down and over_r then
        local key = over_r * 100 + over_c
        if paint_val == nil then
            paint_val = not cell_on(over_r, over_c)
            touched = {}
        end
        if not touched[key] then
            touched[key] = true
            local i = (over_r - 1) * STEPS + (over_c - 1)
            if pending[i] == nil then pending_n = pending_n + 1 end
            pending[i] = paint_val
            -- hear what you switch on, when the beat is stopped
            if paint_val and not d.playing then sound(over_r) end
        end
        ui.request_frame()
    elseif not inp.mouse_down and paint_val ~= nil then
        paint_val = nil
        flush()
    end
    cv:done()
end

local function draw_controls(ui, now)
    local d = S.doc
    local cv, inp = K.block(ui, 48)
    local W = inp.w
    local wave_w = math.min(240, W * 0.42)
    local pick = K.segmented(cv, inp, WAVE_LABELS, d.wave, 0, 8, wave_w, 32)
    if pick then S.op({ k = "wave", v = pick }) end
    local kx = wave_w + 14
    cv:text(kx, 15, "Key", "mini", "dim")
    local _, prev = K.pill(cv, inp, "", kx + 34, 8, 32, { icon = "skip_previous", w = 32 })
    cv:rect(kx + 72, 8, 44, 32, K.well, 16)
    cv:text(kx + 94, 15, KEYS[d.key + 1], "mini", "text", "center")
    local _, nxt = K.pill(cv, inp, "", kx + 122, 8, 32, { icon = "skip_next", w = 32 })
    if prev then S.op({ k = "key", v = (d.key + 11) % 12 }) end
    if nxt then S.op({ k = "key", v = (d.key + 1) % 12 }) end
    cv:done()

    K.section(ui, "Start from")
    -- chips that wrap onto a second line on a narrow stage
    local W2 = ui.viewport().w
    local widths, lines, lx = {}, 1, 0
    for i, p in ipairs(PRESETS) do
        widths[i] = math.floor(cv:measure(p.name, "mini") + 38 + (i == #PRESETS and 22 or 0))
        if lx > 0 and lx + widths[i] > W2 then lines, lx = lines + 1, 0 end
        lx = lx + widths[i] + 8
    end
    cv, inp = K.block(ui, lines * 40)
    local x, y = 0, 4
    for i, p in ipairs(PRESETS) do
        if x > 0 and x + widths[i] > inp.w then x, y = 0, y + 40 end
        local _, hit = K.pill(cv, inp, p.name, x, y, 32, { icon = i == #PRESETS and "delete" or nil, w = widths[i] })
        if hit then S.op({ k = "preset", v = i }) end
        x = x + widths[i] + 8
    end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    S.on_init(ctx)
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
    local now = net.server_time()
    local step = current_step(now)
    if step and step ~= last_step then
        -- a late tick plays the step it is in, never a burst of the ones it missed
        last_step = step
        play_step(step % STEPS + 1)
    elseif not step then
        last_step = -1
    end
    app.set_tick_hz(S.doc.playing and 60 or 10)
    flush_wait = flush_wait - dt
    if flush_wait <= 0 and paint_val == nil then
        flush_wait = 0.1
        flush()
    end
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local step = current_step(now)
    if step then
        local ms = step_ms(S.doc)
        local next_at = S.doc.start + math.floor((step + 1) * ms)
        ui.wake_in(math.max(1, next_at - now))
    end
    draw_transport(ui, now)
    ui.spacer(6)
    draw_grid(ui, now, step)
    ui.spacer(8)
    draw_controls(ui, now)
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local d = S.doc
    local now = net.server_time()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local step = current_step(now)
    if K.icon_button(cv, inp, d.playing and "pause" or "play", 18, h * 0.5, { size = 20 }) then
        S.op({ k = "play", v = not d.playing, t = now })
    end
    cv:text(42, h * 0.5 - 9, "Beat Grid · " .. d.bpm .. " BPM", "small", "text", "left", inp.w - 140)
    local c = step and (step % STEPS + 1) or 0
    for i = 1, STEPS do
        local x = inp.w - 8 - (STEPS - i + 1) * 6
        cv:rect(x, h * 0.5 - 2, 4, 4, i == c and "accent" or K.line, 1)
    end
    if step then ui.wake_in(math.max(1, math.floor(step_ms(d)))) end
    cv:done()
end

function on_leave()
    flush()
    S.flush_save()
end
