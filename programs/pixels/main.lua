-- Pixel Board: a 32 x 32 pixel canvas everyone in the program paints together.
--
-- Pen, eraser, fill and colour picker, a mirror for symmetric drawings, and undo of your own
-- strokes. The board is a replicated document (lib/shared.lua) kept between sessions, and
-- each member has a gallery of up to six saved drawings on this device that they can bring
-- back onto the board.

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")
local P = require("lib.pack")

-- the header's icon: path data on a 100-unit square (cv:path), or this app icon on older apps
local ICON = {
    { "M50 10C26 10 10 28 10 50C10 72 28 90 48 90C56 90 58 84 55 78C52 71 57 65 65 65H75C84 65 90 59 90 50C90 27 72 10 50 10Z", false, nil, 8.5 },
    { "M38.5 46C38.5 50.1 35.1 53.5 31 53.5C26.9 53.5 23.5 50.1 23.5 46C23.5 41.9 26.9 38.5 31 38.5C35.1 38.5 38.5 41.9 38.5 46Z", nil, false },
    { "M49.5 28C49.5 32.1 46.1 35.5 42 35.5C37.9 35.5 34.5 32.1 34.5 28C34.5 23.9 37.9 20.5 42 20.5C46.1 20.5 49.5 23.9 49.5 28Z", nil, false },
    { "M68.5 28C68.5 32.1 65.1 35.5 61 35.5C56.9 35.5 53.5 32.1 53.5 28C53.5 23.9 56.9 20.5 61 20.5C65.1 20.5 68.5 23.9 68.5 28Z", nil, false },
    { "M79.5 44C79.5 48.1 76.1 51.5 72 51.5C67.9 51.5 64.5 48.1 64.5 44C64.5 39.9 67.9 36.5 72 36.5C76.1 36.5 79.5 39.9 79.5 44Z", nil, false },
    icon = "library_music",
}

local N = 32
local CELLS = N * N
local BATCH = 96          -- cells in one paint op
local FLUSH_S = 0.08      -- a stroke goes out this often
local GALLERY = 6

local PALETTE = {
    { 24, 24, 32 },    { 245, 244, 238 }, { 140, 146, 160 }, { 226, 72, 78 },
    { 245, 137, 60 },  { 250, 206, 82 },  { 134, 206, 92 },  { 46, 160, 104 },
    { 58, 190, 200 },  { 64, 130, 236 },  { 48, 58, 120 },   { 150, 96, 220 },
    { 236, 120, 180 }, { 150, 96, 64 },   { 250, 214, 180 },
}

local EMPTY = string.rep("0", CELLS)
local HEX = "0123456789abcdef"

---------------------------------------------------------------------------------------------
-- Document: { px = 1024 hex digits, 0 = empty }

local function set_cells(px, idx_list, c)
    local t = { px:byte(1, CELLS) }
    local ch = HEX:byte(c + 1)
    local any = false
    for _, i in ipairs(idx_list) do
        if t[i + 1] ~= ch then
            t[i + 1] = ch
            any = true
        end
    end
    if not any then return px, false end
    return string.char(table.unpack(t)), true
end

local function flood(px, start, c)
    local t = { px:byte(1, CELLS) }
    local from = t[start + 1]
    local ch = HEX:byte(c + 1)
    if from == ch then return px, false end
    local stack = { start }
    t[start + 1] = ch
    while #stack > 0 do
        local i = stack[#stack]
        stack[#stack] = nil
        local x, y = i % N, i // N
        if x > 0 and t[i] == from then t[i] = ch; stack[#stack + 1] = i - 1 end
        if x < N - 1 and t[i + 2] == from then t[i + 2] = ch; stack[#stack + 1] = i + 1 end
        if y > 0 and t[i - N + 1] == from then t[i - N + 1] = ch; stack[#stack + 1] = i - N end
        if y < N - 1 and t[i + N + 1] == from then t[i + N + 1] = ch; stack[#stack + 1] = i + N end
    end
    return string.char(table.unpack(t)), true
end

local function valid_px(px)
    return type(px) == "string" and #px == CELLS and not px:find("[^0-9a-f]")
end

local function apply(doc, op)
    if type(op) ~= "table" then return false end
    if op.k == "p" then
        local c = U.int(op.c, 0, #PALETTE)
        if not c or type(op.i) ~= "table" or #op.i > BATCH then return false end
        local list = {}
        for _, i in ipairs(op.i) do
            if not U.int(i, 0, CELLS - 1) then return false end
            list[#list + 1] = i
        end
        local px, did = set_cells(doc.px, list, c)
        doc.px = px
        return did
    elseif op.k == "fill" then
        local c = U.int(op.c, 0, #PALETTE)
        local i = U.int(op.i, 0, CELLS - 1)
        if not c or not i then return false end
        local px, did = flood(doc.px, i, c)
        doc.px = px
        return did
    elseif op.k == "clear" then
        if doc.px == EMPTY then return false end
        doc.px = EMPTY
        return true
    elseif op.k == "load" then
        local px = P.unpack(op.d, CELLS)
        if not px or not valid_px(px) then return false end
        doc.px = px
        return true
    end
    return false
end

local active = {} -- [peer id] = server ms of their last stroke

local function check(d)
    return { px = valid_px(d.px) and d.px or EMPTY }
end

S.setup({
    empty = function() return { px = EMPTY } end,
    apply = function(doc, op, from)
        if not valid_px(doc.px) then doc.px = EMPTY end
        local did = apply(doc, op)
        if did and from ~= net.me() then active[from] = net.server_time() end
        return did
    end,
    check = check,
    store_key = "board",
    commit_every = 0.35,
})

---------------------------------------------------------------------------------------------
-- Local tools

local tool = "pen"        -- pen | eraser | fill | pick
local color = 1
local mirror = false
local pending = {}        -- [cell] = colour, painted here and not sent yet
local pending_list = {}   -- cells in paint order
local flush_wait = 0
local stroke = nil        -- { prev = { [cell] = old colour } } of the stroke being drawn
local last_cell = nil
local undo = {}           -- strokes: { [cell] = old colour }
local confirm_clear = false
local view = "board"      -- board | gallery
local note, note_t = nil, 0

local function show(msg)
    note = msg
    note_t = net.server_time()
end

local function cell_at(px, i)
    return (px:byte(i + 1) or 48) - 48 > 9 and (px:byte(i + 1) - 87) or (px:byte(i + 1) - 48)
end

local function flush_pending()
    if #pending_list == 0 then return end
    -- one op per colour (a stroke has one colour, an undo may have several)
    local by_color = {}
    for _, i in ipairs(pending_list) do
        local c = pending[i]
        if c then
            by_color[c] = by_color[c] or {}
            local l = by_color[c]
            l[#l + 1] = i
        end
    end
    pending, pending_list = {}, {}
    for c, list in pairs(by_color) do
        for s = 1, #list, BATCH do
            local part = {}
            for j = s, math.min(#list, s + BATCH - 1) do part[#part + 1] = list[j] end
            S.op({ k = "p", c = c, i = part })
        end
    end
end

local function paint(i, c)
    if i < 0 or i >= CELLS then return end
    local cur = pending[i] or cell_at(S.doc.px, i)
    if cur == c then return end
    if stroke and stroke.prev[i] == nil then stroke.prev[i] = cell_at(S.doc.px, i) end
    if pending[i] == nil then pending_list[#pending_list + 1] = i end
    pending[i] = c
    if #pending_list >= BATCH then flush_pending() end
end

local function paint_at(x, y, c)
    paint(y * N + x, c)
    if mirror then paint(y * N + (N - 1 - x), c) end
end

-- every cell on the segment, so a fast drag leaves no gaps
local function paint_line(x0, y0, x1, y1, c)
    local dx, dy = math.abs(x1 - x0), -math.abs(y1 - y0)
    local sx, sy = x0 < x1 and 1 or -1, y0 < y1 and 1 or -1
    local err = dx + dy
    for _ = 1, 2 * N do
        paint_at(x0, y0, c)
        if x0 == x1 and y0 == y1 then break end
        local e2 = 2 * err
        if e2 >= dy then err = err + dy; x0 = x0 + sx end
        if e2 <= dx then err = err + dx; y0 = y0 + sy end
    end
end

local function end_stroke()
    if stroke and next(stroke.prev) then
        undo[#undo + 1] = stroke.prev
        if #undo > 30 then table.remove(undo, 1) end
    end
    stroke = nil
    last_cell = nil
    flush_pending()
end

local function do_undo()
    local prev = table.remove(undo)
    if not prev then return end
    for i, c in pairs(prev) do
        if pending[i] == nil then pending_list[#pending_list + 1] = i end
        pending[i] = c
    end
    flush_pending()
end

---------------------------------------------------------------------------------------------
-- Gallery: saved drawings on this device

local function gallery_keys()
    local out = {}
    if not store then return out end
    local ok, keys = pcall(store.keys)
    if not ok then return out end
    for _, k in ipairs(keys) do
        if k:match("^art%d+$") then out[#out + 1] = k end
    end
    table.sort(out, function(a, b) return tonumber(a:sub(4)) > tonumber(b:sub(4)) end)
    return out
end

local gallery = nil -- { { key, px, t, runs32, runs16 } } loaded when the gallery opens

-- Pick the dominant painted colour in a 2 x 2 block (so 1-px strokes survive 16 x 16 downscale).
local function sample_2x2(grid, bx, by)
    local x, y = bx * 2, by * 2
    local c1 = grid[y * N + x]
    local c2 = grid[y * N + x + 1]
    local c3 = grid[(y + 1) * N + x]
    local c4 = grid[(y + 1) * N + x + 1]
    if c1 == 0 and c2 == 0 and c3 == 0 and c4 == 0 then return 0 end
    if c1 > 0 and (c1 == c2 or c1 == c3 or c1 == c4) then return c1 end
    if c2 > 0 and (c2 == c3 or c2 == c4) then return c2 end
    if c3 > 0 and c3 == c4 then return c3 end
    if c1 > 0 then return c1 end
    if c2 > 0 then return c2 end
    if c3 > 0 then return c3 end
    return c4
end

-- Precompute horizontal colour runs for a saved thumbnail: { x, y, len, c } in grid units.
local function build_runs(px, step)
    local grid = {}
    local b = { px:byte(1, CELLS) }
    for i = 0, CELLS - 1 do
        local v = b[i + 1]
        grid[i] = v >= 97 and v - 87 or v - 48
    end
    local dim = N // step
    local runs = {}
    for y = 0, dim - 1 do
        local run_c, run_x = 0, 0
        for x = 0, dim do
            local c = -1
            if x < dim then
                c = step == 1 and grid[y * N + x] or sample_2x2(grid, x, y)
            end
            if c ~= run_c then
                if run_c > 0 then
                    runs[#runs + 1] = { run_x, y, x - run_x, run_c }
                end
                run_c, run_x = c, x
            end
        end
    end
    return runs
end

local function load_gallery()
    gallery = {}
    for _, k in ipairs(gallery_keys()) do
        local ok, v = pcall(store.get, k)
        if ok and type(v) == "table" and valid_px(v.px) then
            local runs32 = build_runs(v.px, 1)
            -- Cap prim count across 6 cards well under PROG_UI_MAX_PRIMS (2048).
            local runs16 = #runs32 > 220 and build_runs(v.px, 2) or nil
            gallery[#gallery + 1] = { key = k, px = v.px, t = v.t or 0, runs32 = runs32, runs16 = runs16 }
        end
    end
end

local function save_drawing()
    flush_pending()
    if S.doc.px == EMPTY then
        show("Nothing to save yet")
        return
    end
    local keys = gallery_keys()
    if #keys >= GALLERY then
        show("Gallery full: delete a drawing first")
        return
    end
    local n = 0
    for _, k in ipairs(keys) do n = math.max(n, tonumber(k:sub(4))) end
    local ok, err = pcall(store.set, "art" .. (n + 1), { px = S.doc.px, t = net.server_time() })
    if ok and err then show("Saved to your gallery") else show("Could not save") end
    if gallery then load_gallery() end
end

---------------------------------------------------------------------------------------------
-- Drawing

local grid_cache_px, grid_cache = nil, nil

local function grid_of(px)
    if px ~= grid_cache_px then
        grid_cache = {}
        local b = { px:byte(1, CELLS) }
        for i = 0, CELLS - 1 do
            local v = b[i + 1]
            grid_cache[i] = v >= 97 and v - 87 or v - 48
        end
        grid_cache_px = px
    end
    return grid_cache
end

-- The board's cells as horizontal runs: one rect per run of one colour.
local function draw_cells(cv, x0, y0, cs, get, step)
    step = step or 1
    for y = 0, N - 1, step do
        local run_c, run_x = 0, 0
        for x = 0, N, step do
            local c = x < N and get(y * N + x) or -1
            if c ~= run_c then
                if run_c > 0 then
                    local col = PALETTE[run_c]
                    cv:rect(x0 + run_x * cs // step, y0 + y * cs // step, (x - run_x) * cs // step, cs, col)
                end
                run_c, run_x = c, x
            end
        end
    end
end

local function draw_board(cv, inp, bx, by, size, ui)
    local cs = size // N
    size = cs * N
    local grid = grid_of(S.doc.px)
    local function get(i)
        local p = pending[i]
        if p ~= nil then return p end
        return grid[i]
    end
    -- a soft shadow and the paper
    cv:rect(bx - 6, by - 4, size + 12, size + 14, U.alpha({ 0, 0, 0 }, K.dark and 70 or 26), 14)
    cv:rect(bx - 6, by - 6, size + 12, size + 12, K.dark and { 52, 54, 62 } or { 255, 255, 255 }, 12)
    local light = K.dark and { 44, 46, 54 } or { 244, 244, 246 }
    local dark2 = K.dark and { 38, 40, 47 } or { 233, 233, 237 }
    cv:rect(bx, by, size, size, light)
    -- a checker for "empty", in 4 x 4 cell blocks
    for y = 0, N - 1, 4 do
        for x = (y // 4) % 2 * 4, N - 1, 8 do
            cv:rect(bx + x * cs, by + y * cs, cs * 4, cs * 4, dark2)
        end
    end
    draw_cells(cv, bx, by, cs, get)
    if mirror then
        cv:line(bx + size * 0.5, by, bx + size * 0.5, by + size, 1, U.alpha(K.T.accent, 150))
    end

    -- the pointer: paint, fill or pick
    local over = U.inside(inp, bx, by, size, size)
    local cx = math.floor((inp.mouse_x - bx) / cs)
    local cy = math.floor((inp.mouse_y - by) / cs)
    cx, cy = U.clamp(cx, 0, N - 1), U.clamp(cy, 0, N - 1)
    if over and inp.pointer == "mouse" and not inp.mouse_down then
        local hc = tool == "eraser" and K.T.text or (PALETTE[color] or K.T.text)
        cv:rect_lines(bx + cx * cs, by + cy * cs, cs, cs, 2, hc)
        if mirror then cv:rect_lines(bx + (N - 1 - cx) * cs, by + cy * cs, cs, cs, 1, U.alpha(hc, 140)) end
    end
    if inp.mouse_clicked and over then
        if tool == "fill" then
            flush_pending()
            S.op({ k = "fill", i = cy * N + cx, c = color })
            if mirror then S.op({ k = "fill", i = cy * N + (N - 1 - cx), c = color }) end
        elseif tool == "pick" then
            local c = get(cy * N + cx)
            if c > 0 then
                color = c
                tool = "pen"
            end
        end
    end
    if (tool == "pen" or tool == "eraser") then
        if inp.mouse_down and (over or stroke) then
            local c = tool == "eraser" and 0 or color
            if not stroke then
                if over then
                    stroke = { prev = {} }
                    paint_at(cx, cy, c)
                    last_cell = { cx, cy }
                end
            elseif last_cell and (last_cell[1] ~= cx or last_cell[2] ~= cy) then
                paint_line(last_cell[1], last_cell[2], cx, cy, c)
                last_cell = { cx, cy }
            end
        elseif stroke and not inp.mouse_down then
            end_stroke()
        end
    end
    if stroke then ui.request_frame() end
end

local TOOLS = {
    { id = "pen", label = "Pen", icon = "edit" },
    { id = "eraser", label = "Eraser" },
    { id = "fill", label = "Fill" },
    { id = "pick", label = "Pick" },
}

local function draw_palette(cv, inp, x, y, w, cols)
    local sw = math.min(34, math.floor((w - (cols - 1) * 8) / cols))
    local gap = cols > 1 and (w - cols * sw) / (cols - 1) or 0
    for i, col in ipairs(PALETTE) do
        local r = (i - 1) // cols
        local c = (i - 1) % cols
        local sx, sy = x + c * (sw + gap), y + r * (sw + 8)
        local sel = i == color and tool ~= "eraser"
        if sel then cv:circle(sx + sw * 0.5, sy + sw * 0.5, sw * 0.5 + 3, "accent") end
        cv:circle(sx + sw * 0.5, sy + sw * 0.5, sw * 0.5, sel and K.T.surface or K.line)
        cv:circle(sx + sw * 0.5, sy + sw * 0.5, sw * 0.5 - (sel and 3 or 1), col)
        if U.clicked(inp, sx, sy, sw, sw) then
            color = i
            if tool == "eraser" or tool == "pick" then tool = "pen" end
        end
    end
    return math.ceil(#PALETTE / cols) * (sw + 8)
end

local function draw_tools(cv, inp, x, y, w, vertical)
    local h = 34
    local cx, cy = x, y
    local each = math.floor((w - 4 * 8) / 5)
    local half = math.floor((w - 8) / 2)
    for n, t in ipairs(TOOLS) do
        local bw = vertical and half or each
        if vertical then cx = x + ((n - 1) % 2) * (half + 8) end
        local tw, hit = K.pill(cv, inp, t.label, cx, cy, h, { active = tool == t.id, icon = t.icon, w = bw })
        if hit then tool = t.id end
        if vertical then
            if n % 2 == 0 then cy = cy + h + 8 end
        else
            cx = cx + tw + 8
        end
    end
    if vertical then cx = x end
    if vertical then
        local tw, hit = K.pill(cv, inp, "Mirror", cx, cy, h, { active = mirror, w = w })
        if hit then mirror = not mirror end
        return cy + h + 8 - y
    end
    local tw, hit = K.pill(cv, inp, "Mirror", cx, cy, h, { active = mirror, w = w - 4 * (each + 8) })
    if hit then mirror = not mirror end
    return h + 8
end

local function draw_actions(cv, inp, x, y, w)
    local h = 34
    local half = math.floor((w - 8) / 2)
    local _, u = K.pill(cv, inp, "Undo", x, y, h, { icon = "back", w = half, disabled = #undo == 0 })
    if u then do_undo() end
    local _, sv = K.pill(cv, inp, "Save", x + half + 8, y, h, { icon = "check", w = half })
    if sv then save_drawing() end
    local _, g = K.pill(cv, inp, "My drawings", x, y + h + 8, h, { icon = "library_music", w = w })
    if g then
        view = "gallery"
        load_gallery()
    end
    if confirm_clear then
        local _, no = K.pill(cv, inp, "Keep", x, y + 2 * (h + 8), h, { w = half })
        local _, yes = K.pill(cv, inp, "Clear all", x + half + 8, y + 2 * (h + 8), h, { danger = true, w = half })
        if no then confirm_clear = false end
        if yes then
            confirm_clear = false
            flush_pending()
            S.op({ k = "clear" })
        end
    else
        local _, c = K.pill(cv, inp, "Clear board", x, y + 2 * (h + 8), h, { icon = "delete", w = w })
        if c then confirm_clear = true end
    end
    return 3 * (h + 8)
end

local function draw_people(cv, x, y, w)
    local now = net.server_time()
    local ids = {}
    for id, t in pairs(active) do
        if now - t < 2500 then ids[#ids + 1] = id end
    end
    table.sort(ids)
    if #ids > 0 then
        local aw = K.avatar_stack(cv, x, y + 12, 11, ids, 4)
        local who = #ids == 1 and (U.name(ids[1]) .. " is drawing") or (#ids .. " people drawing")
        cv:text(x + aw + 8, y + 4, who, "mini", "dim", "left", w - aw - 8)
        return true
    end
    local n = #net.peers()
    cv:text(x, y + 4, n > 1 and (U.plural(n, "person", "people") .. " on this board") or "Invite someone to draw with you",
        "mini", "muted", "left", w)
    return false
end

local function draw_gallery(ui, w, h)
    K.header(ui, ICON, "My drawings", "Saved on this device · open one to put it on the board for everyone",
        function(cv, inp, rx)
            local bw, back = K.pill(cv, inp, "Back to board", rx, 16, 34, { icon = "back", align_right = true })
            if back then view = "board" end
            return rx - bw - 8
        end)
    if not gallery or #gallery == 0 then
        K.empty(ui, "library_music", "No saved drawings", "Press Save on the board to keep one here (up to six).")
        return
    end
    local cols = w < 560 and 2 or 3
    local gap = 16
    local rows = math.ceil(#gallery / cols)
    local cv, inp = K.block(ui, 8)
    local cw = (inp.w - gap * (cols - 1)) / cols
    cv:done()
    local cs32 = math.floor((cw - 24) / N)
    local ts = cs32 >= 1 and (cs32 * N) or math.max(16, math.floor((cw - 24) / 16) * 16)
    local card_h = ts + 64
    cv, inp = K.block(ui, rows * (card_h + gap))
    cw = (inp.w - gap * (cols - 1)) / cols
    cs32 = math.floor((cw - 24) / N)
    ts = cs32 >= 1 and (cs32 * N) or math.max(16, math.floor((cw - 24) / 16) * 16)
    local now = net.server_time()
    local action = nil
    for i, g in ipairs(gallery) do
        local c = (i - 1) % cols
        local r = (i - 1) // cols
        local x, y = math.floor(c * (cw + gap)), r * (card_h + gap)
        K.card(cv, x, y, cw, card_h, { r = 14 })
        local tx = math.floor(x + (cw - ts) * 0.5)
        local ty = y + 12
        cv:rect(tx, ty, ts, ts, K.dark and { 44, 46, 54 } or { 244, 244, 246 }, 4)
        local runs, cell_px
        if cs32 >= 1 and not g.runs16 then
            runs, cell_px = g.runs32, cs32
        else
            if not g.runs16 then g.runs16 = build_runs(g.px, 2) end
            runs, cell_px = g.runs16, ts // 16
        end
        for _, run in ipairs(runs) do
            cv:rect(tx + run[1] * cell_px, ty + run[2] * cell_px, run[3] * cell_px, cell_px, PALETTE[run[4]])
        end
        local fy = ty + ts + 12
        cv:text(x + 12, fy + 6, U.ago(g.t, now), "mini", "dim", "left", cw - 110)
        local _, open = K.pill(cv, inp, "Open", x + cw - 52, fy, 28, { primary = true, align_right = true })
        local _, del = K.pill(cv, inp, "", x + cw - 12, fy, 28, { icon = "delete", align_right = true, w = 34 })
        if open then action = { "open", g } end
        if del then action = { "del", g } end
    end
    cv:done()
    if action and action[1] == "open" then
        flush_pending()
        S.op({ k = "load", d = P.pack(action[2].px) })
        view = "board"
        show("Opened on the board")
    elseif action and action[1] == "del" then
        pcall(store.del, action[2].key)
        load_gallery()
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(20)
    S.on_init(ctx)
    local has_demo, demo = pcall(require, "lib.demo")
    if has_demo and type(demo) == "table" then demo.install(S, U, active) end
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
    flush_wait = flush_wait - dt
    if flush_wait <= 0 then
        flush_wait = FLUSH_S
        flush_pending()
    end
    S.tick(dt)
end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    if view == "gallery" then
        draw_gallery(ui, w, h)
        return
    end
    local wide = w >= 640
    local ch = math.max(360, math.floor(h - 24))
    local cv = ui.canvas(ch, { bare = true })
    local inp = cv:input()
    local W = inp.w
    local now = net.server_time()

    if wide then
        local side = 220
        local size = math.min(W - side - 32, ch - 16)
        local bx = math.floor((W - side - 32 - size) * 0.5)
        draw_board(cv, inp, bx + 6, 8, size - 12, ui)
        local sx = W - side
        cv:text(sx, 6, "Pixel Board", "medium", "text", "left", side)
        local y = 40
        y = y + draw_palette(cv, inp, sx, y, side, 5) + 6
        y = y + draw_tools(cv, inp, sx, y, side, true) + 6
        y = y + draw_actions(cv, inp, sx, y, side) + 8
        draw_people(cv, sx, y, side)
        if note and now - note_t < 2500 then
            cv:text(sx, y + 28, note, "mini", "accent", "left", side)
            ui.wake_in(2600 - (now - note_t))
        end
    else
        local y = 0
        local th = draw_tools(cv, inp, 0, y, W, false)
        y = y + th + 4
        y = y + draw_palette(cv, inp, 0, y, W, 8) + 6
        local size = math.max(160, math.min(W - 12, ch - y - 140))
        draw_board(cv, inp, math.floor((W - size) * 0.5) + 6, y + 6, size - 12, ui)
        y = y + size + 10
        local half = math.floor((W - 16) / 3)
        local _, u = K.pill(cv, inp, "Undo", 0, y, 34, { icon = "back", w = half, disabled = #undo == 0 })
        if u then do_undo() end
        local _, sv = K.pill(cv, inp, "Save", half + 8, y, 34, { icon = "check", w = half })
        if sv then save_drawing() end
        local _, g = K.pill(cv, inp, "Drawings", 2 * (half + 8), y, 34, { w = W - 2 * (half + 8) })
        if g then
            view = "gallery"
            load_gallery()
        end
        y = y + 42
        if confirm_clear then
            local hw = math.floor((W - 8) / 2)
            local _, no = K.pill(cv, inp, "Keep", 0, y, 34, { w = hw })
            local _, yes = K.pill(cv, inp, "Clear all", hw + 8, y, 34, { danger = true, w = W - hw - 8 })
            if no then confirm_clear = false end
            if yes then
                confirm_clear = false
                flush_pending()
                S.op({ k = "clear" })
            end
        else
            local _, c = K.pill(cv, inp, "Clear board", 0, y, 34, { icon = "delete", w = W })
            if c then confirm_clear = true end
        end
        y = y + 44
        draw_people(cv, 0, y, W)
        if note and now - note_t < 2500 then
            cv:text(W, y + 4, note, "mini", "accent", "right", W * 0.5)
            ui.wake_in(2600 - (now - note_t))
        end
    end
    cv:done()
    if next(active) then ui.wake_in(500) end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local ts = math.floor(h - 8) // N * N
    local grid = grid_of(S.doc.px)
    if ts >= N then
        local ty = math.floor((h - ts) * 0.5)
        cv:rect(4, ty, ts, ts, K.dark and { 44, 46, 54 } or { 244, 244, 246 }, 3)
        draw_cells(cv, 4, ty, ts // N, function(i) return grid[i] end, 1)
    else
        ts = math.floor(h - 8) // 16 * 16
        if ts >= 16 then
            local ty = math.floor((h - ts) * 0.5)
            local cs = ts // 16
            cv:rect(4, ty, ts, ts, K.dark and { 44, 46, 54 } or { 244, 244, 246 }, 3)
            draw_cells(cv, 4, ty, cs, function(i) return sample_2x2(grid, (i % N) // 2, (i // N) // 2) end, 2)
        end
    end
    cv:text(ts + 16, h * 0.5 - 9, "Pixel Board", "small", "text", "left", inp.w - ts - 24)
    cv:done()
end

function on_leave()
    end_stroke()
    S.flush_save()
end
