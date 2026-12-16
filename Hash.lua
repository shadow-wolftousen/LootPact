-- Hash.lua
-- Pure-Lua SHA-256 implementation using WoW's built-in LuaBitOp `bit` library
-- (with a pure-arithmetic fallback for offline Lua testing environments).

local _, ns = ...
local Hash = {}
ns.Hash = Hash

local band, bor, bxor, bnot, rshift, lshift

if bit and bit.band and bit.bxor and bit.rshift and bit.lshift and bit.bnot then
    band   = bit.band
    bor    = bit.bor
    bxor   = bit.bxor
    bnot   = bit.bnot
    rshift = bit.rshift
    lshift = bit.lshift
else
    -- Pure Lua 5.1 arithmetic fallback (32-bit unsigned)
    local MOD = 4294967296
    band = function(a, b)
        local res, p = 0, 1
        a, b = a % MOD, b % MOD
        while a > 0 and b > 0 do
            local ra, rb = a % 2, b % 2
            if ra + rb == 2 then res = res + p end
            a = (a - ra) / 2
            b = (b - rb) / 2
            p = p * 2
        end
        return res
    end
    bor = function(a, b)
        local res, p = 0, 1
        a, b = a % MOD, b % MOD
        while a > 0 or b > 0 do
            local ra, rb = a % 2, b % 2
            if ra + rb > 0 then res = res + p end
            a = (a - ra) / 2
            b = (b - rb) / 2
            p = p * 2
        end
        return res
    end
    bxor = function(a, b)
        local res, p = 0, 1
        a, b = a % MOD, b % MOD
        while a > 0 or b > 0 do
            local ra, rb = a % 2, b % 2
            if ra ~= rb then res = res + p end
            a = (a - ra) / 2
            b = (b - rb) / 2
            p = p * 2
        end
        return res
    end
    bnot = function(a)
        return (MOD - 1) - (a % MOD)
    end
    rshift = function(a, disp)
        return math.floor((a % MOD) / (2 ^ disp))
    end
    lshift = function(a, disp)
        return ((a % MOD) * (2 ^ disp)) % MOD
    end
end

local function rrotate(x, n)
    return bor(rshift(x, n), lshift(x, 32 - n))
end

local function u32(x)
    return band(x, 0xFFFFFFFF)
end

-- First 32 bits of the fractional parts of the cube roots of the first 64 primes
local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function uint32ToBytesBE(n)
    return string.char(
        band(rshift(n, 24), 0xFF),
        band(rshift(n, 16), 0xFF),
        band(rshift(n, 8), 0xFF),
        band(n, 0xFF)
    )
end

local function bytesToUint32BE(str, offset)
    local b1, b2, b3, b4 = string.byte(str, offset, offset + 3)
    return (((b1 * 256 + b2) * 256 + b3) * 256 + b4)
end

function Hash.SHA256(msg)
    msg = tostring(msg or "")
    local len = #msg
    local bitLen = len * 8

    -- Pre-processing: append 0x80, zero pad to 56 mod 64, append 64-bit big-endian bit length
    local padLen = (55 - len) % 64
    local hiLen = math.floor(bitLen / 4294967296)
    local loLen = bitLen % 4294967296
    local padded = msg .. "\128" .. string.rep("\0", padLen) .. uint32ToBytesBE(hiLen) .. uint32ToBytesBE(loLen)

    local h0 = 0x6a09e667
    local h1 = 0xbb67ae85
    local h2 = 0x3c6ef372
    local h3 = 0xa54ff53a
    local h4 = 0x510e527f
    local h5 = 0x9b05688c
    local h6 = 0x1f83d9ab
    local h7 = 0x5be0cd19

    local w = {}

    for chunkStart = 1, #padded, 64 do
        for i = 0, 15 do
            w[i] = bytesToUint32BE(padded, chunkStart + i * 4)
        end
        for i = 16, 63 do
            local s0 = bxor(rrotate(w[i - 15], 7), rrotate(w[i - 15], 18), rshift(w[i - 15], 3))
            local s1 = bxor(rrotate(w[i - 2], 17), rrotate(w[i - 2], 19), rshift(w[i - 2], 10))
            w[i] = u32(w[i - 16] + s0 + w[i - 7] + s1)
        end

        local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7

        for i = 0, 63 do
            local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
            local ch = bxor(band(e, f), band(bnot(e), g))
            local temp1 = u32(h + S1 + ch + K[i + 1] + w[i])
            local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
            local maj = bxor(band(a, b), band(a, c), band(b, c))
            local temp2 = u32(S0 + maj)

            h = g
            g = f
            f = e
            e = u32(d + temp1)
            d = c
            c = b
            b = a
            a = u32(temp1 + temp2)
        end

        h0 = u32(h0 + a)
        h1 = u32(h1 + b)
        h2 = u32(h2 + c)
        h3 = u32(h3 + d)
        h4 = u32(h4 + e)
        h5 = u32(h5 + f)
        h6 = u32(h6 + g)
        h7 = u32(h7 + h)
    end

    -- Format as lowercase 64-char hex string (handle signed LuaBitOp outputs via % 4294967296)
    local function hex8(n)
        if n < 0 then n = n + 4294967296 end
        return string.format("%08x", n)
    end

    return hex8(h0) .. hex8(h1) .. hex8(h2) .. hex8(h3)
        .. hex8(h4) .. hex8(h5) .. hex8(h6) .. hex8(h7)
end

-- Short 16-hex-char digest (64 bits) for compact addon messages
function Hash.ShortDigest(msg)
    return string.sub(Hash.SHA256(msg), 1, 16)
end

-- Deterministic canonical serialization for Lua tables (sorted keys)
function Hash.CanonicalSerialize(value)
    local t = type(value)
    if t == "nil" then
        return "nil"
    elseif t == "boolean" then
        return value and "true" or "false"
    elseif t == "number" then
        return tostring(value)
    elseif t == "string" then
        return string.format("%q", value)
    elseif t == "table" then
        local keys = {}
        for k in pairs(value) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            local ta, tb = type(a), type(b)
            if ta ~= tb then return ta < tb end
            return a < b
        end)
        local parts = {}
        for i = 1, #keys do
            local k = keys[i]
            parts[i] = Hash.CanonicalSerialize(k) .. "=" .. Hash.CanonicalSerialize(value[k])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return tostring(t)
end

function Hash.HashTable(tbl)
    return Hash.SHA256(Hash.CanonicalSerialize(tbl))
end

-- Nonce generator using game time + entropy
function Hash.GenerateNonce(salt)
    local t = GetTime and GetTime() or os.clock and os.clock() or 0
    local r1 = math.random(100000, 999999)
    local r2 = math.random(100000, 999999)
    local raw = tostring(t) .. ":" .. tostring(r1) .. ":" .. tostring(r2) .. ":" .. tostring(salt or "")
    return string.sub(Hash.SHA256(raw), 1, 16)
end
