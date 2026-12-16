-- Internet radio directory: radio-browser.info, a free community-run catalogue with several
-- mirrors. Only stations the program player decodes are asked for (HTTPS + MP3).
--
-- Views ask for a path every frame with R.get(path, kind) and draw what the entry holds; the
-- module fetches, caches and retries on its own:
--   - mirror failover: a mirror that fails cools down (5 s doubling to 5 min) and the request
--     goes to the next one; a random mirror first, to spread the load
--   - its own budget (8 requests / 10 s, 2 at once) under the sandbox's 16 / 10 s, so the
--     Subsonic library is never starved; a refused start waits in the queue
--   - a small cache (32 answers); an answer that cannot be refreshed stays shown, marked stale
--   - offline: when every mirror is down only one small probe goes out (30 s doubling to
--     5 min, or now on Retry); favorites keep playing since they carry their stream URLs
--   - the last good Popular page is kept in store "rb_home" for an instant first paint

local U = require("lib.util")

local R = {}

R.MIRRORS = {
    "de1.api.radio-browser.info",
    "de2.api.radio-browser.info",
    "fi1.api.radio-browser.info",
    "all.api.radio-browser.info",
}

R.PAGE = 40
local FILTER = "codec=MP3&is_https=true&hidebroken=true"
local BUDGET_MAX = 8            -- requests
local BUDGET_WINDOW_MS = 10000  -- per this long
local MAX_INFLIGHT = 2
local CACHE_MAX = 32
local TTL_LIST = 10 * 60000
local TTL_META = 6 * 3600000
local RETRY_FAILED_MS = 20000   -- a failed entry asks again this long after
local COOL_FIRST_MS, COOL_MAX_MS = 5000, 300000
local PROBE_FIRST_MS, PROBE_MAX_MS = 30000, 300000

-- The genre chips: a fixed, tidy set (the directory's own tag list is mostly places and
-- languages; "More genres" shows it, filtered). Needs no request, so it shows offline too.
R.GENRES = {
    "pop", "rock", "jazz", "classical", "electronic", "dance", "hits", "chillout", "lounge",
    "ambient", "hip hop", "oldies", "80s", "90s", "country", "metal", "blues", "soul",
    "reggae", "latin", "folk", "indie", "news", "talk",
}

-- Tags that are places, languages or filler rather than genres.
local NOT_GENRE = {
    music = true, radio = true, ["local"] = true, ["public radio"] = true, usa = true,
    ["united states"] = true, ["south-america"] = true, ["western-europe"] = true,
    ["eastern-europe"] = true, ["north america"] = true, ["community radio"] = true,
    entretenimiento = true, variety = true, fm = true, am = true, germany = true, brazil = true,
    france = true, italy = true, spain = true, mexico = true, india = true, russia = true,
    english = true, spanish = true, german = true, french = true, ["various"] = true,
    ["information"] = true, ["noticias"] = true, ["musica"] = true, ["música"] = true,
}

local mirrors = {}
for i, h in ipairs(R.MIRRORS) do mirrors[i] = { host = h, bad_at = 0, cool = 0 } end
local next_mirror = math.random(#mirrors)   -- spread the load over the mirrors

local entries = {}   -- path -> { data, at, loading, failed, stale, kind, last_use }
local entry_n = 0
local queue = {}     -- jobs waiting: { path, kind, tried = { [mirror] = true }, tag }
local inflight = {}  -- req_id -> job
local inflight_n = 0
local tokens = BUDGET_MAX
local tokens_at = nil
local hold_since, hold_ms = 0, 0   -- the sandbox refused a start: wait this long

R.offline = false
local probe = { since = 0, period = PROBE_FIRST_MS, req = nil }
local recovered_at = 0

local function now_ms()
    return (net and net.server_time) and net.server_time() or 0
end

-- "has period passed since t", safe when the clock steps back
local function elapsed(now, since, period)
    local d = now - since
    return d < 0 or d >= period
end

---------------------------------------------------------------------------------------------
-- Paths

local function enc(s) return U.urlencode(s) end

function R.path_stations(q)
    q = q or {}
    local p = "/json/stations/search?" .. FILTER .. "&limit=" .. tostring(q.limit or R.PAGE)
    if q.offset and q.offset > 0 then p = p .. "&offset=" .. tostring(q.offset) end
    p = p .. "&order=" .. (q.order or "clickcount") .. "&reverse=true"
    if q.tag and q.tag ~= "" then p = p .. "&tag=" .. enc(q.tag) .. "&tagExact=true" end
    if q.cc and q.cc ~= "" then p = p .. "&countrycode=" .. enc(q.cc) end
    if q.name and q.name ~= "" then p = p .. "&name=" .. enc(q.name) end
    return p
end

function R.path_tags()
    return "/json/tags?order=stationcount&reverse=true&limit=60&hidebroken=true"
end

function R.path_countries()
    return "/json/countries?order=stationcount&reverse=true&hidebroken=true"
end

R.POPULAR = R.path_stations({ order = "clickcount" })
R.TRENDING = R.path_stations({ order = "clicktrend" })

---------------------------------------------------------------------------------------------
-- Sanitising (the directory is third-party data; peers' copies are checked the same way)

local UUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

function R.valid_id(id)
    return type(id) == "string" and #id == 36 and id:match(UUID) ~= nil
end

local function clean_text(s, max)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%c]", " "):gsub("%s+", " ")
    return U.cut(U.trim(s), max)
end

function R.valid_url(u)
    if type(u) ~= "string" or #u < 12 or #u > 400 then return false end
    if not u:match("^https://[%w%.%-]+[:/%?]") and not u:match("^https://[%w%.%-]+$") then return false end
    if u:find("[%s%c]") then return false end
    local path = u:lower():match("^https://[^/%?#]+([^%?#]*)") or ""
    if path:match("%.m3u8$") then return false end
    return true
end

-- A compact station { id, n, u, cc, tg, br }, or nil.
function R.clean_station(s)
    if type(s) ~= "table" then return nil end
    local id = s.id or s.stationuuid
    local u = s.u or s.url_resolved
    if not R.valid_id(id) or not R.valid_url(u) then return nil end
    local n = clean_text(s.n or s.name, 60)
    if n == "" then n = U.host_of(u) end
    local cc = s.cc or s.countrycode
    cc = (type(cc) == "string" and cc:match("^%a%a$")) and cc:upper() or ""
    local tg = s.tg
    if tg == nil and type(s.tags) == "string" then
        local parts = {}
        for raw in s.tags:gmatch("[^,]+") do
            local t = clean_text(raw, 20):lower()
            if t ~= "" then parts[#parts + 1] = t end
            if #parts >= 2 then break end
        end
        tg = table.concat(parts, " · ")
    end
    tg = clean_text(tg, 44)
    local br = s.br or s.bitrate
    br = (math.type(br) == "integer" and br > 0 and br <= 2000) and br or 0
    return { id = id:lower(), n = n, u = u, cc = cc, tg = tg, br = br }
end

local function parse_stations(doc)
    local out, seen = {}, {}
    if type(doc) ~= "table" then return nil end
    for _, s in ipairs(doc) do
        if type(s) == "table" and (s.lastcheckok == nil or s.lastcheckok == 1) then
            local st = R.clean_station(s)
            if st and not seen[st.u] and not seen[st.id] then
                seen[st.u] = true
                seen[st.id] = true
                out[#out + 1] = st
            end
        end
        if #out >= 100 then break end
    end
    return out
end

local function parse_tags(doc)
    if type(doc) ~= "table" then return nil end
    local out = {}
    for _, t in ipairs(doc) do
        if type(t) == "table" and type(t.name) == "string" and math.type(t.stationcount) == "integer" and
           t.stationcount >= 25 then
            local n = clean_text(t.name, 24):lower()
            if #n > 2 and not NOT_GENRE[n] and n:match("^[%w][%w &'%-%.]*$") then
                out[#out + 1] = { name = n, count = t.stationcount }
            end
        end
        if #out >= 60 then break end
    end
    return out
end

local function parse_countries(doc)
    if type(doc) ~= "table" then return nil end
    local out = {}
    for _, c in ipairs(doc) do
        if type(c) == "table" and type(c.iso_3166_1) == "string" and c.iso_3166_1:match("^%a%a$") and
           math.type(c.stationcount) == "integer" and c.stationcount >= 5 then
            out[#out + 1] = { cc = c.iso_3166_1:upper(), name = clean_text(c.name, 40), count = c.stationcount }
        end
        if #out >= 120 then break end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

local PARSERS = { stations = parse_stations, tags = parse_tags, countries = parse_countries }

---------------------------------------------------------------------------------------------
-- Cache

local function evict()
    if entry_n <= CACHE_MAX then return end
    local old_k, old_use = nil, nil
    for k, e in pairs(entries) do
        if not e.loading and (old_use == nil or e.last_use < old_use) then
            old_k, old_use = k, e.last_use
        end
    end
    if old_k then
        entries[old_k] = nil
        entry_n = entry_n - 1
    end
end

local function entry_for(path, kind)
    local e = entries[path]
    if not e then
        e = { kind = kind, at = 0, last_use = now_ms() }
        entries[path] = e
        entry_n = entry_n + 1
        evict()
    end
    return e
end

---------------------------------------------------------------------------------------------
-- Mirrors and budget

local function mirror_ok(m, now)
    return m.cool == 0 or elapsed(now, m.bad_at, m.cool)
end

local function mirror_failed(m, now)
    m.cool = (m.cool == 0) and COOL_FIRST_MS or math.min(m.cool * 2, COOL_MAX_MS)
    m.bad_at = now
    -- the next request (and the offline probe) starts at another mirror
    for i, x in ipairs(mirrors) do
        if x == m then next_mirror = i % #mirrors + 1 end
    end
end

local function pick_mirror(job, now)
    for k = 0, #mirrors - 1 do
        local i = (next_mirror - 1 + k) % #mirrors + 1
        local m = mirrors[i]
        if not job.tried[m] and mirror_ok(m, now) then
            next_mirror = i
            return m
        end
    end
    return nil
end

local function any_mirror_ok(now)
    for _, m in ipairs(mirrors) do
        if mirror_ok(m, now) then return true end
    end
    return false
end

local function refill(now)
    if not tokens_at then tokens_at = now end
    local d = now - tokens_at
    if d < 0 then d = 0 end
    tokens = math.min(BUDGET_MAX, tokens + d * BUDGET_MAX / BUDGET_WINDOW_MS)
    tokens_at = now
end

local function go_offline(now)
    if not R.offline then
        R.offline = true
        probe.since = now
        probe.period = PROBE_FIRST_MS
    end
end

local function back_online(now)
    if R.offline then
        R.offline = false
        recovered_at = now
    end
    probe.period = PROBE_FIRST_MS
end

---------------------------------------------------------------------------------------------
-- Requests

local function finish(job, data)
    local e = entries[job.path]
    if not e then return end
    e.loading = false
    if data then
        e.data = data
        e.at = now_ms()
        e.failed = false
        e.stale = false
        if job.path == R.POPULAR then R.save_home(data) end
    else
        e.failed = true
        e.at = now_ms()
        e.stale = e.data ~= nil
    end
end

local function start(job, m, now)
    local url = "https://" .. m.host .. job.path
    local req_id, err = http.get(url, { headers = { Accept = "application/json" } })
    if not req_id then
        if err == "http rate limit exceeded" or err == "http request rejected or busy" then
            hold_since, hold_ms = now, 1500
            return "hold"
        end
        return "fail"
    end
    job.mirror = m
    inflight[req_id] = job
    inflight_n = inflight_n + 1
    tokens = tokens - 1
    return "ok", req_id
end

-- Starts what the budget allows; call often (on_tick, and a frame that asked for something).
function R.pump()
    if not http or not http.get then return end
    local now = now_ms()
    refill(now)
    if hold_ms > 0 and not elapsed(now, hold_since, hold_ms) then return end
    hold_ms = 0

    if R.offline then
        -- one probe at a time, on its own clock; it counts against the budget too
        if probe.req or not elapsed(now, probe.since, probe.period) or tokens < 1 then return end
        for _, m in ipairs(mirrors) do m.cool = 0 end
        local job = { path = "/json/stats", kind = "probe", tried = {} }
        local m = pick_mirror(job, now)
        if m then
            local r, id = start(job, m, now)
            if r == "ok" then probe.req = id end
        end
        probe.since = now
        return
    end

    while #queue > 0 and inflight_n < MAX_INFLIGHT and tokens >= 1 do
        local job = queue[1]
        local m = pick_mirror(job, now)
        if not m then
            table.remove(queue, 1)
            finish(job, nil)
            if not any_mirror_ok(now) then go_offline(now) end
        else
            local r = start(job, m, now)
            if r == "hold" then return end
            table.remove(queue, 1)
            if r == "fail" then finish(job, nil) end
        end
    end
end

local function queued(path)
    for _, j in ipairs(queue) do if j.path == path then return true end end
    for _, j in pairs(inflight) do if j.path == path then return true end end
    return false
end

local function enqueue(path, kind, tag, front)
    if queued(path) then return end
    if tag then
        -- a newer search makes the queued older ones pointless
        for i = #queue, 1, -1 do
            if queue[i].tag == tag then
                local old = table.remove(queue, i)
                local oe = entries[old.path]
                if oe then oe.loading = false end
            end
        end
    end
    local job = { path = path, kind = kind, tried = {}, tag = tag }
    if front then table.insert(queue, 1, job) else queue[#queue + 1] = job end
end

-- The entry for a path, fetching it when missing, expired or failed a while ago.
-- opts: { tag = "search" (drops older queued jobs with the tag), front = true }
function R.get(path, kind, opts)
    kind = kind or "stations"
    local e = entry_for(path, kind)
    local now = now_ms()
    e.last_use = now
    if e.loading then return e end
    local ttl = (kind == "stations") and TTL_LIST or TTL_META
    local want = false
    if e.at == 0 and not e.failed then
        want = true
    elseif e.failed then
        want = (not R.offline) and (elapsed(now, e.at, RETRY_FAILED_MS) or e.at < recovered_at)
    else
        want = elapsed(now, e.at, ttl) or e.stale
    end
    if want and not R.offline then
        e.loading = true
        enqueue(path, kind, opts and opts.tag, opts and opts.front)
        R.pump()
    end
    return e
end

-- An entry already asked for, without fetching.
function R.peek(path)
    return entries[path]
end

-- Retry now: a failed entry, or the probe when offline.
function R.retry(path)
    local now = now_ms()
    if R.offline then
        probe.since = now - probe.period
        probe.period = PROBE_FIRST_MS
    end
    local e = path and entries[path]
    if e and not e.loading then
        e.failed = false
        e.at = 0
        if e.data then e.stale = true end
    end
    R.pump()
end

-- radio-browser ranks stations by plays: the group host tells it once per station an hour.
local clicked = {}
function R.count_click(id)
    if not R.valid_id(id) or R.offline then return end
    local now = now_ms()
    if clicked[id] and not elapsed(now, clicked[id], 3600000) then return end
    if tokens < 4 then return end   -- only when the budget has room to spare
    clicked[id] = now
    local m = pick_mirror({ tried = {} }, now)
    if m then start({ path = "/json/url/" .. id, kind = "click", tried = {} }, m, now) end
end

-- on_http: true when the response was ours.
function R.on_http(req_id, resp)
    local job = inflight[req_id]
    if not job then return false end
    inflight[req_id] = nil
    inflight_n = inflight_n - 1
    local now = now_ms()
    local m = job.mirror

    if type(resp) == "table" and resp.error == "suspended" then
        -- not the mirror's fault: ask again once we are back
        if job.kind ~= "probe" and job.kind ~= "click" then
            table.insert(queue, 1, { path = job.path, kind = job.kind, tried = {}, tag = job.tag })
        end
        if probe.req == req_id then probe.req = nil end
        return true
    end

    local doc = nil
    local ok = type(resp) == "table" and resp.ok and resp.status == 200
    if ok then
        doc = json.decode(resp.body or "")
        if type(doc) ~= "table" then ok = false end
    end

    if job.kind == "probe" then
        probe.req = nil
        if ok then
            m.cool = 0
            back_online(now)
        else
            mirror_failed(m, now)
            probe.since = now
            probe.period = math.min(probe.period * 2, PROBE_MAX_MS)
        end
        R.pump()
        return true
    end
    if job.kind == "click" then
        if ok then m.cool = 0 end
        return true
    end

    if ok then
        m.cool = 0
        back_online(now)
        local data = PARSERS[job.kind] and PARSERS[job.kind](doc) or nil
        finish(job, data or {})
    else
        mirror_failed(m, now)
        job.tried[m] = true
        local nm = pick_mirror(job, now)
        if nm then
            table.insert(queue, 1, job)   -- the same request, on the next mirror
        else
            finish(job, nil)
            if not any_mirror_ok(now) then go_offline(now) end
        end
    end
    R.pump()
    return true
end

-- Whether anything is in flight or waiting (the page keeps waking while so).
function R.busy()
    return inflight_n > 0 or #queue > 0
end

---------------------------------------------------------------------------------------------
-- The last good Popular page, for an instant (and offline) first paint

local home_saved_at = nil

function R.save_home(list)
    if not store or type(list) ~= "table" or #list == 0 then return end
    local now = now_ms()
    if home_saved_at and not elapsed(now, home_saved_at, 3600000) then return end
    local top = {}
    for i = 1, math.min(12, #list) do top[i] = list[i] end
    local enc_ok, s = pcall(json.encode, top)
    if not enc_ok or #s > 3800 then
        top = { table.unpack(top, 1, 8) }
        enc_ok, s = pcall(json.encode, top)
        if not enc_ok or #s > 3800 then return end
    end
    home_saved_at = now
    pcall(store.set, "rb_home", top)
end

function R.restore_home()
    if not store then return end
    local ok, top = pcall(store.get, "rb_home")
    if not ok or type(top) ~= "table" then return end
    local list = {}
    for _, s in ipairs(top) do
        local st = R.clean_station(s)
        if st then list[#list + 1] = st end
    end
    if #list == 0 then return end
    local e = entry_for(R.POPULAR, "stations")
    e.data = list
    e.stale = true
    e.at = 0
end

-- Test hooks (the screenshot fixture fills entries directly).
function R._set(path, kind, data, flags)
    local e = entry_for(path, kind)
    e.data = data
    e.at = now_ms()
    e.loading = false
    e.failed = flags and flags.failed or false
    e.stale = flags and flags.stale or false
    e.last_use = math.huge
end

function R._set_offline(on)
    R.offline = on
    probe.since = now_ms()
end

return R
