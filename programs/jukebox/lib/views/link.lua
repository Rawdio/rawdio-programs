-- Play a direct HTTPS audio link or a Radio Garden page, with no music server.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local links = require("lib.links")

local V = {}

local url_input, title_input = "", ""

local function submit(op)
    A.ensure_group_for_link()
    local parsed = links.parse(url_input, title_input)
    if parsed.kind == "rg_place" then
        local _, note = links.lookup_place(parsed, op)
        A.set_note(note)
    else
        links.auto_fallback = false
        if A.send({ op = op, url = parsed.url, title = parsed.title, headers = parsed.headers }) then
            A.set_note(op == "play_url" and ("Playing “" .. parsed.title .. "”") or ("Queued “" .. parsed.title .. "”"))
        end
    end
    url_input, title_input = "", ""
end

function V.draw(ui, w, h)
    K.top_bar(ui, "Play a link")
    local cv = ui.canvas(52, { bare = true, scroll = true })
    cv:text(0, 4, "Any HTTPS audio stream: MP3, FLAC, WAV, Icecast,", "mini", "dim", "left", cv:input().w)
    cv:text(0, 24, "M3U / PLS playlists, or a radio.garden page.", "mini", "dim", "left", cv:input().w)
    cv:done()

    ui.row(40, { -1 })
    local submitted
    url_input, submitted = ui.textbox("jb_link_url", url_input, "https://radio.garden/listen/… or https://…/live.mp3")
    ui.row(40, { -1 })
    title_input = ui.textbox("jb_link_title", title_input, "Name (optional)")

    local cv2 = ui.canvas(52, { bare = true, scroll = true })
    local inp = cv2:input()
    local empty = U.trim(url_input) == ""
    local pw, play = K.pill(cv2, inp, "Play now", 0, 8, 38, { primary = true, icon = "play", size = "small" })
    local _, add = K.pill(cv2, inp, "Add to queue", pw + 10, 8, 38, { icon = "add", size = "small" })
    cv2:done()
    if not empty and (play or submitted) then
        submit("play_url")
    elseif not empty and add then
        submit("enqueue")
    end

    if #links.stations > 0 then
        K.section(ui, "Stations in " .. links.city, tostring(#links.stations))
        local tracks = {}
        for i, s in ipairs(links.stations) do
            tracks[i] = { url = s.url, ti = s.title, ar = links.city, d = 0, h = links.RG_HEADERS }
        end
        K.track_rows(ui, tracks, {
            on_play = function(i)
                links.fallback_idx = i
                links.auto_fallback = false
                local s = links.stations[i]
                A.send({ op = "play_url", url = s.url, title = s.title .. " · " .. links.city, headers = links.RG_HEADERS })
            end,
            on_add = function(i)
                local s = links.stations[i]
                if A.send({ op = "enqueue", url = s.url, title = s.title .. " · " .. links.city, headers = links.RG_HEADERS }) then
                    A.set_note("Queued “" .. s.title .. "”")
                end
            end,
        })
    end
end

return V
