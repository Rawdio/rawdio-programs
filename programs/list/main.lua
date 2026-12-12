-- Shared List: one checklist everyone here edits: groceries, packing, chores, a to-do.
--
-- Add items, tick them off, tap an item to change its text, and say "I'll do it" so others
-- know it is taken. Done items sink to the bottom; Clear done removes them. The list is kept
-- between sessions (the newest copy anyone brings wins).

local U = require("lib.util")
local K = require("lib.kit")
local S = require("lib.shared")

local MAX_ITEMS = 40
local TEXT_BYTES = 80
local TITLE_BYTES = 48

---------------------------------------------------------------------------------------------
-- Document: { title, items = { { id, text, done, by, claim } } } in the order added

local function find(doc, id)
    for i, it in ipairs(doc.items) do
        if it.id == id then return it, i end
    end
    return nil
end

local function apply(doc, op, from)
    if type(op) ~= "table" then return false end
    local k = op.k
    if k == "add" then
        local id = U.int(op.id, 1, 1 << 52)
        local text = U.clean(op.text, TEXT_BYTES)
        if not id or text == "" or find(doc, id) or #doc.items >= MAX_ITEMS then return false end
        doc.items[#doc.items + 1] = { id = id, text = text, done = false, by = from, claim = 0 }
        return true
    elseif k == "title" then
        local t = U.clean(op.text, TITLE_BYTES)
        if t == "" or t == doc.title then return false end
        doc.title = t
        return true
    elseif k == "clear_done" then
        local keep = {}
        for _, it in ipairs(doc.items) do if not it.done then keep[#keep + 1] = it end end
        if #keep == #doc.items then return false end
        doc.items = keep
        return true
    end
    local it, idx = find(doc, op.id)
    if not it then return false end
    if k == "done" then
        local v = op.v == true
        if it.done == v then return false end
        it.done = v
        return true
    elseif k == "edit" then
        local text = U.clean(op.text, TEXT_BYTES)
        if text == "" or text == it.text then return false end
        it.text = text
        return true
    elseif k == "claim" then
        -- take it, or let go of your own claim
        if op.v == true then
            if it.claim == from then return false end
            it.claim = from
        else
            if it.claim ~= from then return false end
            it.claim = 0
        end
        return true
    elseif k == "del" then
        table.remove(doc.items, idx)
        return true
    end
    return false
end

local function check(d)
    local out = { title = U.str(d.title, TITLE_BYTES, "Our list"), items = {} }
    if out.title == "" then out.title = "Our list" end
    if type(d.items) ~= "table" then return out end
    local seen = {}
    for _, it in ipairs(d.items) do
        if #out.items >= MAX_ITEMS then break end
        if type(it) == "table" then
            local id = U.int(it.id, 1, 1 << 52)
            local text = U.str(it.text, TEXT_BYTES)
            if id and not seen[id] and text ~= "" then
                seen[id] = true
                out.items[#out.items + 1] = { id = id, text = text, done = U.bool(it.done),
                    by = U.int_or(it.by, 0, 1 << 52, 0), claim = U.int_or(it.claim, 0, 1 << 52, 0) }
            end
        end
    end
    return out
end

S.setup({
    empty = function() return { title = "Our list", items = {} } end,
    apply = apply,
    check = check,
    store_key = "list",
})

---------------------------------------------------------------------------------------------
-- Local state

local new_text = ""
local editing = nil     -- { id, text }
local title_edit = nil  -- text while renaming
local hide_done = false
local seq = 0

local function add_item()
    local text = U.clean(new_text, TEXT_BYTES)
    if text == "" then return end
    if #S.doc.items >= MAX_ITEMS then return end
    seq = seq + 1
    S.op({ k = "add", id = net.server_time() * 16 + seq % 16, text = text })
    new_text = ""
end

local function ordered()
    local todo, done = {}, {}
    for _, it in ipairs(S.doc.items) do
        if it.done then done[#done + 1] = it else todo[#todo + 1] = it end
    end
    return todo, done
end

---------------------------------------------------------------------------------------------
-- Drawing

local ROW = 52

local function draw_items(ui, list, now)
    if #list == 0 then return end
    local vp = ui.viewport()
    local cv, inp = K.block(ui, #list * (ROW + 6))
    local W = inp.w
    local first = math.max(1, math.floor((vp.scroll_y - inp.y) / (ROW + 6)))
    local last = math.min(#list, math.ceil((vp.scroll_y - inp.y + vp.h) / (ROW + 6)) + 1)
    local act = nil
    for i = first, last do
        local it = list[i]
        local y = (i - 1) * (ROW + 6)
        local hov = U.hovered(inp, 0, y, W, ROW)
        K.card(cv, 0, y, W, ROW, { r = 12, hover = hov })
        -- the tick
        local cx, cy = 26, y + ROW * 0.5
        local on_box = U.inside(inp, 4, y, 46, ROW)
        if it.done then
            cv:circle(cx, cy, 11, "success")
            cv:icon("check", cx - 8, cy - 8, 16, "white")
        else
            cv:circle(cx, cy, 11, on_box and inp.pointer == "mouse" and "accent" or K.line)
            cv:circle(cx, cy, 9.5, hov and K.card_hover or K.panel)
        end
        if on_box and inp.mouse_clicked then act = { k = "done", id = it.id, v = not it.done } end
        -- right side: claim, delete
        local rx = W - 14
        local del_hit = false
        if hov or inp.pointer == "touch" then
            del_hit = K.icon_button(cv, inp, "close", rx - 6, cy, { size = 16 })
            if del_hit then act = { k = "del", id = it.id } end
            rx = rx - 34
        end
        local claim_w = 0
        if it.claim ~= 0 then
            local mine = it.claim == net.me()
            local label = mine and "You" or U.name(it.claim)
            local tw = math.min(cv:measure(label, "tiny"), 90)
            claim_w = tw + 36
            local bx = rx - claim_w
            local hit = U.inside(inp, bx, cy - 13, claim_w, 26)
            cv:rect(bx, cy - 13, claim_w, 26, mine and "accent_soft" or K.well, 13)
            K.avatar(cv, bx + 13, cy, 9, it.claim, U.name(it.claim))
            cv:text(bx + 27, cy - 7, label, "tiny", mine and "accent" or "dim", "left", tw)
            if mine and hit and inp.mouse_clicked then act = { k = "claim", id = it.id, v = false } end
        elseif not it.done and (hov or inp.pointer == "touch") then
            local w, hit = K.pill(cv, inp, "I'll do it", rx, cy - 13, 26, { align_right = true, size = "tiny" })
            claim_w = w
            if hit then act = { k = "claim", id = it.id, v = true } end
        end
        -- the text (tap to edit)
        local tx = 50
        local tw = rx - claim_w - tx - 10
        if editing and editing.id == it.id then
            -- drawn as a textbox below the block
        else
            local col = it.done and "muted" or "text"
            local drawn = cv:text(tx, y + (ROW - 18) * 0.5, it.text, "small", col, "left", tw) or 0
            if it.done then cv:line(tx, cy + 1, tx + math.min(drawn, tw), cy + 1, 1, K.T.muted) end
            if not act and U.clicked(inp, tx, y, tw, ROW) and not it.done then
                editing = { id = it.id, text = it.text }
            end
        end
    end
    cv:done()
    if act then S.op(act) end
end

local function draw_edit(ui)
    if not editing then return end
    local it = nil
    for _, x in ipairs(S.doc.items) do if x.id == editing.id then it = x end end
    if not it then
        editing = nil
        return
    end
    K.section(ui, "Change item")
    ui.row(36, { -1, 84, 84 })
    local v, enter = ui.textbox("edit", editing.text, "Item")
    editing.text = U.cut(v, TEXT_BYTES)
    local cancel = ui.button("Cancel")
    if ui.button("Save", { primary = true }) or enter then
        S.op({ k = "edit", id = editing.id, text = editing.text })
        editing = nil
    elseif cancel then
        editing = nil
    end
end

---------------------------------------------------------------------------------------------
-- Callbacks

function on_init(ctx)
    app.set_tick_hz(5)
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
function on_tick(dt) S.tick(dt) end

function on_ui(ui, w, h)
    K.begin_frame(ui)
    local now = net.server_time()
    local d = S.doc
    local todo, done = ordered()
    local total = #todo + #done
    local sub = total == 0 and "Add the first item below"
        or (#done .. " of " .. total .. " done" .. (#todo > 0 and "" or " · all done!"))

    if title_edit then
        K.section(ui, "Rename the list")
        ui.row(36, { -1, 84, 84 })
        local v, enter = ui.textbox("title", title_edit, "List name")
        title_edit = U.cut(v, TITLE_BYTES)
        local cancel = ui.button("Cancel")
        if ui.button("Save", { primary = true }) or enter then
            S.op({ k = "title", text = title_edit })
            title_edit = nil
        elseif cancel then
            title_edit = nil
        end
    else
        K.header(ui, "check", d.title, sub, function(cv, inp, rx)
            if K.icon_button(cv, inp, "edit", rx - 18, 32, { size = 18 }) then title_edit = d.title end
            return rx - 44
        end)
    end
    if total > 0 then
        local cv, inp = K.block(ui, 14)
        cv:rect(0, 4, inp.w, 6, K.well, 3)
        if #done > 0 then cv:rect(0, 4, math.max(6, inp.w * #done / total), 6, "success", 3) end
        cv:done()
    end
    ui.spacer(6)

    ui.row(38, { -1, 90 })
    local v, enter = ui.textbox("new", new_text, total >= MAX_ITEMS and "The list is full (40 items)" or "Add an item…")
    new_text = U.cut(v, TEXT_BYTES)
    if ui.button("Add", { primary = true, disabled = U.clean(new_text, TEXT_BYTES) == "" }) or enter then add_item() end
    ui.spacer(6)

    draw_edit(ui)
    if total == 0 then
        K.empty(ui, "check", "Nothing on the list", "Everyone here sees the same list, and it is kept for next time.")
        return
    end
    draw_items(ui, todo, now)
    if #done > 0 then
        K.section(ui, "Done · " .. #done)
        local cv, inp = K.block(ui, 40)
        local bw, hd = K.pill(cv, inp, hide_done and "Show" or "Hide", 0, 4, 30, {})
        if hd then hide_done = not hide_done end
        local _, cd = K.pill(cv, inp, "Clear done", bw + 8, 4, 30, { icon = "delete" })
        if cd then S.op({ k = "clear_done" }) end
        cv:done()
        if not hide_done then draw_items(ui, done, now) end
    end
end

function on_bar(ui, w, h)
    K.begin_frame(ui)
    local cv = ui.canvas(h, { bare = true })
    local inp = cv:input()
    local todo, done = ordered()
    cv:icon("check", 6, h * 0.5 - 10, 20, "success")
    cv:text(34, h * 0.5 - 9, S.doc.title, "small", "text", "left", inp.w - 140)
    cv:text(inp.w - 8, h * 0.5 - 8, #done .. " / " .. (#todo + #done), "mini", "dim", "right")
    cv:done()
end

function on_leave() S.flush_save() end
