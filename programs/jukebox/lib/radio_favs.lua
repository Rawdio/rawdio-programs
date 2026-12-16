-- Radio favorites: this person's starred stations (kept on the device) and the group's shelf
-- (what everyone in the listening group starred, merged).
--
-- Personal: up to 96 stations in store keys rf1..rf8, 12 to a key (a store value holds at
-- most 4 KiB). A station keeps its key until it is unstarred, so a change writes one key.
--
-- Group shelf: each member sends its 12 newest favorites to the session when they change or
-- when it joins a group ({ op = "rfav", g, v, part, of, l, ask }); members of the same group
-- keep them per sender and merge them, most-starred first. "ask" makes the others in that
-- group send theirs to the asker. Everything received is checked like directory data, and
-- the shelf carries stream URLs, so it plays with the directory down.

local A = require("lib.app")
local G = require("lib.groups")
local R = require("lib.radio")
local U = require("lib.util")

local F = {}

F.MAX = 96
local SHARDS, PER_SHARD = 8, 12
local SHARE_N = 12
local FRAME_BUDGET = 700

local shards = {}     -- [1..8] -> list of { st, at }
local by_id = {}      -- id -> { shard, entry }
local seq = 0         -- "at" counter: newest has the largest
local list_cache = nil

local peers = {}      -- sender -> { g, v, list }
local incoming = {}   -- sender -> { g, v, of, parts }
local sent_gid = nil  -- the group our favorites were last sent for
local sent_v = 0
local dirty_share = false

---------------------------------------------------------------------------------------------
-- Personal

local function save_shard(i)
    if not store then return end
    local out = {}
    for _, e in ipairs(shards[i]) do
        out[#out + 1] = { id = e.st.id, n = e.st.n, u = e.st.u, cc = e.st.cc, tg = e.st.tg, br = e.st.br, at = e.at }
    end
    -- a long URL could push 12 past 4 KiB: drop the oldest of this key until it fits
    while #out > 0 do
        local ok, s = pcall(json.encode, out)
        if ok and #s <= 3900 then break end
        table.remove(out)
    end
    if #out == 0 then
        pcall(store.del, "rf" .. i)
    else
        pcall(store.set, "rf" .. i, out)
    end
end

function F.load()
    shards, by_id, seq, list_cache = {}, {}, 0, nil
    for i = 1, SHARDS do
        shards[i] = {}
        local ok, raw = false, nil
        if store then ok, raw = pcall(store.get, "rf" .. i) end
        if ok and type(raw) == "table" then
            for _, r in ipairs(raw) do
                local st = R.clean_station(r)
                if st and not by_id[st.id] and #shards[i] < PER_SHARD then
                    local at = math.type(r.at) == "integer" and r.at or 0
                    local e = { st = st, at = at }
                    shards[i][#shards[i] + 1] = e
                    by_id[st.id] = { shard = i, entry = e }
                    if at > seq then seq = at end
                end
            end
        end
    end
end

-- Newest first.
function F.list()
    if list_cache then return list_cache end
    local all = {}
    for i = 1, SHARDS do
        for _, e in ipairs(shards[i] or {}) do all[#all + 1] = e end
    end
    table.sort(all, function(a, b) return a.at > b.at end)
    local out = {}
    for k, e in ipairs(all) do out[k] = e.st end
    list_cache = out
    return out
end

function F.has(id)
    return id ~= nil and by_id[id] ~= nil
end

-- Star / unstar; returns the new state (or nil and a note when full).
function F.toggle(st)
    st = R.clean_station(st)
    if not st then return nil end
    local cur = by_id[st.id]
    if cur then
        local sh = shards[cur.shard]
        for k, e in ipairs(sh) do
            if e == cur.entry then table.remove(sh, k) break end
        end
        by_id[st.id] = nil
        list_cache = nil
        save_shard(cur.shard)
        dirty_share = true
        return false
    end
    local slot = nil
    for i = 1, SHARDS do
        if #shards[i] < PER_SHARD then slot = i break end
    end
    if not slot then return nil, "Favorites are full (" .. F.MAX .. "). Unstar one to add another." end
    seq = seq + 1
    local e = { st = st, at = seq }
    shards[slot][#shards[slot] + 1] = e
    by_id[st.id] = { shard = slot, entry = e }
    list_cache = nil
    save_shard(slot)
    dirty_share = true
    return true
end

---------------------------------------------------------------------------------------------
-- Group shelf

local function frames(gid, v, ask)
    local mine = F.list()
    local out, cur, size = {}, {}, 120
    for i = 1, math.min(SHARE_N, #mine) do
        local s = mine[i]
        local c = { id = s.id, n = s.n, u = s.u, cc = s.cc, tg = s.tg }
        local n = #json.encode(c) + 1
        if #cur > 0 and size + n > FRAME_BUDGET then
            out[#out + 1] = cur
            cur, size = {}, 120
        end
        cur[#cur + 1] = c
        size = size + n
    end
    if #cur > 0 or #out == 0 then out[#out + 1] = cur end
    local msgs = {}
    for i, l in ipairs(out) do
        msgs[i] = { op = "rfav", g = gid, v = v, part = i, of = #out, l = l, ask = ask or nil }
    end
    return msgs
end

local function send_mine(to, ask)
    local gid = A.my_gid
    if not gid then return end
    for _, m in ipairs(frames(gid, sent_v, ask)) do G.enqueue_send(to, m) end
end

-- on_tick: sends ours after a change or a group change.
function F.tick()
    local gid = A.my_gid
    if gid ~= sent_gid then
        sent_gid = gid
        sent_v = (sent_v + 1) % 1000000
        dirty_share = false
        if gid then send_mine(nil, true) end
    elseif dirty_share and gid then
        dirty_share = false
        sent_v = (sent_v + 1) % 1000000
        send_mine(nil, false)
    end
end

function F.on_net(sender, msg)
    if sender == net.me() then return end
    local g = A.my_group()
    if not g or msg.g ~= g.id or not G.is_member(g, sender) then return end
    local v = math.type(msg.v) == "integer" and msg.v or 0
    local part = math.type(msg.part) == "integer" and msg.part or 0
    local of = math.type(msg.of) == "integer" and msg.of or 0
    if of < 1 or of > 6 or part < 1 or part > of then return end
    local inc = incoming[sender]
    if not inc or inc.v ~= v or inc.g ~= msg.g or inc.of ~= of then
        inc = { g = msg.g, v = v, of = of, parts = {}, n = 0 }
        incoming[sender] = inc
    end
    if not inc.parts[part] then
        local l = {}
        if type(msg.l) == "table" then
            for _, raw in ipairs(msg.l) do
                local st = R.clean_station(raw)
                if st then l[#l + 1] = st end
                if #l >= SHARE_N then break end
            end
        end
        inc.parts[part] = l
        inc.n = inc.n + 1
    end
    if inc.n == inc.of then
        local all = {}
        for i = 1, inc.of do
            for _, st in ipairs(inc.parts[i]) do
                if #all < SHARE_N then all[#all + 1] = st end
            end
        end
        peers[sender] = { g = inc.g, v = v, list = all }
        incoming[sender] = nil
    end
    -- someone new in our group: they get ours
    if msg.ask and part == 1 then send_mine(sender, false) end
end

function F.on_peer_leave(peer_id)
    peers[peer_id] = nil
    incoming[peer_id] = nil
end

-- The group's favorites: { st, n = how many starred it, names = { … } }, most-starred first,
-- at most 24; empty outside a group or when only we starred things.
function F.shelf()
    local g = A.my_group()
    if not g then return {} end
    local acc, order = {}, {}
    local function add(st, who, rank)
        local a = acc[st.id]
        if not a then
            a = { st = st, n = 0, names = {}, rank = rank }
            acc[st.id] = a
            order[#order + 1] = a
        end
        a.n = a.n + 1
        if #a.names < 3 then a.names[#a.names + 1] = who end
        if rank < a.rank then a.rank = rank end
    end
    local others = 0
    for sender, p in pairs(peers) do
        if p.g == g.id and G.is_member(g, sender) and #p.list > 0 then
            others = others + 1
            local who = A.peer_name(sender)
            for i, st in ipairs(p.list) do add(st, who, i) end
        end
    end
    if others == 0 then return {} end
    local mine = F.list()
    for i = 1, math.min(SHARE_N, #mine) do add(mine[i], "You", i) end
    table.sort(order, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.st.n < b.st.n
    end)
    local out = {}
    for i = 1, math.min(24, #order) do out[i] = order[i] end
    return out
end

-- Test hook: our own list, newest first, without touching the store (screenshot fixture).
function F._set_mine(list)
    shards, by_id, seq, list_cache = {}, {}, 0, nil
    for i = 1, SHARDS do shards[i] = {} end
    for k = #list, 1, -1 do
        local st = R.clean_station(list[k])
        if st then
            seq = seq + 1
            local slot = (seq - 1) // PER_SHARD + 1
            local e = { st = st, at = seq }
            shards[slot][#shards[slot] + 1] = e
            by_id[st.id] = { shard = slot, entry = e }
        end
    end
end

-- Test hook: a peer's shared list (screenshot fixture).
function F._set_peer(sender, gid, list)
    peers[sender] = { g = gid, v = 0, list = list }
end

return F
