-- Tables: several two-seat games at once in one shared document, so nobody has to wait for
-- a game to end to play.
--
--   local T = require("lib.tables").wrap({
--       new = function() return game end,          -- a fresh game, with seats = { 0, 0 }
--       apply = function(game, op, from) end,      -- the game's own ops, on one table
--       check = function(d) return game end,       -- a game from the network, cleaned
--       max = 4,                                   -- tables at most
--       fit = function(game, n) end,               -- optional: trim a game's history to
--                                                  -- its share when n tables are open
--       in_play = function(game) end,              -- optional: a game going on, whose
--   })                                             -- seats are held for players who leave
--   S.setup({ empty = T.new_doc, apply = T.apply, check = T.check })
--
-- The document is { tables = { game, … }, next = id }; every game gets an id. A game op
-- names its table: { k = …, t = id }. T.apply adds:
--   { k = "open", s = seat }  a new table with the sender in that seat
--   { k = "free", id = … }    the game's own "free" op, on whichever table that member sits
-- A member sits at one table at a time. A table nobody sits at goes away (one always stays).
-- A document from before tables (one game, no list) becomes table 1.
--
-- T.view(doc) is the table this member looks at; T.strip(ui, …) draws the list of tables.
--
-- Held seats: leaving the program (the app suspends it when another program is opened, or the
-- link drops) must not cost anyone a game. A player who leaves a game going on (in_play) keeps
-- the seat and carries on where they were on coming back; T.away_s(id) says for how long they
-- have been gone, and after T.HOLD_S seconds the game offers their opponent a "claim" op (the
-- game's own). Seats at a table with no game going on are freed at once. Call T.tick(dt, doc)
-- from on_tick, and T.free_absent(S) from on_peer_leave and on_host_change.

local U = require("lib.util")
local K = require("lib.kit")

local M = {}

function M.wrap(cfg)
    local T = {}
    local max = cfg.max or 4
    T.HOLD_S = cfg.hold_s or 120

    local away = {}   -- [seated member who is not in the program] = clock_s they were first missed
    local clock_s = 0

    function T.present(id)
        if id == net.me() then return true end
        for _, p in ipairs(net.peers()) do if p == id then return true end end
        return false
    end

    -- Seconds a seated player has been out of the program, or nil while they are in it.
    function T.away_s(id)
        local t = away[id]
        return t and clock_s - t or nil
    end

    function T.tick(dt, doc)
        clock_s = clock_s + dt
        local now = {}
        for _, g in ipairs(doc.tables) do
            for s = 1, 2 do
                local id = g.seats[s]
                if id > 0 and not T.present(id) then now[id] = away[id] or clock_s end
            end
        end
        away = now
    end

    -- Host: free the seats of members who left, except in a game going on (held for them).
    function T.free_absent(S)
        if not net.is_host() then return end
        local ids = {}
        for _, g in ipairs(S.doc.tables) do
            if not (cfg.in_play and cfg.in_play(g)) then
                for s = 1, 2 do
                    local id = g.seats[s]
                    if id > 0 and not T.present(id) then ids[#ids + 1] = id end
                end
            end
        end
        for _, id in ipairs(ids) do S.op({ k = "free", id = id }) end
    end

    function T.new_doc()
        local g = cfg.new()
        g.id = 1
        return { tables = { g }, next = 2 }
    end

    function T.find(doc, id)
        for i, g in ipairs(doc.tables) do
            if g.id == id then return g, i end
        end
        return nil
    end

    -- The table and seat where who sits, or nil.
    function T.seat(doc, who)
        for _, g in ipairs(doc.tables) do
            if g.seats[1] == who then return g, 1 end
            if g.seats[2] == who then return g, 2 end
        end
        return nil
    end

    local function tidy(doc)
        for i = #doc.tables, 1, -1 do
            local g = doc.tables[i]
            if #doc.tables > 1 and g.seats[1] <= 0 and g.seats[2] <= 0 then table.remove(doc.tables, i) end
        end
        if cfg.fit then
            for _, g in ipairs(doc.tables) do cfg.fit(g, #doc.tables) end
        end
    end

    function T.apply(doc, op, from)
        if type(op) ~= "table" then return false end
        if op.k == "open" then
            local s = U.int(op.s, 1, 2)
            if not s or T.seat(doc, from) or #doc.tables >= max then return false end
            local g = cfg.new()
            g.id = doc.next
            doc.next = doc.next + 1
            g.seats[s] = from
            doc.tables[#doc.tables + 1] = g
            tidy(doc)
            return true
        elseif op.k == "free" then
            local id = U.int(op.id, 1, 1 << 52)
            local g = id and T.seat(doc, id)
            if not g or not cfg.apply(g, op, from) then return false end
            tidy(doc)
            return true
        end
        local g = T.find(doc, op.t)
        if not g then return false end
        if op.k == "sit" and T.seat(doc, from) then return false end
        if not cfg.apply(g, op, from) then return false end
        tidy(doc)
        return true
    end

    function T.check(d)
        local out = { tables = {}, next = 2 }
        local list = d.tables
        local old = type(list) ~= "table"
        if old then list = { d } end
        local ids, seated = {}, {}
        for i = 1, math.min(#list, max) do
            local raw = list[i]
            if type(raw) == "table" then
                local id = old and 1 or U.int(raw.id, 1, 1 << 30)
                if id and not ids[id] then
                    local g = cfg.check(raw)
                    for s = 1, 2 do
                        local who = g.seats[s]
                        if who > 0 then
                            if seated[who] then g.seats[s] = 0 else seated[who] = true end
                        end
                    end
                    g.id = id
                    ids[id] = true
                    out.tables[#out.tables + 1] = g
                    if id >= out.next then out.next = id + 1 end
                end
            end
        end
        if not old then out.next = math.max(out.next, U.int_or(d.next, 2, 1 << 30, 2)) end
        if #out.tables == 0 then
            local g = cfg.new()
            g.id = out.next
            out.next = out.next + 1
            out.tables[1] = g
        end
        tidy(out)
        return out
    end

    -- Which table this member looks at: the one they picked while it lasts, else where they
    -- sit (and they are taken there when they sit down), else a game going on, else the first.
    local picked, my_last = nil, nil
    function T.view(doc)
        local mine = T.seat(doc, net.me())
        local mid = mine and mine.id or nil
        if mid ~= my_last then
            my_last = mid
            if mid then picked = mid end
        end
        local g = picked and T.find(doc, picked)
        if g then return g end
        picked = nil
        if mine then return mine end
        for _, t in ipairs(doc.tables) do
            if t.seats[1] ~= 0 and t.seats[2] ~= 0 then return t end
        end
        return doc.tables[1]
    end

    function T.pick(id) picked = id end
    function T.full(doc) return #doc.tables >= max end

    -- The list of tables, as pills, with "Start your own game" when this member sits nowhere.
    -- names(id) gives a seat's name (0 an open seat, -1 the computer). Shown when there is
    -- more than one table, or when the one in view is taken and this member could start one.
    local strip_h = 44
    function T.strip(ui, doc, names, S)
        local view = T.view(doc)
        local mine = T.seat(doc, net.me())
        local taken = view.seats[1] ~= 0 and view.seats[2] ~= 0
        local can_open = not mine and #doc.tables < max
        if #doc.tables <= 1 and not (taken and can_open) then return end
        local cv, inp = K.block(ui, strip_h)
        local W = inp.w
        local x, y = 0, 4
        local h = 32
        local function place(w)
            if x > 0 and x + w > W then
                x = 0
                y = y + h + 8
            end
            local px = x
            x = x + w + 8
            return px
        end
        local function short(id)
            local n = names(id)
            return U.cut(n:match("^%S+") or n, 12)
        end
        if #doc.tables > 1 then
            for i, g in ipairs(doc.tables) do
                local a, b = short(g.seats[1]), short(g.seats[2])
                local label = i .. "  " .. a .. " – " .. b
                if g == mine then label = i .. "  You – " .. (g.seats[1] == net.me() and b or a) end
                local w = math.min(W, cv:measure(label, "mini") + 36)
                local px = place(w)
                local _, hit = K.pill(cv, inp, label, px, y, h, { active = g == view, w = w })
                if hit then T.pick(g.id) end
            end
        end
        if can_open then
            local label = taken and "Start your own game" or "New table"
            local w = cv:measure(label, "mini") + 58
            local px = place(w)
            local _, hit = K.pill(cv, inp, label, px, y, h, { icon = "add", primary = taken, w = w })
            if hit then S.op({ k = "open", s = 1 }) end
        end
        cv:done()
        local want = y + h + 8
        if want ~= strip_h then
            strip_h = want
            ui.request_frame()
        end
    end

    return T
end

return M
