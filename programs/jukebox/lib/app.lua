-- Shared program state: multi-group listening sessions, shared Subsonic libraries,
-- per-library caches, navigation, and group playback commands.

local U = require("lib.util")
local sub = require("lib.subsonic")
local links = require("lib.links")
local G = require("lib.groups")
local radio = require("lib.radio")

local A = {}

A.G = G
A.QUEUE_MAX = 30        -- tracks in Up next per group
A.FRAME_BUDGET = 820    -- JSON bytes of tracks per net message (1 KiB CBOR frames)
A.MAX_DUR_MS = 86400000 -- 24 h cap on durations and seek positions
A.DETAILS_MAX = 24

function A.clamp_ms(v)
    v = tonumber(v)
    if not v or v ~= v or v < 0 then return 0 end
    if v > A.MAX_DUR_MS then return A.MAX_DUR_MS end
    return math.floor(v)
end

-- Current group's playback state (authoritative at g.host, synced to g.members).
local function empty_state(gid)
    return {
        gid = gid,
        v = 0,
        srcs = {}, -- up to 4 shared Subsonic libraries: { b, u, t, s, own, on }
        now = nil,
        playing = false,
        pos_ms = 0,
        ts_ms = 0,
        queue = {},
        prev = nil,
        ctx = "",
        ctxk = "",
        shuffle = false,
        seq = 0,
    }
end

A.state = empty_state(nil)
A.my_gid = nil          -- group id I currently belong to (nil = Lobby)
A.my_g_host = nil       -- cached host id of my current group
local my_g_members = {} -- set of member IDs seen in my current group

-- Pending group creation state while dir_create round-trips to net.host_id().
A.pending_create = nil

A.note = ""             -- one-line status toast under the views
A.note_ms = 0

-- This person's own connected Subsonic server (optional; persisted in store).
A.my_src = nil          -- { b, u, t, s }
A.browse_key = nil      -- src_key currently browsed in Home / Search / Collection
A.libs = {}             -- src_key -> { playlists, albums, err, loading, retry_prompt }
A.details = {}          -- "<src_key>:<kind>:<id>" -> collection with tracks / { loading } / { err }
A.details_order = {}
A.nav = { { v = "connect" } }
A.search = { q = "", sent_q = "", src_key = "", typed_ms = 0, res = nil, loading = false, err = nil }
A.seek_drag = nil       -- 0..1 preview position while dragging the seek bar
A.seek_pending = nil    -- { pos_ms, at_ms, seq } right after releasing seek drag
A.in_init = false       -- true while applying initial snapshot in on_init
A.T = nil               -- ui.theme() of this frame

function A.now_ms()
    return net.server_time()
end

function A.set_note(msg)
    A.note = msg or ""
    A.note_ms = A.now_ms()
end

---------------------------------------------------------------------------------------------
-- Navigation

function A.view()
    return A.nav[#A.nav]
end

function A.push(v)
    if #A.nav >= 12 then table.remove(A.nav, 2) end
    A.nav[#A.nav + 1] = v
    A.scroll_top = true
end

function A.back()
    if #A.nav > 1 then
        A.nav[#A.nav] = nil
        A.scroll_top = true
    end
end

function A.reset_nav(v)
    A.nav = { v }
    A.scroll_top = true
end

---------------------------------------------------------------------------------------------
-- Group queries

function A.my_group()
    if not A.my_gid then return nil end
    return G.find_group(A.my_gid)
end

function A.is_group_host()
    local g = A.my_group()
    return g ~= nil and g.host == net.me()
end

function A.other_open_groups()
    return G.open_groups(A.my_gid)
end

function A.peer_name(id)
    return G.peer_name(id)
end

---------------------------------------------------------------------------------------------
-- Sources & multi-library browsing

function A.src_key(src)
    if type(src) ~= "table" or type(src.b) ~= "string" or type(src.u) ~= "string" then return "" end
    return src.b:lower() .. "|" .. src.u:lower()
end

local function same_src_identity(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    return a.b == b.b and a.u == b.u
end

local function same_src(a, b)
    return same_src_identity(a, b) and a.t == b.t and a.s == b.s
end

function A.tagged_my_src()
    if not A.my_src then return nil end
    local me = net.me()
    return {
        b = A.my_src.b,
        u = A.my_src.u,
        t = A.my_src.t,
        s = A.my_src.s,
        own = me,
        on = U.cut(G.peer_name(me), 24),
    }
end

function A.my_lib_shared()
    if not A.my_src then return false end
    for _, s in ipairs(A.state.srcs) do
        if same_src_identity(s, A.my_src) then return true end
    end
    return false
end

function A.src_display_name(src)
    if not src then return "Library" end
    if A.my_src and same_src_identity(src, A.my_src) then
        return "Your library"
    end
    local owner = (type(src.on) == "string" and src.on ~= "" and src.on ~= "You") and src.on
        or (math.type(src.own) == "integer" and src.own > 0 and G.peer_name(src.own))
        or src.u
    if owner == "You" or owner == "" then return U.host_of(src.b) end
    return U.cut(owner .. "'s library", 28)
end

-- All Subsonic libraries browsable in the current group (shared group srcs; plus A.my_src
-- while a brand-new own group is still round-tripping).
function A.group_libraries()
    local out, seen = {}, {}
    for _, s in ipairs(A.state.srcs) do
        if sub.valid_src(s) then
            local k = A.src_key(s)
            if not seen[k] then
                seen[k] = true
                local mine = A.my_src ~= nil and same_src_identity(s, A.my_src)
                out[#out + 1] = {
                    key = k,
                    src = s,
                    label = A.src_display_name(s),
                    host = U.host_of(s.b),
                    owner_id = s.own,
                    owner_name = s.on,
                    is_mine = mine,
                }
            end
        end
    end
    if #out == 0 and A.my_src and (not A.my_gid or A.pending_create) then
        local k = A.src_key(A.my_src)
        out[1] = {
            key = k,
            src = A.my_src,
            label = "Your library",
            host = U.host_of(A.my_src.b),
            owner_id = net.me(),
            owner_name = G.peer_name(net.me()),
            is_mine = true,
        }
    end
    return out
end

-- The Subsonic library currently shown in Home / Search / Collection.
function A.browse_src()
    local libs = A.group_libraries()
    if #libs == 0 then return nil end
    if A.browse_key then
        for _, entry in ipairs(libs) do
            if entry.key == A.browse_key then return entry.src end
        end
    end
    A.browse_key = libs[1].key
    return libs[1].src
end

function A.select_library(src_key)
    if A.browse_key == src_key then return end
    A.browse_key = src_key
    A.search = { q = "", sent_q = "", src_key = src_key or "", typed_ms = 0, res = nil, loading = false, err = nil }
    local bs = A.browse_src()
    if bs then
        local lib = A.current_lib(bs)
        if lib.playlists == nil and lib.loading == 0 then
            A.load_home(bs)
        end
    end
end

function A.current_lib(src)
    src = src or A.browse_src()
    local k = A.src_key(src)
    if k == "" then return { playlists = nil, albums = nil, err = nil, loading = 0 } end
    local lib = A.libs[k]
    if not lib then
        lib = { playlists = nil, albums = nil, err = nil, loading = 0, retry_prompt = false }
        A.libs[k] = lib
    end
    return lib
end

function A.detail_key(kind, id, src)
    local s = src or A.browse_src()
    local sk = A.src_key(s)
    if sk ~= "" then return sk .. ":" .. kind .. ":" .. id end
    return kind .. ":" .. id
end

A.key = function(kind, id) return kind .. ":" .. id end

function A.ctx_key(kind, id, src)
    local s = src or A.browse_src()
    local h = s and U.host_of(s.b):lower() or ""
    if h ~= "" then return U.cut(h .. ":" .. kind .. ":" .. id, 80) end
    return U.cut(kind .. ":" .. id, 80)
end

function A.is_current_ctx(kind, id, src)
    local st = A.state
    if not st.now then return false end
    local s = src or A.browse_src()
    if st.ctxk == A.ctx_key(kind, id, s) then return true end
    if st.ctxk == A.key(kind, id) then
        local ns = st.now.s and st.srcs[st.now.s]
        if ns and s then return ns.b == s.b and ns.u == s.u end
        return true
    end
    return false
end

local function sub_opts(src)
    return {
        on_base_changed = function(nb)
            if src then src.b = nb end
            if A.my_src and src and same_src_identity(src, A.my_src) then
                A.my_src.b = nb
                if store then store.set("server", A.my_src) end
            end
        end,
        on_note = function(note) A.set_note(note) end,
    }
end

local function set_detail(k, val)
    if A.details[k] == nil then
        A.details_order[#A.details_order + 1] = k
        while #A.details_order > A.DETAILS_MAX do
            local evicted = false
            for idx = 1, #A.details_order do
                local old_k = A.details_order[idx]
                local entry = A.details[old_k]
                if not entry or not entry.loading then
                    table.remove(A.details_order, idx)
                    A.details[old_k] = nil
                    evicted = true
                    break
                end
            end
            if not evicted then break end
        end
    end
    A.details[k] = val
end

function A.load_home(src, opts)
    src = src or A.browse_src()
    if not src then return end
    opts = opts or {}
    local lib = A.current_lib(src)
    if lib.loading > 0 then return end
    lib.err = nil
    lib.retry_prompt = false
    local notify = opts.notify == true
    local any_err = false
    local sub_o = sub_opts(src)
    local function done(field)
        return function(ok, data)
            lib.loading = math.max(0, lib.loading - 1)
            if ok then
                lib[field] = data
            else
                lib[field] = lib[field] or {}
                lib.err = data
                any_err = true
            end
            if notify and lib.loading == 0 then
                A.set_note(any_err and (lib.err or "Couldn't refresh library") or "Library updated")
            end
        end
    end
    local function load_albums()
        lib.loading = lib.loading + 1
        local ok2, note2, code2 = sub.get(src, "getAlbumList2", { type = "newest", size = 24 }, done("albums"), sub_o)
        if not ok2 then
            lib.loading = math.max(0, lib.loading - 1)
            if code2 == "prompt_pending" then
                lib.retry_prompt = true
            else
                lib.albums = lib.albums or {}
                lib.err = note2
                any_err = true
                if notify and lib.loading == 0 then A.set_note(note2 or "Couldn't refresh library") end
            end
        elseif note2 then
            A.set_note(note2)
        end
    end

    lib.loading = 1
    local deferred_albums = false
    local ok, note, code = sub.get(src, "getPlaylists", nil, function(ok1, data)
        if deferred_albums and ok1 then
            -- Start albums before decrementing loading to 0 so notify fires once both complete.
            load_albums()
            done("playlists")(ok1, data)
        else
            if deferred_albums and not ok1 then
                lib.albums = lib.albums or {}
            end
            done("playlists")(ok1, data)
        end
    end, sub_o)
    if not ok then
        lib.loading = 0
        if code == "prompt_pending" then
            -- Another prompt (e.g. audio stream for the same server) is open; retry on tick.
            lib.retry_prompt = true
            A.set_note(note)
            return
        end
        lib.playlists = lib.playlists or {}
        lib.albums = lib.albums or {}
        lib.err = note
        if notify then A.set_note(note or "Couldn't refresh library") end
        return
    end
    if note then
        -- Wait for user to approve this host before firing a second request (single prompt at a time).
        deferred_albums = true
        A.set_note(note)
        return
    end
    load_albums()
end

-- Reload playlists, new albums, and invalidate cached playlist/album track lists for src.
function A.refresh_library(src)
    src = src or A.browse_src()
    if not src then return end
    local sk = A.src_key(src)
    if sk == "" then return end
    local lib = A.current_lib(src)
    if lib.loading > 0 then return end
    local prefix = sk .. ":"
    for i = #A.details_order, 1, -1 do
        local dk = A.details_order[i]
        if dk:sub(1, #prefix) == prefix then
            local entry = A.details[dk]
            if not entry or not entry.loading then
                table.remove(A.details_order, i)
                A.details[dk] = nil
            end
        end
    end
    if A.search.src_key == sk then
        A.search.sent_q = ""
    end
    A.load_home(src, { notify = true })
end

function A.tick_library_retries()
    local bs = A.browse_src()
    if not bs then return end
    local lib = A.current_lib(bs)
    if lib.retry_prompt and lib.loading == 0 then
        A.load_home(bs)
    end
end

function A.load_collection(kind, id, src, force)
    src = src or A.browse_src()
    if not src then return end
    local k = A.detail_key(kind, id, src)
    local d = A.details[k]
    if d and d.loading then return end
    if not force and d and d.tracks then return end
    local prev = (force and d and d.tracks) and d or nil
    if prev then
        prev.loading = true
        prev.err = nil
    else
        set_detail(k, { loading = true })
    end
    local ok, note = sub.get(src, kind == "album" and "getAlbum" or "getPlaylist", { id = id }, function(ok2, data)
        if ok2 then
            set_detail(k, data)
            if force then
                A.set_note((kind == "album" and "Album" or "Playlist") .. " updated")
            end
            if A.autoplay == k then
                A.autoplay = nil
                A.play_list(data.tracks, 1, A.ctx_label(data), A.ctx_key(kind, id, src), src)
            end
        else
            if prev then
                prev.loading = false
                A.set_note(data or "Couldn't refresh")
            else
                set_detail(k, { err = data })
            end
        end
    end, sub_opts(src))
    if not ok then
        if prev then
            prev.loading = false
            A.set_note(note or "Couldn't refresh")
        else
            set_detail(k, { err = note })
        end
    end
end

function A.ctx_label(c)
    return (c.kind == "album" and "Album · " or "Playlist · ") .. U.cut(c.name or "", 48)
end

function A.play_collection(c, src)
    src = src or A.browse_src()
    if not src then return end
    local k = A.detail_key(c.kind, c.id, src)
    local d = A.details[k]
    if d and d.tracks then
        if #d.tracks == 0 then A.set_note("Nothing to play in “" .. U.cut(c.name, 40) .. "”") return end
        A.play_list(d.tracks, 1, A.ctx_label(d), A.ctx_key(c.kind, c.id, src), src)
    else
        A.autoplay = k
        if d and d.err then A.details[k] = nil end
        A.load_collection(c.kind, c.id, src)
    end
end

function A.open_collection(c, src)
    src = src or A.browse_src()
    A.push({ v = "collection", kind = c.kind, id = c.id, name = c.name, src = src })
    if src then A.load_collection(c.kind, c.id, src) end
end

function A.open_track(t, from)
    A.push({ v = "track", t = t, from = from })
end

function A.run_search(q)
    local src = A.browse_src()
    q = U.trim(q)
    local sk = A.src_key(src)
    if not src or #q < 2 or (q == A.search.sent_q and sk == A.search.src_key) then return end
    A.search.sent_q = q
    A.search.src_key = sk
    A.search.loading = true
    A.search.err = nil
    local ok, note = sub.get(src, "search3", { query = q, songCount = 30, albumCount = 12, artistCount = 0 },
        function(ok2, data)
            if A.search.sent_q ~= q or A.search.src_key ~= sk then return end
            A.search.loading = false
            if ok2 then A.search.res = data else A.search.err = data end
        end, sub_opts(src))
    if not ok then
        A.search.loading = false
        A.search.err = note
    end
end

---------------------------------------------------------------------------------------------
-- Personal Subsonic server connect / disconnect / restore

function A.connect(base, user, password)
    local src = sub.make_src(base, user, password)
    if src.b == "" or src.u == "" then
        A.connect_err = "Enter the server address and your username"
        return
    end
    if not sub.valid_src(src) then
        A.connect_err = "Enter a valid server address (e.g. music.example.com)"
        return
    end
    A.connecting = true
    A.connect_err = nil
    A.connect_note = nil
    local ok, note = sub.get(src, "ping", nil, function(ok2, msg)
        A.connecting = false
        A.connect_note = nil
        if not ok2 then
            A.connect_err = msg
            return
        end
        A.my_src = src
        if A.after_connect then A.after_connect() end
        if store then store.set("server", src) end
        local k = A.src_key(src)
        A.libs[k] = nil
        if A.my_gid then
            -- Already inside a group: keep them in the group, offer/return to previous view
            -- (if they are host of their own empty-lib group, share it automatically!).
            local g = A.my_group()
            if g and g.host == net.me() and #A.state.srcs == 0 then
                A.send({ op = "share_src", src = A.tagged_my_src() })
                A.browse_key = k
                A.reset_nav({ v = "home" })
                A.load_home(src)
            else
                A.set_note("Connected " .. U.host_of(src.b) .. " · share it from Groups anytime")
                if #A.nav > 1 then A.back() else A.reset_nav({ v = "home" }) end
            end
        else
            -- Not in a group yet: start their own Open group and jump into their library!
            A.create_own_group({ share_my_src = true, open_view = "home" })
        end
    end, {
        on_note = function(n) A.connect_note = n end,
    })
    if not ok then
        A.connecting = false
        A.connect_err = note
    elseif note then
        A.connect_note = note
    end
end

function A.disconnect()
    local old = A.my_src
    if store then store.del("server") end
    sub.cancel_all()
    if old then
        A.libs[A.src_key(old)] = nil
    end
    A.my_src = nil
    A.search = { q = "", sent_q = "", src_key = "", typed_ms = 0, res = nil, loading = false, err = nil }
    if old then
        -- Revoke credentials from our current group AND any previous group still holding them.
        local revoke = { op = "revoke_src", b = old.b, u = old.u }
        if A.is_group_host() then
            A.handle_revoke_src(net.me(), revoke)
        end
        G.enqueue_send(nil, revoke)
        if A.my_gid and not A.is_group_host() then
            A.send({ op = "drop_src", b = old.b, u = old.u })
        end
    end
    -- Pick a sensible destination after disconnecting.
    local g = A.my_group()
    if g and #g.members > 1 then
        -- Still listening with friends: stay in group!
        A.browse_key = nil
        A.set_note("Disconnected your server")
    elseif g and #g.members <= 1 and not A.state.now then
        -- Was solo with nothing playing: leave empty solo group and go to Lobby/Connect.
        A.leave_group()
    else
        A.set_note("Disconnected your server")
    end
end

function A.restore_login()
    if not store then return false end
    local s = store.get("server")
    if sub.valid_src(s) then
        A.my_src = { b = s.b, u = s.u, t = s.t, s = s.s }
        return true
    end
    return false
end

---------------------------------------------------------------------------------------------
-- Group lifecycle actions (Create, Join, Merge, Leave, Privacy, Rename, Share)

function A.create_own_group(opts)
    opts = opts or {}
    local share = opts.share_my_src == true and A.my_src ~= nil
    local libs = {}
    if share then
        libs[1] = {
            host = U.cut(U.host_of(A.my_src.b), 80),
            owner = net.me(),
            owner_name = U.cut(G.peer_name(net.me()), 24),
        }
    end
    A.pending_create = {
        share_my_src = share,
        open_view = opts.open_view or "home",
        cmds = opts.cmds or {},
    }
    if share then
        A.browse_key = A.src_key(A.my_src)
        A.load_home(A.my_src)
    end
    if opts.open_view == "link" or opts.open_view == "radio" then
        A.reset_nav({ v = "home" })
        A.push({ v = opts.open_view })
    elseif opts.open_view then
        A.reset_nav({ v = opts.open_view })
    end
    G.send_dir({
        op = "dir_create",
        name = opts.name or G.default_group_name(net.me()),
        open = opts.open ~= false,
        libs = libs,
    })
end

function A.ensure_group_for_link()
    if A.my_gid then return end
    A.create_own_group({ share_my_src = A.my_src ~= nil, open_view = nil })
end

function A.join_group(gid)
    local g = G.find_group(gid)
    if not g or not g.open then
        A.set_note("That group is private or no longer active")
        return
    end
    if gid == A.my_gid then
        A.reset_nav({ v = "home" })
        return
    end
    A.pending_create = nil
    G.send_dir({ op = "dir_join", gid = gid })
    A.set_note("Joining “" .. g.name .. "”…")
    A.reset_nav({ v = "home" })
end

function A.merge_into_group(to_gid)
    local my_g = A.my_group()
    local to_g = G.find_group(to_gid)
    if not my_g or my_g.host ~= net.me() or not to_g or not to_g.open or my_g.id == to_g.id then return end
    A.pending_create = nil
    G.send_dir({ op = "dir_merge", from_gid = my_g.id, to_gid = to_g.id })
    A.set_note("Moved group to “" .. to_g.name .. "”")
    A.reset_nav({ v = "home" })
end

function A.leave_group()
    A.pending_create = nil
    if A.my_gid then
        G.send_dir({ op = "dir_leave" })
    end
    if #G.open_groups(A.my_gid) > 0 or A.my_src then
        A.reset_nav({ v = "groups" })
    else
        A.open_radio()
    end
end

function A.set_group_open(open)
    local g = A.my_group()
    if not g or g.host ~= net.me() then return end
    G.send_dir({ op = "dir_privacy", gid = g.id, open = open == true })
    A.set_note(open and "Group is now open to the community" or "Group is now private")
end

function A.rename_group(name)
    local g = A.my_group()
    name = U.trim(name)
    if not g or g.host ~= net.me() or name == "" then return end
    G.send_dir({ op = "dir_rename", gid = g.id, name = U.cut(name, 36) })
end

function A.toggle_share_my_lib()
    if not A.my_src or not A.my_gid then return end
    if A.my_lib_shared() then
        A.send({ op = "drop_src", b = A.my_src.b, u = A.my_src.u })
        A.set_note("Stopped sharing your library with this group")
    else
        A.send({ op = "share_src", src = A.tagged_my_src() })
        A.set_note("Shared your library with this group")
    end
end

-- Called whenever G.dir changes (snapshot received or coordinator applied a dir op).
function A.on_dir_changed()
    local me = net.me()
    local g = G.group_of(me)
    local new_gid = g and g.id or nil
    local old_gid = A.my_gid
    local old_host = A.my_g_host

    if new_gid ~= old_gid then
        A.my_gid = new_gid
        A.my_g_host = g and g.host or nil
        my_g_members = {}
        if g then
            for _, m in ipairs(g.members) do my_g_members[m] = true end
        end

        -- Reset per-group playback state when switching or leaving groups.
        A.state = empty_state(new_gid)
        A.browse_key = nil
        A.seek_drag = nil
        A.seek_pending = nil
        A.search = { q = "", sent_q = "", src_key = "", typed_ms = 0, res = nil, loading = false, err = nil }

        if not new_gid then
            if A.on_state then A.on_state() end
            return
        end

        if g.host == me then
            -- If we just joined the program and received a stale snapshot listing us as host of
            -- a multi-member group we did not create, do not overwrite it with empty state; wait
            -- for the coordinator's reconciled snapshot.
            if A.in_init and not A.pending_create and #g.members > 1 then
                if A.on_state then A.on_state() end
                return
            end
            -- We just created this group.
            local pc = A.pending_create
            A.pending_create = nil
            if pc and pc.share_my_src and A.my_src then
                A.state.srcs[1] = A.tagged_my_src()
                A.browse_key = A.src_key(A.my_src)
            end
            if pc and pc.cmds and #pc.cmds > 0 then
                for _, c in ipairs(pc.cmds) do
                    A.host_apply(me, c)
                end
            else
                G.broadcast_state(new_gid, A.state, { srcs_changed = #A.state.srcs > 0 })
            end
            if A.on_state then A.on_state() end
            A.on_srcs_updated()
        else
            -- We joined someone else's group: ask g.host for credentials + playback + queue!
            G.enqueue_send(g.host, { op = "g_hello", g = new_gid })
            if A.on_state then A.on_state() end
            local v = A.view()
            if v.v == "connect" or v.v == "groups" then
                A.reset_nav({ v = "home" })
            end
        end
        return
    end

    if not new_gid then return end

    -- Still in the same group: detect host failover or new members joining!
    A.my_g_host = g.host
    if old_host ~= me and g.host == me then
        -- Failover: we are now the authoritative group host! Keep existing A.state intact.
        A.set_note("You're now hosting “" .. g.name .. "”")
        G.broadcast_state(new_gid, A.state, { srcs_changed = false })
    end

    if g.host == me then
        for _, m in ipairs(g.members) do
            if m ~= me and not my_g_members[m] then
                G.sync_member(m, new_gid, A.state)
            end
        end
    end

    my_g_members = {}
    for _, m in ipairs(g.members) do my_g_members[m] = true end
end

G.on_dir_changed = A.on_dir_changed

G.on_host_changed = function()
    -- If we host a listening group (and aren't the new directory coordinator), re-announce our
    -- group's now-playing preview and libraries to the new coordinator.
    if A.my_gid and A.is_group_host() and not net.is_host() then
        local st = A.state
        G.send_dir({
            op = "dir_update",
            gid = A.my_gid,
            now_ti = st.now and st.now.ti or "",
            now_ar = st.now and st.now.ar or "",
            playing = st.now ~= nil and st.playing == true,
            libs = G.public_libs_of(st.srcs),
        })
    end
end

function A.on_srcs_updated()
    local bs = A.browse_src()
    if bs then
        local lib = A.current_lib(bs)
        if lib.playlists == nil and lib.loading == 0 and lib.err == nil then
            A.load_home(bs)
        end
    end
end

---------------------------------------------------------------------------------------------
-- Track validation & playback helpers

function A.sane_track(t)
    if type(t) ~= "table" then return nil end
    if t.url ~= nil then
        if type(t.url) ~= "string" or #t.url < 10 or #t.url > 512 or not t.url:match("^https?://") then return nil end
    elseif type(t.id) ~= "string" or t.id == "" or #t.id > 64 then
        return nil
    end
    return {
        s = math.type(t.s) == "integer" and t.s or nil,
        id = type(t.id) == "string" and t.id or nil,
        url = t.url,
        h = links.sanitize_headers(t.h),
        ti = type(t.ti) == "string" and U.cut(t.ti, 80) or "",
        ar = type(t.ar) == "string" and U.cut(t.ar, 40) or "",
        al = type(t.al) == "string" and U.cut(t.al, 40) or "",
        d = A.clamp_ms(t.d),
        sfx = type(t.sfx) == "string" and U.cut(t.sfx, 8) or "",
        st = (t.url ~= nil and radio.valid_id(t.st)) and t.st or nil,
    }
end

function A.track_url(t, srcs)
    if type(t) ~= "table" then return "" end
    if type(t.url) == "string" then return t.url end
    local s = (srcs or A.state.srcs)[t.s or 0]
    if type(s) ~= "table" or type(t.id) ~= "string" then return "" end
    return sub.stream_url(s, t.id, t.sfx)
end

function A.is_current(t, src)
    local n = A.state.now
    if not n or not t then return false end
    if t.url then return n.url == t.url end
    if n.url ~= nil or n.id ~= t.id then return false end
    if t.s ~= nil and n.s ~= nil then return t.s == n.s end
    local bs = src or A.browse_src()
    if n.s and bs then
        local ns = A.state.srcs[n.s]
        if ns then return ns.b == bs.b and ns.u == bs.u end
    end
    return true
end

---------------------------------------------------------------------------------------------
-- Per-group host logic (authoritative at g.host)

local function wire_track(t)
    return {
        id = t.id,
        ti = U.cut(t.ti, 64),
        ar = U.cut(t.ar, 40),
        al = U.cut(t.al, 40),
        d = A.clamp_ms(t.d),
        sfx = t.sfx,
    }
end

-- Compact srcs only for explicitly removed slots (kept slots remain browsable even when idle!).
local function compact_srcs(removed_set)
    local st = A.state
    local new_srcs, map = {}, {}
    for i, s in ipairs(st.srcs) do
        if not removed_set[i] then
            new_srcs[#new_srcs + 1] = s
            map[i] = #new_srcs
        end
    end
    st.srcs = new_srcs
    if st.now and st.now.s then st.now.s = map[st.now.s] end
    if st.prev and st.prev.s then st.prev.s = map[st.prev.s] end
    for _, q in ipairs(st.queue) do if q.s then q.s = map[q.s] end end
end

local function src_index(src, sender_id)
    if not sub.valid_src(src) then return nil, false end
    local srcs = A.state.srcs
    for i, s in ipairs(srcs) do
        if same_src(s, src) then return i, false end
        -- Same server+user with refreshed salt/token: update in place.
        if same_src_identity(s, src) and (s.own == nil or s.own == sender_id) then
            s.t = src.t
            s.s = src.s
            return i, true
        end
    end
    local own = math.type(src.own) == "integer" and src.own or sender_id
    local on = (type(src.on) == "string" and src.on ~= "") and U.cut(src.on, 24)
        or (own and U.cut(G.peer_name(own), 24) or U.cut(src.u, 24))
    local clean = { b = U.cut(src.b, 200), u = U.cut(src.u, 64), t = src.t, s = src.s, own = own, on = on }
    if #srcs < 4 then
        srcs[#srcs + 1] = clean
        return #srcs, true
    end
    -- Replace one no track currently refers to.
    local used = {}
    if A.state.now and A.state.now.s then used[A.state.now.s] = true end
    if A.state.prev and A.state.prev.s then used[A.state.prev.s] = true end
    for _, q in ipairs(A.state.queue) do if q.s then used[q.s] = true end end
    for i = 1, 4 do
        if not used[i] then
            srcs[i] = clean
            return i, true
        end
    end
    return nil, false
end

local function clean_items(items, si)
    local out = {}
    if type(items) ~= "table" then return out end
    for _, t in ipairs(items) do
        if type(t) == "table" and type(t.id) == "string" and t.id ~= "" and #t.id <= 64 then
            out[#out + 1] = {
                s = si,
                id = t.id,
                ti = U.cut(type(t.ti) == "string" and t.ti or "Untitled", 64),
                ar = U.cut(type(t.ar) == "string" and t.ar or "", 40),
                al = U.cut(type(t.al) == "string" and t.al or "", 40),
                d = A.clamp_ms(t.d),
                sfx = type(t.sfx) == "string" and U.cut(t.sfx, 8) or "",
            }
        end
        if #out >= A.QUEUE_MAX then break end
    end
    return out
end

local function is_subsonic_csrf_url(url)
    local lower = url:lower()
    if not lower:find("/rest/", 1, true) then return false end
    local host = U.host_of(url):lower()
    if A.my_src and U.host_of(A.my_src.b):lower() == host then return true end
    for _, s in ipairs(A.state.srcs) do
        if U.host_of(s.b):lower() == host then return true end
    end
    return false
end

local function session_pos_ms(st)
    local pos = A.clamp_ms(st.pos_ms)
    if st.playing and st.ts_ms and st.ts_ms > 0 then
        pos = pos + math.max(0, A.now_ms() - st.ts_ms)
    end
    local d = (st.now and st.now.d and st.now.d > 0) and st.now.d or 0
    if d > 0 and pos > d then pos = d end
    return A.clamp_ms(pos)
end

local function start_track(t)
    local st = A.state
    st.seq = ((st.seq or 0) + 1) % 1000000
    st.now = t
    st.playing = t ~= nil
    st.pos_ms = 0
    st.ts_ms = A.now_ms()
    if t and t.st then radio.count_click(t.st) end
end

local function advance(save_prev)
    local st = A.state
    local nxt = table.remove(st.queue, 1)
    if save_prev ~= false and st.now then st.prev = st.now end
    if nxt then
        start_track(nxt)
    else
        st.now = nil
        st.playing = false
        st.pos_ms = 0
        st.ctx = ""
        st.ctxk = ""
    end
end

local function drop_matching_srcs(b, u, require_owner)
    local st = A.state
    local dropped = {}
    for i, s in ipairs(st.srcs) do
        if s.b == b and s.u == u and (not require_owner or s.own == require_owner or s.own == nil) then
            dropped[i] = true
        end
    end
    if next(dropped) == nil then return false end
    local new_q = {}
    for _, q in ipairs(st.queue) do
        if not (q.s and dropped[q.s]) then new_q[#new_q + 1] = q end
    end
    st.queue = new_q
    if st.prev and st.prev.s and dropped[st.prev.s] then st.prev = nil end
    if st.now and st.now.s and dropped[st.now.s] then
        advance(false)
    end
    compact_srcs(dropped)
    return true
end

-- Cross-group revoke_src broadcast when an owner explicitly disconnects their server.
function A.handle_revoke_src(sender, msg)
    if not A.is_group_host() or type(msg.b) ~= "string" or type(msg.u) ~= "string" then return end
    if drop_matching_srcs(msg.b, msg.u, sender) then
        A.state.v = ((A.state.v or 0) + 1) % 1000000
        G.broadcast_state(A.my_gid, A.state, { srcs_changed = true, queue_changed = true })
        if A.on_state then A.on_state() end
        A.on_srcs_updated()
    end
end

-- Group host: apply one playback / queue / library command from a verified group member.
function A.host_apply(sender, msg)
    local g = A.my_group()
    if not g or g.host ~= net.me() or not G.is_member(g, sender) then return end
    if msg.g and msg.g ~= g.id then return end
    local st = A.state
    local op = msg.op
    local srcs_changed = false
    local queue_changed = false

    if op == "toggle" then
        if not st.now then return end
        st.pos_ms = session_pos_ms(st)
        st.playing = not st.playing
        st.ts_ms = A.now_ms()
    elseif op == "share_src" then
        if not sub.valid_src(msg.src) then return end
        local si, added = src_index(msg.src, sender)
        if not si then return end
        srcs_changed = added
        if not srcs_changed then return end
    elseif op == "play_tracks" then
        if not sub.valid_src(msg.src) then return end
        if #clean_items(msg.items, 1) == 0 then return end
        if st.now then st.prev = st.now end
        st.queue = {}
        local si, added = src_index(msg.src, sender)
        if not si then return end
        srcs_changed = added
        local items = clean_items(msg.items, si)
        if #items == 0 then return end
        if st.shuffle and #items > 1 then
            local first = table.remove(items, 1)
            U.shuffle(items)
            table.insert(items, 1, first)
        end
        start_track(table.remove(items, 1))
        st.ctx = U.cut(type(msg.ctx) == "string" and msg.ctx or "", 64)
        st.ctxk = U.cut(type(msg.ctxk) == "string" and msg.ctxk or "", 80)
        for _, t in ipairs(items) do
            if #st.queue >= A.QUEUE_MAX then break end
            st.queue[#st.queue + 1] = t
        end
        queue_changed = true
    elseif op == "add_tracks" then
        local si, added = src_index(msg.src, sender)
        if not si then return end
        srcs_changed = added
        local items = clean_items(msg.items, si)
        if #items == 0 then return end
        if st.shuffle and msg.cont then U.shuffle(items) end
        for _, t in ipairs(items) do
            if #st.queue >= A.QUEUE_MAX then break end
            st.queue[#st.queue + 1] = t
        end
        if not st.now then advance() end
        queue_changed = true
    elseif op == "drop_src" then
        if type(msg.b) ~= "string" or type(msg.u) ~= "string" then return end
        local req_owner = (sender == g.host) and nil or sender
        if not drop_matching_srcs(msg.b, msg.u, req_owner) then return end
        srcs_changed = true
        queue_changed = true
    elseif op == "next" or op == "skip" then
        advance()
        queue_changed = true
    elseif op == "prev" then
        if not st.now then return end
        if session_pos_ms(st) > 3000 or not st.prev then
            st.pos_ms = 0
            st.ts_ms = A.now_ms()
        else
            table.insert(st.queue, 1, st.now)
            if #st.queue > A.QUEUE_MAX then st.queue[#st.queue] = nil end
            start_track(st.prev)
            st.prev = nil
            queue_changed = true
        end
    elseif op == "seek" and type(msg.pos_ms) == "number" and st.now then
        local pos = A.clamp_ms(msg.pos_ms)
        if st.now.d and st.now.d > 0 and pos > st.now.d then pos = st.now.d end
        st.pos_ms = pos
        st.ts_ms = A.now_ms()
    elseif op == "jump" and math.type(msg.i) == "integer" and st.queue[msg.i] then
        local t = table.remove(st.queue, msg.i)
        if st.now then st.prev = st.now end
        start_track(t)
        queue_changed = true
    elseif op == "remove" and math.type(msg.i) == "integer" and st.queue[msg.i] then
        table.remove(st.queue, msg.i)
        queue_changed = true
    elseif op == "clear" then
        st.queue = {}
        queue_changed = true
    elseif op == "shuffle" then
        st.shuffle = msg.on == true
        if st.shuffle then
            U.shuffle(st.queue)
            queue_changed = true
        end
    elseif op == "play_url" or op == "enqueue" then
        if type(msg.url) ~= "string" or #msg.url < 10 or #msg.url > 512 then return end
        if not msg.url:match("^https?://") then return end
        if is_subsonic_csrf_url(msg.url) then return end
        local t = {
            url = msg.url,
            ti = U.cut((type(msg.title) == "string" and msg.title ~= "") and msg.title or msg.url, 80),
            h = links.sanitize_headers(msg.headers),
            ar = type(msg.ar) == "string" and U.cut(msg.ar, 40) or nil,
            st = radio.valid_id(msg.st) and msg.st or nil,
        }
        if op == "play_url" then
            if st.now then st.prev = st.now end
            start_track(t)
            st.ctx = ""
            st.ctxk = ""
        else
            if #st.queue >= A.QUEUE_MAX then return end
            st.queue[#st.queue + 1] = t
            if not st.now then advance() end
            queue_changed = true
        end
    else
        return
    end

    st.v = ((st.v or 0) + 1) % 1000000
    G.broadcast_state(g.id, st, { srcs_changed = srcs_changed, queue_changed = queue_changed })
    if A.on_state then A.on_state() end
    if srcs_changed then A.on_srcs_updated() end
end

---------------------------------------------------------------------------------------------
-- Per-group member receivers (g_src, g_sync, g_queue, g_moved)

function A.apply_g_src(sender, msg)
    local g = A.my_group()
    if not g or msg.g ~= g.id or sender ~= g.host then return end
    local n = math.type(msg.n) == "integer" and U.clamp(msg.n, 0, 4) or 0
    if n == 0 then
        A.state.srcs = {}
    else
        local i = math.type(msg.i) == "integer" and msg.i or 0
        if i >= 1 and i <= 4 and sub.valid_src(msg.src) then
            local s = msg.src
            A.state.srcs[i] = {
                b = U.cut(s.b, 200),
                u = U.cut(s.u, 64),
                t = s.t,
                s = s.s,
                own = math.type(s.own) == "integer" and s.own or nil,
                on = type(s.on) == "string" and U.cut(s.on, 24) or nil,
            }
        end
        for k = #A.state.srcs, n + 1, -1 do
            A.state.srcs[k] = nil
        end
    end
    A.on_srcs_updated()
    if A.on_state then A.on_state() end
end

function A.apply_g_sync(sender, msg)
    local g = A.my_group()
    if not g or msg.g ~= g.id or sender ~= g.host then return end
    local v = math.type(msg.v) == "integer" and msg.v or 0
    if A.state.gid == g.id and v < (A.state.v or 0) and (A.state.v - v) < 500000 then return end
    local st = A.state
    st.gid = g.id
    st.v = v
    st.seq = math.type(msg.seq) == "integer" and msg.seq or st.seq
    st.now = A.sane_track(msg.now)
    st.playing = msg.playing == true
    st.pos_ms = A.clamp_ms(msg.pos_ms)
    st.ts_ms = tonumber(msg.ts_ms) or A.now_ms()
    st.prev = A.sane_track(msg.prev)
    st.ctx = type(msg.ctx) == "string" and U.cut(msg.ctx, 64) or ""
    st.ctxk = type(msg.ctxk) == "string" and U.cut(msg.ctxk, 80) or ""
    st.shuffle = msg.shuffle == true
    if math.type(msg.qn) == "integer" and msg.qn == 0 then
        st.queue = {}
    end
    if A.on_state then A.on_state() end
end

function A.apply_g_queue(sender, msg)
    local g = A.my_group()
    if not g or msg.g ~= g.id or sender ~= g.host then return end
    local v = math.type(msg.v) == "integer" and msg.v or 0
    if A.state.gid == g.id and v < (A.state.v or 0) and (A.state.v - v) < 500000 then return end
    local off = math.type(msg.off) == "integer" and msg.off or 1
    local tot = math.type(msg.tot) == "integer" and U.clamp(msg.tot, 0, A.QUEUE_MAX) or 0
    if off < 1 or off > A.QUEUE_MAX then return end
    local q = A.state.queue
    if type(msg.items) == "table" then
        for idx, raw in ipairs(msg.items) do
            local pos = off + idx - 1
            if pos > A.QUEUE_MAX then break end
            local t = A.sane_track(raw)
            if t then q[pos] = t end
        end
    end
    for k = #q, tot + 1, -1 do q[k] = nil end
end

function A.apply_g_moved(sender, msg)
    if sender ~= net.host_id() then return end
    local by = type(msg.by_name) == "string" and msg.by_name ~= "" and msg.by_name or G.peer_name(msg.by)
    local to = type(msg.to_name) == "string" and msg.to_name ~= "" and msg.to_name or "another group"
    A.set_note(by .. " moved the group to “" .. to .. "”")
end

---------------------------------------------------------------------------------------------
-- Command sender (routes to current group's host)

function A.send(cmd)
    local g = A.my_group()
    if not g then
        if A.pending_create then
            A.pending_create.cmds[#A.pending_create.cmds + 1] = cmd
            return true
        end
        A.create_own_group({ share_my_src = A.my_src ~= nil, cmds = { cmd } })
        return true
    end
    cmd.g = g.id
    if g.host == net.me() then
        A.host_apply(net.me(), cmd)
        return true
    end
    local ok, err = net.send_to(g.host, cmd)
    if not ok and err == "rate" then A.set_note("Slow down a little") end
    return ok
end

local function chunks(items, src)
    local out, cur, size = {}, {}, #json.encode(src or A.browse_src() or {}) + 120
    local base = size
    for _, t in ipairs(items) do
        local n = #json.encode(t) + 1
        if #cur > 0 and size + n > A.FRAME_BUDGET then
            out[#out + 1] = cur
            cur, size = {}, base
        end
        cur[#cur + 1] = t
        size = size + n
    end
    if #cur > 0 then out[#out + 1] = cur end
    return out
end
A.chunks = chunks

function A.play_list(tracks, i, ctx, ctxk, src_override)
    local src = src_override or A.browse_src()
    if not src or not tracks or #tracks == 0 then return end
    i = U.clamp(i or 1, 1, #tracks)
    local items = {}
    for k = i, math.min(#tracks, i + A.QUEUE_MAX) do
        items[#items + 1] = wire_track(tracks[k])
    end
    for n, chunk in ipairs(chunks(items, src)) do
        if n == 1 then
            A.send({ op = "play_tracks", src = src, items = chunk, ctx = ctx or "", ctxk = ctxk or "" })
        else
            A.send({ op = "add_tracks", src = src, items = chunk, cont = true })
        end
    end
end

function A.add_list(tracks, src_override)
    local src = src_override or A.browse_src()
    if not src or not tracks or #tracks == 0 then return end
    local room_left = A.QUEUE_MAX - #A.state.queue
    if room_left <= 0 then
        A.set_note("The queue is full")
        return
    end
    local items = {}
    for k = 1, math.min(#tracks, room_left) do items[#items + 1] = wire_track(tracks[k]) end
    local all_ok = true
    for _, chunk in ipairs(chunks(items, src)) do
        if not A.send({ op = "add_tracks", src = src, items = chunk }) then all_ok = false end
    end
    if all_ok then
        A.set_note(#items == 1 and ("Added “" .. U.cut(tracks[1].ti, 40) .. "” to the queue")
            or ("Added " .. #items .. " songs to the queue"))
    end
end

---------------------------------------------------------------------------------------------
-- Radio stations

-- The Radio page over the library page (Back goes to the library).
function A.open_radio()
    A.reset_nav({ v = "home" })
    A.push({ v = "radio" })
end

-- "NL · jazz · smooth jazz" (the subtitle of a station everywhere it shows)
function A.station_sub(st)
    local parts = {}
    if st.cc and st.cc ~= "" then parts[#parts + 1] = st.cc end
    if st.tg and st.tg ~= "" then parts[#parts + 1] = st.tg end
    return table.concat(parts, " · ")
end

function A.is_station_current(st)
    local n = A.state.now
    return n ~= nil and st ~= nil and (n.st == st.id or n.url == st.u)
end

-- Plays (op "play_url") or queues (op "enqueue") a station for the group. list: the stations
-- it was picked from, so a dead one can give way to the next once.
function A.play_station(st, op, list)
    op = op or "play_url"
    A.ensure_group_for_link()
    local ok = A.send({ op = op, url = st.u, title = st.n, ar = U.cut(A.station_sub(st), 40), st = st.id })
    if ok then
        if op == "play_url" then
            A.station_list = list
            A.station_fallback = true
            A.set_note("")
        else
            A.set_note("Queued “" .. st.n .. "”")
        end
    end
    return ok
end

return A
