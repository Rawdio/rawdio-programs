-- Connect a personal Subsonic server (Navidrome, Airsonic, Gonic, ...).
-- Also surfaces a live banner if another listening group is active so newcomers can join
-- without needing their own music server.

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")

local V = {}

local form = { base = "", user = "", pass = "" }

-- The password is kept only until the server answers.
A.after_connect = function() form.pass = "" end

function V.draw(ui, w, h)
    local function centered_row(rh, fw)
        ui.row(rh, { -1, fw, -1 })
    end
    local compact = K.compact(w)
    local fw = math.min(400, ui.viewport().w - (compact and 0 or 40))

    if #A.nav > 1 then
        K.top_bar(ui, "Connect Server")
    end

    -- Live banner if open groups are active while user is on Connect (not yet in a group)
    local open = A.other_open_groups()
    if #open > 0 and not A.my_gid then
        local bcv = ui.canvas(54, { bare = true, scroll = true })
        local binp = bcv:input()
        local bw = math.min(540, binp.w)
        local bx = (binp.w - bw) * 0.5
        bcv:rect(bx, 4, bw, 44, "accent", 10)
        bcv:rect(bx + 1, 5, bw - 2, 42, K.card, 9)
        bcv:icon("headphones", bx + 12, 16, 20, "accent")
        local g1 = open[1]
        local msg = #open == 1
            and (g1.name .. " is listening (" .. tostring(#g1.members) .. ")")
            or (U.plural(#open, "group", "groups") .. " listening now")
        bcv:text(bx + 40, 18, msg, "mini", "text", "left", bw - 140)
        local _, go = K.pill(bcv, binp, #open == 1 and "Join" or "Browse", bx + bw - 10, 11, 30,
            { primary = true, align_right = true })
        bcv:done()
        if go then
            if #open == 1 then A.join_group(g1.id) else A.reset_nav({ v = "groups" }) end
            return
        end
    end

    -- the hero: a disc with the library glyph, a title and what works
    local cv = ui.canvas(compact and 196 or 226, { bare = true, scroll = true })
    local inp = cv:input()
    local cx, cy = inp.w * 0.5, compact and 64 or 80
    local r = compact and 44 or 54
    cv:circle(cx, cy, r + 10, K.card)
    cv:circle(cx, cy, r, "accent")
    if A.connecting then
        local a = (K.step(ui, 40) % 30) * 12
        cv:ring(cx, cy, r + 5, r + 9, a, a + 100, "accent")
    end
    cv:icon("library_music", cx - r * 0.55, cy - r * 0.55, r * 1.1, "on_accent")
    local ty = cy + r + 22
    cv:text(cx, ty, "Connect your music server", compact and "normal" or "large", "text", "center", inp.w - 16)
    cv:text(cx, ty + (compact and 34 or 40), "Navidrome, Airsonic, Gonic and other Subsonic servers", "mini", "dim",
        "center", inp.w - 16)
    cv:done()

    local submitted = false
    local s
    centered_row(18, fw); ui.label(""); ui.label("Server address", { size = "tiny", color = "dim" }); ui.label("")
    centered_row(40, fw); ui.label("")
    form.base, s = ui.textbox("jb_base", form.base, "music.example.com")
    submitted = submitted or s
    ui.label("")
    centered_row(18, fw); ui.label(""); ui.label("Username", { size = "tiny", color = "dim" }); ui.label("")
    centered_row(40, fw); ui.label("")
    form.user, s = ui.textbox("jb_user", form.user, "Your username")
    submitted = submitted or s
    ui.label("")
    centered_row(18, fw); ui.label(""); ui.label("Password", { size = "tiny", color = "dim" }); ui.label("")
    centered_row(40, fw); ui.label("")
    form.pass, s = ui.textbox("jb_pass", form.pass, "Your password", { password = true })
    submitted = submitted or s
    ui.label("")
    ui.spacer(6)

    local cv2 = ui.canvas(compact and 150 or 140, { bare = true, scroll = true })
    local inp2 = cv2:input()
    local bx = (inp2.w - fw) * 0.5
    local busy = A.connecting
    local hov = not busy and K.T and inp2.hovered and inp2.pointer == "mouse" and
        inp2.mouse_x >= bx and inp2.mouse_x < bx + fw and inp2.mouse_y >= 0 and inp2.mouse_y < 44
    cv2:rect(bx, 0, fw, 44, busy and "border" or (hov and "accent_hover" or "accent"), 22)
    cv2:text(inp2.w * 0.5, 13, busy and "Connecting…" or "Connect", "small", busy and "dim" or "on_accent", "center")
    local clicked = not busy and inp2.mouse_clicked and inp2.mouse_x >= bx and inp2.mouse_x < bx + fw and
        inp2.mouse_y >= 0 and inp2.mouse_y < 44
    local y = 58
    if A.connect_err then
        cv2:icon("close", bx, y - 1, 16, "danger")
        cv2:text(bx + 22, y, A.connect_err, "mini", "danger", "left", fw - 22)
        y = y + 26
    elseif busy and A.connect_note then
        cv2:text(inp2.w * 0.5, y, A.connect_note, "mini", "dim", "center", fw)
        y = y + 26
    end
    cv2:text(inp2.w * 0.5, y, "Your Subsonic login token is shared only with members who join your group.", "tiny",
        "muted", "center", inp2.w - 8)
    cv2:text(inp2.w * 0.5, y + 16, "Use a dedicated read-only Subsonic account with a unique password.", "tiny", "muted",
        "center", inp2.w - 8)
    -- direct links and radio, no music server required
    local lbl = "Play a link or radio station instead"
    local lw = cv2:measure(lbl, "mini")
    local ly = y + 44
    local lhov = inp2.hovered and inp2.pointer == "mouse" and math.abs(inp2.mouse_x - inp2.w * 0.5) < lw * 0.5 and
        inp2.mouse_y >= ly - 4 and inp2.mouse_y < ly + 18
    cv2:text(inp2.w * 0.5, ly, lbl, "mini", lhov and "text" or "accent", "center")
    if inp2.mouse_clicked and math.abs(inp2.mouse_x - inp2.w * 0.5) < lw * 0.5 and
       inp2.mouse_y >= ly - 4 and inp2.mouse_y < ly + 18 then
        A.push({ v = "link" })
    end
    cv2:done()

    if (clicked or submitted) and not busy then
        A.connect(form.base, form.user, form.pass)
    end
end

return V
