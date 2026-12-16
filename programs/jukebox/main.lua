-- Community Jukebox: multi-group listening with shared Subsonic libraries.
--
-- Anyone can start a listening group with their Subsonic server (Navidrome, Airsonic, Gonic, ...)
-- or a direct audio / Radio Garden link, and anyone else can join to listen in sync and browse
-- the group's shared libraries as if they were their own. Multiple groups can run at once, and
-- listeners (or whole groups) can switch freely.

local A = require("lib.app")
local G = require("lib.groups")
local K = require("lib.kit")
local sub = require("lib.subsonic")
local links = require("lib.links")
local radio = require("lib.radio")
local favs = require("lib.radio_favs")
local bar = require("lib.player_bar")
local U = require("lib.util")

local views = {
    groups = require("lib.views.groups"),
    connect = require("lib.views.connect"),
    link = require("lib.views.link"),
    radio = require("lib.views.radio"),
    radio_list = require("lib.views.radio_list"),
    home = require("lib.views.home"),
    collection = require("lib.views.collection"),
    track = require("lib.views.track"),
    search = require("lib.views.search"),
    queue = require("lib.views.queue"),
}

local player = media.create()
A.player = player

-- Fixtures for the GUI screenshot scenes; not part of the shipped bundle.
local has_demo, demo = pcall(require, "lib.demo")
if not has_demo then demo = nil end

---------------------------------------------------------------------------------------------
-- Group state -> local audio player

local loaded_seq = -1
local loaded_gid = nil
local retry_load = false

local function sync_player()
    local st = A.state
    local url = A.track_url(st.now)
    if url == "" then
        retry_load = false
        loaded_seq = -1
        loaded_gid = st.gid
        player:stop()
        return
    end
    local ps = player:state()
    local cur_url = player:url()
    if cur_url ~= url:sub(1, 511) or loaded_seq ~= st.seq or loaded_gid ~= st.gid or
       ps.status == "idle" or ps.status == "error" then
        local opts = st.now.url and links.load_opts(st.now.url, st.now.h) or nil
        local ok, err = player:load(url, opts)
        if ok or err == "awaiting_user_approval" or err == "denied_by_user" then
            loaded_seq = st.seq
            loaded_gid = st.gid
            retry_load = false
        else
            retry_load = (err == "prompt_pending" or
                (type(err) == "string" and err:find("media load rate limit", 1, true) ~= nil))
        end
        if not ok and err then A.set_note(sub.reason(err)) end
    else
        retry_load = false
    end
    player:sync_to(st.pos_ms, st.ts_ms, st.playing)
end

---------------------------------------------------------------------------------------------
-- The phone's lock screen (media.now_playing; apps before it have none)

local function update_now_playing()
    if not media.now_playing then return end
    local t = A.state.now
    if not t then
        media.now_playing(nil)
        return
    end
    media.now_playing({
        title = t.ti or "",
        artist = (t.ar and t.ar ~= "") and t.ar or (t.url and U.host_of(t.url)) or "",
        album = t.al or "",
        player = player,
        can_next = #A.state.queue > 0,
        can_prev = true,
    })
end

local function sync_player_and_card()
    sync_player()
    update_now_playing()
end

A.on_state = sync_player_and_card

-- The lock screen's buttons: what the player bar's do, for the whole group.
function on_media_command(cmd, pos_ms)
    local st = A.state
    if cmd == "play" or cmd == "pause" then
        if st.now and st.playing ~= (cmd == "play") then A.send({ op = "toggle" }) end
    elseif cmd == "next" then
        A.send({ op = "next" })
    elseif cmd == "prev" then
        A.send({ op = "prev" })
    elseif cmd == "seek" and st.now then
        A.seek_pending = { pos_ms = pos_ms, at_ms = A.now_ms(), seq = st.seq }
        A.send({ op = "seek", pos_ms = pos_ms })
    end
end

---------------------------------------------------------------------------------------------
-- Lifecycle callbacks

function on_init(ctx)
    app.set_tick_hz(4)
    G.refresh_names()
    local had_login = A.restore_login()
    radio.restore_home()
    favs.load()
    if demo then
        demo.install(A)
        return
    end
    if ctx.snapshot then
        A.in_init = true
        G.on_dir_snapshot(ctx.snapshot, ctx.snapshot_rev)
        A.in_init = false
    elseif ctx.snapshot_rev then
        G.snap_rev = ctx.snapshot_rev
    end
    if net.is_host() then
        G.reconcile_peers()
    end

    -- Choose a clean, friction-free starting screen.
    if A.my_gid then
        A.reset_nav({ v = "home" })
    elseif had_login then
        -- Returning user with a saved Subsonic server: start in their own Open group right away!
        A.create_own_group({ share_my_src = true, open_view = "home" })
    elseif #G.open_groups(nil) > 0 then
        -- Active groups exist & user has no server: land on Listening Groups Lobby to Join!
        A.reset_nav({ v = "groups" })
    else
        -- First user, no saved login: internet radio, ready to play.
        A.open_radio()
    end
end

function on_peer_join(peer)
    G.on_peer_join(peer)
end

function on_peer_leave(peer_id)
    G.on_peer_leave(peer_id)
    favs.on_peer_leave(peer_id)
end

function on_snapshot(data, rev)
    G.on_dir_snapshot(data, rev)
    -- If we landed on Connect with nothing typed and a group just appeared, we stay calm:
    -- connect.lua shows a live "Join" banner at the top without stealing focus!
end

function on_host_change(new_host_id)
    G.on_host_change()
end

function on_net(sender_id, msg)
    if type(msg) ~= "table" or type(msg.op) ~= "string" then return end
    local op = msg.op

    -- Layer 1: Directory ops (instance coordinator only).
    if op:sub(1, 4) == "dir_" then
        if net.is_host() then
            G.dir_apply(sender_id, msg)
        end
        return
    end

    -- Layer 2: Per-group sync messages (member side).
    if op == "g_src" then
        A.apply_g_src(sender_id, msg)
        return
    elseif op == "g_sync" then
        A.apply_g_sync(sender_id, msg)
        return
    elseif op == "g_queue" then
        A.apply_g_queue(sender_id, msg)
        return
    elseif op == "g_moved" then
        A.apply_g_moved(sender_id, msg)
        return
    elseif op == "g_hello" then
        if A.is_group_host() and msg.g == A.my_gid then
            G.sync_member(sender_id, A.my_gid, A.state, true)
        end
        return
    elseif op == "rfav" then
        favs.on_net(sender_id, msg)
        return
    elseif op == "revoke_src" then
        A.handle_revoke_src(sender_id, msg)
        return
    end

    -- Layer 2: Playback / queue / library commands (group host only).
    if A.is_group_host() then
        A.host_apply(sender_id, msg)
    end
end

function on_http(req_id, resp)
    if radio.on_http(req_id, resp) then return end
    if sub.on_http(req_id, resp) then return end
    local handled, cmd, note = links.on_http(req_id, resp)
    if handled then
        if cmd then A.send(cmd) end
        A.set_note(note or "")
    end
end

local station_err_seq = -1
local ended_seq = -1
local ended_gid = nil

function on_tick(dt)
    G.flush_sends()
    if net.is_host() and G.dir_hosting and G.snap_dirty then
        G.publish_dir()
    end

    A.tick_library_retries()
    radio.pump()
    favs.tick()

    local st = A.state
    if retry_load and st.now then sync_player() end
    local ps = player:state()
    if st.now and st.playing and ps.status == "playing" then
        -- gentle drift correction by micro-resampling
        player:sync_to(st.pos_ms, st.ts_ms, true)
        if links.auto_fallback then links.auto_fallback = false end
    end
    -- a dead Radio Garden station: try the next one in the city
    if links.auto_fallback and #links.stations > 1 and ps.status == "error" and
       links.fallback_idx >= 1 and links.fallback_idx <= #links.stations and
       ps.url == links.stations[links.fallback_idx].url then
        links.fallback_idx = links.fallback_idx + 1
        if links.fallback_idx <= #links.stations then
            local nxt = links.stations[links.fallback_idx]
            A.set_note("Switching station: " .. nxt.title)
            A.send({ op = "play_url", url = nxt.url, title = nxt.title .. " · " .. links.city, headers = links.RG_HEADERS })
        else
            links.auto_fallback = false
        end
    end
    -- a station that does not play: whoever picked it moves on to the next one in that list,
    -- once; after that a note says so
    if st.now and st.now.st and ps.status == "error" and station_err_seq ~= st.seq then
        station_err_seq = st.seq
        local nxt = nil
        if A.station_fallback and A.station_list then
            A.station_fallback = false
            for i, x in ipairs(A.station_list) do
                local s = x.st or x
                if s.id == st.now.st then
                    local n = A.station_list[i + 1]
                    nxt = n and (n.st or n) or nil
                    break
                end
            end
        end
        if nxt then
            A.set_note("“" .. (st.now.ti or "") .. "” is off the air · trying “" .. nxt.n .. "”")
            A.play_station(nxt, "play_url", A.station_list)
            A.station_fallback = false
        else
            A.set_note("This station is off the air right now · try another")
        end
    elseif ps.status == "playing" and A.station_fallback then
        A.station_fallback = false
    end
    -- the group host moves on when the track ends
    if A.is_group_host() and st.now and st.playing and ps.status == "ended" and
       (ended_seq ~= st.seq or ended_gid ~= st.gid) then
        ended_seq = st.seq
        ended_gid = st.gid
        A.send({ op = "next" })
    end
    update_now_playing()
end

function on_ui(ui, w, h)
    A.T = ui.theme()
    K.begin_frame(A.T)
    local v = A.view()
    if A.scroll_top then
        ui.scroll_to(v.scroll or 0)
        A.scroll_top = false
    end
    bar.footer(ui, w)
    local view = views[v.v] or views.home
    view.draw(ui, w, h, v)
    -- remember where this page was scrolled, for Back
    local cur = A.view()
    if cur == v then v.scroll = ui.viewport().scroll_y end
    if sub.busy() or radio.busy() then ui.wake_in(250) end
end

function on_bar(ui, w, h)
    A.T = ui.theme()
    K.begin_frame(A.T)
    bar.mini(ui, w, h)
end
