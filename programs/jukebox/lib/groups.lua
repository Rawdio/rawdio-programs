-- Multi-group listening directory (Layer 1, in the 4 KiB server snapshot) and per-group
-- peer sync (Layer 2, authoritative at each group's host).
--
-- Privacy model:
--   - The global directory snapshot holds ONLY group names, member IDs, now-playing previews,
--     and public server hostnames (ZERO Subsonic tokens, salts, or passwords).
--   - Subsonic credentials (srcs) travel ONLY via net.send_to(member_id, ...) to peers who are
--     verified members of that group.

local U = require("lib.util")
local sub = require("lib.subsonic")

local G = {}

G.MAX_GROUPS = 12
G.DIR_SNAP_BUDGET = 3500
G.QUEUE_FRAME_BUDGET = 760
G.OUTBOX_MAX = 64

-- Layer 1: Community directory (maintained by net.host_id() via CAS snapshot).
G.dir = { ver = 2, v = 0, by = 0, next_gid = 1, groups = {} }
G.snap_rev = 0
G.dir_hosting = false
G.snap_dirty = false
G.snap_inflight = nil
G.dir_local_dirty = false -- local G.dir changed while non-host (e.g. previous host left before on_host_change)

-- Peer display names cached from room.members() and on_peer_join().
G.peer_names = {}

-- Paced outbound messages when net.send / net.send_to hits "rate".
G.outbox = {}

-- Per-peer debounce for full group onboarding sync (peer_id -> server_time_ms).
local last_synced = {}

-- Hook installed by app.lua: called whenever G.dir changes.
G.on_dir_changed = nil
-- Hook installed by app.lua: called after net.host_id() changes.
G.on_host_changed = nil

---------------------------------------------------------------------------------------------
-- Peer names & helpers

local function now_ms()
    return (net and net.server_time) and net.server_time() or 0
end

local function is_peer_online(uid)
    for _, p in ipairs(net.peers()) do
        if p == uid then return true end
    end
    return false
end

function G.refresh_names()
    if room and room.members then
        local ok, members = pcall(room.members)
        if ok and type(members) == "table" then
            for _, m in ipairs(members) do
                if type(m) == "table" and math.type(m.id) == "integer" and
                   type(m.name) == "string" and m.name ~= "" then
                    G.peer_names[m.id] = U.cut(m.name, 32)
                end
            end
        end
    end
end

function G.on_peer_join(peer)
    if type(peer) == "table" and math.type(peer.id) == "integer" and
       type(peer.name) == "string" and peer.name ~= "" then
        G.peer_names[peer.id] = U.cut(peer.name, 32)
    end
    G.refresh_names()
    if net.is_host() and G.dir_hosting and G.snap_dirty then
        G.publish_dir()
    end
end

function G.peer_name(id)
    if math.type(id) ~= "integer" then return "Listener" end
    local n = G.peer_names[id]
    if n and n ~= "" then return n end
    G.refresh_names()
    n = G.peer_names[id]
    if n and n ~= "" then return n end
    if net and net.me and id == net.me() then return "You" end
    return "Listener #" .. tostring(id)
end

function G.default_group_name(uid)
    local n = G.peer_name(uid)
    if n == "" or n == "You" then return "Listening Group" end
    return U.cut(n .. "'s Group", 36)
end

---------------------------------------------------------------------------------------------
-- Outbound pacing queue

local function drop_stale_broadcasts(gid, drop_queue)
    for i = #G.outbox, 1, -1 do
        local item = G.outbox[i]
        if item.to == nil and item.msg and item.msg.g == gid then
            if item.msg.op == "g_sync" or (drop_queue and item.msg.op == "g_queue") then
                table.remove(G.outbox, i)
            end
        end
    end
end

function G.enqueue_send(peer_id, msg)
    if #G.outbox == 0 then
        local ok, err
        if peer_id then
            ok, err = net.send_to(peer_id, msg)
        else
            ok, err = net.send(msg)
        end
        if ok or err ~= "rate" then return ok, err end
    end
    if #G.outbox >= G.OUTBOX_MAX then return false, "rate" end
    G.outbox[#G.outbox + 1] = { to = peer_id, msg = msg }
    return true
end

function G.flush_sends()
    local sent = 0
    while #G.outbox > 0 and sent < 6 do
        local item = G.outbox[1]
        if item.to and not is_peer_online(item.to) then
            table.remove(G.outbox, 1)
        else
            local ok, err
            if item.to then
                ok, err = net.send_to(item.to, item.msg)
            else
                ok, err = net.send(item.msg)
            end
            if ok then
                table.remove(G.outbox, 1)
                sent = sent + 1
            elseif err == "rate" then
                break
            else
                -- permanent failure (e.g. peer gone): drop frame
                table.remove(G.outbox, 1)
            end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Directory validation & queries

local function clean_libs_pub(libs)
    local out = {}
    if type(libs) ~= "table" then return out end
    local seen = {}
    for _, l in ipairs(libs) do
        if type(l) == "table" and type(l.host) == "string" and l.host ~= "" then
            local host = U.cut(l.host, 80)
            local owner = math.type(l.owner) == "integer" and l.owner or 0
            local oname = type(l.owner_name) == "string" and U.cut(l.owner_name, 24) or ""
            local k = host:lower() .. ":" .. tostring(owner)
            if not seen[k] then
                seen[k] = true
                out[#out + 1] = { host = host, owner = owner, owner_name = oname }
            end
        end
        if #out >= 4 then break end
    end
    return out
end

function G.public_libs_of(srcs)
    local out = {}
    if type(srcs) ~= "table" then return out end
    for _, s in ipairs(srcs) do
        if sub.valid_src(s) then
            local own = math.type(s.own) == "integer" and s.own or 0
            local oname = (type(s.on) == "string" and s.on ~= "") and s.on or (own > 0 and G.peer_name(own) or s.u)
            out[#out + 1] = {
                host = U.cut(U.host_of(s.b), 80),
                owner = own,
                owner_name = U.cut(oname, 24),
            }
        end
        if #out >= 4 then break end
    end
    return out
end

local function sane_group(raw)
    if type(raw) ~= "table" or type(raw.id) ~= "string" or raw.id == "" or #raw.id > 24 then return nil end
    if type(raw.members) ~= "table" then return nil end
    local members, seen = {}, {}
    for _, m in ipairs(raw.members) do
        if math.type(m) == "integer" and not seen[m] then
            seen[m] = true
            members[#members + 1] = m
        end
        if #members >= 32 then break end
    end
    if #members == 0 then return nil end
    local host = math.type(raw.host) == "integer" and seen[raw.host] and raw.host or members[1]
    return {
        id = raw.id,
        name = (type(raw.name) == "string" and raw.name ~= "") and U.cut(raw.name, 36) or G.default_group_name(host),
        host = host,
        open = raw.open ~= false,
        members = members,
        now_ti = type(raw.now_ti) == "string" and U.cut(raw.now_ti, 48) or "",
        now_ar = type(raw.now_ar) == "string" and U.cut(raw.now_ar, 32) or "",
        playing = raw.playing == true,
        libs = clean_libs_pub(raw.libs),
    }
end

function G.sane_dir(raw)
    local d = { ver = 2, v = 0, by = 0, next_gid = 1, groups = {} }
    if type(raw) ~= "table" or raw.ver ~= 2 then return d end
    d.v = math.type(raw.v) == "integer" and raw.v or 0
    d.by = math.type(raw.by) == "integer" and raw.by or 0
    d.next_gid = (math.type(raw.next_gid) == "integer" and raw.next_gid >= 1) and raw.next_gid or 1
    if type(raw.groups) == "table" then
        local seen_id = {}
        for _, rg in ipairs(raw.groups) do
            local g = sane_group(rg)
            if g and not seen_id[g.id] then
                seen_id[g.id] = true
                d.groups[#d.groups + 1] = g
                local num = tonumber(g.id:match("^g(%d+)$"))
                if num and num >= d.next_gid then d.next_gid = num + 1 end
            end
            if #d.groups >= G.MAX_GROUPS then break end
        end
    end
    return d
end

function G.find_group(gid)
    if not gid then return nil, nil end
    for i, g in ipairs(G.dir.groups) do
        if g.id == gid then return g, i end
    end
    return nil, nil
end

function G.group_of(uid)
    uid = uid or net.me()
    for i, g in ipairs(G.dir.groups) do
        for _, m in ipairs(g.members) do
            if m == uid then return g, i end
        end
    end
    return nil, nil
end

function G.is_member(g, uid)
    if not g or not uid then return false end
    for _, m in ipairs(g.members) do
        if m == uid then return true end
    end
    return false
end

function G.open_groups(exclude_gid)
    local out = {}
    for _, g in ipairs(G.dir.groups) do
        if g.open and g.id ~= exclude_gid then
            out[#out + 1] = g
        end
    end
    return out
end

---------------------------------------------------------------------------------------------
-- Directory snapshot publishing (net.host_id() only)

local function fit_dir_snapshot()
    local d = G.dir
    if #json.encode(d) <= G.DIR_SNAP_BUDGET then return end
    for _, g in ipairs(d.groups) do
        g.now_ar = ""
        for _, l in ipairs(g.libs) do l.owner_name = "" end
    end
    if #json.encode(d) <= G.DIR_SNAP_BUDGET then return end
    for _, g in ipairs(d.groups) do g.libs = {} end
    while #d.groups > 1 and #json.encode(d) > G.DIR_SNAP_BUDGET do
        d.groups[#d.groups] = nil
    end
end

function G.publish_dir()
    if not net.is_host() then return end
    G.snap_dirty = true
    if G.snap_inflight and now_ms() - G.snap_inflight < 1500 then return end
    fit_dir_snapshot()
    local ok, sent = pcall(net.set_snapshot, G.dir, G.snap_rev)
    if ok and sent then
        G.snap_dirty = false
        G.snap_inflight = now_ms()
    end
end

function G.on_dir_snapshot(data, rev)
    if net.is_host() and G.dir_hosting then
        G.snap_rev = rev
        G.snap_inflight = nil
        local v = type(data) == "table" and data.v or nil
        local by = type(data) == "table" and data.by or nil
        if v ~= G.dir.v or by ~= G.dir.by then G.snap_dirty = true end
        if G.snap_dirty then G.publish_dir() end
        return
    end
    if rev then G.snap_rev = rev end
    if type(data) ~= "table" then return end
    G.dir_local_dirty = false
    G.dir = G.sane_dir(data)
    if G.on_dir_changed then G.on_dir_changed() end
end

function G.on_host_change()
    G.dir_hosting = false
    G.snap_dirty = false
    G.snap_inflight = nil
    if net.is_host() then
        -- Always publish when promoted if our local G.dir diverged before host_change arrived
        -- (the server sends PEER_LEAVE before PEER_HOST_CHANGE, so on_peer_leave already removed
        -- the old host from local G.dir while net.is_host() was still false).
        G.reconcile_peers(G.dir_local_dirty or #G.dir.groups > 0 or G.snap_rev > 0)
    end
    if G.on_host_changed then G.on_host_changed() end
end

local function remove_member_from_all(uid)
    local changed = false
    local groups = G.dir.groups
    for i = #groups, 1, -1 do
        local g = groups[i]
        for j = #g.members, 1, -1 do
            if g.members[j] == uid then
                table.remove(g.members, j)
                changed = true
            end
        end
        if #g.members == 0 then
            table.remove(groups, i)
        elseif g.host == uid then
            g.host = g.members[1]
        end
    end
    return changed
end

function G.reconcile_peers(force_publish)
    if not net.is_host() then return end
    local online = {}
    for _, p in ipairs(net.peers()) do online[p] = true end
    local changed = false
    local groups = G.dir.groups
    for i = #groups, 1, -1 do
        local g = groups[i]
        for j = #g.members, 1, -1 do
            if not online[g.members[j]] then
                table.remove(g.members, j)
                changed = true
            end
        end
        if #g.members == 0 then
            table.remove(groups, i)
        elseif not online[g.host] then
            g.host = g.members[1]
            changed = true
        end
    end
    if changed or force_publish then
        G.dir_local_dirty = false
        G.dir_hosting = true
        G.dir.by = net.me()
        G.dir.v = ((G.dir.v or 0) + 1) % 1000000
        G.publish_dir()
        if changed and G.on_dir_changed then G.on_dir_changed() end
    end
end

function G.on_peer_leave(peer_id)
    last_synced[peer_id] = nil
    if remove_member_from_all(peer_id) then
        if net.is_host() then
            G.dir_local_dirty = false
            G.dir_hosting = true
            G.dir.by = net.me()
            G.dir.v = ((G.dir.v or 0) + 1) % 1000000
            G.publish_dir()
        else
            G.dir_local_dirty = true
        end
        if G.on_dir_changed then G.on_dir_changed() end
    end
end

local function libs_equal(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i].host ~= b[i].host or a[i].owner ~= b[i].owner or a[i].owner_name ~= b[i].owner_name then
            return false
        end
    end
    return true
end

-- Coordinator: apply one directory op (called only on net.host_id()).
function G.dir_apply(sender, msg)
    if not net.is_host() or type(msg) ~= "table" then return false end
    local op = msg.op
    local changed = false
    if op == "dir_create" then
        remove_member_from_all(sender)
        if #G.dir.groups >= G.MAX_GROUPS then
            -- Reclaim if removal freed nothing and already at cap
            return true
        end
        local gid = "g" .. tostring(G.dir.next_gid)
        G.dir.next_gid = G.dir.next_gid + 1
        local name = (type(msg.name) == "string" and U.trim(msg.name) ~= "")
            and U.cut(U.trim(msg.name), 36) or G.default_group_name(sender)
        G.dir.groups[#G.dir.groups + 1] = {
            id = gid,
            name = name,
            host = sender,
            open = msg.open ~= false,
            members = { sender },
            now_ti = "",
            now_ar = "",
            playing = false,
            libs = clean_libs_pub(msg.libs),
        }
        changed = true
    elseif op == "dir_join" then
        local g = G.find_group(msg.gid)
        if not g or not g.open or G.is_member(g, sender) then return true end
        if #g.members >= 32 then return true end
        remove_member_from_all(sender)
        -- Re-lookup in case removing sender shifted indices (table ref stays valid)
        g = G.find_group(msg.gid)
        if not g then return true end
        g.members[#g.members + 1] = sender
        changed = true
    elseif op == "dir_leave" then
        changed = remove_member_from_all(sender)
    elseif op == "dir_merge" then
        local from_g, from_idx = G.find_group(msg.from_gid)
        local to_g = G.find_group(msg.to_gid)
        if not from_g or not to_g or from_g == to_g then return true end
        if from_g.host ~= sender or not to_g.open then return true end
        local moved = {}
        for _, m in ipairs(from_g.members) do
            moved[#moved + 1] = m
            if not G.is_member(to_g, m) and #to_g.members < 32 then
                to_g.members[#to_g.members + 1] = m
            end
        end
        table.remove(G.dir.groups, from_idx)
        local by_name = G.peer_name(sender)
        for _, m in ipairs(moved) do
            if m ~= sender then
                G.enqueue_send(m, {
                    op = "g_moved",
                    by = sender,
                    by_name = U.cut(by_name, 24),
                    to_gid = to_g.id,
                    to_name = to_g.name,
                })
            end
        end
        changed = true
    elseif op == "dir_update" then
        local g = G.find_group(msg.gid)
        if not g or g.host ~= sender then return true end
        local ti = type(msg.now_ti) == "string" and U.cut(msg.now_ti, 48) or ""
        local ar = type(msg.now_ar) == "string" and U.cut(msg.now_ar, 32) or ""
        local pl = msg.playing == true
        local libs = clean_libs_pub(msg.libs)
        if g.now_ti ~= ti or g.now_ar ~= ar or g.playing ~= pl or not libs_equal(g.libs, libs) then
            g.now_ti = ti
            g.now_ar = ar
            g.playing = pl
            g.libs = libs
            changed = true
        end
    elseif op == "dir_rename" then
        local g = G.find_group(msg.gid)
        if not g or g.host ~= sender or type(msg.name) ~= "string" then return true end
        local nm = U.cut(U.trim(msg.name), 36)
        if nm ~= "" and g.name ~= nm then
            g.name = nm
            changed = true
        end
    elseif op == "dir_privacy" then
        local g = G.find_group(msg.gid)
        if not g or g.host ~= sender then return true end
        local open = msg.open == true
        if g.open ~= open then
            g.open = open
            changed = true
        end
    else
        return false
    end
    if changed then
        G.dir_hosting = true
        G.dir.by = net.me()
        G.dir.v = ((G.dir.v or 0) + 1) % 1000000
        G.publish_dir()
        if G.on_dir_changed then G.on_dir_changed() end
    end
    return true
end

function G.send_dir(cmd)
    if net.is_host() then
        G.dir_apply(net.me(), cmd)
        return true
    end
    return G.enqueue_send(net.host_id(), cmd)
end

---------------------------------------------------------------------------------------------
-- Layer 2: Per-group state sync (g_src, g_sync, g_queue)

local function build_sync_frame(gid, st)
    local msg = {
        op = "g_sync",
        g = gid,
        v = st.v or 0,
        seq = st.seq or 0,
        now = st.now,
        playing = st.playing == true,
        pos_ms = st.pos_ms or 0,
        ts_ms = st.ts_ms or 0,
        prev = st.prev,
        ctx = st.ctx or "",
        ctxk = st.ctxk or "",
        shuffle = st.shuffle == true,
        qn = #st.queue,
    }
    -- Keep well under 1 KiB CBOR frame even with long direct URLs.
    if #json.encode(msg) > 880 then
        msg.prev = nil
    end
    if #json.encode(msg) > 880 then
        msg.ctx = ""
        msg.ctxk = ""
    end
    return msg
end

local function queue_chunks(gid, st)
    local out = {}
    if #st.queue == 0 then return out end
    local cur, off, size = {}, 1, 90
    for i, t in ipairs(st.queue) do
        local compact = {
            s = t.s, id = t.id, url = t.url, h = t.h,
            ti = t.ti, ar = t.ar, d = t.d, sfx = t.sfx, st = t.st,
        }
        local n = #json.encode(compact) + 1
        if #cur > 0 and size + n > G.QUEUE_FRAME_BUDGET then
            out[#out + 1] = { op = "g_queue", g = gid, v = st.v or 0, off = off, tot = #st.queue, items = cur }
            cur, off, size = {}, i, 90
        end
        cur[#cur + 1] = compact
        size = size + n
    end
    if #cur > 0 then
        out[#out + 1] = { op = "g_queue", g = gid, v = st.v or 0, off = off, tot = #st.queue, items = cur }
    end
    return out
end

local function send_srcs_to(peer_id, gid, st)
    if #st.srcs == 0 then
        G.enqueue_send(peer_id, { op = "g_src", g = gid, v = st.v or 0, i = 0, n = 0 })
        return
    end
    for idx, s in ipairs(st.srcs) do
        G.enqueue_send(peer_id, {
            op = "g_src",
            g = gid,
            v = st.v or 0,
            i = idx,
            n = #st.srcs,
            src = { b = s.b, u = s.u, t = s.t, s = s.s, own = s.own, on = s.on },
        })
    end
end

-- Unicast complete state (credentials + playback + queue) to one verified group member.
function G.sync_member(peer_id, gid, st, force)
    if not peer_id or peer_id == net.me() or not gid or not st then return end
    local g = G.find_group(gid)
    if not g or g.host ~= net.me() or not G.is_member(g, peer_id) then return end
    local now = now_ms()
    if not force and last_synced[peer_id] and now - last_synced[peer_id] < 400 then return end
    last_synced[peer_id] = now
    send_srcs_to(peer_id, gid, st)
    G.enqueue_send(peer_id, build_sync_frame(gid, st))
    for _, chunk in ipairs(queue_chunks(gid, st)) do
        G.enqueue_send(peer_id, chunk)
    end
end

-- Push group state mutation to all members + update directory preview if needed.
function G.broadcast_state(gid, st, opts)
    opts = opts or {}
    local g = G.find_group(gid)
    if not g or g.host ~= net.me() then return end

    -- Count remote members in this group.
    local remotes = {}
    for _, m in ipairs(g.members) do
        if m ~= net.me() then remotes[#remotes + 1] = m end
    end

    if #remotes > 0 then
        -- Credentials travel STRICTLY via unicast to group members.
        if opts.srcs_changed then
            for _, m in ipairs(remotes) do
                send_srcs_to(m, gid, st)
            end
        end
        -- Non-secret playback head & queue travel via one broadcast (scales to 32 peers).
        drop_stale_broadcasts(gid, opts.queue_changed)
        G.enqueue_send(nil, build_sync_frame(gid, st))
        if opts.queue_changed then
            for _, chunk in ipairs(queue_chunks(gid, st)) do
                G.enqueue_send(nil, chunk)
            end
        end
    end

    -- Keep directory lobby preview in sync (only updates snapshot if preview changed).
    G.send_dir({
        op = "dir_update",
        gid = gid,
        now_ti = st.now and st.now.ti or "",
        now_ar = st.now and st.now.ar or "",
        playing = st.now ~= nil and st.playing == true,
        libs = G.public_libs_of(st.srcs),
    })
end

return G
