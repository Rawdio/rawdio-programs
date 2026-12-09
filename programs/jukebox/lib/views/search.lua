-- Search the library: songs and albums, as you type.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")

local V = {}

local DEBOUNCE_MS = 400

function V.draw(ui, w, h)
    local S = A.search
    local bs = A.browse_src()
    K.top_bar(ui, bs and ("Search · " .. A.src_display_name(bs)) or "Search")
    ui.row(42, { -1 })
    local q, submitted = ui.textbox("jb_search", S.q, "What do you want to listen to?")
    if q ~= S.q then
        S.q = q
        S.typed_ms = A.now_ms()
    end
    local tq = U.trim(S.q)
    if submitted or (tq ~= S.sent_q and #tq >= 2 and A.now_ms() - S.typed_ms >= DEBOUNCE_MS) then
        A.run_search(tq)
    elseif tq ~= S.sent_q and #tq >= 2 then
        local rem = DEBOUNCE_MS - (A.now_ms() - S.typed_ms)
        ui.wake_in(math.max(16, rem))
    end
    ui.spacer(6)

    if #tq < 2 then
        K.message(ui, "Search " .. (bs and A.src_display_name(bs):lower() or "the library"),
            "Songs and albums on " .. (bs and U.host_of(bs.b) or "your server"), "search")
        return
    end
    if S.err then
        if K.error_banner(ui, S.err) then
            S.sent_q = ""
            A.run_search(tq)
        end
        return
    end
    local r = S.res
    if not r or (S.loading and (#r.songs == 0 and #r.albums == 0)) then
        K.message(ui, "Searching…", nil, "search")
        return
    end
    if #r.songs == 0 and #r.albums == 0 then
        K.message(ui, "Nothing found for “" .. U.cut(S.sent_q, 40) .. "”", "Check the spelling, or try fewer words.",
            "search")
        return
    end
    if #r.songs > 0 then
        K.section(ui, "Songs", U.plural(#r.songs, "song", "songs"))
        K.track_rows(ui, r.songs, {
            numbered = true,
            on_play = function(i)
                local t = r.songs[i]
                if A.is_current(t) then
                    A.send({ op = "toggle" })
                else
                    A.play_list(r.songs, i, "Search · " .. U.cut(S.sent_q, 40), "search:" .. S.sent_q)
                end
            end,
            on_open = function(i) A.open_track(r.songs[i], { src = bs }) end,
            on_add = function(i) A.add_list({ r.songs[i] }, bs) end,
        })
    end
    if #r.albums > 0 then
        ui.spacer(10)
        K.section(ui, "Albums")
        K.card_grid(ui, r.albums, {
            on_play = function(c, playing_this)
                if playing_this then A.send({ op = "toggle" }) else A.play_collection(c) end
            end,
            on_open = A.open_collection,
        })
    end
    ui.spacer(16)
end

return V
