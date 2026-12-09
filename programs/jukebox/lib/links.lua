-- Direct links: any HTTPS audio URL, and Radio Garden pages (resolved entirely here with
-- http.get + json.decode).

local sub = require("lib.subsonic")

local L = {}

L.RG_HEADERS = { Referer = "https://radio.garden/" }
local RG_JSON_HEADERS = { Referer = "https://radio.garden/", Accept = "application/json" }

local function pretty_slug(s)
    if not s or s == "" then return "" end
    return (s:gsub("%-", " "):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

function L.sanitize_headers(h)
    if type(h) ~= "table" then return nil end
    local out, n = {}, 0
    for _, k in ipairs({ "Referer", "Accept", "Origin" }) do
        if type(h[k]) == "string" and h[k] ~= "" and #h[k] <= 200 and h[k]:match("^[%g ]+$") then
            out[k] = h[k]
            n = n + 1
        end
    end
    return n > 0 and out or nil
end

-- Load options for a session track's URL.
function L.load_opts(url, hdrs)
    local h = L.sanitize_headers(hdrs)
    if not h and type(url) == "string" and url:match("^https://radio%.garden/") then
        h = L.RG_HEADERS
    end
    if h then return { headers = h } end
    return nil
end

-- A pasted URL: { kind = "stream", url, title, headers } or { kind = "rg_place", place, place_id, title }.
function L.parse(raw_url, raw_title)
    local u = (raw_url or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local t = (raw_title or ""):gsub("^%s+", ""):gsub("%s+$", "")

    local slug, cid = u:match("^https?://[w%.]*radio%.garden/listen/([^/%?#]+)/([A-Za-z0-9_%-]+)")
    if not cid then
        slug, cid = u:match("^https?://[w%.]*garden%.radio/listen/([^/%?#]+)/([A-Za-z0-9_%-]+)")
    end
    if cid then
        return {
            kind = "stream",
            url = "https://radio.garden/api/ara/content/listen/" .. cid .. "/channel.mp3",
            title = (t ~= "") and t or pretty_slug(slug),
            headers = L.RG_HEADERS,
        }
    end

    local place, pid = u:match("^https?://[w%.]*radio%.garden/visit/([^/%?#]+)/([A-Za-z0-9_%-]+)")
    if not pid then
        place, pid = u:match("^https?://[w%.]*garden%.radio/visit/([^/%?#]+)/([A-Za-z0-9_%-]+)")
    end
    if pid then
        return { kind = "rg_place", place = pretty_slug(place), place_id = pid, title = t }
    end

    local api_cid = u:match("^https?://[w%.]*garden%.radio/api/ara/content/listen/([A-Za-z0-9_%-]+)")
        or u:match("^https?://[w%.]*radio%.garden/api/ara/content/listen/([A-Za-z0-9_%-]+)")
    if api_cid then
        return {
            kind = "stream",
            url = "https://radio.garden/api/ara/content/listen/" .. api_cid .. "/channel.mp3",
            title = t,
            headers = L.RG_HEADERS,
        }
    end

    local name = t
    if name == "" then
        name = u:match("([^/%?#]+)%.%w+[%?#]?[^/]*$") or u:match("^%a+://([^/%?#]+)") or u
        name = name:gsub("%%20", " "):gsub("[_]", " ")
    end
    return { kind = "stream", url = u, title = name, headers = nil }
end

local function extract_rg_stations(doc)
    local out, seen = {}, {}
    if type(doc) ~= "table" or type(doc.data) ~= "table" then return out, "" end
    local city = type(doc.data.title) == "string" and doc.data.title or ""
    local content = doc.data.content
    if type(content) ~= "table" then return out, city end
    for _, section in ipairs(content) do
        if type(section) == "table" and type(section.items) == "table" then
            for _, item in ipairs(section.items) do
                local href = type(item) == "table" and item.href or nil
                local title = type(item) == "table" and item.title or nil
                if not href and type(item) == "table" and type(item.page) == "table" then
                    href = item.page.url
                    title = title or item.page.title
                end
                if type(href) == "string" then
                    local id = href:match("/listen/[^/%?#]+/([A-Za-z0-9_%-]+)")
                    if id and not seen[id] then
                        seen[id] = true
                        out[#out + 1] = {
                            id = id,
                            title = (type(title) == "string" and title ~= "") and title or ("Station " .. id),
                            url = "https://radio.garden/api/ara/content/listen/" .. id .. "/channel.mp3",
                        }
                        if #out >= 16 then return out, city end
                    end
                end
            end
        end
    end
    return out, city
end

-- Radio Garden city lookups in flight and their result.
L.pending = nil
L.city = ""
L.stations = {}
L.fallback_idx = 0
L.auto_fallback = false

-- Starts a lookup for a rg_place; returns ok, note.
function L.lookup_place(parsed, op)
    if not http or not http.get then return false, "No network access for Radio Garden" end
    local api_url = "https://radio.garden/api/ara/content/page/" .. parsed.place_id .. "/channels"
    local req_id, err = http.get(api_url, { headers = RG_JSON_HEADERS })
    if not req_id then return false, sub.reason(err or "Radio Garden lookup blocked") end
    L.pending = {
        req_id = req_id, op = op,
        place = parsed.place ~= "" and parsed.place or parsed.place_id,
        title = parsed.title,
    }
    return true, err and sub.reason(err) or ("Looking up stations in " .. L.pending.place .. "…")
end

-- on_http for lookups: returns handled, command to send (or nil), note.
function L.on_http(req_id, resp)
    if not L.pending or L.pending.req_id ~= req_id then return false end
    local job = L.pending
    L.pending = nil
    if type(resp) ~= "table" or not resp.ok then
        local reason = (type(resp) == "table" and resp.error ~= "" and resp.error)
            or ("HTTP " .. tostring(type(resp) == "table" and resp.status or 0))
        return true, nil, "Radio Garden lookup failed: " .. tostring(reason)
    end
    local doc, jerr = json.decode(resp.body or "")
    if type(doc) ~= "table" then
        return true, nil, "Invalid Radio Garden response: " .. tostring(jerr or "parse error")
    end
    local stations, city = extract_rg_stations(doc)
    if #stations == 0 then
        return true, nil, "No playable stations found in " .. job.place
    end
    L.city = (city ~= "") and city or job.place
    L.stations = stations
    L.fallback_idx = 1
    L.auto_fallback = (job.op == "play_url")
    local first = stations[1]
    local lbl = (job.title ~= "") and job.title or (first.title .. " · " .. L.city)
    return true, { op = job.op, url = first.url, title = lbl, headers = L.RG_HEADERS }, nil
end

return L
