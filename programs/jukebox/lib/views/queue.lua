-- The shared queue: what plays now, and Up next (everyone in the session sees the same).

local A = require("lib.app")
local K = require("lib.kit")
local U = require("lib.util")

local V = {}

function V.draw(ui, w, h)
    local st = A.state
    local my_g = A.my_group()
    K.top_bar(ui, my_g and ("Queue · " .. my_g.name) or "Queue")
    if not st.now and #st.queue == 0 then
        K.message(ui, "The queue is empty", "Play a playlist or add songs, and everyone in your group hears them.",
            "queue_music")
        return
    end
    if st.now then
        K.section(ui, "Now playing", st.ctx ~= "" and ("From " .. st.ctx) or nil)
        K.track_rows(ui, { st.now }, {
            on_open = function() A.open_track(st.now, nil) end,
        })
    end
    if #st.queue > 0 then
        ui.spacer(8)
        local cv = ui.canvas(40, { bare = true, scroll = true })
        local inp = cv:input()
        cv:text(0, 10, "Next up", "normal", "text")
        local _, clear = K.pill(cv, inp, "Clear", inp.w, 6, 30, { align_right = true })
        cv:text(inp.w - 74, 15, U.plural(#st.queue, "song", "songs"), "mini", "dim", "right")
        cv:done()
        if clear then A.send({ op = "clear" }) end
        K.track_rows(ui, st.queue, {
            numbered = true,
            on_play = function(i) A.send({ op = "jump", i = i }) end,
            on_remove = function(i) A.send({ op = "remove", i = i }) end,
        })
    end
    ui.spacer(16)
end

return V
