-- The now-playing bar pinned under every view, and the minibar shown while browsing chat.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local cover = require("lib.cover")

local B = {}

local function pos_and_dur()
    local ps = A.player:state()
    local d = (ps.duration_ms and ps.duration_ms > 0) and ps.duration_ms or ((A.state.now and A.state.now.d) or 0)
    return ps.pos_ms or 0, d, ps.status
end

local function subtitle(t)
    if t.ar and t.ar ~= "" then return t.ar end
    if t.url then return U.host_of(t.url) end
    return ""
end

-- The seek bar; dragging shows where it lands and sends one seek on release.
local function seek_bar(cv, inp, x, y, w, pos, dur, live)
    local hit_h = 18
    local over = U.inside(inp, x - 6, y - hit_h * 0.5, w + 12, hit_h)
    local hov = over and inp.hovered and inp.pointer == "mouse"
    if dur > 0 and inp.mouse_clicked and over then
        A.seek_drag = U.clamp((inp.mouse_x - x) / w, 0, 1)
    end
    if A.seek_drag then
        if inp.mouse_down then
            A.seek_drag = U.clamp((inp.mouse_x - x) / w, 0, 1)
        else
            A.send({ op = "seek", pos_ms = math.floor(A.seek_drag * dur) })
            A.seek_drag = nil
        end
    end
    local frac = live and 1 or (dur > 0 and U.clamp(pos / dur, 0, 1) or 0)
    if A.seek_drag then frac = A.seek_drag end
    local th = (hov or A.seek_drag) and 5 or 4
    cv:rect(x, y - th * 0.5, w, th, "border", th * 0.5)
    if frac > 0 then
        -- whole pixels: the bar changes (and costs a frame) only when it moves a pixel
        cv:rect(x, y - th * 0.5, math.max(th, math.floor(w * frac + 0.5)), th, (hov or A.seek_drag) and "accent" or "text", th * 0.5)
    end
    if (hov or A.seek_drag) and not live then
        cv:circle(x + math.floor(w * frac + 0.5), y, 7, "text")
    end
    return A.seek_drag and math.floor(A.seek_drag * dur) or pos
end

-- The status note, as a toast on a strip above the bar (part of the footer: the content above
-- never moves). Returns the strip's height.
local NOTE_H = 40

local function note_active()
    if A.note == "" then return false end
    local age = A.now_ms() - A.note_ms
    if age > 4000 or age < 0 then
        A.note = ""
        return false
    end
    return true
end

local function draw_note(ui, cv, W)
    cv:rect(0, 0, W, NOTE_H, K.T.surface)
    local tw = math.min(W - 20, cv:measure(A.note, "mini") + 32)
    cv:rect((W - tw) * 0.5, 6, tw, 30, "accent_soft", 15)
    cv:text(W * 0.5, 13, A.note, "mini", "text", "center", tw - 24)
    ui.wake_in(4000 - (A.now_ms() - A.note_ms) + 20)
end

local function full(ui, w)
    local st = A.state
    local t = st.now
    local oy = note_active() and NOTE_H or 0
    local cv = ui.footer(84 + oy)
    local inp = cv:input()
    local W, H = inp.w, inp.h - oy
    if oy > 0 then draw_note(ui, cv, W) end
    cv:rect(0, oy, W, H, K.footer)
    cv:rect(0, oy, W, 1, "border")
    local pos, dur, status = pos_and_dur()
    local live = t.url ~= nil and dur == 0

    -- left: cover, title, artist (opens the song)
    local left_w = math.max(160, W * 0.28)
    cover.draw(cv, 14, oy + 14, 56, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, "track")
    local hov_t = U.hovered(inp, 14, oy + 10, left_w - 14, 64)
    cv:text(82, oy + 22, t.ti or "", "small", hov_t and "accent" or "text", "left", left_w - 90)
    cv:text(82, oy + 44, subtitle(t), "mini", "dim", "left", left_w - 90)
    if U.clicked(inp, 14, oy + 10, left_w - 14, 64) then
        local v = A.view()
        if not (v.v == "track" and A.is_current(v.t)) then A.open_track(t, nil) end
    end

    -- centre: transport, then the seek bar
    local cx = W * 0.5
    if K.icon_button(cv, inp, "shuffle", cx - 96, oy + 28, { size = 20, active = st.shuffle, dot = true }) then
        A.send({ op = "shuffle", on = not st.shuffle })
    end
    if K.icon_button(cv, inp, "skip_previous", cx - 48, oy + 28, { size = 26, color = "text" }) then
        A.send({ op = "prev" })
    end
    local hov_p = U.inside(inp, cx - 19, oy + 9, 38, 38) and inp.hovered and inp.pointer == "mouse"
    cv:circle(cx, oy + 28, hov_p and 20 or 19, "text")
    if status == "buffering" and st.playing then
        local a = (K.step(ui, 40) % 24) * 15
        cv:ring(cx, oy + 28, 9, 12, a, a + 260, K.T.surface)
    else
        cv:icon(st.playing and "pause" or "play", cx - 12, oy + 16, 24, K.T.surface)
    end
    if U.clicked(inp, cx - 20, oy + 8, 40, 40) or cv:key_pressed("space") then A.send({ op = "toggle" }) end
    if K.icon_button(cv, inp, "skip_next", cx + 48, oy + 28, { size = 26, color = "text",
        disabled = #st.queue == 0 }) then
        A.send({ op = "next" })
    end

    local bw = math.min(W * 0.42, 560)
    local bx = cx - bw * 0.5
    local shown = seek_bar(cv, inp, bx, oy + 64, bw, pos, dur, live)
    if live then
        local on = not st.playing or K.step(ui, 800) % 2 == 0
        cv:circle(bx - 38, oy + 64, 3, on and "danger" or "muted")
        cv:text(bx - 10, oy + 57, "LIVE", "tiny", "dim", "right")
    else
        cv:text(bx - 10, oy + 57, U.fmt_ms(shown), "tiny", "dim", "right")
        cv:text(bx + bw + 10, oy + 57, dur > 0 and U.fmt_ms(dur) or "--:--", "tiny", "dim")
    end

    -- right: queue and clickable listening group button
    local qv = A.view().v == "queue"
    if K.icon_button(cv, inp, "queue_music", W - 102, oy + 42, { size = 22, active = qv, dot = true }) then
        if qv then A.back() else A.push({ v = "queue" }) end
    end
    local my_g = A.my_group()
    local listeners = my_g and #my_g.members or 1
    local others = #A.other_open_groups() > 0
    local gv = A.view().v == "groups"
    local g_hit = U.inside(inp, W - 76, oy + 24, 66, 36)
    local g_hov = g_hit and inp.hovered and inp.pointer == "mouse"
    cv:rect(W - 76, oy + 26, 64, 32, gv and "accent_soft" or (g_hov and K.T.hover or K.card), 16)
    cv:icon(my_g and not my_g.open and "lock" or "group", W - 64, oy + 32, 18, (gv or g_hov) and "accent" or "dim")
    cv:text(W - 41, oy + 34, tostring(listeners), "mini", (gv or g_hov) and "text" or "dim")
    if others then
        cv:circle(W - 18, oy + 32, 3, "accent")
    end
    if g_hit and inp.mouse_clicked then
        if gv then A.back() else A.push({ v = "groups" }) end
    end
    cv:done()
    if st.playing and status == "playing" then ui.wake_in(500) end
end

local function compact(ui, w)
    local st = A.state
    local t = st.now
    local oy = note_active() and NOTE_H or 0
    local cv = ui.footer(68 + oy)
    local inp = cv:input()
    local W, H = inp.w, inp.h - oy
    if oy > 0 then draw_note(ui, cv, W) end
    cv:rect(0, oy, W, H, K.footer)
    local pos, dur, status = pos_and_dur()
    local frac = dur > 0 and U.clamp(pos / dur, 0, 1) or 0
    cv:rect(0, oy, W, 2, "border")
    if frac > 0 then cv:rect(0, oy, math.floor(W * frac + 0.5), 2, "accent") end
    cover.draw(cv, 10, oy + 12, 44, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, "track")
    cv:text(64, oy + 16, t.ti or "", "small", "text", "left", W - 64 - 138)
    cv:text(64, oy + 37, subtitle(t), "mini", "dim", "left", W - 64 - 138)
    local qv = A.view().v == "queue"
    local acted = false
    if K.icon_button(cv, inp, "queue_music", W - 112, oy + 34, { size = 22, active = qv }) then
        acted = true
        if qv then A.back() else A.push({ v = "queue" }) end
    end
    if K.icon_button(cv, inp, st.playing and "pause" or "play", W - 68, oy + 34, { size = 30, color = "text" }) then
        acted = true
        A.send({ op = "toggle" })
    end
    if K.icon_button(cv, inp, "skip_next", W - 26, oy + 34, { size = 26, color = "text", disabled = #st.queue == 0 }) then
        acted = true
        A.send({ op = "next" })
    end
    if not acted and U.clicked(inp, 0, oy, W - 136, H) then
        local v = A.view()
        if not (v.v == "track" and A.is_current(v.t)) then A.open_track(t, nil) end
    end
    cv:done()
    if st.playing and status == "playing" then ui.wake_in(1000) end
    if status == "buffering" then ui.wake_in(200) end
end

function B.footer(ui, w)
    if not A.state.now then
        if note_active() then
            local cv = ui.footer(NOTE_H)
            draw_note(ui, cv, cv:input().w)
            cv:done()
        end
        return
    end
    if K.compact(w) then compact(ui, w) else full(ui, w) end
end

-- on_bar: one line, cover, title · artist, play/pause and next.
function B.mini(ui, w, h)
    local st = A.state
    local t = st.now
    local cv = ui.canvas(math.max(24, h - 8), { bare = true })
    local inp = cv:input()
    local W, H = inp.w, inp.h
    if not t then
        local open = A.other_open_groups()
        local my_g = A.my_group()
        local idle_lbl = "Jukebox"
        if my_g then
            idle_lbl = my_g.name .. "  ·  " .. tostring(#my_g.members)
        elseif #open > 0 then
            idle_lbl = "Jukebox  ·  " .. U.plural(#open, "group", "groups") .. " live"
        end
        cv:icon("library_music", 2, (H - 20) * 0.5, 20, #open > 0 and "accent" or "dim")
        cv:text(30, (H - 14) * 0.5, idle_lbl, "mini", "dim", "left", W - 34)
        cv:done()
        return
    end
    local cs = math.min(H, 32)
    cover.draw(cv, 0, (H - cs) * 0.5, cs, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, "track")
    local label = t.ti or ""
    local s = subtitle(t)
    if s ~= "" then label = label .. "  ·  " .. s end
    cv:text(cs + 8, (H - 14) * 0.5, label, "mini", "text", "left", W - cs - 8 - 72)
    if K.icon_button(cv, inp, st.playing and "pause" or "play", W - 52, H * 0.5, { size = 22, color = "text", radius = 14 }) then
        A.send({ op = "toggle" })
    end
    if K.icon_button(cv, inp, "skip_next", W - 16, H * 0.5, { size = 20, color = "text", radius = 14,
        disabled = #st.queue == 0 }) then
        A.send({ op = "next" })
    end
    cv:done()
end

return B
