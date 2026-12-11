-- Soundboard: a rimshot for a bad joke, applause for a good one, an air horn for a win.
--
-- Tap a pad (or press its key) and everyone in the program hears it, played by each
-- member's own synth: no audio is sent, only which pad, so it costs nothing. Each person
-- can play one sound every 0.7 s; members ignore anything faster. "Only me" plays a pad
-- just here, and "Mute others" keeps the room's sounds off on this device.

local U = require("lib.util")
local K = require("lib.kit")
local F = require("lib.sfx")

local COOLDOWN_MS = 700
local MAX_RECENT = 8

---------------------------------------------------------------------------------------------
-- The sounds: each a recipe of tones (F.at(delay_s, freq, dur_ms, wave, gain))

local function sweep(t0, f0, f1, dur, steps, wave, g)
    for i = 0, steps - 1 do
        local f = f0 + (f1 - f0) * i / (steps - 1)
        F.at(t0 + dur * i / steps, f, math.floor(dur * 1000 / steps) + 8, wave, g)
    end
end

local function noise_env(t0, dur, steps, g0, g1)
    for i = 0, steps - 1 do
        local g = g0 + (g1 - g0) * i / math.max(1, steps - 1)
        F.at(t0 + dur * i / steps, 1000, math.floor(dur * 1000 / steps) + 10, "noise", g)
    end
end

local rng = 1
local function r01()
    rng = (rng * 1103515245 + 12345) & 0x7fffffff
    return rng / 0x7fffffff
end

local SOUNDS = {
    { name = "Air horn", key = "1", hue = 8, play = function()
        for b = 0, 2 do
            local t = b * 0.32
            local d = b == 2 and 620 or 240
            F.at(t, 466, d, "square", 0.16); F.at(t, 587, d, "square", 0.12); F.at(t, 698, d, "square", 0.1)
        end
    end },
    { name = "Rimshot", key = "2", hue = 30, play = function()
        F.at(0, 196, 90, "triangle", 0.4)
        F.at(0.18, 147, 110, "triangle", 0.4)
        F.at(0.42, 1000, 60, "noise", 0.3)
        noise_env(0.48, 0.5, 6, 0.16, 0.02)
    end },
    { name = "Sad trombone", key = "3", hue = 50, play = function()
        local notes = { 392, 370, 349 }
        for i, f in ipairs(notes) do F.at((i - 1) * 0.42, f, 380, "triangle", 0.28) end
        for i = 0, 11 do F.at(1.26 + i * 0.09, 330 + (i % 2 == 0 and 6 or -6), 100, "triangle", 0.28 - i * 0.015) end
    end },
    { name = "Applause", key = "4", hue = 80, play = function()
        for i = 0, 40 do
            local t = i * 0.045 + r01() * 0.03
            local g = (i < 30 and 0.2 or 0.2 * (40 - i) / 10) * (0.5 + r01() * 0.5)
            F.at(t, 1000, 25, "noise", g)
        end
    end },
    { name = "Drumroll", key = "5", hue = 110, play = function()
        for i = 0, 34 do F.at(i * 0.05, 1000, 30, "noise", 0.05 + 0.15 * i / 34) end
        F.at(1.78, 110, 200, "triangle", 0.45)
        noise_env(1.78, 0.9, 8, 0.3, 0.02)
    end },
    { name = "Ta-da", key = "6", hue = 140, play = function()
        F.at(0, 523, 120, "square", 0.12); F.at(0, 659, 120, "square", 0.1)
        for _, f in ipairs({ 523, 659, 784, 1047 }) do F.at(0.18, f, 700, "triangle", 0.16) end
    end },
    { name = "Ding", key = "7", hue = 170, play = function()
        F.at(0, 1319, 500, "sine", 0.3); F.at(0, 2637, 300, "sine", 0.08)
        F.at(0.16, 1760, 700, "sine", 0.26)
    end },
    { name = "Wrong", key = "8", hue = 200, play = function()
        F.at(0, 110, 700, "square", 0.2); F.at(0, 117, 700, "square", 0.16)
    end },
    { name = "Crickets", key = "9", hue = 230, play = function()
        for c = 0, 3 do
            for i = 0, 2 do F.at(c * 0.55 + i * 0.06, 4300, 35, "sine", 0.09) end
        end
    end },
    { name = "Laser", key = "0", hue = 260, play = function()
        sweep(0, 1900, 250, 0.36, 12, "square", 0.12)
    end },
    { name = "Boing", key = "q", hue = 290, play = function()
        sweep(0, 180, 520, 0.18, 6, "triangle", 0.3)
        sweep(0.18, 520, 260, 0.42, 10, "triangle", 0.26)
    end },
    { name = "Coin", key = "w", hue = 320, play = function()
        F.at(0, 988, 80, "square", 0.14); F.at(0.08, 1319, 420, "square", 0.14)
    end },
    { name = "Level up", key = "e", hue = 345, play = function()
        local n = { 392, 523, 659, 784, 1047, 1319 }
        for i, f in ipairs(n) do F.at((i - 1) * 0.07, f, i == #n and 380 or 80, "square", 0.12) end
    end },
    { name = "Countdown", key = "r", hue = 20, play = function()
        for i = 0, 2 do F.at(i * 0.6, 880, 140, "sine", 0.3) end
        F.at(1.8, 1760, 700, "sine", 0.3)
    end },
    { name = "Heartbeat", key = "t", hue = 0, play = function()
        for b = 0, 2 do
            F.at(b * 0.8, 60, 110, "sine", 0.6); F.at(b * 0.8 + 0.2, 55, 130, "sine", 0.5)
        end
    end },
    { name = "Whoosh", key = "y", hue = 190, play = function()
        for i = 0, 11 do
            local x = i / 11
            F.at(i * 0.04, 1000, 50, "noise", 0.24 * math.sin(x * math.pi) + 0.01)
        end
    end },
}

---------------------------------------------------------------------------------------------
-- Playing and sending

local flash = {}        -- [pad] = { t, by }
local recent = {}       -- { by, i, t }
local last_from = {}    -- [member] = server ms of their last sound here
local only_me = false
local mute_others = false
local my_last = 0

local function play_pad(i, by, now)
    local s = SOUNDS[i]
    if not s then return end
    rng = (now ~ (by * 7919) ~ i) & 0x7fffffff
    if rng == 0 then rng = 1 end
    s.play()
    flash[i] = { t = now, by = by }
    table.insert(recent, 1, { by = by, i = i, t = now })
    while #recent > MAX_RECENT do table.remove(recent) end
end

local function press(i)
    local now = net.server_time()
    if now - my_last < COOLDOWN_MS then return end
    my_last = now
    play_pad(i, net.me(), now)
    if not only_me then pcall(net.send, { sb = i }) end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(10)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(U, play_pad, recent) end
end

function on_peer_join(peer) U.remember_name(peer) end

function on_net(sender, msg)
    if type(msg) ~= "table" then return end
    local i = U.int(msg.sb, 1, #SOUNDS)
    if not i or sender == net.me() then return end
    local now = net.server_time()
    -- one sound every COOLDOWN_MS from each member, whatever they send
    if last_from[sender] and now - last_from[sender] < COOLDOWN_MS then return end
    last_from[sender] = now
    if mute_others then
        table.insert(recent, 1, { by = sender, i = i, t = now, muted = true })
        while #recent > MAX_RECENT do table.remove(recent) end
        return
    end
    play_pad(i, sender, now)
end

function on_tick(dt)
    F.tick(dt)
    app.set_tick_hz(F.busy() and 60 or 10)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    K.header(ui, "volume", "Soundboard", only_me and "Playing just for you" or "Everyone here hears what you play", nil,
        { 236, 120, 60 })
    local W = ui.viewport().w
    local cols = W >= 900 and 6 or (W >= 640 and 4 or 3)
    local gap = 10
    local pw = math.floor((W - (cols - 1) * gap) / cols)
    local ph = math.min(110, math.floor(pw * 0.78))
    local rows = (#SOUNDS + cols - 1) // cols
    local cv, inp = K.block(ui, rows * (ph + gap))
    local any_flash = false
    local cool = now - my_last < COOLDOWN_MS
    for i, s in ipairs(SOUNDS) do
        local x = ((i - 1) % cols) * (pw + gap)
        local y = ((i - 1) // cols) * (ph + gap)
        local base = U.hsl(s.hue, 0.62, K.dark and 0.42 or 0.48)
        local f = flash[i]
        local lit = f and now - f.t < 450
        if lit then any_flash = true end
        local hit = U.inside(inp, x, y, pw, ph)
        if hit then cv:claim() end
        local col = lit and U.hsl(s.hue, 0.8, K.dark and 0.6 or 0.5) or
            (hit and inp.pointer == "mouse" and U.hsl(s.hue, 0.66, K.dark and 0.5 or 0.52) or base)
        local push = (hit and inp.mouse_down) and 3 or 0
        cv:rect(x, y + 4, pw, ph - 4, U.mix(base, { 0, 0, 0 }, 0.35), 16)
        cv:rect(x, y + push, pw, ph - 4, col, 16)
        cv:text(x + 14, y + push + 12, s.name, "small", "white", "left", pw - 28)
        if inp.pointer == "mouse" and not K.compact(W) then
            cv:rect(x + pw - 34, y + push + ph - 36, 24, 22, U.alpha({ 0, 0, 0 }, 60), 6)
            cv:text(x + pw - 22, y + push + ph - 33, s.key:upper(), "tiny", "white", "center")
        end
        if lit and f.by ~= net.me() then
            K.avatar(cv, x + 24, y + push + ph - 26, 11, f.by, U.name(f.by))
        end
        if (hit and inp.mouse_clicked) or cv:key_pressed(s.key) then press(i) end
    end
    cv:done()
    if any_flash then ui.wake_in(120) end
    if cool then ui.wake_in(COOLDOWN_MS - (now - my_last) + 5) end

    ui.spacer(4)
    only_me = ui.toggle("Only me (try a sound without the room hearing it)", only_me)
    mute_others = ui.toggle("Mute others' sounds on this device", mute_others)

    if #recent > 0 then
        K.section(ui, "Just played")
        local cv2, inp2 = K.block(ui, #recent * 32)
        for k, r in ipairs(recent) do
            local y = (k - 1) * 32
            K.avatar(cv2, 12, y + 14, 10, r.by, U.name(r.by))
            local who = r.by == net.me() and "You" or U.name(r.by)
            cv2:text(32, y + 5, who .. " · " .. SOUNDS[r.i].name .. (r.muted and " (muted)" or ""), "small",
                k == 1 and "text" or "dim", "left", inp2.w - 120)
            cv2:text(inp2.w, y + 7, U.ago(r.t, now), "mini", "muted", "right")
        end
        cv2:done()
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    cv:icon("volume", 6, h * 0.5 - 10, 20, { 236, 120, 60 })
    -- the first pads, playable from the bar
    local x = 34
    local shown = 0
    for i = 1, 4 do
        local s = SOUNDS[i]
        local tw = cv:measure(s.name, "mini") + 20
        if x + tw > inp.w - 4 then break end
        local hit = U.inside(inp, x, 6, tw, h - 12)
        if hit then cv:claim() end
        local f = flash[i]
        local lit = f and now - f.t < 450
        cv:rect(x, 6, tw, h - 12, U.hsl(s.hue, 0.62, lit and 0.6 or (K.dark and 0.42 or 0.48)), (h - 12) * 0.5)
        cv:text(x + tw * 0.5, h * 0.5 - 8, s.name, "mini", "white", "center")
        if hit and inp.mouse_clicked then press(i) end
        x = x + tw + 6
        shown = shown + 1
        if lit then ui.wake_in(120) end
    end
    if shown == 0 then cv:text(34, h * 0.5 - 9, "Soundboard", "small", "text") end
    cv:done()
end
