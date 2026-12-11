-- Chess rules and a small engine, for a sandbox that counts every Lua instruction.
--
-- Squares are 0..63, a1 = 0, h1 = 7, a8 = 56. Pieces: 0 empty, white 1..6 (P N B R Q K),
-- black 9..14 (the same + 8). A move is an integer: from | to << 6 | promotion type << 12
-- (2..5, knight to queen) | flag << 15 (1 double step, 2 en passant, 3 castling).
--
-- The search is alpha-beta written as a loop over its own stack (the sandbox has no
-- coroutines), so it can stop after a budget of work and go on at the next tick.

local E = {}

local P, N, B, R, Q, K = 1, 2, 3, 4, 5, 6
E.P, E.N, E.B, E.R, E.Q, E.K = P, N, B, R, Q, K

local CHARS = "PNBRQK"
local CODE = {}
for i = 1, 6 do
    CODE[CHARS:sub(i, i)] = i
    CODE[CHARS:sub(i, i):lower()] = i + 8
end
CODE["."] = 0
local CHAR = { [0] = "." }
for c, v in pairs(CODE) do CHAR[v] = c end
E.CODE, E.CHAR = CODE, CHAR

E.START = "RNBQKBNR" .. "PPPPPPPP" .. string.rep(".", 32) .. "pppppppp" .. "rnbqkbnr"

---------------------------------------------------------------------------------------------
-- Tables

local KNIGHT, KING, RAYS = {}, {}, {}
local ROOK_DIRS = { { 0, 1 }, { 0, -1 }, { 1, 0 }, { -1, 0 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
for sq = 0, 63 do
    local f, r = sq % 8, sq // 8
    local kn, kg = {}, {}
    for _, d in ipairs({ { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }) do
        local ff, rr = f + d[1], r + d[2]
        if ff >= 0 and ff < 8 and rr >= 0 and rr < 8 then kn[#kn + 1] = rr * 8 + ff end
    end
    for df = -1, 1 do
        for dr = -1, 1 do
            local ff, rr = f + df, r + dr
            if (df ~= 0 or dr ~= 0) and ff >= 0 and ff < 8 and rr >= 0 and rr < 8 then kg[#kg + 1] = rr * 8 + ff end
        end
    end
    KNIGHT[sq], KING[sq] = kn, kg
    local rays = {}
    for i, d in ipairs({ ROOK_DIRS[1], ROOK_DIRS[2], ROOK_DIRS[3], ROOK_DIRS[4],
        BISHOP_DIRS[1], BISHOP_DIRS[2], BISHOP_DIRS[3], BISHOP_DIRS[4] }) do
        local ray = {}
        local ff, rr = f + d[1], r + d[2]
        while ff >= 0 and ff < 8 and rr >= 0 and rr < 8 do
            ray[#ray + 1] = rr * 8 + ff
            ff, rr = ff + d[1], rr + d[2]
        end
        rays[i] = ray
    end
    RAYS[sq] = rays
end

-- Castling rights: 1 white short, 2 white long, 4 black short, 8 black long.
local CMASK = {}
for sq = 0, 63 do CMASK[sq] = 15 end
CMASK[4], CMASK[0], CMASK[7] = 12, 13, 14
CMASK[60], CMASK[56], CMASK[63] = 3, 7, 11

-- Values and piece-square tables (white's view, a8 first as printed).
local VALUE = { 100, 320, 330, 500, 900, 0 }
E.VALUE = VALUE
local PST = {
    { 0, 0, 0, 0, 0, 0, 0, 0, 50, 50, 50, 50, 50, 50, 50, 50, 10, 10, 20, 30, 30, 20, 10, 10, 5, 5, 10, 25, 25, 10, 5, 5,
        0, 0, 0, 20, 20, 0, 0, 0, 5, -5, -10, 0, 0, -10, -5, 5, 5, 10, 10, -20, -20, 10, 10, 5, 0, 0, 0, 0, 0, 0, 0, 0 },
    { -50, -40, -30, -30, -30, -30, -40, -50, -40, -20, 0, 0, 0, 0, -20, -40, -30, 0, 10, 15, 15, 10, 0, -30, -30, 5, 15,
        20, 20, 15, 5, -30, -30, 0, 15, 20, 20, 15, 0, -30, -30, 5, 10, 15, 15, 10, 5, -30, -40, -20, 0, 5, 5, 0, -20, -40,
        -50, -40, -30, -30, -30, -30, -40, -50 },
    { -20, -10, -10, -10, -10, -10, -10, -20, -10, 0, 0, 0, 0, 0, 0, -10, -10, 0, 5, 10, 10, 5, 0, -10, -10, 5, 5, 10, 10,
        5, 5, -10, -10, 0, 10, 10, 10, 10, 0, -10, -10, 10, 10, 10, 10, 10, 10, -10, -10, 5, 0, 0, 0, 0, 5, -10, -20, -10,
        -10, -10, -10, -10, -10, -20 },
    { 0, 0, 0, 0, 0, 0, 0, 0, 5, 10, 10, 10, 10, 10, 10, 5, -5, 0, 0, 0, 0, 0, 0, -5, -5, 0, 0, 0, 0, 0, 0, -5, -5, 0, 0, 0,
        0, 0, 0, -5, -5, 0, 0, 0, 0, 0, 0, -5, -5, 0, 0, 0, 0, 0, 0, -5, 0, 0, 0, 5, 5, 0, 0, 0 },
    { -20, -10, -10, -5, -5, -10, -10, -20, -10, 0, 0, 0, 0, 0, 0, -10, -10, 0, 5, 5, 5, 5, 0, -10, -5, 0, 5, 5, 5, 5, 0, -5,
        0, 0, 5, 5, 5, 5, 0, -5, -10, 5, 5, 5, 5, 5, 0, -10, -10, 0, 5, 0, 0, 0, 0, -10, -20, -10, -10, -5, -5, -10, -10, -20 },
    { -30, -40, -40, -50, -50, -40, -40, -30, -30, -40, -40, -50, -50, -40, -40, -30, -30, -40, -40, -50, -50, -40, -40,
        -30, -30, -40, -40, -50, -50, -40, -40, -30, -20, -30, -30, -40, -40, -30, -30, -20, -10, -20, -20, -20, -20, -20,
        -20, -10, 20, 20, 0, 0, 0, 0, 20, 20, 20, 30, 10, 0, 0, 10, 30, 20 },
}
local KING_END = { -50, -40, -30, -20, -20, -30, -40, -50, -30, -20, -10, 0, 0, -10, -20, -30, -30, -10, 20, 30, 30, 20,
    -10, -30, -30, -10, 30, 40, 40, 30, -10, -30, -30, -10, 30, 40, 40, 30, -10, -30, -30, -10, 20, 30, 30, 20, -10, -30,
    -30, -30, 0, 0, 0, 0, -30, -30, -50, -30, -30, -30, -30, -30, -30, -50 }

-- PV[code][sq]: value + table, from white's side (black's negative).
local PV = {}
local KE = { [6] = {}, [14] = {} }   -- king endgame minus middlegame, same sign rule
for code = 1, 14 do
    local t = code & 7
    if t >= 1 and t <= 6 then
        local white = code < 8
        local row = {}
        for sq = 0, 63 do
            local f, r = sq % 8, sq // 8
            local i = white and ((7 - r) * 8 + f + 1) or (r * 8 + f + 1)
            local v = VALUE[t] + PST[t][i]
            row[sq] = white and v or -v
            if t == K then
                local d = KING_END[i] - PST[K][i]
                KE[code][sq] = white and d or -d
            end
        end
        PV[code] = row
    end
end
PV[0] = {}
for sq = 0, 63 do PV[0][sq] = 0 end

---------------------------------------------------------------------------------------------
-- Positions: { b = {[0..63]}, side (1 white, 2 black), castle, ep (-1 none), half, fm,
--   kings = { white sq, black sq }, score (white's view), npm (non-pawn material) }

function E.parse(board, side, castle, ep, half, fm)
    local pos = { b = {}, side = side or 1, castle = castle or 15, ep = ep or -1, half = half or 0, fm = fm or 1,
        kings = { -1, -1 }, score = 0, npm = 0,
        -- the undo stack
        u_m = {}, u_cap = {}, u_castle = {}, u_ep = {}, u_half = {}, u_score = {}, u_npm = {}, ply = 0 }
    for sq = 0, 63 do
        local code = CODE[board:sub(sq + 1, sq + 1)] or 0
        pos.b[sq] = code
        pos.score = pos.score + PV[code][sq]
        local t = code & 7
        if t == K then pos.kings[code < 8 and 1 or 2] = sq
        elseif t >= N and t <= Q then pos.npm = pos.npm + VALUE[t] end
    end
    return pos
end

function E.board(pos)
    local out = {}
    for sq = 0, 63 do out[sq + 1] = CHAR[pos.b[sq]] end
    return table.concat(out)
end

local function attacked(b, sq, by)
    -- by: 1 white, 2 black
    local base = by == 1 and 0 or 8
    local f = sq % 8
    if by == 1 then
        if sq >= 8 then
            if f > 0 and b[sq - 9] == P then return true end
            if f < 7 and b[sq - 7] == P then return true end
        end
    else
        if sq < 56 then
            if f > 0 and b[sq + 7] == P + 8 then return true end
            if f < 7 and b[sq + 9] == P + 8 then return true end
        end
    end
    local kn = base + N
    for _, s in ipairs(KNIGHT[sq]) do if b[s] == kn then return true end end
    local kg = base + K
    for _, s in ipairs(KING[sq]) do if b[s] == kg then return true end end
    local rays = RAYS[sq]
    local rk, qn, bs = base + R, base + Q, base + B
    for d = 1, 4 do
        for _, s in ipairs(rays[d]) do
            local p = b[s]
            if p ~= 0 then
                if p == rk or p == qn then return true end
                break
            end
        end
    end
    for d = 5, 8 do
        for _, s in ipairs(rays[d]) do
            local p = b[s]
            if p ~= 0 then
                if p == bs or p == qn then return true end
                break
            end
        end
    end
    return false
end
E.attacked = attacked

function E.in_check(pos)
    return attacked(pos.b, pos.kings[pos.side], 3 - pos.side)
end

-- Pseudo-legal moves appended to out as sort keys (order * 2^18 + move); caps: captures and
-- promotions only. Returns how many there are.
local SHIFT = 262144
local function gen(pos, out, caps)
    local b, side = pos.b, pos.side
    local n = #out
    local own = side == 1 and 0 or 8
    local them = side == 1 and 8 or 0
    for sq = 0, 63 do
        local p = b[sq]
        if p ~= 0 and (p & 8) == own then
            local t = p & 7
            if t == P then
                local fwd = side == 1 and 8 or -8
                local to = sq + fwd
                local last = side == 1 and to >= 56 or to < 8
                local f = sq % 8
                -- captures
                for _, df in ipairs(f == 0 and { 1 } or (f == 7 and { -1 } or { -1, 1 })) do
                    local c = to + df
                    local v = b[c]
                    if v ~= 0 and (v & 8) == them then
                        local key = 16 + (v & 7) * 8 - P
                        if last then
                            for pr = Q, N, -1 do
                                n = n + 1
                                out[n] = (key + (pr == Q and 64 or 0)) * SHIFT + sq + c * 64 + pr * 4096
                            end
                        else
                            n = n + 1
                            out[n] = key * SHIFT + sq + c * 64
                        end
                    elseif c == pos.ep then
                        n = n + 1
                        out[n] = (16 + 8 - P) * SHIFT + sq + c * 64 + 2 * 32768
                    end
                end
                if b[to] == 0 then
                    if last then
                        for pr = Q, N, -1 do
                            if pr == Q or not caps then
                                n = n + 1
                                out[n] = (pr == Q and 64 or 1) * SHIFT + sq + to * 64 + pr * 4096
                            end
                        end
                    elseif not caps then
                        n = n + 1
                        out[n] = sq + to * 64
                        local start = side == 1 and sq < 16 or sq >= 48
                        if start and b[to + fwd] == 0 then
                            n = n + 1
                            out[n] = sq + (to + fwd) * 64 + 1 * 32768
                        end
                    end
                end
            elseif t == N or t == K then
                for _, c in ipairs(t == N and KNIGHT[sq] or KING[sq]) do
                    local v = b[c]
                    if v == 0 then
                        if not caps then
                            n = n + 1
                            out[n] = sq + c * 64
                        end
                    elseif (v & 8) == them then
                        n = n + 1
                        out[n] = (16 + (v & 7) * 8 - t) * SHIFT + sq + c * 64
                    end
                end
                if t == K and not caps then
                    local cs = pos.castle
                    local opp = 3 - side
                    if side == 1 and sq == 4 then
                        if cs & 1 ~= 0 and b[5] == 0 and b[6] == 0 and b[7] == R
                            and not attacked(b, 4, opp) and not attacked(b, 5, opp) and not attacked(b, 6, opp) then
                            n = n + 1
                            out[n] = 2 * SHIFT + 4 + 6 * 64 + 3 * 32768
                        end
                        if cs & 2 ~= 0 and b[3] == 0 and b[2] == 0 and b[1] == 0 and b[0] == R
                            and not attacked(b, 4, opp) and not attacked(b, 3, opp) and not attacked(b, 2, opp) then
                            n = n + 1
                            out[n] = 2 * SHIFT + 4 + 2 * 64 + 3 * 32768
                        end
                    elseif side == 2 and sq == 60 then
                        if cs & 4 ~= 0 and b[61] == 0 and b[62] == 0 and b[63] == R + 8
                            and not attacked(b, 60, opp) and not attacked(b, 61, opp) and not attacked(b, 62, opp) then
                            n = n + 1
                            out[n] = 2 * SHIFT + 60 + 62 * 64 + 3 * 32768
                        end
                        if cs & 8 ~= 0 and b[59] == 0 and b[58] == 0 and b[57] == 0 and b[56] == R + 8
                            and not attacked(b, 60, opp) and not attacked(b, 59, opp) and not attacked(b, 58, opp) then
                            n = n + 1
                            out[n] = 2 * SHIFT + 60 + 58 * 64 + 3 * 32768
                        end
                    end
                end
            else
                local rays = RAYS[sq]
                local d0, d1 = (t == B) and 5 or 1, (t == R) and 4 or 8
                for d = d0, d1 do
                    for _, c in ipairs(rays[d]) do
                        local v = b[c]
                        if v == 0 then
                            if not caps then
                                n = n + 1
                                out[n] = sq + c * 64
                            end
                        else
                            if (v & 8) == them then
                                n = n + 1
                                out[n] = (16 + (v & 7) * 8 - t) * SHIFT + sq + c * 64
                            end
                            break
                        end
                    end
                end
            end
        end
    end
    return n
end

local function make(pos, m)
    local b = pos.b
    local from, to = m & 63, (m >> 6) & 63
    local pr, flag = (m >> 12) & 7, (m >> 15) & 3
    local p = b[from]
    local cap = b[to]
    local ply = pos.ply + 1
    pos.ply = ply
    pos.u_m[ply], pos.u_cap[ply], pos.u_castle[ply], pos.u_ep[ply] = m, cap, pos.castle, pos.ep
    pos.u_half[ply], pos.u_score[ply], pos.u_npm[ply] = pos.half, pos.score, pos.npm
    local score = pos.score - PV[p][from] - PV[cap][to]
    if cap ~= 0 then
        local ct = cap & 7
        if ct >= N and ct <= Q then pos.npm = pos.npm - VALUE[ct] end
    end
    b[from] = 0
    local np = p
    if pr ~= 0 then
        np = (p & 8) + pr
        pos.npm = pos.npm + VALUE[pr]
    end
    b[to] = np
    score = score + PV[np][to]
    pos.ep = -1
    if flag == 1 then
        pos.ep = (from + to) // 2
    elseif flag == 2 then
        local cs = to + (p < 8 and -8 or 8)
        score = score - PV[b[cs]][cs]
        pos.u_cap[ply] = -b[cs]   -- negative: taken en passant
        b[cs] = 0
    elseif flag == 3 then
        local rf, rt
        if to == 6 then rf, rt = 7, 5 elseif to == 2 then rf, rt = 0, 3
        elseif to == 62 then rf, rt = 63, 61 else rf, rt = 56, 59 end
        local rk = b[rf]
        score = score - PV[rk][rf] + PV[rk][rt]
        b[rf], b[rt] = 0, rk
    end
    if (p & 7) == K then pos.kings[p < 8 and 1 or 2] = to end
    pos.castle = pos.castle & CMASK[from] & CMASK[to]
    pos.half = ((p & 7) == P or cap ~= 0 or flag == 2) and 0 or pos.half + 1
    if pos.side == 2 then pos.fm = pos.fm + 1 end
    pos.side = 3 - pos.side
    pos.score = score
end

local function unmake(pos)
    local b = pos.b
    local ply = pos.ply
    local m, cap = pos.u_m[ply], pos.u_cap[ply]
    local from, to = m & 63, (m >> 6) & 63
    local pr, flag = (m >> 12) & 7, (m >> 15) & 3
    pos.side = 3 - pos.side
    if pos.side == 2 then pos.fm = pos.fm - 1 end
    local p = b[to]
    if pr ~= 0 then p = (p & 8) + P end
    b[from] = p
    if flag == 2 then
        b[to] = 0
        b[to + (p < 8 and -8 or 8)] = -cap
    else
        b[to] = cap
    end
    if flag == 3 then
        local rf, rt
        if to == 6 then rf, rt = 7, 5 elseif to == 2 then rf, rt = 0, 3
        elseif to == 62 then rf, rt = 63, 61 else rf, rt = 56, 59 end
        b[rf], b[rt] = b[rt], 0
    end
    if (p & 7) == K then pos.kings[p < 8 and 1 or 2] = from end
    pos.castle, pos.ep, pos.half = pos.u_castle[ply], pos.u_ep[ply], pos.u_half[ply]
    pos.score, pos.npm = pos.u_score[ply], pos.u_npm[ply]
    pos.ply = ply - 1
end
E.make, E.unmake = make, unmake

-- Legal moves (plain moves, no order keys).
function E.legal(pos)
    local keys = {}
    local n = gen(pos, keys, false)
    local out = {}
    local side = pos.side
    for i = 1, n do
        local m = keys[i] % SHIFT
        make(pos, m)
        if not attacked(pos.b, pos.kings[side], 3 - side) then out[#out + 1] = m end
        unmake(pos)
    end
    return out
end

-- The legal move that m names (from | to << 6 | promotion << 12), or nil. Cheaper than
-- E.legal: only the moves m could be are tried.
function E.find_legal(pos, m)
    local keys = {}
    local n = gen(pos, keys, false)
    local side = pos.side
    for i = 1, n do
        local mv = keys[i] % SHIFT
        if mv & 32767 == m then
            make(pos, mv)
            local ok = not attacked(pos.b, pos.kings[side], 3 - side)
            unmake(pos)
            if ok then return mv end
        end
    end
    return nil
end

function E.has_legal(pos)
    local keys = {}
    local n = gen(pos, keys, false)
    local side = pos.side
    for i = 1, n do
        make(pos, keys[i] % SHIFT)
        local ok = not attacked(pos.b, pos.kings[side], 3 - side)
        unmake(pos)
        if ok then return true end
    end
    return false
end

-- Neither side can mate: kings alone, a lone minor piece, or bishops all on one colour.
function E.insufficient(pos)
    local minors, bishops_light, bishops_dark = 0, 0, 0
    for sq = 0, 63 do
        local t = pos.b[sq] & 7
        if t == P or t == R or t == Q then return false end
        if t == N then minors = minors + 1
        elseif t == B then
            minors = minors + 1
            if (sq % 8 + sq // 8) % 2 == 0 then bishops_dark = bishops_dark + 1 else bishops_light = bishops_light + 1 end
        end
    end
    if minors <= 1 then return true end
    return minors == bishops_dark or minors == bishops_light
end

function E.hash(pos)
    local h = pos.side * 131 + pos.castle * 7 + pos.ep + 2
    local b = pos.b
    for sq = 0, 63 do h = (h * 31 + b[sq]) & 0x3FFFFFFF end
    return h
end

---------------------------------------------------------------------------------------------
-- Names

local FILES = "abcdefgh"
function E.sq_name(sq) return FILES:sub(sq % 8 + 1, sq % 8 + 1) .. tostring(sq // 8 + 1) end
function E.sq(name)
    local f = FILES:find(name:sub(1, 1), 1, true)
    local r = tonumber(name:sub(2, 2))
    return (f - 1) + (r - 1) * 8
end

-- The move in standard notation; legal: E.legal(pos) when the caller has it (for telling
-- pieces apart), else the other moves to the same square are checked here.
function E.san(pos, m, legal)
    local from, to = m & 63, (m >> 6) & 63
    local pr, flag = (m >> 12) & 7, (m >> 15) & 3
    local p = pos.b[from]
    local t = p & 7
    local s
    if flag == 3 then
        s = (to % 8 == 6) and "O-O" or "O-O-O"
    else
        local cap = pos.b[to] ~= 0 or flag == 2
        if t == P then
            s = (cap and (FILES:sub(from % 8 + 1, from % 8 + 1) .. "x") or "") .. E.sq_name(to)
            if pr ~= 0 then s = s .. "=" .. CHARS:sub(pr, pr) end
        else
            local same_f, same_r, other = false, false, false
            if not legal then
                legal = {}
                local keys = {}
                local n = gen(pos, keys, false)
                local side = pos.side
                for i = 1, n do
                    local o = keys[i] % SHIFT
                    if ((o >> 6) & 63) == to and pos.b[o & 63] == p and o ~= m then
                        make(pos, o)
                        if not attacked(pos.b, pos.kings[side], 3 - side) then legal[#legal + 1] = o end
                        unmake(pos)
                    end
                end
            end
            for _, o in ipairs(legal) do
                local of = o & 63
                if o ~= m and ((o >> 6) & 63) == to and of ~= from and pos.b[of] == p then
                    other = true
                    if of % 8 == from % 8 then same_f = true end
                    if of // 8 == from // 8 then same_r = true end
                end
            end
            local dis = ""
            if other then
                if not same_f then dis = FILES:sub(from % 8 + 1, from % 8 + 1)
                elseif not same_r then dis = tostring(from // 8 + 1)
                else dis = E.sq_name(from) end
            end
            s = CHARS:sub(t, t) .. dis .. (cap and "x" or "") .. E.sq_name(to)
        end
    end
    make(pos, m)
    if E.in_check(pos) then s = s .. (E.has_legal(pos) and "+" or "#") end
    unmake(pos)
    return s
end

---------------------------------------------------------------------------------------------
-- Evaluation, from the side to move

local function evaluate(pos)
    local s = pos.score
    if pos.npm <= 1300 then
        local wk, bk = pos.kings[1], pos.kings[2]
        s = s + KE[6][wk] + KE[14][bk]
        -- winning endgames: drive the lone king to the edge and bring the other one close
        if s > 300 or s < -300 then
            local lose = s > 0 and bk or wk
            local win = s > 0 and wk or bk
            local lf, lr = lose % 8, lose // 8
            local centre = math.max(3 - lf, lf - 4) + math.max(3 - lr, lr - 4)
            local dist = math.abs(lf - win % 8) + math.abs(lr - win // 8)
            local bonus = centre * 12 + (14 - dist) * 4
            s = s + (s > 0 and bonus or -bonus)
        end
    end
    return pos.side == 1 and s or -s
end
E.evaluate = evaluate

---------------------------------------------------------------------------------------------
-- Search, resumable

local INF = 1000000
local MATE = 100000
local QMAX = 4

-- opts: { depth, noise (centipawns at the root), avoid = { [hash] = true } (positions not
-- to go back to), cap (work units at most) }
function E.search_new(pos, opts)
    local st = { pos = pos, depth = opts.depth or 2, noise = opts.noise or 0, cap = opts.cap or 1e9, work = 0,
        ply = 0, done = false, best = nil, value = 0, root_noise = {},
        moves = {}, i = {}, alpha = {}, beta = {}, bestv = {}, dep = {}, legal = {}, q = {}, mv = {} }
    -- the root: legal moves only, noise fixed per move, repeated positions scored as draws
    local legal = E.legal(pos)
    local keys = {}
    local scratch = {}
    gen(pos, scratch, false)
    local order = {}
    for _, k in ipairs(scratch) do order[k % SHIFT] = k // SHIFT end
    for i, m in ipairs(legal) do
        keys[i] = (order[m] or 0) * SHIFT + m
        if st.noise > 0 then st.root_noise[m] = math.random(-st.noise, st.noise) end
        if opts.avoid then
            make(pos, m)
            if opts.avoid[E.hash(pos)] then st.root_noise[m] = "draw" end
            unmake(pos)
        end
    end
    table.sort(keys)
    st.moves[0] = keys
    st.i[0], st.alpha[0], st.beta[0], st.bestv[0], st.dep[0], st.legal[0], st.q[0] = 0, -INF, INF, -INF, st.depth, 0, false
    if #legal > 0 then st.best = legal[1] end
    return st
end

-- Enter the node at ply (its move already made). Returns its value when it is a leaf.
local function enter(st, ply, depth, alpha, beta)
    local pos = st.pos
    if depth <= 0 then
        local stand = evaluate(pos)
        if stand >= beta or depth <= -QMAX or ply >= 30 then return stand end
        st.q[ply] = true
        st.bestv[ply] = stand
        st.alpha[ply] = stand > alpha and stand or alpha
        local keys = st.moves[ply] or {}
        for i = #keys, 1, -1 do keys[i] = nil end
        gen(pos, keys, true)
        table.sort(keys)
        st.moves[ply] = keys
        st.work = st.work + 2
    else
        st.q[ply] = false
        st.bestv[ply] = -INF
        st.alpha[ply] = alpha
        local keys = st.moves[ply] or {}
        for i = #keys, 1, -1 do keys[i] = nil end
        gen(pos, keys, false)
        table.sort(keys)
        st.moves[ply] = keys
        st.work = st.work + 4
    end
    st.beta[ply], st.dep[ply], st.i[ply], st.legal[ply] = beta, depth, 0, 0
    return nil
end

local child_result

-- The node at st.ply is done with value v.
local function finish(st, v)
    local ply = st.ply
    if ply == 0 then
        st.done = true
        st.value = v
        return
    end
    st.ply = ply - 1
    unmake(st.pos)
    child_result(st, ply - 1, -v, st.mv[ply - 1])
end

child_result = function(st, ply, score, m)
    if ply == 0 then
        local nz = st.root_noise[m]
        if nz == "draw" then score = 0 elseif nz then score = score + nz end
    end
    if score > st.bestv[ply] then
        st.bestv[ply] = score
        if ply == 0 then st.best = m end
    end
    if score > st.alpha[ply] then st.alpha[ply] = score end
    if st.alpha[ply] >= st.beta[ply] then
        st.ply = ply
        finish(st, st.bestv[ply])
    end
end

-- Work through about budget units; returns true when the search is over (st.best is the move).
function E.search_step(st, budget)
    local pos = st.pos
    local stop = st.work + budget
    while not st.done and st.work < stop do
        if st.work >= st.cap then
            -- out of time: keep the best root move found so far
            while st.ply > 0 do
                unmake(pos)
                st.ply = st.ply - 1
            end
            st.done = true
            break
        end
        local ply = st.ply
        local keys = st.moves[ply]
        local i = st.i[ply] + 1
        st.i[ply] = i
        local n = #keys
        if i > n then
            local v
            if st.legal[ply] == 0 and not st.q[ply] then
                v = E.in_check(pos) and -(MATE - ply) or 0
            else
                v = st.bestv[ply]
            end
            finish(st, v)
        else
            local m = keys[n - i + 1] % SHIFT
            local side = pos.side
            make(pos, m)
            st.work = st.work + 1
            if attacked(pos.b, pos.kings[side], 3 - side) then
                unmake(pos)
            else
                st.legal[ply] = st.legal[ply] + 1
                st.mv[ply] = m
                local v = enter(st, ply + 1, st.dep[ply] - 1, -st.beta[ply], -st.alpha[ply])
                if v ~= nil then
                    unmake(pos)
                    child_result(st, ply, -v, m)
                else
                    st.ply = ply + 1
                end
            end
        end
    end
    return st.done
end

E.SHIFT = SHIFT
E.gen = gen
return E
