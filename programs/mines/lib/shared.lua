-- A small replicated document for programs that several people edit together.
--
-- Everyone applies an edit ("op") the moment it is made and sends it to the others, so the
-- page reacts at once. The host (the oldest peer) commits the result to the server's
-- late-join snapshot a few times a second; the snapshot carries, per member, the last op it
-- holds, so an op that crossed a commit is applied again on top of it, never twice and never
-- lost. Everyone keeps the last committed document in `store` (with the "storage"
-- capability), and the newest copy anyone brings wins when a session starts again, so a list
-- or a drawing outlives the session.
--
-- The program gives:
--   empty()                      a new document
--   apply(doc, op, sender_id)    checks op (it came from the network) and changes doc;
--                                returns true when it did. Keep the document under ~3.5 KiB.
--   check(doc)                   a clean copy of a whole document from the network or the
--                                store (any member can set the snapshot), or nil to refuse it
--   restore(doc)                 optional: adjust a copy brought back from the store (a
--                                timer that ran out while nobody was here, ...)
--   on_change()                  optional: the document changed
--   store_key                    optional: where to keep it ("storage" capability)
--
-- Call S.on_init / S.on_resume / S.on_snapshot / S.on_net / S.tick / S.on_host_change from the
-- program's callbacks, S.op(op) to edit, and read S.doc (never change it directly).
--
-- S.send(msg[, peer]) also queues plain messages, sent as the program's send budget allows.

local S = {}

S.doc = nil
S.rev = 0

local cfg = nil
local base = nil       -- the last committed document
local acks = {}        -- [peer id] = last op seq that `base` holds
local log = {}         -- ops on top of `base`: { from, q, t, o }
local my_seq = 0
local dirty = false    -- host: S.doc differs from what was committed
local commit_wait = 0
local offered = false  -- this member already offered its saved copy this session
local outbox = {}      -- { msg, to }
local save_wait = -1
local held = nil       -- what this member held when the app suspended the program (no store needed)

local MAX_LOG = 400
local MAX_OUTBOX = 64

local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end
S.copy = copy

local function stamp(doc)
    return math.type(doc._t) == "integer" and doc._t or 0
end

local function changed()
    if cfg.on_change then cfg.on_change() end
end

-- Apply one op to S.doc; true when it changed something.
local function apply_one(doc, e)
    local ok, did = pcall(cfg.apply, doc, e.o, e.from)
    if not ok then
        print("op refused: " .. tostring(did))
        return false
    end
    if did and e.t > stamp(doc) then doc._t = e.t end
    return did and true or false
end

local function rebuild()
    S.doc = copy(base)
    for _, e in ipairs(log) do apply_one(S.doc, e) end
    changed()
end

local function save_soon()
    if cfg.store_key and store then save_wait = 1.0 end
end

local function save_now()
    save_wait = -1
    if not (cfg.store_key and store) or not base then return end
    local ok, err = pcall(store.set, cfg.store_key, base)
    if not ok then print("save: " .. tostring(err)) end
end

-- A whole document someone else made: cleaned by the program, or nil.
local function checked(d)
    if type(d) ~= "table" then return nil end
    local ok, v = pcall(cfg.check, d)
    if not ok then
        print("document refused: " .. tostring(v))
        return nil
    end
    if type(v) ~= "table" then return nil end
    v._t = math.type(d._t) == "integer" and math.min(d._t, net.server_time() + 5000) or 0
    return v
end

local function saved_copy()
    local v = nil
    if cfg.store_key and store then
        local ok, got = pcall(store.get, cfg.store_key)
        if ok then v = got end
    end
    -- a program without the "storage" capability still brings back what it held before a
    -- suspend: a session everyone left is gone from the server
    if v == nil then v = held end
    v = checked(v)
    if v and cfg.restore then
        local ok2, r = pcall(cfg.restore, v)
        if ok2 and type(r) == "table" then v = r end
    end
    return v
end

-- The acks as a list, newest 48 (seqs start at the member's clock, so larger is newer).
-- Members who left stay: someone may still hold one of their ops that this commit has.
local function acks_list(a)
    local out = {}
    for id, q in pairs(a) do out[#out + 1] = { id, q } end
    if #out > 48 then
        table.sort(out, function(x, y) return x[2] > y[2] end)
        for i = #out, 49, -1 do out[i] = nil end
    end
    return out
end

-- Offer this member's saved copy when it is newer than what the session has.
local function maybe_offer()
    if offered then return false end
    local saved = saved_copy()
    if not saved or stamp(saved) <= stamp(base) then return false end
    offered = true
    local ok, sent = pcall(net.set_snapshot, { d = saved, a = acks_list(acks) }, S.rev)
    if ok and sent then
        base = copy(saved)
        S.rev = S.rev + 1
        if net.is_host() and #log > 0 then dirty = true end
        rebuild()
        return true
    end
    return false
end

-- Returns false when the snapshot's document was refused (the current one stays).
local function adopt(payload, rev)
    S.rev = math.type(rev) == "integer" and rev or S.rev
    local raw = type(payload) == "table" and payload.d or nil
    if raw ~= nil then
        local d = checked(raw)
        if not d then
            -- the host writes its own good copy back over it
            if net.is_host() then dirty = true end
            return false
        end
        base = d
    else
        base = cfg.empty()
    end
    acks = {}
    if type(payload) == "table" and type(payload.a) == "table" then
        for _, p in ipairs(payload.a) do
            if type(p) == "table" and math.type(p[1]) == "integer" and math.type(p[2]) == "integer" then
                acks[p[1]] = p[2]
            end
        end
    end
    local keep = {}
    for _, e in ipairs(log) do
        if not acks[e.from] or e.q > acks[e.from] then keep[#keep + 1] = e end
    end
    log = keep
    return true
end

function S.setup(c)
    assert(type(c.check) == "function", "shared: a program must check whole documents")
    cfg = c
    base = c.empty()
    S.doc = copy(base)
end

function S.on_init(ctx)
    my_seq = net.server_time()
    S.rev = ctx.snapshot_rev or 0
    if ctx.snapshot then
        if not adopt(ctx.snapshot, S.rev) then base = cfg.empty() end
        rebuild()
        if not maybe_offer() then save_soon() end
    else
        local saved = saved_copy()
        base = cfg.empty()
        if saved and net.is_host() then
            -- a new session: bring back the last one this member saw
            base = saved
            offered = true
            dirty = true
            commit_wait = 0.3
        end
        rebuild()
        if not net.is_host() then maybe_offer() end
    end
end

-- A new session after the app suspended the program (on_resume): what this member held is
-- kept as its saved copy and offered like one, so nothing made before the suspend is lost.
function S.on_resume(ctx)
    base = copy(S.doc)
    held = copy(S.doc)
    log, acks, outbox = {}, {}, {}
    offered, dirty, commit_wait = false, false, 0
    save_now()
    S.on_init(ctx)
end

function S.on_snapshot(payload, rev)
    if not adopt(payload, rev) then return end
    rebuild()
    if net.is_host() and #log > 0 then dirty = true end
    if not maybe_offer() then save_soon() end
end

function S.on_host_change()
    if net.is_host() and #log > 0 then
        dirty = true
        commit_wait = 0
    end
end

-- Edit the document. Returns true when the op changed it here (and it went out).
function S.op(o)
    my_seq = my_seq + 1
    local e = { from = net.me(), q = my_seq, t = net.server_time(), o = o }
    if not apply_one(S.doc, e) then
        my_seq = my_seq - 1
        return false
    end
    if #log >= MAX_LOG then table.remove(log, 1) end
    log[#log + 1] = e
    if net.is_host() then dirty = true end
    S.send({ _d = 1, q = e.q, t = e.t, o = o })
    changed()
    return true
end

-- Returns true when msg was one of this module's.
function S.on_net(sender, msg)
    if type(msg) ~= "table" or msg._d ~= 1 then return false end
    if sender == net.me() then return true end
    if math.type(msg.q) ~= "integer" or math.type(msg.t) ~= "integer" then return true end
    if acks[sender] and msg.q <= acks[sender] then return true end
    -- a time from the future cannot win "newest copy" later
    local t = math.min(msg.t, net.server_time() + 5000)
    local e = { from = sender, q = msg.q, t = t, o = msg.o }
    if #log >= MAX_LOG then table.remove(log, 1) end
    log[#log + 1] = e
    if apply_one(S.doc, e) then changed() end
    if net.is_host() then dirty = true end
    return true
end

function S.send(msg, to)
    if #outbox >= MAX_OUTBOX then table.remove(outbox, 1) end
    outbox[#outbox + 1] = { msg = msg, to = to }
    S.flush()
end

function S.flush()
    while #outbox > 0 do
        local m = outbox[1]
        local ok, sent, why
        if m.to then
            ok, sent, why = pcall(net.send_to, m.to, m.msg)
        else
            ok, sent, why = pcall(net.send, m.msg)
        end
        if ok and not sent and why == "rate" then return end
        if not ok then print("send: " .. tostring(sent)) end
        table.remove(outbox, 1)
    end
end

local function commit()
    local a = copy(acks)
    for _, e in ipairs(log) do
        if not a[e.from] or e.q > a[e.from] then a[e.from] = e.q end
    end
    local snap = { d = S.doc, a = acks_list(a) }
    local ok, sent, why = pcall(net.set_snapshot, snap, S.rev)
    if not ok then
        -- too big: keep what was committed and drop the ops that made it grow past the limit
        print("commit: " .. tostring(sent))
        log = {}
        rebuild()
        dirty = false
        return
    end
    if not sent then
        if why ~= "rate" then dirty = false end
        return
    end
    base = copy(S.doc)
    acks = a
    log = {}
    S.rev = S.rev + 1
    dirty = false
    save_soon()
end

function S.tick(dt)
    S.flush()
    if dirty and net.is_host() then
        commit_wait = commit_wait - dt
        if commit_wait <= 0 then
            commit_wait = cfg.commit_every or 0.4
            commit()
        end
    end
    if save_wait >= 0 then
        save_wait = save_wait - dt
        if save_wait < 0 then save_now() end
    end
end

-- Persist right away (on_leave).
function S.flush_save()
    if save_wait >= 0 then save_now() end
end

-- Forget the saved copy here (a "start over" a program offers).
function S.forget_saved()
    if cfg.store_key and store then pcall(store.del, cfg.store_key) end
end

return S
