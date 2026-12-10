-- Dice notation: parse and roll.
--
--   d20, 2d6+3, 4d6dl1 (drop lowest), 2d20kh1 (keep highest), 2d20kl1, 3d6! (exploding),
--   d% (d100), 1d8+1d6-2. Spaces and case do not matter.
--
-- A roll is a list of parts: { s = sides, v = { values } } for dice (a dropped die is
-- negative) or { c = constant }, each with `neg` when subtracted; total is their sum.

local D = {}

D.MAX_DICE = 60
D.MAX_SIDES = 1000
D.MAX_TERMS = 8

-- Returns terms or nil, reason.
function D.parse(src)
    if type(src) ~= "string" then return nil, "Nothing to roll" end
    local s = src:lower():gsub("%s+", "")
    if s == "" then return nil, "Nothing to roll" end
    if #s > 60 then return nil, "Too long" end
    local terms = {}
    local pos = 1
    local dice = 0
    local first = true
    while pos <= #s do
        local sign = 1
        local c = s:sub(pos, pos)
        if c == "+" or c == "-" then
            sign = c == "-" and -1 or 1
            pos = pos + 1
        elseif not first then
            return nil, "Expected + or - at \"" .. s:sub(pos) .. "\""
        end
        first = false
        local n, sides, rest = s:match("^(%d*)d(%d+)()", pos)
        local pct = false
        if not n then
            n, rest = s:match("^(%d*)d%%()", pos)
            if n then
                sides = "100"
                pct = true
            end
        end
        if n then
            local count = n == "" and 1 or tonumber(n)
            local sd = tonumber(sides)
            if count < 1 then return nil, "Roll at least one die" end
            if sd < 2 or sd > D.MAX_SIDES then return nil, "Dice have 2 to " .. D.MAX_SIDES .. " sides" end
            dice = dice + count
            if dice > D.MAX_DICE then return nil, "At most " .. D.MAX_DICE .. " dice" end
            local t = { n = count, s = sd, neg = sign < 0 }
            pos = rest
            local mode, k, after = s:match("^([kd][hl]?)(%d+)()", pos)
            if mode then
                if mode == "k" then mode = "kh" elseif mode == "d" then mode = "dl" end
                k = tonumber(k)
                if k < 1 or k > count then return nil, "Keep / drop between 1 and " .. count end
                t.keep = mode
                t.k = k
                pos = after
            end
            if s:sub(pos, pos) == "!" then
                if sd < 3 then return nil, "Exploding dice need 3 or more sides" end
                t.explode = true
                pos = pos + 1
            end
            terms[#terms + 1] = t
        else
            local num, after = s:match("^(%d+)()", pos)
            if not num then return nil, "Can't read \"" .. s:sub(pos) .. "\"" end
            local v = tonumber(num)
            if v > 10000 then return nil, "Numbers up to 10000" end
            terms[#terms + 1] = { c = v, neg = sign < 0 }
            pos = after
        end
        if #terms > D.MAX_TERMS then return nil, "At most " .. D.MAX_TERMS .. " terms" end
    end
    return terms
end

-- The canonical text of parsed terms: "2d20kh1 + 5".
function D.format(terms)
    local out = {}
    for i, t in ipairs(terms) do
        local s
        if t.c then
            s = tostring(t.c)
        else
            s = (t.n > 1 and t.n or "") .. "d" .. (t.s == 100 and "%" or t.s)
            if t.keep then s = s .. t.keep .. t.k end
            if t.explode then s = s .. "!" end
        end
        if i > 1 then s = (t.neg and "- " or "+ ") .. s elseif t.neg then s = "-" .. s end
        out[#out + 1] = s
    end
    return table.concat(out, " ")
end

-- Roll parsed terms with rnd(n) -> 1..n. Returns parts, total.
function D.roll(terms, rnd)
    local parts, total = {}, 0
    local rolled = 0
    for _, t in ipairs(terms) do
        if t.c then
            parts[#parts + 1] = { c = t.c, neg = t.neg or nil }
            total = total + (t.neg and -t.c or t.c)
        else
            local vals = {}
            for _ = 1, t.n do
                local v = rnd(t.s)
                vals[#vals + 1] = v
                rolled = rolled + 1
                -- an exploding die rolls again on its highest face (bounded)
                local extra = 0
                while t.explode and v == t.s and extra < 5 and rolled < D.MAX_DICE do
                    v = rnd(t.s)
                    vals[#vals + 1] = v
                    rolled = rolled + 1
                    extra = extra + 1
                end
            end
            if t.keep then
                local idx = {}
                for i = 1, #vals do idx[i] = i end
                table.sort(idx, function(a, b)
                    if vals[a] ~= vals[b] then return vals[a] > vals[b] end
                    return a < b
                end)
                local kept = {}
                local k = t.k
                if t.keep == "kh" then
                    for i = 1, k do kept[idx[i]] = true end
                elseif t.keep == "kl" then
                    for i = #idx - k + 1, #idx do kept[idx[i]] = true end
                elseif t.keep == "dh" then
                    for i = k + 1, #idx do kept[idx[i]] = true end
                else -- dl
                    for i = 1, #idx - k do kept[idx[i]] = true end
                end
                for i = 1, #vals do
                    if not kept[i] then vals[i] = -vals[i] end
                end
            end
            local sum = 0
            for _, v in ipairs(vals) do if v > 0 then sum = sum + v end end
            parts[#parts + 1] = { s = t.s, v = vals, neg = t.neg or nil }
            total = total + (t.neg and -sum or sum)
        end
    end
    return parts, total
end

-- Checks parts that came over the network; returns cleaned parts and their total, or nil.
function D.check(parts)
    if type(parts) ~= "table" or #parts < 1 or #parts > D.MAX_TERMS then return nil end
    local out, total, dice = {}, 0, 0
    for _, p in ipairs(parts) do
        if type(p) ~= "table" then return nil end
        local neg = p.neg == true
        if math.type(p.c) == "integer" then
            if p.c < 0 or p.c > 10000 then return nil end
            out[#out + 1] = { c = p.c, neg = neg or nil }
            total = total + (neg and -p.c or p.c)
        elseif math.type(p.s) == "integer" and p.s >= 2 and p.s <= D.MAX_SIDES and type(p.v) == "table" then
            local vals, sum = {}, 0
            for _, v in ipairs(p.v) do
                if math.type(v) ~= "integer" or v == 0 or math.abs(v) > p.s then return nil end
                vals[#vals + 1] = v
                if v > 0 then sum = sum + v end
            end
            dice = dice + #vals
            if #vals == 0 or dice > D.MAX_DICE then return nil end
            out[#out + 1] = { s = p.s, v = vals, neg = neg or nil }
            total = total + (neg and -sum or sum)
        else
            return nil
        end
    end
    return out, total
end

return D
