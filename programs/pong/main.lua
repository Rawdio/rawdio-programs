-- Rawdio Pong: interactive 2D Ritile/pf canvas game with procedural synth SFX
-- and host-authoritative state sync over MSG_PROG_DATA.

local W, H = 600, 340
local PAD_W, PAD_H = 12, 72
local BALL_R = 8

local game = {
    p1 = H / 2,
    p2 = H / 2,
    bx = W / 2,
    by = H / 2,
    vx = 240,
    vy = 135,
    s1 = 0,
    s2 = 0,
    running = true,
}
local sync_accum = 0
local remote_p2 = H / 2
local key_dir = 0
-- Guest paddle: the latest position goes to the host at most 15 times a second (the server
-- budgets program frames; net.send returns false, "rate" past it).
local paddle_pending = nil
local paddle_accum = 0
-- Late-join score snapshot: compare-and-set against the revision we last saw.
local snap_rev = 0
local score_dirty = false
local snap_retry_accum = 0

local function want_paddle(y)
    paddle_pending = math.floor(y)
end

local function flush_score()
    if not net.is_host() or not score_dirty then return end
    if net.set_snapshot({ s1 = game.s1, s2 = game.s2 }, snap_rev) then
        score_dirty = false
        snap_retry_accum = 0
    end
end

local function save_score()
    score_dirty = true
    flush_score()
end

local function reset_ball(dir)
    game.bx = W / 2
    game.by = H / 2
    game.vx = 240 * dir
    game.vy = (math.random() * 2 - 1) * 160
end

function on_init(ctx)
    app.set_tick_hz(60)
    snap_rev = ctx.snapshot_rev or 0
    if ctx.snapshot then
        game.s1 = ctx.snapshot.s1 or 0
        game.s2 = ctx.snapshot.s2 or 0
    end
    print("Pong ready! Drag on the court (or move the mouse), or hold W/S / Up/Down.")
end

function on_snapshot(payload, rev, server_ms)
    snap_rev = rev
    if type(payload) == "table" and not net.is_host() then
        game.s1 = payload.s1 or game.s1
        game.s2 = payload.s2 or game.s2
    elseif net.is_host() and type(payload) == "table" and
           (payload.s1 ~= game.s1 or payload.s2 ~= game.s2) then
        score_dirty = true
        flush_score()
    end
end

function on_net(sender_id, msg)
    if type(msg) ~= "table" then return end
    if net.is_host() and msg.op == "paddle" and type(msg.y) == "number" then
        remote_p2 = math.max(PAD_H / 2, math.min(H - PAD_H / 2, msg.y))
    elseif not net.is_host() and msg.op == "state" then
        game.p1 = msg.p1 or game.p1
        game.p2 = msg.p2 or game.p2
        game.bx = msg.bx or game.bx
        game.by = msg.by or game.by
        game.s1 = msg.s1 or game.s1
        game.s2 = msg.s2 or game.s2
        if msg.sfx == "hit" then audio.tone(520, 45, "square", 0.25)
        elseif msg.sfx == "wall" then audio.tone(330, 35, "triangle", 0.2)
        elseif msg.sfx == "score" then audio.tone(660, 140, "sine", 0.3) end
    end
end

function on_tick(dt)
    if not game.running then return end

    if key_dir ~= 0 then
        local speed = 340 * dt
        if net.is_host() then
            game.p1 = math.max(PAD_H / 2, math.min(H - PAD_H / 2, game.p1 + key_dir * speed))
        else
            local my = math.max(PAD_H / 2, math.min(H - PAD_H / 2, game.p2 + key_dir * speed))
            if math.abs(my - game.p2) > 1 then
                game.p2 = my
                want_paddle(my)
            end
        end
    end

    if not net.is_host() then
        paddle_accum = paddle_accum + dt
        if paddle_pending and paddle_accum >= 0.066 then
            local hid = net.host_id()
            if hid ~= 0 and net.send_to(hid, { op = "paddle", y = paddle_pending }) then
                paddle_pending = nil
            end
            paddle_accum = 0
        end
        return
    end

    if score_dirty then
        snap_retry_accum = snap_retry_accum + dt
        if snap_retry_accum >= 0.6 then
            snap_retry_accum = 0
            flush_score()
        end
    end

    -- Solo mode: smooth AI right paddle when only 1 peer is joined
    if #net.peers() <= 1 then
        local diff = game.by - game.p2
        local step = 210 * dt
        if math.abs(diff) < step then game.p2 = game.by
        elseif diff > 0 then game.p2 = game.p2 + step
        else game.p2 = game.p2 - step end
    else
        game.p2 = remote_p2
    end
    game.p2 = math.max(PAD_H / 2, math.min(H - PAD_H / 2, game.p2))

    game.bx = game.bx + game.vx * dt
    game.by = game.by + game.vy * dt

    local sfx = nil
    if game.by - BALL_R < 0 then
        game.by = BALL_R
        game.vy = math.abs(game.vy)
        sfx = "wall"
        audio.tone(330, 35, "triangle", 0.2)
    elseif game.by + BALL_R > H then
        game.by = H - BALL_R
        game.vy = -math.abs(game.vy)
        sfx = "wall"
        audio.tone(330, 35, "triangle", 0.2)
    end

    -- Left paddle collision
    if game.vx < 0 and game.bx - BALL_R <= 24 + PAD_W and game.bx >= 16 then
        if math.abs(game.by - game.p1) <= PAD_H / 2 + BALL_R then
            game.bx = 24 + PAD_W + BALL_R
            game.vx = math.min(460, math.abs(game.vx) * 1.05)
            game.vy = game.vy + (game.by - game.p1) * 3.5
            sfx = "hit"
            audio.tone(520, 45, "square", 0.25)
        end
    end

    -- Right paddle collision
    if game.vx > 0 and game.bx + BALL_R >= W - 24 - PAD_W and game.bx <= W - 16 then
        if math.abs(game.by - game.p2) <= PAD_H / 2 + BALL_R then
            game.bx = W - 24 - PAD_W - BALL_R
            game.vx = -math.min(460, math.abs(game.vx) * 1.05)
            game.vy = game.vy + (game.by - game.p2) * 3.5
            sfx = "hit"
            audio.tone(560, 45, "square", 0.25)
        end
    end

    -- Scoring
    if game.bx < -BALL_R then
        game.s2 = game.s2 + 1
        reset_ball(1)
        sfx = "score"
        audio.tone(660, 140, "sine", 0.3)
        save_score()
    elseif game.bx > W + BALL_R then
        game.s1 = game.s1 + 1
        reset_ball(-1)
        sfx = "score"
        audio.tone(660, 140, "sine", 0.3)
        save_score()
    end

    sync_accum = sync_accum + dt
    if #net.peers() > 1 and (sync_accum >= 0.066 or sfx ~= nil) then
        sync_accum = 0
        net.send({
            op = "state",
            p1 = math.floor(game.p1), p2 = math.floor(game.p2),
            bx = math.floor(game.bx), by = math.floor(game.by),
            s1 = game.s1, s2 = game.s2, sfx = sfx,
        })
    end
end

function on_ui(ui, w, h)
    if net.is_host() then
        ui.row(36, { -1, 96, 84 })
        ui.label(string.format("Score   %d  —  %d", game.s1, game.s2), { size = "normal" })
        if ui.button(game.running and "Pause" or "Resume", { primary = true }) then
            game.running = not game.running
        end
        if ui.button("Reset") then
            game.s1, game.s2 = 0, 0
            reset_ball(1)
            save_score()
            if #net.peers() > 1 then
                net.send({
                    op = "state",
                    p1 = math.floor(game.p1), p2 = math.floor(game.p2),
                    bx = math.floor(game.bx), by = math.floor(game.by),
                    s1 = game.s1, s2 = game.s2,
                })
            end
        end
    else
        ui.row(36, { -1 })
        ui.label(string.format("Score   %d  —  %d", game.s1, game.s2), { size = "normal" })
    end

    ui.label("Drag on the court (or move the mouse), or hold W/S / Up/Down", { size = "tiny", color = "dim" })

    local ch = math.max(180, math.floor(h - 72))
    local cv = ui.canvas(ch)
    local inp = cv:input()

    -- Aspect-preserving court centered inside the canvas
    local pad = 10
    local avail_w = math.max(60, inp.w - pad * 2)
    local avail_h = math.max(60, inp.h - pad * 2)
    local s = math.min(avail_w / W, avail_h / H)
    local cw = W * s
    local ch_court = H * s
    local ox = (inp.w - cw) * 0.5
    local oy = (inp.h - ch_court) * 0.5

    -- Controls: keyboard (applied in on_tick) or direct pointer tracking
    key_dir = 0
    if cv:key_down("w") or cv:key_down("up") then key_dir = -1 end
    if cv:key_down("s") or cv:key_down("down") then key_dir = 1 end

    if inp.hovered and key_dir == 0 then
        local target_y = math.max(PAD_H / 2, math.min(H - PAD_H / 2, (inp.mouse_y - oy) / s))
        if net.is_host() then
            game.p1 = target_y
        elseif math.abs(target_y - game.p2) > 2 then
            game.p2 = target_y
            want_paddle(target_y)
        end
    end

    -- Render court
    cv:clear("sunken")
    cv:rect(ox, oy, cw, ch_court, "surface", 6)
    cv:rect_lines(ox, oy, cw, ch_court, 1, "border")
    for y = 12, H - 12, 22 do
        cv:rect(ox + (W / 2 - 2) * s, oy + y * s, 4 * s, 12 * s, "border", 2)
    end
    cv:rect(ox + 24 * s, oy + (game.p1 - PAD_H / 2) * s, PAD_W * s, PAD_H * s, "accent", 4)
    cv:rect(ox + (W - 24 - PAD_W) * s, oy + (game.p2 - PAD_H / 2) * s, PAD_W * s, PAD_H * s, "success", 4)
    cv:circle(ox + game.bx * s, oy + game.by * s, (BALL_R + 3) * s, "accent_soft")
    cv:circle(ox + game.bx * s, oy + game.by * s, BALL_R * s, "white")
    cv:done()

    if game.running then ui.request_frame() end
end
