-- A full list from the Radio page: a directory query (paged as it scrolls), your stations, the
-- group's favorites, all genres, or the country picker.
-- v = { v = "radio_list", kind = "query"|"favs"|"shelf"|"tags"|"countries", title, q, pages }

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local R = require("lib.radio")
local favs = require("lib.radio_favs")
local radio_view = require("lib.views.radio")

local V = {}

local MAX_PAGES = 5   -- 200 stations is plenty to scroll through

local function station_opts(list)
    return {
        on_play = function(i)
            local st = list[i].st or list[i]
            if A.is_station_current(st) then A.send({ op = "toggle" }) else A.play_station(st, "play_url", list) end
        end,
        on_star = function(i) radio_view.toggle_fav(list[i].st or list[i]) end,
        on_add = function(i) A.play_station(list[i].st or list[i], "enqueue") end,
        is_fav = favs.has,
    }
end

local function query_list(ui, v)
    v.pages = v.pages or 1
    local all, seen = {}, {}
    local last_e, any_loading, full_last = nil, false, false
    for p = 1, v.pages do
        local q = {}
        for k, x in pairs(v.q or {}) do q[k] = x end
        q.offset = (p - 1) * R.PAGE
        local e = R.get(R.path_stations(q))
        last_e = e
        if e.loading and not e.data then any_loading = true end
        if e.data then
            for _, st in ipairs(e.data) do
                if not seen[st.id] then
                    seen[st.id] = true
                    all[#all + 1] = st
                end
            end
            full_last = #e.data >= R.PAGE
        else
            full_last = false
            break
        end
    end
    if #all == 0 then
        if any_loading then
            K.station_rows(ui, nil, {})
        elseif R.offline or (last_e and last_e.failed) then
            if K.offline_card(ui, "The radio directory isn't answering", "Your stations still play.") then R.retry() end
        else
            K.message(ui, "No stations here yet", "Only stations this app can play are listed.", "music_note")
        end
        return
    end
    K.section(ui, U.plural(#all, "station", "stations"))
    local at_end = K.station_rows(ui, all, station_opts(all))
    if any_loading then
        K.station_rows(ui, nil, {})
    elseif last_e and last_e.failed then
        if K.stale_hint(ui, "Couldn't load more") then R.retry() end
    elseif at_end and full_last and v.pages < MAX_PAGES then
        -- the end is on screen: the next page (one request at a time)
        v.pages = v.pages + 1
        ui.request_frame()
    end
end

local function favs_list(ui)
    local mine = favs.list()
    if #mine == 0 then
        K.message(ui, "No stations yet", "Tap the star on a station to keep it here.", "music_note")
        return
    end
    K.section(ui, U.plural(#mine, "station", "stations"), favs.MAX .. " at most")
    K.station_rows(ui, mine, station_opts(mine))
end

local function shelf_list(ui)
    local shelf = favs.shelf()
    if #shelf == 0 then
        K.message(ui, "Nothing shared yet", "Stations people in your group star show up here.", "group")
        return
    end
    local opts = station_opts(shelf)
    opts.sub = function(i)
        local a = shelf[i]
        local who = table.concat(a.names, ", ")
        return a.n > 1 and ("★ " .. a.n .. " · " .. who) or who
    end
    K.station_rows(ui, shelf, opts)
end

-- Chips for a list of names, wrapped; the height is last frame's layout. Returns the index tapped.
local cloud_h = 120
local function chip_cloud(ui, items, label)
    local cv = ui.canvas(cloud_h, { bare = true, scroll = true })
    local inp = cv:input()
    local x, y = 0, 4
    local hit = nil
    for i, it in ipairs(items) do
        local pw = cv:measure(label(it), "mini") + 30
        if x > 0 and x + pw > inp.w then x, y = 0, y + 40 end
        local _, c = K.pill(cv, inp, label(it), x, y, 32, { fill = K.card })
        if c then hit = i end
        x = x + pw + 8
    end
    cv:done()
    if y + 40 ~= cloud_h then
        cloud_h = y + 40
        ui.request_frame()
    end
    return hit
end

local function tags_list(ui)
    local e = R.get(R.path_tags(), "tags")
    local items = {}
    local seen = {}
    for _, g in ipairs(R.GENRES) do
        items[#items + 1] = { name = g }
        seen[g] = true
    end
    if e.data then
        for _, t in ipairs(e.data) do
            if not seen[t.name] then items[#items + 1] = t end
        end
    end
    local i = chip_cloud(ui, items, function(t) return t.name end)
    if e.loading then K.message(ui, "Loading more genres…", nil, "music_note") end
    if i then
        local g = items[i].name
        A.back()
        A.push({ v = "radio_list", kind = "query", title = g:gsub("^%l", string.upper),
            q = { tag = g, cc = radio_view.cc ~= "" and radio_view.cc or nil } })
    end
end

local function countries_list(ui)
    local cv = ui.canvas(52, { bare = true, scroll = true })
    local inp = cv:input()
    local _, ww = K.pill(cv, inp, "Worldwide", 0, 8, 34, { icon = "globe", active = radio_view.cc == "" })
    cv:done()
    if ww then
        radio_view.set_country("", "")
        A.back()
        return
    end
    local e = R.get(R.path_countries(), "countries")
    if not e.data then
        if e.loading then
            K.station_rows(ui, nil, {})
        elseif K.offline_card(ui, "Countries can't be loaded right now", "Worldwide stations still work.") then
            R.retry(R.path_countries())
        end
        return
    end
    local list = e.data
    local ROW = 48
    local vp = ui.viewport()
    local cv2 = ui.canvas(#list * ROW, { bare = true, scroll = true })
    local inp2 = cv2:input()
    local first = math.max(1, math.floor((vp.scroll_y - inp2.y) / ROW))
    local last = math.min(#list, math.ceil((vp.scroll_y - inp2.y + vp.h) / ROW) + 1)
    local picked = nil
    for i = first, last do
        local c = list[i]
        local y = (i - 1) * ROW
        local on = c.cc == radio_view.cc
        if U.hovered(inp2, 0, y, inp2.w, ROW) then cv2:rect(0, y + 2, inp2.w, ROW - 4, K.row_hover, 8) end
        cv2:rect(8, y + 12, 34, 24, on and "accent" or K.card, 6)
        cv2:text(25, y + 16, c.cc, "tiny", on and "on_accent" or "dim", "center")
        cv2:text(56, y + 14, c.name, "small", on and "accent" or "text", "left", inp2.w - 160)
        cv2:text(inp2.w - 12, y + 16, U.plural(c.count, "station", "stations"), "mini", "dim", "right")
        if U.clicked(inp2, 0, y, inp2.w, ROW) then picked = c end
    end
    cv2:done()
    if picked then
        radio_view.set_country(picked.cc, picked.name)
        A.back()
    end
end

function V.draw(ui, w, h, v)
    K.top_bar(ui, v.title or "Radio")
    if v.kind == "favs" then
        favs_list(ui)
    elseif v.kind == "shelf" then
        shelf_list(ui)
    elseif v.kind == "tags" then
        tags_list(ui)
    elseif v.kind == "countries" then
        countries_list(ui)
    else
        query_list(ui, v)
    end
    ui.spacer(16)
end

return V
