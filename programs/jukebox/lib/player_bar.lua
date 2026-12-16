-- The now-playing bar pinned under every view, and the minibar shown while browsing chat.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local cover = require("lib.cover")
local favs = require("lib.radio_favs")

local B = {}

-- Stars / unstars the station that plays (a station track: url, ti, ar, st).
function B.toggle_star(t)
    local cc, tg = (t.ar or ""):match("^(%u%u) · (.*)$")
    if not cc then cc, tg = (t.ar or ""):match("^(%u%u)$"), "" end
    local on, note = favs.toggle({ id = t.st, n = t.ti, u = t.url, cc = cc or "", tg = tg or (cc and "" or t.ar), br = 0 })
    if on == nil then
        A.set_note(note or "Couldn't save this station")
    else
        A.set_note(on and ("Saved “" .. (t.ti or "") .. "” to your stations") or "Removed from your stations")
    end
end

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

-- The seek bar; dragging keeps the original playback position untouched while letting the user
-- smoothly preview and pick a target position, applying the seek only when they let go.
local function seek_bar(cv, inp, x, y, w, pos, dur, live)
    local hit_h = 20
    local over = not live and dur > 0 and U.inside(inp, x - 6, y - hit_h * 0.5, w + 12, hit_h)
    local hov = over and inp.hovered and inp.pointer == "mouse"

    -- Hold the newly committed seek position briefly until the player/host reflects it so
    -- releasing the knob never jumps back to the old position for a few frames.
    local eff_pos = pos
    if A.seek_pending then
        local sp = A.seek_pending
        local age = A.now_ms() - sp.at_ms
        if A.state.seq ~= sp.seq or age > 1500 or age < 0 or math.abs(pos - sp.pos_ms) < 750 then
            A.seek_pending = nil
        else
            eff_pos = sp.pos_ms
        end
    end

    if live or dur <= 0 then
        A.seek_drag = nil
        A.seek_pending = nil
    else
        if inp.mouse_clicked and over then
            A.seek_drag = U.clamp((inp.mouse_x - x) / w, 0, 1)
        end
        if A.seek_drag then
            if cv:key_pressed("escape") then
                A.seek_drag = nil
            else
                local down = (inp.pointer_down ~= nil) and inp.pointer_down or inp.mouse_down
                if down then
                    A.seek_drag = U.clamp((inp.mouse_x - x) / w, 0, 1)
                else
                    local target_ms = math.floor(A.seek_drag * dur + 0.5)
                    A.seek_pending = { pos_ms = target_ms, at_ms = A.now_ms(), seq = A.state.seq }
                    A.send({ op = "seek", pos_ms = target_ms })
                    A.seek_drag = nil
                    eff_pos = target_ms
                end
            end
        end
    end

    local real_frac = live and 1 or (dur > 0 and U.clamp(eff_pos / dur, 0, 1) or 0)
    local dragging = A.seek_drag ~= nil
    local th = (hov or dragging) and 5 or 4
    cv:rect(x, y - th * 0.5, w, th, "border", th * 0.5)

    if dragging then
        -- Keep the original playback bar in place and show a preview range + draggable knob.
        local preview_frac = A.seek_drag
        local lo = math.min(real_frac, preview_frac)
        local hi = math.max(real_frac, preview_frac)
        if hi > lo then
            local rx = x + w * lo
            local rw = math.max(th, w * (hi - lo))
            cv:rect(rx, y - th * 0.5, rw, th, U.mix(K.T.border, K.T.accent, 0.55), th * 0.5)
        end
        if real_frac > 0 then
            cv:rect(x, y - th * 0.5, math.max(th, math.floor(w * real_frac + 0.5)), th, "text", th * 0.5)
        end
        -- Anchor marker showing the current playback position while picking a new one.
        cv:circle(x + w * real_frac, y, 4, "text")
        -- Smooth draggable target knob (no pixel snapping).
        local kx = x + w * preview_frac
        cv:circle(kx, y, 7.5, "accent")
        cv:circle(kx, y, 3, "on_accent")
        return math.floor(preview_frac * dur + 0.5), true
    end

    if real_frac > 0 then
        -- whole pixels when idle: the bar changes (and costs a frame) only when it moves a pixel
        cv:rect(x, y - th * 0.5, math.max(th, math.floor(w * real_frac + 0.5)), th, hov and "accent" or "text", th * 0.5)
    end
    if hov and not live then
        local hx = U.clamp(inp.mouse_x, x, x + w)
        cv:circle(hx, y, 5, U.mix(K.T.border, K.T.accent, 0.7))
        cv:circle(x + math.floor(w * real_frac + 0.5), y, 6.5, "text")
    end
    return eff_pos, false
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
    cover.draw(cv, 14, oy + 14, 56, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, t.st and "station" or "track")
    local hov_t = U.hovered(inp, 14, oy + 10, left_w - 14, 64)
    local star_w = t.st and 34 or 0
    cv:text(82, oy + 22, t.ti or "", "small", hov_t and "accent" or "text", "left", left_w - 90 - star_w)
    cv:text(82, oy + 44, subtitle(t), "mini", "dim", "left", left_w - 90 - star_w)
    local starred = false
    if t.st and K.star_button(cv, inp, left_w - 14, oy + 42, favs.has(t.st), { size = 18 }) then
        starred = true
        B.toggle_star(t)
    end
    if not starred and t.st and U.clicked(inp, 14, oy + 10, left_w - 14, 64) then
        -- a station has no song page: the radio is its page
        if A.view().v ~= "radio" then A.push({ v = "radio" }) end
    elseif not starred and U.clicked(inp, 14, oy + 10, left_w - 14, 64) then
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
    local shown, seeking = seek_bar(cv, inp, bx, oy + 64, bw, pos, dur, live)
    if live then
        local on = not st.playing or K.step(ui, 800) % 2 == 0
        cv:circle(bx - 38, oy + 64, 3, on and "danger" or "muted")
        cv:text(bx - 10, oy + 57, "LIVE", "tiny", "dim", "right")
    else
        cv:text(bx - 10, oy + 57, U.fmt_ms(shown), "tiny", seeking and "accent" or "dim", "right")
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
    cover.draw(cv, 10, oy + 12, 44, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, t.st and "station" or "track")
    local star_w = t.st and 40 or 0
    cv:text(64, oy + 16, t.ti or "", "small", "text", "left", W - 64 - 138 - star_w)
    cv:text(64, oy + 37, subtitle(t), "mini", "dim", "left", W - 64 - 138 - star_w)
    local qv = A.view().v == "queue"
    local acted = false
    if t.st and K.star_button(cv, inp, W - 156, oy + 34, favs.has(t.st), { size = 18, radius = 18 }) then
        acted = true
        B.toggle_star(t)
    end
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
    if not acted and U.clicked(inp, 0, oy, W - 136 - star_w, H) then
        local v = A.view()
        if t.st then
            if v.v ~= "radio" then A.push({ v = "radio" }) end
        elseif not (v.v == "track" and A.is_current(v.t)) then
            A.open_track(t, nil)
        end
    end
    cv:done()
    if st.playing and status == "playing" then ui.wake_in(1000) end
    if status == "buffering" then ui.wake_in(200) end
end

function B.footer(ui, w)
    if not A.state.now then
        A.seek_drag = nil
        A.seek_pending = nil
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
    cover.draw(cv, 0, (H - cs) * 0.5, cs, cover.track_seed(t), (t.al and t.al ~= "") and t.al or t.ti, t.st and "station" or "track")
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
