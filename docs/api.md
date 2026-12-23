# Writing a Rawdio program

The functions a program can call, the functions Rawdio calls in it, and the limits both work within.
To run and publish one, see the [README](../README.md#develop).

- [A complete program](#a-complete-program)
- [How a session works](#how-a-session-works)
- [Manifest](#manifest)
- [Callbacks](#callbacks)
- [Always available: `net`, `ui`, `json`, `app`](#net)
- [With a capability: `media`, `http`, `audio`, `store`, `room`](#media)
- [Several programs open at once](#several-programs-open-at-once)
- [Limits](#limits)
- [Shared helpers](#shared-helpers)

## A complete program

A counter everyone in the program shares. Put it in `programs/tally/`, and copy `shared.lua` from
[`programs/list/lib/`](../programs/list/lib) into `programs/tally/lib/`.

`manifest.json`:

```json
{
  "schema": 1,
  "id": "io.github.yourname.tally",
  "name": "Tally",
  "version": "1.0.0",
  "author": "Your name",
  "entry": "main.lua",
  "capabilities": [],
  "domains": [],
  "allow_user_urls": false,
  "max_peers": 32
}
```

`main.lua`:

```lua
local S = require("lib.shared")   -- keeps one document in step between everyone who joined

S.setup({
    empty = function() return { count = 0 } end,
    -- an edit, ours or someone else's: check it, change the document, return true if it changed
    apply = function(doc, op, sender)
        if op.k ~= "add" or (op.n ~= 1 and op.n ~= -1) then return false end
        doc.count = doc.count + op.n
        return true
    end,
    -- a whole document from the network: return a clean copy
    check = function(d)
        return { count = math.type(d.count) == "integer" and d.count or 0 }
    end,
})

function on_init(ctx)
    app.set_tick_hz(10)
    S.on_init(ctx)
end
function on_resume(ctx) S.on_resume(ctx) end
function on_net(sender, msg) S.on_net(sender, msg) end
function on_snapshot(payload, rev) S.on_snapshot(payload, rev) end
function on_host_change() S.on_host_change() end
function on_tick(dt) S.tick(dt) end

function on_ui(ui, w, h)
    ui.label("Count: " .. S.doc.count, { size = "title", align = "center" })
    ui.row(40, 2)
    if ui.button("-1") then S.op({ k = "add", n = -1 }) end
    if ui.button("+1", { primary = true }) then S.op({ k = "add", n = 1 }) end
end
```

## How a session works

Everyone who opens the program in a community is in one session and is a *peer*. Each peer runs its own copy of
your Lua. Nothing runs on the server: it passes messages between peers and keeps one small value, the
*snapshot*, for people who join later.

One peer is the *host*: the one who has been in the longest. When the host leaves, Rawdio picks the next one and calls
`on_host_change`. Use the host for what one peer must decide, such as a dice roll.

Messages come from other people's devices, and a changed app could send anything. **Check every value you receive.**

## Manifest

| Field | |
|---|---|
| `schema` | `1` |
| `id` | Unique, in reverse domain style. Keep it the same between versions. |
| `name`, `author` | Shown to people |
| `version` | `major.minor.patch` |
| `entry` | The file that runs first, usually `main.lua` |
| `capabilities` | Any of `media`, `http`, `audio`, `storage`, `room`. Each is shown on the consent card. |
| `domains` | Up to 16 exact host names that `media` and `http` may reach |
| `allow_user_urls` | `true`: other hosts may be asked for, and the member decides, once per host |
| `any_stream_host` | `true` (with `media`): a player may load any public HTTPS host without a question, for internet radio |
| `max_peers` | 2 to 64 |

`require("lib.foo")` loads `lib/foo.lua` from your program. Sounds go in `assets/`.

## Callbacks

Define the ones you need as global functions. All are optional.

```lua
function on_init(ctx) end                     -- { me, host_id, instance_id, peers, snapshot, snapshot_rev, server_ms }
function on_ui(ui, w, h) end                  -- draw the page; w, h: its size
function on_bar(ui, w, h) end                 -- draw the small bar while the program is minimized
function on_tick(dt_sec) end                  -- runs at the rate set with app.set_tick_hz
function on_net(sender_id, payload, meta) end -- a message; meta = { seq, flags }
function on_snapshot(payload, rev, server_ms) end
function on_peer_join(peer) end               -- { id, name, role_rank, is_host }
function on_peer_leave(peer_id) end
function on_host_change(new_host_id) end
function on_http(req_id, resp) end            -- { ok, status, body, error, location }
function on_leave() end

-- see "Several programs open at once"
function on_background() end
function on_foreground() end
function on_suspend() end
function on_resume(ctx) end                   -- ctx as in on_init
function on_audio_focus(has) end
function on_media_command(cmd, pos_ms) end    -- "play", "pause", "next", "prev", "seek"
```

`ctx.peers` is a list of ids. After a lost connection the program starts again with `on_init` and the current snapshot.

## `net`

| | |
|---|---|
| `net.send(value)` | To every other peer. At most 1024 bytes once encoded. |
| `net.send_to(peer_id, value)` | To one peer |
| `net.set_snapshot(value, expected_rev)` | Replace the snapshot, at most 4 KiB. Pass the last revision you saw. If someone was quicker, yours is refused and `on_snapshot` brings theirs. |
| `net.me()`, `net.host_id()`, `net.is_host()` | |
| `net.peers()` | List of ids |
| `net.name(id)` | Display name of a peer or yourself, else `nil` |
| `net.server_time()` | Milliseconds (UTC), the same for everyone |

Values are `nil`, booleans, numbers, strings and tables of these, nested at most 8 deep. A value that is too large or
cannot be encoded raises an error.

The three sending functions return `true`, or `false, "rate"` when you send too much: about 18 messages (burst 30)
and 15 KB a second, and about 2 snapshots a second. Send changes, not every frame.

## `ui`

`on_ui` draws the whole page each time, from top to bottom, and the page scrolls when it is taller than the window. Sizes are in
logical pixels, the same on every screen.

### Layout

| | |
|---|---|
| `ui.row(height, columns)` | The next widgets share a row. `columns` is a count (up to 12), or a list of widths: a positive number is pixels, `0` or `-1` is one share of what is left, `-2` two shares. |
| `ui.spacer(px)`, `ui.separator()` | |

### Widgets

| | Returns |
|---|---|
| `ui.label(text, { size, color, align })` | |
| `ui.button(label, { primary, danger, disabled })` | `clicked` |
| `ui.selectable(label, selected)` | `clicked` |
| `ui.toggle(label, value)` | `value, changed` |
| `ui.slider(id, value, lo, hi)` | `value, changed` |
| `ui.progress(fraction, text)` | |
| `ui.textbox(id, value, hint, { password })` | `value, submitted` (Enter) |

Keep the returned value and pass it back in the next frame:

```lua
name, submitted = ui.textbox("name", name, "Your name")
```

### Canvas

`local cv = ui.canvas(height, opts)` gives an area to draw in, as wide as the page. `opts.bare` leaves out the background and
border. `opts.scroll` lets a finger scroll the page from it; without it, touches belong to the canvas.
`local f = ui.footer(height)` is a canvas fixed to the bottom of the page: call it first in `on_ui`.
End both with `cv:done()`.

| | |
|---|---|
| `cv:clear(color)` | |
| `cv:rect(x, y, w, h, color, radius)` | |
| `cv:rect_lines(x, y, w, h, thickness, color)` | |
| `cv:circle(cx, cy, r, color)` | |
| `cv:ring(cx, cy, r_in, r_out, from_deg, to_deg, color)` | |
| `cv:line(x1, y1, x2, y2, thickness, color)` | |
| `cv:tri(x1, y1, x2, y2, x3, y3, color)` | |
| `cv:gradient(x, y, w, h, top, bottom)` | |
| `cv:text(x, y, text, size, color, align, max_w)` | Returns the width. `align` is `"left"`, `"center"` or `"right"` of `x`; `max_w` cuts the text with an ellipsis. |
| `cv:measure(text, size)` | Returns width, height |
| `cv:icon(name, x, y, size, color)` | |
| `cv:path(d, x, y, size, fill, stroke, width)` | SVG path data (no arcs) in a 100 × 100 square, drawn at `size`. `fill = false` for none. `d` may be a list of up to 16 layers `{ d, fill, stroke, width }`. |
| `cv:clip(x, y, w, h)`, `cv:unclip()` | Up to 4 deep |
| `cv:input()` | `{ w, h, y, mouse_x, mouse_y, hovered, mouse_down, mouse_clicked, pointer_down, pointer }` |
| `cv:key_down(key)`, `cv:key_pressed(key)` | `"a"`..`"z"`, `"0"`..`"9"`, `"up"`, `"down"`, `"left"`, `"right"`, `"space"`, `"enter"`, `"escape"`, `"shift"`, `"ctrl"`, `"alt"`, ... |
| `cv:claim()` | In `on_bar`: this tap was for your control. Any other tap on the bar opens the program. |

In `cv:input()`, `pointer_down` stays true while a drag goes on outside the canvas, and `pointer` is `"touch"` or `"mouse"`.
With touch there is no hovering. Phones have no keyboard, so a game needs controls that work with a finger.

**Text sizes:** `tiny`, `mini`, `small`, `medium`, `normal`, `large`, `title`, `display`.

**Colours:** `{ r, g, b, a }` from 0 to 255, or a name that follows the member's light or dark theme: `text`, `dim`, `muted`, `accent`,
`accent_soft`, `accent_hover`, `on_accent`, `app_bg`, `surface`, `raised`, `sunken`, `border`, `hover`, `pressed`, `separator`,
`success`, `warning`, `danger`, `white`, `black`.

**Icons:** `play`, `pause`, `skip_next`, `skip_previous`, `shuffle`, `queue_music`, `library_music`, `music_note`, `album`,
`graphic_eq`, `back`, `add`, `close`, `search`, `more`, `chevron_right`, `expand_more`, `check`, `volume`, `group`, `settings`,
`edit`, `delete`, `copy`, `leave`, `lock`, `mic`, `headphones`, `send`, `tag`, `chat`, `videocam`, `crown`.

### Page and animation

| | |
|---|---|
| `ui.theme()` | `dark` (true or false), and the theme's main colours as `{ r, g, b }` |
| `ui.viewport()` | `{ scroll_y, w, h }`: the part of the page in view |
| `ui.scroll_to(y)` | |
| `ui.wake_in(ms)` | Draw again within that time |
| `ui.request_frame()` | Draw again at once |

A page nobody touches is not redrawn. For an animation, ask for the next frame with `ui.wake_in`, and move things
in steps (`net.server_time() // 50`) rather than by the exact time: a frame that looks the same costs almost nothing.

## `json`

`json.decode(text)` returns the value, or `nil, "invalid json"`. `json.encode(value)` returns text, at most 16 KiB.

## `app`

| | |
|---|---|
| `app.set_tick_hz(hz)` | How often `on_tick` runs, 0 to 60. It starts at 0: never. |
| `app.state()` | `"active"` or `"background"` |
| `app.log(...)`, `print(...)` | Shown under **Dev** |
| `app.version()` | Version of this interface |

## `media`

*Capability `media`.* Streams audio from HTTPS: MP3, WAV and FLAC files, Icecast and Shoutcast radio in MP3, M3U and PLS playlists. Ogg, AAC
and HLS (`.m3u8`) do not play. It plays under the voices, and is kept out of everyone's microphone.

| | |
|---|---|
| `local p = media.create()` | A player. 2 at a time, 1 in the browser; one more raises an error. |
| `p:load(url, { headers })` | `true`, or `false` and a reason (below). At most 2 a second. |
| `p:play()`, `p:pause()`, `p:stop()`, `p:seek(ms)`, `p:set_gain(0..1)` | |
| `p:sync_to(position_ms, server_ms, playing)` | Play in time with the others: at `server_ms`, the track was at `position_ms`. |
| `p:state()` | `{ status, url, pos_ms, duration_ms, buffered_ms, error }`; `status` is `idle`, `buffering`, `playing`, `paused`, `ended` or `error` |
| `p:url()` | |
| `p:spectrum(n)` | `n` levels (1 to 32) for a visualizer |
| `media.now_playing({ title, artist, album, player, can_next, can_prev, can_seek })` | What a phone's lock screen shows. Call it when the track changes, with `nil` at the end. The buttons arrive in `on_media_command`. |

For a host that is not in `domains`, the member is asked. The reasons a load did not start:

| | |
|---|---|
| `"awaiting_user_approval"` | The question is on screen; the load starts if they allow it |
| `"prompt_pending"` | Another question is open; try later |
| `"denied_by_user"` | They said no; it is not asked again in this session |
| anything else | The address or the options were refused |

The only headers you may set are `Accept`, `Referer` and `Origin`.

## `http`

*Capability `http`.*

`http.get(url, { headers })` returns a request id, or `nil` and a reason, as for `media`. While the member is being asked it returns both the id and
`"awaiting_user_approval"`. The answer arrives in `on_http(req_id, resp)`.

HTTPS only, 10 seconds, 512 KiB, 4 requests at once and 16 in 10 seconds. Redirects are not followed: you get `ok = false` and
`location`, and may request that yourself.

## `audio`

*Capability `audio`.*

| | |
|---|---|
| `audio.tone(hz, ms, wave, gain)` | `wave`: `"sine"`, `"square"`, `"triangle"`, `"noise"`. 40 to 8000 Hz, up to 2 seconds. |
| `audio.play_asset(path, { gain, pitch })` | A WAV, MP3 or FLAC file from your program, such as `"assets/hit.wav"`, up to 10 seconds |

## `store`

*Capability `storage`.* Kept on this member's device, for this community and this program. Others do not see it.

`store.get(key)`, `store.set(key, value)`, `store.del(key)`, `store.keys()`

At most 64 keys of up to 63 bytes, 4 KiB a value and 64 KiB together. `store.set` returns `false` when it did not save, and raises an error for a value
over 4 KiB. An update keeps what is stored; removing the program and installing it again starts empty.

## `room`

*Capability `room`.*

| | |
|---|---|
| `room.community_name()` | |
| `room.members()` | Up to 128 of `{ id, name, role_rank, voice_channel_id, speaking_level, is_online }` |
| `room.speaking_level(id)` | |

You do not need `room` for the names of the people in your program: use `net.name(id)`.

## Several programs open at once

A member can open another program without closing yours.

- **If your music is playing**, yours goes to the background: `on_background()`, then ticks at up to 10 a second and messages as before,
  but no `on_ui`. If the other program plays music too, yours goes silent and gets `on_audio_focus(false)`, then `true` when it ends.
- **Otherwise it is suspended.** `on_suspend()` is your last call: save there. The others see you leave.
- **When it is opened again** it joins as a new session. With `on_resume(ctx)` your variables are as you left them; without it the program
  starts fresh with `on_init`. Players from before a suspend are gone: make new ones.

So in a game, do not count a player who left as having lost right away. [`programs/chess`](../programs/chess) holds the seat for two minutes.

## Limits

| | |
|---|---|
| Bundle | 512 KiB zipped, 2 MiB unzipped, 64 files |
| Memory | 8 MiB |
| One frame (`on_ui`, `on_bar`) | 100,000 Lua instructions, 12 ms |
| `on_init` and the other callbacks | 250,000 instructions, 12 ms |
| Shapes in one frame | 2048 |
| Text boxes | 16 |
| `string.find`, `match`, `gmatch`, `gsub` | Text up to 4096 bytes, pattern up to 128 |

Going over a time limit ends that call, and `pcall` cannot catch it. After three in a row, or when memory runs out, the program is stopped.
Spread long work over several ticks.

The language is Lua 5.4 with `math`, `string`, `table` and `utf8`. There is no `io`, `os`, `debug`, `load`, `dofile` or `collectgarbage`, and
`setmetatable` does not take `__gc` or `__close`.

**Dev** in the title bar shows memory, frame time and `print()` output while you run a program from its folder.

## Shared helpers

The programs here share three small libraries. They are not built in: copy the files into your own `lib/`.

- **`shared.lua`**: one document everyone edits, as in the example above. An edit shows at once, survives messages arriving in another order,
  and is kept for people who join later. Keep the document under about 3.5 KiB. With the `storage` capability and a `store_key`, it also
  outlives the session.
- **`kit.lua`**: headers, cards, pill buttons, avatars and other pieces the programs draw with. It needs `util.lua`.
- **`util.lua`**: checks for values from the network, text, colours, time and names.

[Shared List](../programs/list) and [Quick Poll](../programs/poll) use all three and are short enough to read in one go.
