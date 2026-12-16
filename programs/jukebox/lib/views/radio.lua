-- Radio: search the directory, genres, a country, your stations, the group's, popular and
-- trending. Everything here plays for the whole listening group.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local R = require("lib.radio")
local favs = require("lib.radio_favs")

local V = {}

local DEBOUNCE_MS = 400

V.search = { q = "", typed_ms = 0, sent = "" }

-- Country chosen on this device ("" = worldwide), kept in store "rb_cc".
local cc_loaded = false
V.cc, V.cc_name = "", ""

function V.load_country()
    if cc_loaded then return end
    cc_loaded = true
    if not store then return end
    local ok, v = pcall(store.get, "rb_cc")
    if ok and type(v) == "table" and type(v.cc) == "string" and v.cc:match("^%u%u$") then
        V.cc = v.cc
        V.cc_name = type(v.name) == "string" and U.cut(v.name, 40) or v.cc
    end
end

function V.set_country(cc, name)
    V.cc, V.cc_name = cc or "", name or ""
    if store then
        if V.cc == "" then pcall(store.del, "rb_cc") else pcall(store.set, "rb_cc", { cc = V.cc, name = V.cc_name }) end
    end
end

-- Star with a note when the list is full.
function V.toggle_fav(st)
    local on, note = favs.toggle(st)
    if on == nil then
        A.set_note(note or "Couldn't save this station")
    elseif on then
        A.set_note("Saved “" .. st.n .. "” to your stations")
    end
end

local function play(list)
    return function(i)
        local st = list[i].st or list[i]
        if A.is_station_current(st) then
            A.send({ op = "toggle" })
        else
            A.play_station(st, "play_url", list)
        end
    end
end

local function star(list)
    return function(i) V.toggle_fav(list[i].st or list[i]) end
end

local function add(list)
    return function(i) A.play_station(list[i].st or list[i], "enqueue") end
end

-- A grid section of a directory query; hidden when it came back empty.
local function query_section(ui, title, path, list_view, rows)
    local e = R.get(path)
    if e.data and #e.data == 0 and not e.loading then return end
    if not e.data and (e.failed or R.offline) then return end
    if K.section_link(ui, title, "See all") then
        A.push(list_view)
        return
    end
    K.station_grid(ui, e.data, {
        max_rows = rows or 1,
        on_play = e.data and play(e.data),
        on_star = e.data and star(e.data),
        is_fav = favs.has,
    })
    if e.stale and e.failed and not e.loading and not R.offline then
        if K.stale_hint(ui) then R.retry(path) end
    end
    ui.spacer(8)
end

local function header(ui, compact)
    -- search
    ui.row(42, { -1 })
    local S = V.search
    local q, submitted = ui.textbox("jb_radio_q", S.q, "Search stations")
    if q ~= S.q then
        S.q = q
        S.typed_ms = A.now_ms()
    end
    local tq = U.trim(S.q)
    if submitted or (tq ~= S.sent and A.now_ms() - S.typed_ms >= DEBOUNCE_MS) then
        S.sent = tq
    elseif tq ~= S.sent then
        ui.wake_in(math.max(16, DEBOUNCE_MS - (A.now_ms() - S.typed_ms)))
    end

    -- country + link, then genre chips (two rows, then "More")
    local cv = ui.canvas(compact and 120 or 88, { bare = true, scroll = true })
    local inp = cv:input()
    local ctry = V.cc ~= "" and V.cc_name or "Worldwide"
    local cw, cclick = K.pill(cv, inp, ctry, 0, 8, 32, { icon = "globe", active = V.cc ~= "", max_w = 200 })
    local _, lclick = K.pill(cv, inp, "Paste a link", cw + 8, 8, 32, { icon = "music_note" })
    local x, y = 0, 50
    local more_w = cv:measure("More genres", "mini") + 30 + 21   -- the pill's icon too
    local genre = nil
    local row = 1
    for _, g in ipairs(R.GENRES) do
        local gw = cv:measure(g, "mini") + 30
        if x + gw > inp.w - (row == (compact and 2 or 1) and (more_w + 8) or 0) then
            row = row + 1
            if row > (compact and 2 or 1) then break end
            x, y = 0, y + 38
        end
        local _, gc = K.pill(cv, inp, g, x, y, 30, { fill = K.card })
        if gc then genre = g end
        x = x + gw + 8
    end
    local _, mc = K.pill(cv, inp, "More genres", x, y, 30, { icon = "expand_more" })
    cv:done()
    if cclick then A.push({ v = "radio_list", kind = "countries", title = "Choose a country" }) end
    if lclick then A.push({ v = "link" }) end
    if mc then A.push({ v = "radio_list", kind = "tags", title = "Genres" }) end
    if genre then
        A.push({ v = "radio_list", kind = "query", title = genre:gsub("^%l", string.upper),
            q = { tag = genre, cc = V.cc ~= "" and V.cc or nil } })
    end
    return tq
end

local function search_results(ui, tq)
    if #tq < 2 then
        K.message(ui, "Keep typing", "Station names, at least two letters.", "search")
        return
    end
    local path = R.path_stations({ name = tq, order = "clickcount" })
    local e = R.get(path, "stations", { tag = "search", front = true })
    if not e.data then
        if e.loading then
            K.station_rows(ui, nil, {})
        else
            K.message(ui, "Search isn't answering", "The radio directory can't be reached right now.", "search")
            if K.offline_card(ui, "Radio directory unreachable", "Your stations still play.") then R.retry(path) end
        end
        return
    end
    if #e.data == 0 then
        K.message(ui, "No stations called “" .. U.cut(tq, 40) .. "”", "Only stations this app can play are listed.", "search")
        return
    end
    K.section(ui, "Stations", U.plural(#e.data, "station", "stations"))
    K.station_rows(ui, e.data, { on_play = play(e.data), on_star = star(e.data), on_add = add(e.data), is_fav = favs.has })
end

function V.draw(ui, w, h)
    V.load_country()
    local compact = K.compact(w)
    K.top_bar(ui, "Radio")
    local tq = header(ui, compact)
    if tq ~= "" then
        search_results(ui, tq)
        ui.spacer(16)
        return
    end

    if R.offline then
        if K.offline_card(ui, "The radio directory isn't answering", "Your stations and the group's still play.") then
            R.retry()
        end
        ui.spacer(4)
    end

    local mine = favs.list()
    if #mine > 0 then
        if K.section_link(ui, "Your stations", #mine > 4 and "See all" or nil) then
            A.push({ v = "radio_list", kind = "favs", title = "Your stations" })
            return
        end
        K.station_grid(ui, mine, { max_rows = 1, on_play = play(mine), on_star = star(mine), is_fav = favs.has })
        ui.spacer(8)
    end

    local shelf = favs.shelf()
    if #shelf > 0 then
        if K.section_link(ui, "Group favorites", #shelf > 4 and "See all" or nil) then
            A.push({ v = "radio_list", kind = "shelf", title = "Group favorites" })
            return
        end
        K.station_grid(ui, shelf, {
            max_rows = 1, on_play = play(shelf), on_star = star(shelf), is_fav = favs.has,
            sub = function(i)
                local a = shelf[i]
                return a.n > 1 and ("★ " .. a.n .. " · " .. table.concat(a.names, ", ")) or a.names[1]
            end,
        })
        ui.spacer(8)
    end

    if V.cc ~= "" then
        local q = { cc = V.cc, order = "clickcount" }
        query_section(ui, "Popular in " .. V.cc_name, R.path_stations(q),
            { v = "radio_list", kind = "query", title = "Popular in " .. V.cc_name, q = q }, 1)
    end
    query_section(ui, "Popular worldwide", R.POPULAR,
        { v = "radio_list", kind = "query", title = "Popular worldwide", q = { order = "clickcount" } }, 2)
    query_section(ui, "Trending now", R.TRENDING,
        { v = "radio_list", kind = "query", title = "Trending now", q = { order = "clicktrend" } }, 1)

    local pe = R.peek(R.POPULAR)
    if R.offline and #mine == 0 and #shelf == 0 and not (pe and pe.data) then
        K.message(ui, "Nothing to play yet", "Star stations once the directory is back and they play from here any time.",
            "music_note")
    end
    ui.spacer(16)
end

return V
