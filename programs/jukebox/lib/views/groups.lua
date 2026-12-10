-- Listening Groups: Lobby (join an active group or start your own) and in-session Group
-- switcher (manage privacy, rename, share library, switch solo, or move your whole group).

local A = require("lib.app")
local G = require("lib.groups")
local K = require("lib.kit")
local U = require("lib.util")
local cover = require("lib.cover")

local V = {}

local editing_name = false
local name_buf = ""
local confirm_disconnect = false

local function member_summary(g)
    local names = {}
    local lim = math.min(#g.members, 4)
    for i = 1, lim do
        names[#names + 1] = G.peer_name(g.members[i])
    end
    local s = table.concat(names, ", ")
    if #g.members > lim then
        s = s .. " +" .. tostring(#g.members - lim)
    end
    return s
end

local function lib_summary(g)
    if not g.libs or #g.libs == 0 then return "" end
    local hosts = {}
    for _, l in ipairs(g.libs) do
        if l.host and l.host ~= "" then hosts[#hosts + 1] = l.host end
    end
    return table.concat(hosts, ", ")
end

local function now_line(g)
    if g.now_ti and g.now_ti ~= "" then
        if g.now_ar and g.now_ar ~= "" then
            return g.now_ti .. "  ·  " .. g.now_ar
        end
        return g.now_ti
    end
    return "Ready to play"
end

-- One joinable group card. can_move: show "Move group (N)" beside "Join".
local function group_card(ui, g, opts)
    opts = opts or {}
    local vp = ui.viewport()
    local compact = K.compact(vp.w)
    local can_move = opts.can_move and (opts.move_count or 0) >= 2
    local ch = compact and (can_move and 138 or 124) or 94
    local cv = ui.canvas(ch, { bare = true, scroll = true })
    local inp = cv:input()
    local W = inp.w
    local hov = U.hovered(inp, 0, 4, W, ch - 8)
    cv:rect(0, 4, W, ch - 8, hov and K.card_hover or K.card, 10)

    -- Cover art + live EQ overlay if playing
    local cs = compact and 52 or 62
    local cx, cy = 14, 16
    local seed_txt = (g.now_ti and g.now_ti ~= "") and g.now_ti or g.name
    cover.draw(cv, cx, cy, cs, cover.seed("playlist", g.id, seed_txt), seed_txt, "playlist")
    if g.playing then
        cv:rect(cx, cy, cs, cs, { 0, 0, 0, 125 }, 4)
        K.eq_bars(ui, cv, cx + (cs - 18) * 0.5, cy + (cs - 20) * 0.5, 18, 20, true, { 255, 255, 255 })
    end

    local tx = cx + cs + 14
    local right_reserve = compact and 16 or (can_move and 258 or 116)
    local tw = math.max(80, W - tx - right_reserve)

    cv:text(tx, 15, g.name, "normal", "text", "left", tw)
    cv:text(tx, 39, now_line(g), "mini", g.playing and "accent" or "dim", "left", tw)

    local sub_parts = { U.plural(#g.members, "listener", "listeners") .. ": " .. member_summary(g) }
    local ls = lib_summary(g)
    if ls ~= "" then sub_parts[#sub_parts + 1] = ls end
    cv:text(tx, 59, table.concat(sub_parts, "  ·  "), "tiny", "muted", "left", tw)

    local joined, moved = false, false
    if compact then
        local by = ch - 44
        local jw
        jw, joined = K.pill(cv, inp, "Join", W - 14, by, 32, { primary = true, align_right = true, fill = K.card })
        if can_move then
            local mlbl = "Move group (" .. tostring(opts.move_count) .. ")"
            _, moved = K.pill(cv, inp, mlbl, W - 14 - jw - 8, by, 32,
                { icon = "group", align_right = true, fill = K.card })
        end
    else
        local by = (ch - 34) * 0.5
        local jw
        jw, joined = K.pill(cv, inp, "Join", W - 16, by, 34, { primary = true, align_right = true, fill = K.card })
        if can_move then
            local mlbl = "Move group (" .. tostring(opts.move_count) .. ")"
            _, moved = K.pill(cv, inp, mlbl, W - 16 - jw - 10, by, 34,
                { icon = "group", align_right = true, fill = K.card })
        end
    end
    cv:done()

    if moved then
        A.merge_into_group(g.id)
    elseif joined then
        A.join_group(g.id)
    end
end

-- Featured card for the group you are currently in.
local function my_group_card(ui, g)
    local vp = ui.viewport()
    local compact = K.compact(vp.w)
    local is_host = (g.host == net.me())
    local st = A.state
    local libs = A.group_libraries()

    -- Header block: cover, title, privacy, rename trigger
    local top_h = compact and 112 or 96
    local cv = ui.canvas(top_h, { bare = true, scroll = true })
    local inp = cv:input()
    local W = inp.w
    cv:rect(0, 4, W, top_h - 8, "accent", 10)
    cv:rect(1, 5, W - 2, top_h - 10, K.card, 9)

    local cs = compact and 52 or 62
    local cx, cy = 14, 16
    local seed_txt = (st.now and st.now.ti and st.now.ti ~= "") and st.now.ti or g.name
    cover.draw(cv, cx, cy, cs, cover.seed("playlist", g.id, seed_txt), seed_txt, "playlist")
    if st.now and st.playing then
        cv:rect(cx, cy, cs, cs, { 0, 0, 0, 125 }, 4)
        K.eq_bars(ui, cv, cx + (cs - 18) * 0.5, cy + (cs - 20) * 0.5, 18, 20, true, { 255, 255, 255 })
    end

    local tx = cx + cs + 14
    local right_w = compact and 16 or (is_host and 170 or 90)
    local tw = math.max(80, W - tx - right_w)
    cv:text(tx, 15, g.name, "normal", "text", "left", tw)
    local playing_txt = st.now and ((st.now.ti or "") .. ((st.now.ar and st.now.ar ~= "") and ("  ·  " .. st.now.ar) or ""))
        or "Nothing playing yet"
    cv:text(tx, 40, playing_txt, "mini", (st.now and st.playing) and "accent" or "dim", "left", tw)
    local role_txt = U.plural(#g.members, "listener", "listeners") .. (is_host and "  ·  You're hosting" or ("  ·  Hosted by " .. G.peer_name(g.host)))
    cv:text(tx, 61, role_txt, "tiny", "muted", "left", tw)

    local toggle_priv, start_edit = false, false
    if is_host then
        local py = compact and (top_h - 38) or 18
        local plbl = g.open and "Open" or "Private"
        local pw
        pw, toggle_priv = K.pill(cv, inp, plbl, W - 14, py, 28, {
            align_right = true,
            icon = g.open and "group" or "lock",
            active = not g.open,
            fill = K.card,
        })
        if K.icon_button(cv, inp, "edit", W - 14 - pw - 22, py + 14, { size = 18 }) then
            start_edit = true
        end
    else
        local py = compact and (top_h - 34) or 20
        K.chip(cv, W - 82, py, g.open and "Open" or "Private", { icon = g.open and "group" or "lock", bg = K.T.surface })
    end
    cv:done()

    if toggle_priv then A.set_group_open(not g.open) end
    if start_edit then
        editing_name = not editing_name
        name_buf = g.name
    end

    -- Inline rename bar
    if editing_name and is_host then
        ui.row(38, { -1 })
        local submitted
        name_buf, submitted = ui.textbox("jb_gname", name_buf, "Group name")
        local rcv = ui.canvas(40, { bare = true, scroll = true })
        local rinp = rcv:input()
        local sw, save = K.pill(rcv, rinp, "Save name", 0, 4, 30, { primary = true })
        local _, cancel = K.pill(rcv, rinp, "Cancel", sw + 8, 4, 30)
        rcv:done()
        if save or submitted then
            A.rename_group(name_buf)
            editing_name = false
        elseif cancel then
            editing_name = false
        end
    end

    -- Members + Shared libraries + Actions strip
    local act_h = compact and 120 or 110
    local mcv = ui.canvas(act_h, { bare = true, scroll = true })
    local minp = mcv:input()
    local MW = minp.w

    -- Row 1: member chips
    local mx = 0
    for i, uid in ipairs(g.members) do
        local lbl = G.peer_name(uid)
        if uid == net.me() and lbl ~= "You" then lbl = lbl .. " (you)" end
        local chip_w = mcv:measure(lbl, "tiny") + 38
        if mx + chip_w > MW - 44 and i < #g.members then
            K.chip(mcv, mx, 6, "+" .. tostring(#g.members - i + 1), { bg = K.card })
            break
        end
        local w_drawn = K.chip(mcv, mx, 6, lbl, {
            icon = uid == g.host and "crown" or nil,
            icon_col = "accent",
            col = uid == net.me() and "text" or "dim",
            bg = K.card,
        })
        mx = mx + w_drawn + 6
    end

    -- Row 2: shared libraries chips
    local lx = 0
    if #libs == 0 then
        K.chip(mcv, 0, 38, "No Subsonic library shared (links / radio mode)", { bg = K.card, col = "muted" })
    else
        for i, entry in ipairs(libs) do
            local lbl = entry.label .. " · " .. entry.host
            local w_drawn = K.chip(mcv, lx, 38, lbl, {
                dot = "success",
                col = "dim",
                bg = K.card,
                max_w = math.max(120, (MW - 12) / math.min(#libs, 2)),
            })
            lx = lx + w_drawn + 6
            if lx > MW - 90 and i < #libs then break end
        end
    end

    -- Row 3: action pills
    local ay = compact and 76 or 70
    local ax = 0
    local share_clicked, link_clicked, leave_clicked = false, false, false
    if A.my_src then
        local shared = A.my_lib_shared()
        local slbl = shared and "Stop sharing library" or "Share my library"
        local sw
        sw, share_clicked = K.pill(mcv, minp, slbl, ax, ay, 30, {
            icon = "library_music",
            active = shared,
        })
        ax = ax + sw + 8
    end
    local lw
    lw, link_clicked = K.pill(mcv, minp, "Play link / radio", ax, ay, 30, { icon = "music_note" })
    ax = ax + lw + 8
    if compact and ax > MW - 110 then
        -- Place Leave aligned right on row 1/2 space? Keep cleanly on right if it fits, else compact label
        _, leave_clicked = K.pill(mcv, minp, "Leave", MW, ay, 30, { align_right = true, icon = "leave" })
    else
        _, leave_clicked = K.pill(mcv, minp, "Leave group", MW, ay, 30, { align_right = true, icon = "leave" })
    end
    mcv:done()

    if share_clicked then A.toggle_share_my_lib() end
    if link_clicked then A.push({ v = "link" }) end
    if leave_clicked then A.leave_group() end
end

-- Two-option launcher when not in any group.
local function start_own_cards(ui)
    local vp = ui.viewport()
    local compact = K.compact(vp.w)
    local gap = 12
    local card_h = 84
    local total_h = compact and (card_h * 2 + gap + 8) or (card_h + 8)
    local cv = ui.canvas(total_h, { bare = true, scroll = true })
    local inp = cv:input()
    local W = inp.w
    local cw = compact and W or (W - gap) * 0.5

    local function draw_action(x, y, w, icon, title, sub_txt, primary)
        local hov = U.hovered(inp, x, y, w, card_h)
        cv:rect(x, y, w, card_h, hov and K.card_hover or K.card, 10)
        cv:circle(x + 32, y + card_h * 0.5, 20, primary and "accent" or K.T.surface)
        cv:icon(icon, x + 21, y + card_h * 0.5 - 11, 22, primary and "on_accent" or "accent")
        cv:text(x + 64, y + 20, title, "small", "text", "left", w - 76)
        cv:text(x + 64, y + 44, sub_txt, "mini", "dim", "left", w - 76)
        return U.clicked(inp, x, y, w, card_h)
    end

    local c1_title = A.my_src and ("Start with " .. U.host_of(A.my_src.b)) or "Connect Subsonic server"
    local c1_sub = A.my_src and "Listen solo or let others join your library" or "Navidrome, Airsonic, Gonic and more"
    local click1 = draw_action(0, 4, cw, "library_music", c1_title, c1_sub, true)

    local x2 = compact and 0 or (cw + gap)
    local y2 = compact and (card_h + gap + 4) or 4
    local click2 = draw_action(x2, y2, cw, "music_note", "Play a link or radio",
        "Direct HTTPS audio stream or Radio Garden", false)
    cv:done()

    if click1 then
        if A.my_src then
            A.create_own_group({ share_my_src = true, open_view = "home" })
        else
            A.push({ v = "connect" })
        end
    elseif click2 then
        A.create_own_group({ share_my_src = A.my_src ~= nil, open_view = "link" })
    end
end

-- Compact personal Subsonic account strip at the bottom.
local function server_strip(ui)
    ui.spacer(10)
    K.section(ui, "Your music server")
    local cv = ui.canvas(56, { bare = true, scroll = true })
    local inp = cv:input()
    local W = inp.w
    cv:rect(0, 4, W, 48, K.card, 10)
    local connect_click, disc_click, refresh_click = false, false, false
    if A.my_src then
        local my_lib = A.current_lib(A.my_src)
        cv:circle(18, 28, 4.5, "success")
        local label = U.host_of(A.my_src.b) .. "  ·  " .. A.my_src.u
        cv:text(30, 19, label, "small", "text", "left", math.max(40, W - 230))
        if confirm_disconnect then
            local pw
            pw, disc_click = K.pill(cv, inp, "Disconnect", W - 12, 13, 30, { align_right = true, fill = K.card })
            if K.icon_button(cv, inp, "close", W - 12 - pw - 22, 28, { size = 18 }) then
                confirm_disconnect = false
            end
        else
            local dw, ask = K.pill(cv, inp, "Disconnect", W - 12, 13, 30, { align_right = true, icon = "leave", fill = K.card })
            if ask then confirm_disconnect = true end
            local rlbl = my_lib.loading > 0 and "Syncing…" or "Refresh"
            local _, rc = K.pill(cv, inp, rlbl, W - 12 - dw - 8, 13, 30, { align_right = true, fill = K.card })
            if rc and my_lib.loading == 0 then refresh_click = true end
        end
    else
        cv:icon("library_music", 14, 18, 20, "dim")
        cv:text(42, 19, "No Subsonic server connected", "mini", "dim", "left", W - 150)
        _, connect_click = K.pill(cv, inp, "Connect", W - 12, 13, 30, { align_right = true, fill = K.card })
    end
    cv:done()

    if disc_click then
        confirm_disconnect = false
        A.disconnect()
    elseif refresh_click then
        A.refresh_library(A.my_src)
    elseif connect_click then
        A.push({ v = "connect" })
    end
end

function V.draw(ui, w, h)
    local my_g = A.my_group()
    local others = A.other_open_groups()
    local compact = K.compact(w)

    if my_g then
        K.top_bar(ui, "Listening Groups")
        K.section(ui, "Your group")
        my_group_card(ui, my_g)

        ui.spacer(8)
        K.section(ui, "Other groups", #others > 0 and U.plural(#others, "group", "groups") or nil)
        if #others == 0 then
            K.message(ui, "No other groups right now",
                my_g.open and "Anyone in the community can join your group and browse its library."
                    or "Your group is private. Switch it to Open when you want others to join.",
                "headphones")
        else
            local can_move = (my_g.host == net.me()) and (#my_g.members >= 2)
            for _, og in ipairs(others) do
                group_card(ui, og, { can_move = can_move, move_count = #my_g.members })
            end
        end
        server_strip(ui)
        ui.spacer(20)
        return
    end

    -- Lobby mode (not currently in a group)
    if #A.nav > 1 then
        K.top_bar(ui, "Listening Groups")
    end
    local hero = ui.canvas(compact and 130 or 146, { bare = true, scroll = true })
    local hinp = hero:input()
    local cx = hinp.w * 0.5
    local r = compact and 28 or 34
    hero:circle(cx, r + 10, r + 7, K.card)
    hero:circle(cx, r + 10, r, "accent")
    hero:icon("headphones", cx - r * 0.55, r + 10 - r * 0.55, r * 1.1, "on_accent")
    hero:text(cx, r * 2 + 24, "Community Jukebox", compact and "normal" or "large", "text", "center", hinp.w - 16)
    hero:text(cx, r * 2 + (compact and 50 or 58), "Join a listening group or start your own", "mini", "dim",
        "center", hinp.w - 16)
    hero:done()

    if #others > 0 then
        K.section(ui, "Listening now", U.plural(#others, "group", "groups"))
        for _, og in ipairs(others) do
            group_card(ui, og, {})
        end
        ui.spacer(8)
    end

    K.section(ui, "Start your own")
    start_own_cards(ui)
    if A.my_src then
        server_strip(ui)
    end
    ui.spacer(20)
end

return V
