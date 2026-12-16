-- The library: playlists and new albums for the active library in your listening group,
-- with a group switcher pill and multi-library tabs when a group shares multiple servers.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local R = require("lib.radio")
local favs = require("lib.radio_favs")
local radio_view = require("lib.views.radio")

local V = {}

-- One row of radio under the library: your stations, else what's popular (from the cache;
-- nothing at all while the directory is down and nothing is cached).
local function radio_row(ui)
    local list = favs.list()
    local title = "Your stations"
    if #list == 0 then
        local e = R.get(R.POPULAR)
        list = e.data
        title = "Radio picks"
        if not list or #list == 0 then return end
    end
    ui.spacer(10)
    if K.section_link(ui, title, "Radio") then
        A.push({ v = "radio" })
        return
    end
    K.station_grid(ui, list, {
        max_rows = 1,
        is_fav = favs.has,
        on_play = function(i)
            local st = list[i]
            if A.is_station_current(st) then A.send({ op = "toggle" }) else A.play_station(st, "play_url", list) end
        end,
        on_star = function(i) radio_view.toggle_fav(list[i]) end,
    })
end

local function on_play(c, playing_this)
    if playing_this then
        A.send({ op = "toggle" })
    else
        A.play_collection(c)
    end
end

function V.draw(ui, w, h)
    local compact = K.compact(w)
    local my_g = A.my_group()
    local others = A.other_open_groups()
    local libs = A.group_libraries()
    local bs = A.browse_src()
    local lib = A.current_lib(bs)

    -- Top group status bar: clickable pill to open Listening Groups, plus live other-groups hint.
    local gbar = ui.canvas(40, { bare = true, scroll = true })
    local ginp = gbar:input()
    local open_groups = false
    if my_g then
        local glbl = my_g.name .. "  ·  " .. tostring(#my_g.members)
        local gw, clicked = K.pill(gbar, ginp, glbl, 0, 4, 30, {
            icon = my_g.open and "headphones" or "lock",
            active = true,
            max_w = math.max(140, ginp.w - (compact and 100 or 180)),
        })
        if clicked then open_groups = true end
        if #others > 0 then
            local olbl = compact and ("+" .. tostring(#others)) or (U.plural(#others, "other group", "other groups"))
            local _, oclick = K.pill(gbar, ginp, olbl, gw + 8, 4, 30, { dot = "accent" })
            if oclick then open_groups = true end
        end
    else
        local olbl = #others > 0 and ("Join a group (" .. tostring(#others) .. ")") or "Listening Groups"
        local _, clicked = K.pill(gbar, ginp, olbl, 0, 4, 30, { icon = "group", primary = #others > 0 })
        if clicked then open_groups = true end
    end
    gbar:done()
    if open_groups then
        A.push({ v = "groups" })
        return
    end

    -- Header: library title, server pill or library tabs, and quick action icons (search / link / groups)
    local show_tabs = (#libs > 1) or (my_g ~= nil and A.my_src ~= nil and not A.my_lib_shared())
    local hh = compact and (show_tabs and 86 or 78) or (show_tabs and 96 or 90)
    local cv = ui.canvas(hh, { bare = true, scroll = true })
    local inp = cv:input()
    local title = bs and A.src_display_name(bs) or (my_g and my_g.name or "Jukebox")
    cv:text(0, compact and 4 or 6, title, compact and "large" or "title", "text", "left", inp.w - 136)

    -- Right-side action buttons: Groups, Link/Radio, Search
    local bx = inp.w - 18
    if K.icon_button(cv, inp, "group", bx, 26, { size = 20, active = #others > 0, dot = #others > 0 }) then
        A.push({ v = "groups" })
        cv:done()
        return
    end
    bx = bx - 42
    if K.icon_button(cv, inp, "radio", bx, 26, { size = 21 }) then
        A.push({ v = "radio" })
        cv:done()
        return
    end
    if bs then
        bx = bx - 42
        if K.icon_button(cv, inp, "search", bx, 26, { size = 22 }) then
            A.push({ v = "search" })
            cv:done()
            return
        end
    end
    if bs and cv:key_pressed("f") and cv:key_down("ctrl") then A.push({ v = "search" }) end
    local refresh_clicked = false
    if bs and cv:key_pressed("r") and cv:key_down("ctrl") then refresh_clicked = true end

    -- Row 2 inside header: either multi-library switcher tabs or single server badge, plus Refresh
    local hy = compact and 44 or 56
    local switched_key = nil
    local share_clicked = false
    local ref_w = 0
    if bs then
        local rh = show_tabs and 28 or 24
        local rlbl = lib.loading > 0 and "Syncing…" or "Refresh"
        local rc
        ref_w, rc = K.pill(cv, inp, rlbl, inp.w, hy, rh, { align_right = true })
        if rc and lib.loading == 0 then refresh_clicked = true end
    end
    local row2_right = ref_w > 0 and (inp.w - ref_w - 8) or inp.w
    if show_tabs then
        local tx = 0
        for _, entry in ipairs(libs) do
            local active = bs and (entry.key == A.src_key(bs))
            local pw, clicked = K.pill(cv, inp, entry.label, tx, hy, 28, {
                dot = active and "success" or nil,
                active = active,
                max_w = math.min(180, math.max(80, row2_right - tx)),
            })
            if clicked then switched_key = entry.key end
            tx = tx + pw + 8
            if tx > row2_right - 90 then break end
        end
        if my_g and A.my_src and not A.my_lib_shared() and tx < row2_right - 90 then
            local _, sc = K.pill(cv, inp, "+ Share mine", tx, hy, 28)
            if sc then share_clicked = true end
        end
    elseif bs then
        local host = U.host_of(bs.b) .. "  ·  " .. bs.u
        local hw = math.max(48, math.min(row2_right, cv:measure(host, "mini") + 34))
        cv:rect(0, hy, hw, 24, K.card, 12)
        cv:circle(13, hy + 12, 4, lib.err and "warning" or "success")
        cv:text(24, hy + 5, host, "mini", "dim", "left", hw - 32)
    end
    cv:done()

    if switched_key then
        A.select_library(switched_key)
        return
    end
    if share_clicked then
        A.toggle_share_my_lib()
        return
    end
    if refresh_clicked and bs then
        A.refresh_library(bs)
    end

    -- No Subsonic library in this group yet
    if not bs then
        if my_g and my_g.libs and #my_g.libs > 0 then
            K.message(ui, "Loading shared library…", "Syncing " .. my_g.libs[1].host .. " from " .. A.peer_name(my_g.host),
                "library_music")
            ui.wake_in(250)
            return
        end
        K.message(ui, "No music library in this group yet",
            "Listen to internet radio together, or connect a Subsonic server.", "radio")
        local acv = ui.canvas(52, { bare = true, scroll = true })
        local ainp = acv:input()
        local b2_lbl = A.my_src and "Share my library" or "Connect Subsonic server"
        local w1 = acv:measure("Browse radio", "small") + 38 * 0.9 + 26
        local w2 = acv:measure(b2_lbl, "small") + 38 * 0.9 + 26
        local total_w = w1 + w2 + 10
        local x0 = math.max(0, (ainp.w - total_w) * 0.5)
        local pw1, c1 = K.pill(acv, ainp, "Browse radio", x0, 6, 38, { primary = true, icon = "radio", size = "small" })
        local _, c2 = K.pill(acv, ainp, b2_lbl, x0 + pw1 + 10, 6, 38, { icon = "library_music", size = "small" })
        acv:done()
        if c1 then
            A.push({ v = "radio" })
        elseif c2 then
            if A.my_src then A.toggle_share_my_lib() else A.push({ v = "connect" }) end
        end
        return
    end

    if lib.err and lib.loading == 0 then
        if K.error_banner(ui, lib.err) then A.load_home(bs) end
    end

    local pls = lib.playlists
    K.section(ui, "Playlists", pls and #pls > 0 and U.plural(#pls, "playlist", "playlists") or nil)
    if pls and #pls == 0 then
        K.message(ui, "No playlists yet", "Make one in your server's web app and it shows up here.", "queue_music")
    else
        K.card_grid(ui, pls, { on_play = on_play, on_open = A.open_collection })
    end

    ui.spacer(10)
    local albums = lib.albums
    if albums == nil or #albums > 0 then
        K.section(ui, "New albums")
        K.card_grid(ui, albums, { on_play = on_play, on_open = A.open_collection, max_rows = 2 })
    end
    radio_row(ui)
    ui.spacer(16)
end

return V
