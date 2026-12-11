-- Short synthesized sounds, scheduled: a few audio.tone calls spread over time make a
-- chime, a fanfare or a buzz. A copy lives in each program's lib/ (see ../sync_common.sh).
--
--   F.at(delay_s, freq_hz, dur_ms[, wave[, gain]])  one tone, delay_s from now
--   F.seq(list[, step_s[, wave[, gain]]])            { f, ... } or { { f, dur_ms }, ... } in a row
--   F.tick(dt)                                       from on_tick: plays what is due
--   F.busy()                                         true while tones wait (tick faster then)
--   F.mute(on)                                       nothing plays while muted
--
-- Without the "audio" capability every call does nothing.

local F = {}

local queue = {}   -- { at, f, d, w, g }
local clock = 0
local muted = false
local MAX = 64

function F.at(delay, f, d, w, g)
    if not audio or muted then return end
    if #queue >= MAX then return end
    queue[#queue + 1] = { at = clock + math.max(0, delay or 0), f = f, d = d or 80, w = w or "sine", g = g or 0.25 }
end

function F.seq(list, step, w, g)
    step = step or 0.12
    for i, n in ipairs(list) do
        if type(n) == "table" then
            F.at((i - 1) * step, n[1], n[2] or math.floor(step * 1000), n[3] or w, n[4] or g)
        elseif n > 0 then
            F.at((i - 1) * step, n, math.floor(step * 1000 * 0.9), w, g)
        end
    end
end

function F.tick(dt)
    clock = clock + (dt or 0)
    if #queue == 0 then return end
    local i = 1
    local played = 0
    while i <= #queue do
        local t = queue[i]
        -- at most 8 voices start a tick: the synth has eight
        if clock >= t.at and played < 8 then
            if audio then pcall(audio.tone, t.f, t.d, t.w, t.g) end
            table.remove(queue, i)
            played = played + 1
        else
            i = i + 1
        end
    end
end

function F.busy()
    return #queue > 0
end

function F.mute(on)
    muted = on and true or false
    if muted then queue = {} end
end

function F.muted()
    return muted
end

return F
