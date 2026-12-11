-- Drawing pieces shared by the example programs: page header, cards, pill buttons, icon
-- buttons, avatars, segmented choices. They draw on a canvas (cv) and take its input (inp).
-- A copy lives in each program's lib/ (see ../sync_common.sh).

local U = require("lib.util")

local K = {}

-- Colours for this frame, from ui.theme() (all opaque).
function K.begin_frame(ui)
    local T = ui.theme()
    K.T = T
    K.dark = T.dark
    if T.dark then
        K.panel = U.mix(T.surface, T.raised, 0.45)
        K.card_hover = U.mix(T.surface, T.hover, 0.9)
        K.well = U.mix(T.app_bg, T.surface, 0.5)
    else
        K.panel = U.mix(T.surface, T.sunken, 0.6)
        K.card_hover = T.hover
        K.well = T.sunken
    end
    K.line = T.border
    return T
end

function K.compact(w)
    return w < 560
end

-- The stepped clock of animations: frames between steps draw the same pixels, so the app
-- draws 1000 / ms frames a second for it (see docs/programs.md, "Frame pacing").
function K.step(ui, ms)
    local now = net.server_time()
    ui.wake_in(ms - now % ms + 1)
    return now // ms
end

-- A bare full-width canvas of height h that scrolls with the page.
function K.block(ui, h)
    local cv = ui.canvas(h, { bare = true, scroll = true })
    return cv, cv:input()
end

-- The page header: an icon tile, a title and a line under it. icon is an app icon's name, or
-- cv:path layers in the tile's colour with .icon naming the app icon older apps draw instead.
-- right(cv, inp, x_right) may draw controls on the right and returns the x they start at.
function K.header(ui, icon, title, sub, right, tint)
    local cv, inp = K.block(ui, 64)
    local tile = tint or K.T.accent
    cv:rect(0, 8, 48, 48, U.alpha(tile, 46), 14)
    if type(icon) ~= "table" then
        cv:icon(icon, 12, 20, 24, tile)
    elseif cv.path then
        cv:path(icon, 12, 20, 24, tile, tile, 0)
    else
        cv:icon(icon.icon or "more", 12, 20, 24, tile)
    end
    local rx = inp.w
    if right then rx = right(cv, inp, inp.w) or inp.w end
    local tw = math.max(40, rx - 64 - 12)
    cv:text(64, 9, title, "large", "text", "left", tw)
    if sub and sub ~= "" then cv:text(64, 38, sub, "mini", "dim", "left", tw) end
    cv:done()
end

function K.section(ui, title, right)
    local cv, inp = K.block(ui, 34)
    local tw = cv:text(0, 10, title, "small", "dim", "left", inp.w - 140) or 0
    if right then cv:text(inp.w, 12, right, "mini", "muted", "right", math.max(0, inp.w - tw - 16)) end
    cv:done()
end

-- A rounded panel. opts: { hover, border, color }.
function K.card(cv, x, y, w, h, opts)
    opts = opts or {}
    local r = opts.r or 12
    if opts.border then
        cv:rect(x, y, w, h, opts.border, r)
        cv:rect(x + 1.5, y + 1.5, w - 3, h - 3, opts.color or (opts.hover and K.card_hover or K.panel), r - 1.5)
    else
        cv:rect(x, y, w, h, opts.color or (opts.hover and K.card_hover or K.panel), r)
    end
end

-- A pill button. opts: { primary, danger, active, icon, size, align_right, disabled, w }.
-- Returns width, clicked.
function K.pill(cv, inp, label, x, y, h, opts)
    opts = opts or {}
    local size = opts.size or "mini"
    local tw = label ~= "" and cv:measure(label, size) or 0
    local ic = opts.icon and math.floor(h * 0.5) or 0
    local pad = math.floor(h * 0.55)
    local w = opts.w or (tw + pad * 2 + (ic > 0 and ic + (tw > 0 and 6 or 0) or 0))
    if opts.align_right then x = x - w end
    local hit = not opts.disabled and U.inside(inp, x, y, w, h)
    if hit and cv.claim then cv:claim() end
    local hov = hit and inp.pointer == "mouse"
    local fg = "text"
    if opts.disabled then
        cv:rect(x, y, w, h, K.well, h * 0.5)
        fg = "muted"
    elseif opts.primary then
        cv:rect(x, y, w, h, hov and "accent_hover" or "accent", h * 0.5)
        fg = "on_accent"
    elseif opts.danger then
        cv:rect(x, y, w, h, hov and U.alpha(K.T.text, 30) or U.alpha({ 230, 72, 72 }, 40), h * 0.5)
        fg = "danger"
    elseif opts.active then
        cv:rect(x, y, w, h, "accent", h * 0.5)
        cv:rect(x + 1, y + 1, w - 2, h - 2, hov and K.card_hover or "accent_soft", h * 0.5 - 1)
    else
        cv:rect(x, y, w, h, hov and "dim" or K.line, h * 0.5)
        cv:rect(x + 1, y + 1, w - 2, h - 2, hov and K.card_hover or (opts.fill or K.T.surface), h * 0.5 - 1)
    end
    local cx = x + (w - (tw + (ic > 0 and ic + (tw > 0 and 6 or 0) or 0))) * 0.5
    if ic > 0 then
        cv:icon(opts.icon, math.floor(cx), math.floor(y + (h - ic) * 0.5), ic,
            opts.active and "accent" or fg)
        cx = cx + ic + 6
    end
    if tw > 0 then
        local _, th = cv:measure(label, size)
        cv:text(math.floor(cx), math.floor(y + (h - th) * 0.5), label, size, fg, "left", w - pad)
    end
    return w, hit and inp.mouse_clicked
end

-- A round icon button. opts: { size, active, disabled, bg, color, r }. Returns clicked.
function K.icon_button(cv, inp, name, cx, cy, opts)
    opts = opts or {}
    local size = opts.size or 20
    local r = opts.r or (size * 0.5 + 8)
    local hit = not opts.disabled and U.inside(inp, cx - r, cy - r, r * 2, r * 2)
    if hit and cv.claim then cv:claim() end
    local hov = hit and inp.pointer == "mouse"
    if opts.bg then
        cv:circle(cx, cy, r, hov and K.card_hover or opts.bg)
    elseif hov then
        cv:circle(cx, cy, r, K.T.hover)
    end
    local col = opts.disabled and "muted" or (opts.color or (opts.active and "accent" or (hov and "text" or "dim")))
    cv:icon(name, math.floor(cx - size * 0.5), math.floor(cy - size * 0.5), size, col)
    return hit and inp.mouse_clicked
end

-- A person's round avatar with their initial.
function K.avatar(cv, cx, cy, r, id, name, ring)
    local col = U.person_color(id, K.dark)
    if ring then cv:circle(cx, cy, r + 2.5, ring) end
    cv:circle(cx, cy, r, col)
    local ini = U.initial(name)
    local size = r >= 15 and "small" or (r >= 11 and "mini" or "tiny")
    local _, th = cv:measure(ini, size)
    cv:text(cx, cy - th * 0.5, ini, size, "white", "center")
end

-- A row of overlapping avatars; returns the width drawn.
function K.avatar_stack(cv, x, cy, r, ids, max)
    max = max or 6
    local n = math.min(#ids, max)
    for i = n, 1, -1 do
        local id = ids[i]
        K.avatar(cv, x + r + (i - 1) * (r * 1.4), cy, r, id, U.name(id), K.T.surface)
    end
    local w = n > 0 and (r * 2 + (n - 1) * r * 1.4) or 0
    if #ids > max then
        cv:text(x + w + 6, cy - 7, "+" .. (#ids - max), "mini", "dim")
        w = w + 30
    end
    return w
end

-- Segmented choice: labels; returns the index clicked (or nil). Draws in [x, x + w).
function K.segmented(cv, inp, labels, sel, x, y, w, h)
    local n = #labels
    cv:rect(x, y, w, h, K.well, h * 0.5)
    local sw = (w - 4) / n
    local picked = nil
    for i, label in ipairs(labels) do
        local sx = x + 2 + (i - 1) * sw
        local hit = U.inside(inp, sx, y, sw, h)
        if i == sel then
            cv:rect(math.floor(sx), y + 2, math.floor(sw), h - 4, K.T.surface, (h - 4) * 0.5)
        elseif hit and inp.pointer == "mouse" then
            cv:rect(math.floor(sx), y + 2, math.floor(sw), h - 4, U.alpha(K.T.text, 14), (h - 4) * 0.5)
        end
        local _, th = cv:measure(label, "mini")
        cv:text(sx + sw * 0.5, y + (h - th) * 0.5, label, "mini", i == sel and "text" or "dim", "center", sw - 8)
        if hit and inp.mouse_clicked then picked = i end
    end
    return picked
end

-- A centred empty state.
function K.empty(ui, icon, title, sub)
    local cv, inp = K.block(ui, 150)
    cv:circle(inp.w * 0.5, 44, 34, K.panel)
    cv:icon(icon, inp.w * 0.5 - 18, 26, 36, "muted")
    cv:text(inp.w * 0.5, 92, title, "medium", "text", "center", inp.w - 32)
    if sub then cv:text(inp.w * 0.5, 120, sub, "mini", "dim", "center", inp.w - 32) end
    cv:done()
end

-- A thin note line (an error or a hint).
function K.note(ui, text, col)
    local cv, inp = K.block(ui, 24)
    cv:text(0, 4, text, "mini", col or "dim", "left", inp.w)
    cv:done()
end

-- Horizontally centre a column of at most max_w: returns x, w inside a canvas of width W.
function K.column(W, max_w)
    local w = math.min(W, max_w)
    return math.floor((W - w) * 0.5), w
end

return K
