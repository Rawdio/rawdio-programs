-- Subsonic API client (Navidrome, Airsonic, Gonic, Funkwhale, ...) over the sandbox's http.get.
--
-- A source is { b = base URL, u = user, t = token, s = salt } with t = md5(password .. salt):
-- the password itself is never kept. Requests are GETs with query parameters only, so they
-- fit http.get (no POST, no custom headers).

local md5 = require("lib.md5")
local U = require("lib.util")

local M = {}

local API_VERSION = "1.16.1"
local CLIENT = "rawdio-jukebox"

-- Formats the program player decodes as they are; anything else is transcoded to MP3.
local NATIVE = { mp3 = true, flac = true, wav = true }

local pending = {} -- req_id -> { cb, src, method, params, redirects }

-- "music.example.com/" -> "https://music.example.com"
function M.normalize_base(raw)
    local b = U.trim(raw)
    if b == "" then return "" end
    if not b:match("^%a+://") then b = "https://" .. b end
    b = b:gsub("/+$", "")
    b = b:gsub("/rest$", "")
    return b
end

local salt_seq = 0
local function salt()
    salt_seq = salt_seq + 1
    local now = (net and net.server_time) and net.server_time() or 0
    local seed = string.format("%s:%d:%d:%d", tostring(now), salt_seq,
        math.random(1, 2147483647), math.random(1, 2147483647))
    return md5(seed):sub(1, 16)
end

function M.valid_base(b)
    if type(b) ~= "string" or #b < 10 or #b > 200 then return false end
    local rest = b:match("^https://(.+)$") or b:match("^http://(.+)$")
    if not rest then return false end
    local auth, path = rest:match("^([^/]+)(/.*)$")
    if not auth then auth, path = rest, "" end
    local host, port = auth:match("^([A-Za-z0-9%.%-]+):(%d+)$")
    if not host then
        if not auth:match("^[A-Za-z0-9%.%-]+$") then return false end
        host = auth
    else
        local pn = tonumber(port)
        if not pn or pn < 1 or pn > 65535 then return false end
    end
    if host:sub(1, 1) == "." or host:sub(-1) == "." or host:find("..", 1, true) then return false end
    if path ~= "" and not path:match("^/[A-Za-z0-9%._~/%-]*$") then return false end
    if path:find("..", 1, true) then return false end
    if path:lower():match("/rest(/|$)") then return false end
    return true
end

function M.valid_src(src)
    if type(src) ~= "table" then return false end
    if not M.valid_base(src.b) then return false end
    if type(src.u) ~= "string" or #src.u < 1 or #src.u > 64 then return false end
    if type(src.t) ~= "string" or #src.t ~= 32 or not src.t:match("^[0-9a-fA-F]+$") then return false end
    if type(src.s) ~= "string" or #src.s < 6 or #src.s > 32 or not src.s:match("^[A-Za-z0-9_%-]+$") then return false end
    return true
end

function M.make_src(base, user, password)
    local s = salt()
    return { b = M.normalize_base(base), u = U.trim(user), t = md5(password .. s), s = s }
end

local function auth_query(src)
    return "u=" .. U.urlencode(src.u) .. "&t=" .. U.urlencode(src.t) .. "&s=" .. U.urlencode(src.s) ..
        "&v=" .. API_VERSION .. "&c=" .. CLIENT
end

function M.url(src, method, params)
    local q = auth_query(src) .. "&f=json"
    if params then
        for k, v in pairs(params) do
            q = q .. "&" .. k .. "=" .. U.urlencode(v)
        end
    end
    return src.b .. "/rest/" .. method .. "?" .. q
end

function M.stream_url(src, id, suffix)
    local u = src.b .. "/rest/stream?" .. auth_query(src) .. "&id=" .. U.urlencode(id)
    if not NATIVE[(suffix or ""):lower()] then
        u = u .. "&format=mp3&maxBitRate=192"
    end
    return u
end

-- Plain-language text for a request that could not start or failed.
function M.reason(err)
    if err == "awaiting_user_approval" then return "Allow the server in the prompt above to continue" end
    if err == "prompt_pending" then return "Answer the open site prompt first" end
    if err == "denied_by_user" then return "This server was blocked for this session" end
    if err == "rate" or err == "rate_limited" then return "Too many requests, try again in a moment" end
    if type(err) == "string" and err:find("media load rate limit", 1, true) then
        return "Too many track changes, try again in a moment"
    end
    if err == "media load rejected" then return "Couldn't play this track from here" end
    if type(err) == "string" and err ~= "" then return err end
    return "Request failed"
end

local function start(job)
    local req_id, err = http.get(M.url(job.src, job.method, job.params), { headers = { Accept = "application/json" } })
    if not req_id then return false, M.reason(err), err end
    pending[req_id] = job
    if err == "awaiting_user_approval" then return true, M.reason(err), err end
    return true
end

-- Starts a request; cb(ok, data_or_message) runs from on_http. Returns ok, note: when ok is
-- false the request never started (note says why); a note with ok means it waits for the user.
function M.get(src, method, params, cb, opts)
    if not http or not http.get then return false, "This program has no network access" end
    if not M.valid_src(src) then return false, "Invalid server address or credentials" end
    return start({
        cb = cb,
        src = src,
        method = method,
        params = params,
        redirects = 0,
        on_base_changed = opts and opts.on_base_changed or nil,
        on_note = opts and opts.on_note or nil,
    })
end

-- Track tables are short-keyed so they fit the shared snapshot:
-- id, ti (title), ar (artist), al (album), d (ms), sfx, br (kbps), yr, n (track number).
local function track_of(e)
    if type(e) ~= "table" or e.id == nil then return nil end
    if e.isDir == true or e.isVideo == true then return nil end
    return {
        id = tostring(e.id),
        ti = type(e.title) == "string" and e.title or "Untitled",
        ar = type(e.artist) == "string" and e.artist or "Unknown artist",
        al = type(e.album) == "string" and e.album or "",
        d = (tonumber(e.duration) or 0) * 1000,
        sfx = type(e.suffix) == "string" and e.suffix or "",
        br = tonumber(e.bitRate) or 0,
        yr = tonumber(e.year) or 0,
        n = tonumber(e.track) or 0,
    }
end

local function tracks_of(list)
    local out = {}
    for _, e in ipairs(U.list(list)) do
        local t = track_of(e)
        if t then out[#out + 1] = t end
    end
    return out
end

local function sum_ms(tracks)
    local d = 0
    for _, t in ipairs(tracks) do d = d + t.d end
    return d
end

local function collection_of(kind, c)
    if type(c) ~= "table" or c.id == nil then return nil end
    return {
        kind = kind,
        id = tostring(c.id),
        name = type(c.name) == "string" and c.name or (type(c.title) == "string" and c.title or "Untitled"),
        owner = type(c.owner) == "string" and c.owner or (type(c.artist) == "string" and c.artist or ""),
        count = tonumber(c.songCount) or 0,
        dur = (tonumber(c.duration) or 0) * 1000,
        yr = tonumber(c.year) or 0,
    }
end

local function collections_of(kind, list)
    local out = {}
    for _, c in ipairs(U.list(list)) do
        local x = collection_of(kind, c)
        if x then out[#out + 1] = x end
    end
    return out
end

-- Response body -> the method's data, or nil and a message.
local PARSE = {
    ping = function(r) return true end,
    getPlaylists = function(r)
        return collections_of("playlist", type(r.playlists) == "table" and r.playlists.playlist)
    end,
    getAlbumList2 = function(r)
        return collections_of("album", type(r.albumList2) == "table" and r.albumList2.album)
    end,
    getPlaylist = function(r)
        local c = collection_of("playlist", r.playlist)
        if not c then return nil, "Playlist not found" end
        c.tracks = tracks_of(r.playlist.entry)
        if c.dur == 0 then c.dur = sum_ms(c.tracks) end
        if c.count == 0 then c.count = #c.tracks end
        return c
    end,
    getAlbum = function(r)
        local c = collection_of("album", r.album)
        if not c then return nil, "Album not found" end
        c.tracks = tracks_of(r.album.song)
        if c.dur == 0 then c.dur = sum_ms(c.tracks) end
        if c.count == 0 then c.count = #c.tracks end
        return c
    end,
    search3 = function(r)
        local s = type(r.searchResult3) == "table" and r.searchResult3 or {}
        return { songs = tracks_of(s.song), albums = collections_of("album", s.album) }
    end,
}

-- Call from on_http. Returns true when the response was one of ours.
function M.on_http(req_id, resp)
    local job = pending[req_id]
    if not job then return false end
    pending[req_id] = nil
    if type(resp) ~= "table" then
        job.cb(false, "No response")
        return true
    end
    if not resp.ok and resp.status and resp.status >= 300 and resp.status < 400 and
       type(resp.location) == "string" and resp.location ~= "" and job.redirects < 2 then
        -- Follow same-host Subsonic base redirects (e.g. subpath / trailing /rest), forbidding
        -- cross-host redirects and https -> http downgrades.
        local nb = resp.location:match("^(.-)/rest/")
        if nb and nb ~= "" then
            nb = nb:gsub("/+$", "")
            local same_host = U.host_of(nb):lower() == U.host_of(job.src.b):lower()
            local downgrade = job.src.b:match("^https://") and nb:match("^http://")
            if same_host and not downgrade and M.valid_base(nb) then
                local next_src = { b = nb, u = job.src.u, t = job.src.t, s = job.src.s }
                local next_job = {
                    cb = job.cb,
                    src = next_src,
                    method = job.method,
                    params = job.params,
                    redirects = job.redirects + 1,
                    on_base_changed = job.on_base_changed,
                    on_note = job.on_note,
                }
                local ok, note = start(next_job)
                if not ok then
                    job.cb(false, note)
                else
                    job.src.b = nb
                    if job.on_base_changed then job.on_base_changed(nb) end
                    if note and job.on_note then job.on_note(note) end
                end
                return true
            end
            job.cb(false, "Server redirected to a different address")
            return true
        end
    end
    if not resp.ok then
        local msg = (resp.error and resp.error ~= "") and resp.error or ("HTTP " .. tostring(resp.status or 0))
        if resp.status == 401 or resp.status == 403 then msg = "The server refused the login" end
        if resp.status == 404 then msg = "No Subsonic API at this address" end
        job.cb(false, msg)
        return true
    end
    local doc = json.decode(resp.body or "")
    if type(doc) ~= "table" then
        job.cb(false, "Invalid JSON from server")
        return true
    end
    local r = doc["subsonic-response"]
    if type(r) ~= "table" then
        job.cb(false, "This doesn't look like a Subsonic server")
        return true
    end
    if r.status ~= "ok" then
        local e = type(r.error) == "table" and r.error or {}
        local msg = type(e.message) == "string" and e.message or "The server returned an error"
        if e.code == 40 or e.code == 41 then msg = "Wrong username or password" end
        job.cb(false, msg, e.code)
        return true
    end
    local parse = PARSE[job.method]
    local data, err = parse(r)
    if data == nil then
        job.cb(false, err or "Unexpected response")
    else
        job.cb(true, data)
    end
    return true
end

function M.busy()
    return next(pending) ~= nil
end

function M.cancel_all()
    pending = {}
end

return M
