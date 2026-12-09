-- Drawing pieces shared by the views: buttons, headers, track rows, card grids.

local U = require("lib.util")
local cover = require("lib.cover")
local A = require("lib.app")

local K = {}

-- Colours for this frame, from ui.theme() (all opaque).
function K.begin_frame(T)
    K.T = T
    if T.dark then
        K.card = U.mix(T.surface, T.raised, 0.45)
        K.footer = U.mix(T.app_bg, T.surface, 0.35)
    else
        K.card = U.mix(T.surface, T.sunken, 0.65)
        K.footer = T.surface
    end
    K.card_hover = T.hover
    K.row_hover = T.dark and U.mix(T.surface, T.hover, 0.75) or T.sunken
    K.skeleton = T.dark and U.mix(T.surface, T.raised, 0.8) or T.sunken
end

function K.compact(w)
    return w < 560
end

-- An icon button: a hover circle behind the glyph. opts: { active, size, disabled, bg }.
-- Returns true when clicked.
function K.icon_button(cv, inp, name, cx, cy, opts)
    opts = opts or {}
    local size = opts.size or 22
    local r = opts.radius or (size * 0.5 + 8)
    local hit = not opts.disabled and U.inside(inp, cx - r, cy - r, r * 2, r * 2)
    -- ours, not a tap that opens the program from its minibar / pill
    if hit and cv.claim then cv:claim() end
    if opts.bg then
        cv:circle(cx, cy, r, opts.bg)
    elseif hit and inp.hovered and inp.pointer == "mouse" then
        cv:circle(cx, cy, r, K.T.hover)
    end
    local col = opts.disabled and "muted" or (opts.color or (opts.active and "accent" or "dim"))
    if hit and inp.hovered and inp.pointer == "mouse" and not opts.color and not opts.active then col = "text" end
    cv:icon(name, cx - size * 0.5, cy - size * 0.5, size, col)
    if opts.active and opts.dot then
        cv:circle(cx, cy + size * 0.5 + 5, 2, "accent")
    end
    return hit and inp.mouse_clicked
end

-- The round accent play button (Spotify's big green one, in the app's accent).
function K.play_button(cv, inp, cx, cy, r, playing)
    local hit = U.inside(inp, cx - r, cy - r, r * 2, r * 2)
    local hov = hit and inp.hovered and inp.pointer == "mouse"
    local rr = hov and r + 1.5 or r
    cv:circle(cx, cy, rr, hov and "accent_hover" or "accent")
    local g = r * 1.05
    cv:icon(playing and "pause" or "play", cx - g * 0.5, cy - g * 0.5, g, "on_accent")
    return hit and inp.mouse_clicked
end

-- A pill button with optional icon or status dot. opts: { primary, active, icon, dot, size, fill, align_right, max_w }.
-- Returns w, clicked.
function K.pill(cv, inp, label, x, y, h, opts)
    opts = opts or {}
    local size = opts.size or "mini"
    local tw = cv:measure(label, size)
    local ic = opts.icon and (h * 0.5) or 0
    local dot = opts.dot and 12 or 0
    local pad = h * 0.9
    local w = tw + pad + (ic > 0 and ic + 6 or 0) + dot
    if opts.max_w and w > opts.max_w then w = opts.max_w end
    if opts.align_right then x = x - w end
    local hit = U.inside(inp, x, y, w, h)
    local hov = hit and inp.hovered and inp.pointer == "mouse"
    if opts.primary then
        cv:rect(x, y, w, h, hov and "accent_hover" or "accent", h * 0.5)
    elseif opts.active then
        cv:rect(x, y, w, h, "accent", h * 0.5)
        cv:rect(x + 1, y + 1, w - 2, h - 2, hov and K.T.hover or "accent_soft", h * 0.5 - 1)
    else
        cv:rect(x, y, w, h, hov and "dim" or "border", h * 0.5)
        cv:rect(x + 1, y + 1, w - 2, h - 2, opts.fill or K.T.surface, h * 0.5 - 1)
    end
    local fg = opts.primary and "on_accent" or (opts.active and "text" or "text")
    local tx = x + h * 0.45
    if opts.dot then
        cv:circle(tx + 2, y + h * 0.5, 4, opts.dot)
        tx = tx + dot
    elseif ic > 0 then
        cv:icon(opts.icon, tx - 2, y + (h - ic) * 0.5, ic, opts.active and "accent" or fg)
        tx = tx + ic + 4
    end
    local _, th = cv:measure(label, size)
    local max_tw = math.max(12, x + w - tx - h * 0.35)
    cv:text(tx, y + (h - th) * 0.5 - 1, label, size, fg, "left", max_tw)
    return w, hit and inp.mouse_clicked
end

-- A compact non-interactive chip (e.g. member badge, shared library tag). Returns width.
function K.chip(cv, x, y, label, opts)
    opts = opts or {}
    local h = opts.h or 24
    local ic = opts.icon and 13 or 0
    local dot = opts.dot and 10 or 0
    local tw = cv:measure(label, "tiny")
    local w = tw + 18 + (ic > 0 and ic + 5 or 0) + dot
    if opts.max_w and w > opts.max_w then w = opts.max_w end
    cv:rect(x, y, w, h, opts.bg or K.card, h * 0.5)
    local tx = x + 9
    if opts.dot then
        cv:circle(tx + 2, y + h * 0.5, 3.5, opts.dot)
        tx = tx + dot
    elseif ic > 0 then
        cv:icon(opts.icon, tx - 1, y + (h - ic) * 0.5, ic, opts.icon_col or "accent")
        tx = tx + ic + 4
    end
    local _, th = cv:measure(label, "tiny")
    cv:text(tx, y + (h - th) * 0.5 - 0.5, label, "tiny", opts.col or "dim", "left", math.max(8, x + w - tx - 8))
    return w
end

-- Eq bars for the track that plays (still when paused).
-- Animation steps: the step index of a clock cut into `ms` slices, and a frame asked for at the
-- next one. Anything drawn from the step (not the raw clock) is the same between steps, so the
-- app draws `1000 / ms` frames a second for it (a frame whose pixels change makes another one).
function K.step(ui, ms)
    local now = A.now_ms()
    ui.wake_in(ms - now % ms + 1)
    return now // ms
end

local EQ_MS = 125 -- the equalizer moves 8 times a second

function K.eq_bars(ui, cv, x, y, w, h, playing, col)
    local t = playing and K.step(ui, EQ_MS) * EQ_MS / 1000 or 0
    local bw = w / 4
    for i = 0, 2 do
        local v = playing and (0.35 + 0.65 * math.abs(math.sin(t * (3.1 + i * 1.7) + i * 1.3))) or 0.35
        local bh = math.max(2, math.floor(h * v + 0.5))
        cv:rect(x + i * (bw + bw / 2), y + h - bh, bw, bh, col or "accent", 1)
    end
end

-- The header of a pushed view: back, a title that fades in once scrolled. Returns nothing.
function K.top_bar(ui, title)
    local cv = ui.canvas(44, { bare = true, scroll = true })
    local inp = cv:input()
    if #A.nav > 1 then
        if K.icon_button(cv, inp, "back", 18, 22, { size = 22, bg = K.card, radius = 18 }) then A.back() end
        if (cv:key_pressed("backspace") or (cv:key_down("alt") and cv:key_pressed("left"))) then A.back() end
    end
    if title and title ~= "" then
        cv:text(48, 12, title, "medium", "text", "left", inp.w - 100)
    end
    -- right icons: search (when a library is browsable) and groups switcher
    local vname = A.view().v
    local rx = inp.w - 18
    if vname ~= "groups" and vname ~= "connect" then
        local others = #A.other_open_groups() > 0
        if K.icon_button(cv, inp, "group", rx, 22, { size = 21, active = others, dot = others }) then
            A.push({ v = "groups" })
        end
        rx = rx - 40
    end
    if A.browse_src() and vname ~= "search" and vname ~= "groups" and vname ~= "connect" then
        if K.icon_button(cv, inp, "search", rx, 22, { size = 22 }) then
            A.push({ v = "search" })
        end
    end
    cv:done()
end

function K.section(ui, title, right)
    local cv = ui.canvas(40, { bare = true, scroll = true })
    local inp = cv:input()
    local tw = cv:text(0, 10, title, "normal", "text", "left", inp.w - 120) or 0
    -- the note gets what the title leaves ("From Playlist · <a long name>" ran over it)
    if right then cv:text(inp.w, 15, right, "mini", "dim", "right", math.max(0, inp.w - tw - 16)) end
    cv:done()
end

function K.message(ui, text, sub, icon)
    local cv = ui.canvas(140, { bare = true, scroll = true })
    local inp = cv:input()
    cv:icon(icon or "music_note", inp.w * 0.5 - 20, 16, 40, "muted")
    cv:text(inp.w * 0.5, 66, text, "medium", "text", "center", inp.w - 32)
    if sub then cv:text(inp.w * 0.5, 94, sub, "mini", "dim", "center", inp.w - 32) end
    cv:done()
end

-- A thin error banner with Retry. Returns true when Retry was clicked.
function K.error_banner(ui, msg)
    local cv = ui.canvas(48, { bare = true, scroll = true })
    local inp = cv:input()
    cv:rect(0, 4, inp.w, 40, K.card, 8)
    cv:rect(0, 4, 4, 40, "danger", 2)
    cv:text(16, 15, msg, "mini", "text", "left", inp.w - 120)
    local _, clicked = K.pill(cv, inp, "Retry", inp.w - 10, 10, 28, { align_right = true, fill = K.card })
    cv:done()
    return clicked
end

---------------------------------------------------------------------------------------------
-- Card grid (playlists, albums)

local function grid_geometry(w, n)
    local min_card = w < 420 and 140 or 156
    local gap = w < 420 and 12 or 18
    local cols = U.clamp(math.floor((w + gap) / (min_card + gap)), 2, 7)
    local cw = (w - gap * (cols - 1)) / cols
    local pad = cw < 150 and 8 or 12
    local cs = cw - pad * 2
    local ch = cs + pad * 2 + 46
    return cols, cw, ch, gap, pad, cs, math.ceil(n / cols)
end

-- items: collections; opts.on_play(c), opts.on_open(c). Draws skeletons when items is nil.
function K.card_grid(ui, items, opts)
    local vp = ui.viewport()
    local probe_w = vp.w
    local n = items and #items or 6
    local cols, cw, ch, gap, pad, cs, rows = grid_geometry(probe_w, n)
    if items and opts.max_rows then rows = math.min(rows, opts.max_rows) end
    local cv = ui.canvas(rows * ch + (rows - 1) * gap, { bare = true, scroll = true })
    local inp = cv:input()
    cols, cw, ch, gap, pad, cs = grid_geometry(inp.w, n)
    local top, bottom = vp.scroll_y - inp.y, vp.scroll_y - inp.y + vp.h
    for i = 1, math.min(n, rows * cols) do
        local col = (i - 1) % cols
        local row = (i - 1) // cols
        local x = col * (cw + gap)
        local y = row * (ch + gap)
        if y + ch >= top and y <= bottom then
            if not items then
                cv:rect(x, y, cw, ch, K.card, 8)
                cv:rect(x + pad, y + pad, cs, cs, K.skeleton, 4)
                cv:rect(x + pad, y + pad + cs + 12, cs * 0.7, 10, K.skeleton, 4)
                cv:rect(x + pad, y + pad + cs + 30, cs * 0.45, 8, K.skeleton, 4)
            else
                local c = items[i]
                local hov = U.hovered(inp, x, y, cw, ch)
                cv:rect(x, y, cw, ch, hov and K.card_hover or K.card, 8)
                cover.draw(cv, x + pad, y + pad, cs, cover.seed(c.kind, c.id, c.name), c.name, c.kind)
                cv:text(x + pad, y + pad + cs + 9, c.name, "small", "text", "left", cs)
                local sub
                if c.kind == "album" then
                    sub = c.owner ~= "" and c.owner or U.plural(c.count, "song", "songs")
                else
                    sub = U.plural(c.count, "song", "songs")
                    if c.dur > 0 then sub = sub .. " · " .. U.fmt_total(c.dur / 1000) end
                end
                cv:text(x + pad, y + pad + cs + 28, sub, "mini", "dim", "left", cs)
                local playing_this = A.is_current_ctx(c.kind, c.id)
                local pr = cs < 120 and 18 or 22
                local px, py = x + pad + cs - pr - 8, y + pad + cs - pr - 8
                local on_play = false
                if hov or playing_this then
                    on_play = K.play_button(cv, inp, px, py, pr, playing_this and A.state.playing)
                end
                if on_play then
                    opts.on_play(c, playing_this)
                elseif U.clicked(inp, x, y, cw, ch) then
                    opts.on_open(c)
                end
            end
        end
    end
    cv:done()
end

---------------------------------------------------------------------------------------------
-- Track rows

-- tracks: library tracks; opts: { cover_seed = fn(t), show_album, numbered, on_play(i), on_open(i),
-- on_add(i), on_remove(i), limit }
function K.track_rows(ui, tracks, opts)
    local ROW = 56
    local n = opts.limit and math.min(opts.limit, #tracks) or #tracks
    if n == 0 then return end
    local vp = ui.viewport()
    local cv = ui.canvas(n * ROW, { bare = true, scroll = true })
    local inp = cv:input()
    local w = inp.w
    local compact = K.compact(w)
    local show_album = opts.show_album and not compact
    local dur_w = 56
    local act_x = w - dur_w - 28
    local title_x = opts.numbered and 104 or 64
    local title_w = (show_album and (w * 0.58) or act_x - 24) - title_x
    local album_x = title_x + title_w + 16
    -- an integer: scroll_y is a float, and float // gives a float (rows showed "7.0", and the
    -- index sent with jump / remove was refused by the host as not an integer)
    local first = math.max(1, math.floor((vp.scroll_y - inp.y) / ROW))
    local last = math.min(n, math.ceil((vp.scroll_y - inp.y + vp.h) / ROW) + 1)
    local removed_idx = nil
    for i = first, last do
        local t = tracks[i]
        local y = (i - 1) * ROW
        local hov = U.hovered(inp, 0, y, w, ROW)
        local cur = A.is_current(t)
        if hov then cv:rect(0, y + 2, w, ROW - 4, K.row_hover, 6) end
        local lx = 0
        if opts.numbered then
            -- the number, a play glyph on hover, eq bars on the current track
            if cur then
                K.eq_bars(ui, cv, 14, y + 20, 14, 16, A.state.playing)
            elseif hov then
                cv:icon("play", 10, y + 16, 24, "text")
            else
                cv:text(22, y + 19, tostring(opts.number and opts.number(i) or i), "small", "dim", "center")
            end
            lx = 44
        end
        local al = t.al or ""
        local seed = cover.track_seed(t)
        cover.draw(cv, lx + 6, y + 8, 40, seed, al ~= "" and al or (t.ti or ""), "track")
        if cur and not opts.numbered then
            cv:rect(lx + 6, y + 8, 40, 40, { 0, 0, 0, 140 })
            K.eq_bars(ui, cv, lx + 18, y + 18, 16, 20, A.state.playing, { 255, 255, 255 })
        end
        cv:text(title_x, y + 9, t.ti or "", "small", cur and "accent" or "text", "left", title_w)
        local by = (t.ar and t.ar ~= "") and t.ar or (t.url and U.host_of(t.url) or "")
        cv:text(title_x, y + 31, by, "mini", "dim", "left", title_w)
        if show_album and al ~= "" then
            cv:text(album_x, y + 20, al, "mini", "dim", "left", act_x - album_x - 12)
        end
        if opts.on_remove then
            if K.icon_button(cv, inp, "close", act_x, y + ROW * 0.5, { size = 18 }) then
                removed_idx = i
                goto continue
            end
        elseif opts.on_add and (hov or inp.pointer == "touch") then
            if K.icon_button(cv, inp, "add", act_x, y + ROW * 0.5, { size = 20 }) then
                opts.on_add(i)
                goto continue
            end
        end
        cv:text(w - 12, y + 20, (t.d and t.d > 0) and U.fmt_ms(t.d) or "", "mini", "dim", "right")
        if U.clicked(inp, 0, y, w, ROW) then
            if opts.numbered and inp.mouse_x < 48 and opts.on_play then
                opts.on_play(i)
            elseif opts.on_open then
                opts.on_open(i)
            elseif opts.on_play then
                opts.on_play(i)
            end
        end
        ::continue::
    end
    cv:done()
    if removed_idx and opts.on_remove then opts.on_remove(removed_idx) end
end

return K
