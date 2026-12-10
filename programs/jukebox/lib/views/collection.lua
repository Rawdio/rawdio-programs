-- A playlist or an album: a hero with its cover, the big play button, and the track table.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")
local cover = require("lib.cover")

local V = {}

local function hero(ui, v, d)
    local vp = ui.viewport()
    local compact = K.compact(vp.w)
    local cs = compact and math.min(176, vp.w - 80) or 192
    local hh = compact and (cs + 112) or (cs + 40)
    local cv = ui.canvas(hh, { bare = true, scroll = true })
    local inp = cv:input()
    local seed = cover.seed(v.kind, v.id, d.name or v.name)
    local wash = U.mix(K.T.surface, cover.wash(seed, v.name), K.T.dark and 0.85 or 0.45)
    cv:gradient(0, 0, inp.w, hh, wash, K.T.surface)
    local kind_lbl = v.kind == "album" and "ALBUM" or "PLAYLIST"
    local name = d.name or v.name or ""
    local meta = {}
    if d.owner and d.owner ~= "" then meta[#meta + 1] = d.owner end
    if d.yr and d.yr > 0 then meta[#meta + 1] = tostring(d.yr) end
    if d.count then
        local m = U.plural(d.count, "song", "songs")
        if d.dur and d.dur > 0 then m = m .. ", " .. U.fmt_total(d.dur / 1000) end
        meta[#meta + 1] = m
    end
    local meta_s = table.concat(meta, "  ·  ")
    if compact then
        local cx = (inp.w - cs) * 0.5
        cover.draw(cv, cx, 12, cs, seed, name, v.kind)
        cv:text(inp.w * 0.5, cs + 26, name, "large", "text", "center", inp.w - 24)
        cv:text(inp.w * 0.5, cs + 62, kind_lbl .. "  ·  " .. meta_s, "mini", "dim", "center", inp.w - 24)
    else
        cover.draw(cv, 20, 20, cs, seed, name, v.kind)
        local tx = cs + 44
        local tw = inp.w - tx - 20
        cv:text(tx, cs - 76, kind_lbl, "tiny", "text")
        local size = cv:measure(name, "display") <= tw and "display" or "title"
        cv:text(tx, cs - (size == "display" and 58 or 50), name, size, "text", "left", tw)
        cv:text(tx, cs + 2, meta_s, "mini", "dim", "left", tw)
    end
    cv:done()
end

local function actions(ui, v, d, src)
    local cv = ui.canvas(76, { bare = true, scroll = true })
    local inp = cv:input()
    local ck = A.ctx_key(v.kind, v.id, src)
    local this = A.is_current_ctx(v.kind, v.id, src)
    local tracks = d.tracks or {}
    if K.play_button(cv, inp, 32, 38, 28, this and A.state.playing) and #tracks > 0 then
        if this then
            A.send({ op = "toggle" })
        else
            A.play_list(tracks, 1, A.ctx_label(d), ck, src)
        end
    end
    if K.icon_button(cv, inp, "shuffle", 100, 38, { size = 26, active = A.state.shuffle, dot = true }) then
        local on = not A.state.shuffle
        A.send({ op = "shuffle", on = on })
        if on and not this and #tracks > 0 then
            -- Shuffle across all tracks so earlier tracks are never dropped.
            local order = {}
            for i = 1, #tracks do order[i] = tracks[i] end
            U.shuffle(order)
            A.play_list(order, 1, A.ctx_label(d), ck, src)
        end
    end
    if K.icon_button(cv, inp, "queue_music", 148, 38, { size = 26, disabled = #tracks == 0 }) then
        A.add_list(tracks, src)
    end
    local refresh_clicked = false
    if src then
        if cv:key_pressed("r") and cv:key_down("ctrl") then refresh_clicked = true end
        local rlbl = d.loading and "Syncing…" or "Refresh"
        local _, rc = K.pill(cv, inp, rlbl, inp.w, 24, 28, { align_right = true })
        if rc and not d.loading then refresh_clicked = true end
    end
    if d.loading then
        local a = (K.step(ui, 40) % 25) * 14.4
        cv:ring(196, 38, 8, 11, a, a + 270, "dim")
    end
    cv:done()
    if refresh_clicked and src and not d.loading then
        A.load_collection(v.kind, v.id, src, true)
    end
end

local function table_head(ui, show_album)
    local cv = ui.canvas(34, { bare = true, scroll = true })
    local inp = cv:input()
    local w = inp.w
    local compact = K.compact(w)
    cv:text(22, 8, "#", "mini", "dim", "center")
    cv:text(104, 8, "Title", "mini", "dim")
    if show_album and not compact then cv:text(w * 0.58 + 16, 8, "Album", "mini", "dim") end
    cv:text(w - 12, 8, "Time", "mini", "dim", "right")
    cv:rect(0, 32, w, 1, "separator")
    cv:done()
end

local function skeleton_rows(ui)
    local cv = ui.canvas(8 * 56, { bare = true, scroll = true })
    local inp = cv:input()
    for i = 0, 7 do
        local y = i * 56
        cv:rect(50, y + 8, 40, 40, K.skeleton, 4)
        cv:rect(104, y + 14, inp.w * 0.32, 10, K.skeleton, 4)
        cv:rect(104, y + 32, inp.w * 0.18, 8, K.skeleton, 4)
    end
    cv:done()
end

function V.draw(ui, w, h, v)
    local src = v.src or A.browse_src()
    local k = A.detail_key(v.kind, v.id, src)
    local d = A.details[k] or { loading = src ~= nil }
    K.top_bar(ui, nil)
    hero(ui, v, d)
    actions(ui, v, d, src)
    if d.err then
        if K.error_banner(ui, d.err) then
            A.details[k] = nil
            A.load_collection(v.kind, v.id, src)
        end
        return
    end
    if not d.tracks then
        skeleton_rows(ui)
        return
    end
    if #d.tracks == 0 then
        K.message(ui, "This " .. (v.kind == "album" and "album" or "playlist") .. " is empty", nil, "queue_music")
        return
    end
    local is_album = v.kind == "album"
    table_head(ui, not is_album)
    K.track_rows(ui, d.tracks, {
        numbered = true,
        show_album = not is_album,
        number = is_album and function(i) return (d.tracks[i].n or 0) > 0 and d.tracks[i].n or i end or nil,
        on_play = function(i)
            local t = d.tracks[i]
            if A.is_current(t, src) then
                A.send({ op = "toggle" })
            else
                A.play_list(d.tracks, i, A.ctx_label(d), A.ctx_key(v.kind, v.id, src), src)
            end
        end,
        on_open = function(i)
            A.open_track(d.tracks[i], { kind = v.kind, id = v.id, name = d.name, idx = i, src = src })
        end,
        on_add = function(i) A.add_list({ d.tracks[i] }, src) end,
    })
    ui.spacer(24)
end

return V
