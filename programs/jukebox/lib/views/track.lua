-- One song: a large cover, its details, Play / Add to queue, a live spectrum while it plays,
-- and what comes next in the playlist or album it was opened from.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local cover = require("lib.cover")

local V = {}

local bands = {}
for i = 1, 32 do bands[i] = 0 end
local SPECTRUM_MS = 40 -- 25 pictures a second
local band_step = -1

local function chip(cv, x, y, text)
    local w = cv:measure(text, "tiny") + 18
    cv:rect(x, y, w, 22, K.card, 11)
    cv:text(x + 9, y + 4, text, "tiny", "dim")
    return w
end

local function chips_of(t)
    local out = {}
    if t.d and t.d > 0 then out[#out + 1] = U.fmt_ms(t.d) end
    if t.sfx and t.sfx ~= "" then out[#out + 1] = t.sfx:upper() end
    if t.br and t.br > 0 then out[#out + 1] = tostring(t.br) .. " kbps" end
    if t.url then out[#out + 1] = "Link" end
    return out
end

local function play_or_toggle(v)
    local t = v.t
    if A.is_current(t) then
        A.send({ op = "toggle" })
        return
    end
    if t.url then
        A.send({ op = "play_url", url = t.url, title = t.ti, headers = t.h })
        return
    end
    local f = v.from
    local fsrc = (f and f.src) or (t.s and A.state.srcs[t.s]) or A.browse_src()
    local d = (f and f.kind and f.id) and A.details[A.detail_key(f.kind, f.id, fsrc)]
    if d and d.tracks and d.tracks[f.idx] and d.tracks[f.idx].id == t.id then
        A.play_list(d.tracks, f.idx, A.ctx_label(d), A.ctx_key(f.kind, f.id, fsrc), fsrc)
    else
        A.play_list({ t }, 1, "", "", fsrc)
    end
end

function V.draw(ui, w, h, v)
    local t = v.t
    local cur = A.is_current(t)
    local playing = cur and A.state.playing
    K.top_bar(ui, nil)

    local vp = ui.viewport()
    local compact = K.compact(vp.w)
    local seed = cover.track_seed(t)
    local by = (t.ar and t.ar ~= "") and t.ar or (t.url and U.host_of(t.url) or "")
    local line2 = {}
    if t.al and t.al ~= "" then line2[#line2 + 1] = t.al end
    if t.yr and t.yr > 0 then line2[#line2 + 1] = tostring(t.yr) end
    local chips = chips_of(t)

    local cs, hh
    if compact then
        cs = math.min(vp.w - 24, 320)
        hh = cs + 236
    else
        cs = 248
        hh = cs + 24
    end
    local cv = ui.canvas(hh, { bare = true, scroll = true })
    local inp = cv:input()
    local wash = U.mix(K.T.surface, cover.wash(seed, t.al or t.ti), K.T.dark and 0.8 or 0.4)
    cv:gradient(0, 0, inp.w, hh, wash, K.T.surface)
    local tx, tw, ty, align, bx
    if compact then
        cover.draw(cv, (inp.w - cs) * 0.5, 12, cs, seed, (t.al and t.al ~= "") and t.al or t.ti, "track")
        tx, tw, ty, align = inp.w * 0.5, inp.w - 24, cs + 28, "center"
    else
        cover.draw(cv, 20, 12, cs, seed, (t.al and t.al ~= "") and t.al or t.ti, "track")
        tx, tw, ty, align = cs + 44, inp.w - cs - 64, 30, "left"
    end
    cv:text(tx, ty, "SONG", "tiny", "text", align)
    local size = cv:measure(t.ti or "", "title") <= tw and "title" or "large"
    cv:text(tx, ty + 18, t.ti or "", size, cur and "accent" or "text", align, tw)
    cv:text(tx, ty + 62, by, "small", "text", align, tw)
    if #line2 > 0 then cv:text(tx, ty + 86, table.concat(line2, "  ·  "), "mini", "dim", align, tw) end
    -- chips
    local cw_total = 0
    for _, c in ipairs(chips) do cw_total = cw_total + cv:measure(c, "tiny") + 26 end
    local cx = compact and (inp.w - cw_total + 8) * 0.5 or tx
    for _, c in ipairs(chips) do cx = cx + chip(cv, cx, ty + 112, c) + 8 end
    -- buttons
    local by_ = ty + 148
    local lbl = playing and "Pause" or "Play"
    local pw_play = cv:measure(lbl, "small") + 38 * 0.9 + 25
    local pw_add = cv:measure("Add to queue", "small") + 38 * 0.9 + 25
    bx = compact and (inp.w - pw_play - pw_add - 10) * 0.5 or tx
    local pw, play = K.pill(cv, inp, lbl, bx, by_, 40, { primary = true, icon = playing and "pause" or "play", size = "small" })
    local _, add = K.pill(cv, inp, "Add to queue", bx + pw + 10, by_, 40, { icon = "add", size = "small" })
    cv:done()
    if play then play_or_toggle(v) end
    if add then
        if t.url then
            if A.send({ op = "enqueue", url = t.url, title = t.ti, headers = t.h }) then
                A.set_note("Queued “" .. U.cut(t.ti, 40) .. "”")
            end
        else
            local src = (t.s and A.state.srcs[t.s]) or (v.from and v.from.src) or A.browse_src()
            A.add_list({ t }, src)
        end
    end

    -- the live spectrum of this track, while it sounds
    if cur and A.player:state().status == "playing" then
        local sp = ui.canvas(72, { bare = true, scroll = true })
        local si = sp:input()
        local n = 32
        -- the bands move once a step, so frames between steps draw the same picture
        local step = playing and K.step(ui, SPECTRUM_MS) or band_step
        if step ~= band_step then
            band_step = step
            local spec = A.player:spectrum(n)
            for i = 1, n do
                local target = playing and (spec[i] or 0) or 0
                if target > bands[i] then bands[i] = target else bands[i] = bands[i] * 0.82 + target * 0.18 end
            end
        end
        local gap = 3
        local bw = (si.w - gap * (n - 1)) / n
        for i = 1, n do
            local bh = math.max(3, math.floor(bands[i] * 64 + 0.5))
            sp:rect((i - 1) * (bw + gap), 68 - bh, bw, bh, playing and "accent" or "border", 2)
        end
        sp:done()
    end

    -- next in the collection it came from
    local f = v.from
    local fsrc = (f and f.src) or A.browse_src()
    local d = (f and f.kind and f.id) and A.details[A.detail_key(f.kind, f.id, fsrc)]
    if d and d.tracks then
        local nxt = {}
        for i = f.idx + 1, math.min(#d.tracks, f.idx + 5) do nxt[#nxt + 1] = d.tracks[i] end
        if #nxt > 0 then
            ui.spacer(8)
            K.section(ui, "Next in " .. (d.name or ""), nil)
            K.track_rows(ui, nxt, {
                on_open = function(i)
                    -- replace this page: Back still returns to the collection
                    A.nav[#A.nav] = { v = "track", t = nxt[i], from = { kind = f.kind, id = f.id, name = f.name, idx = f.idx + i, src = fsrc } }
                    A.scroll_top = true
                end,
                on_add = function(i) A.add_list({ nxt[i] }, fsrc) end,
            })
        end
    end
    ui.spacer(24)
end

return V
