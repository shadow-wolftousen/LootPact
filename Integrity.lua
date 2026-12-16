-- Integrity.lua
-- Multi-layered tamper detection & challenge-response verification (Requirement 7).
--
-- Layers:
--   1. Load-time sealing of pristine WoW API functions (RollOnLoot, ConfirmLootRoll,
--      SendAddonMessage, GetLootRollItemInfo, GetLootRollItemLink) to detect runtime
--      hooking or global shadowing.
--   2. `issecurevariable` verification of protected loot roll globals.
--   3. `debugstack` source file + line number probes inside security-critical modules,
--      matched against Manifest.lua (detects edits/injections that shift code lines
--      or hooks injected from external addons).
--   4. Live canonical SHA-256 verification of the dungeon database and eligibility
--      proficiency tables.
--   5. Leader-issued cryptographic nonce challenge-response (`SHA256`) comparing
--      the member's runtime digest & locked selections hash against the leader's own
--      unmodified client.

local ADDON_NAME, ns = ...
local Compat = ns.Compat
local Hash = ns.Hash

-- Capture pristine global references IMMEDIATELY at load time before other addons can hook them
local CAPTURED_ROLL_ON_LOOT           = _G.RollOnLoot
local CAPTURED_CONFIRM_LOOT_ROLL      = _G.ConfirmLootRoll
local CAPTURED_GET_LOOT_ROLL_INFO     = _G.GetLootRollItemInfo
local CAPTURED_GET_LOOT_ROLL_LINK     = _G.GetLootRollItemLink
local CAPTURED_SEND_ADDON_MSG         = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or _G.SendAddonMessage

local Integrity = {}
ns.Integrity = Integrity

-- Sealed registry of probe functions & sealed internal handler references
local probeRegistry = {}
local sealedHandlers = {}

-- Extract "Filename.lua:Line" from a debugstack line (handles Classic & modern 16001 formats:
--   Interface\AddOns\LootPact\Comm.lua:885:
--   [Interface/AddOns/LootPact/Comm.lua]:885:
--   [string "@Interface/AddOns/LootPact/Comm.lua"]:885: )
function Integrity.ParseStackFrame(stackStr)
    if not stackStr or stackStr == "" then
        return "nostack:0"
    end
    local firstLine = string.match(stackStr, "([^\r\n]+)") or stackStr
    local file, line = string.match(firstLine, "LootPact[/\\]([^:\r\n\"%]]+%.lua)[\"%]]*:(%d+)")
    if not file then
        file, line = string.match(firstLine, "([^/\\:\r\n\"%]]+%.lua)[\"%]]*:(%d+)")
    end
    if file and line then
        file = string.gsub(file, "\\", "/")
        return file .. ":" .. line
    end
    return "unparsed:0"
end

-- Helper kept for compatibility; probes call ParseStackFrame(debugstack(1, 1, 0)) directly
function Integrity.CaptureCallerLocation()
    if type(debugstack) == "function" then
        return Integrity.ParseStackFrame(debugstack(2, 1, 0))
    end
    return "nostack:0"
end

-- Register a module's probe callback (must invoke Integrity.CaptureCallerLocation() on its probe line)
function Integrity.RegisterProbe(probeName, probeFn)
    if probeName and type(probeFn) == "function" then
        probeRegistry[probeName] = probeFn
    end
end

-- Seal a critical internal handler reference so runtime replacement is detected
function Integrity.SealHandler(name, fn)
    if name and type(fn) == "function" then
        sealedHandlers[name] = fn
    end
end

-- Register Integrity's own probe
Integrity.RegisterProbe("Integrity", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:Integrity
end)

-- Run all local integrity checks and return:
--   isClean (boolean), issues (array of short codes), runtimeDigest (16-hex string)
function Integrity.RunSelfCheck()
    local issues = {}

    -- 1. Check pristine WoW API references against current globals
    if CAPTURED_ROLL_ON_LOOT and _G.RollOnLoot ~= CAPTURED_ROLL_ON_LOOT then
        issues[#issues + 1] = "HOOK_ROLL"
    end
    if CAPTURED_CONFIRM_LOOT_ROLL and _G.ConfirmLootRoll ~= CAPTURED_CONFIRM_LOOT_ROLL then
        issues[#issues + 1] = "HOOK_CONFIRM"
    end
    if CAPTURED_GET_LOOT_ROLL_INFO and _G.GetLootRollItemInfo ~= CAPTURED_GET_LOOT_ROLL_INFO then
        issues[#issues + 1] = "HOOK_LOOTINFO"
    end
    if CAPTURED_GET_LOOT_ROLL_LINK and _G.GetLootRollItemLink ~= CAPTURED_GET_LOOT_ROLL_LINK then
        issues[#issues + 1] = "HOOK_LOOTLINK"
    end
    local currentSend = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or _G.SendAddonMessage
    if CAPTURED_SEND_ADDON_MSG and currentSend ~= CAPTURED_SEND_ADDON_MSG then
        issues[#issues + 1] = "HOOK_COMM"
    end

    -- 2. Check Blizzard secure variable status on loot roll APIs
    if not Compat.IsSecureGlobal("RollOnLoot") then
        issues[#issues + 1] = "TAINT_ROLL"
    end
    if not Compat.IsSecureGlobal("ConfirmLootRoll") then
        issues[#issues + 1] = "TAINT_CONFIRM"
    end

    -- 3. Check sealed internal handlers on addon namespace haven't been swapped
    if sealedHandlers.RollOnLoot and ns.RollHandler and ns.RollHandler.ExecuteAutoRoll ~= sealedHandlers.RollOnLoot then
        issues[#issues + 1] = "SWAP_AUTOROLL"
    end
    if sealedHandlers.CanNeed and ns.Eligibility and ns.Eligibility.CanNeed ~= sealedHandlers.CanNeed then
        issues[#issues + 1] = "SWAP_ELIG"
    end
    if sealedHandlers.SendMessage and ns.Comm and ns.Comm.SendDirect ~= sealedHandlers.SendMessage then
        issues[#issues + 1] = "SWAP_COMM"
    end

    -- 4. Verify debugstack file:line probes against Manifest.lua
    local manifest = ns.Manifest or {}
    local expectedProbes = manifest.probes or {}
    local probeResults = {}
    local probeKeys = {}
    for k in pairs(expectedProbes) do
        probeKeys[#probeKeys + 1] = k
    end
    table.sort(probeKeys)

    for i = 1, #probeKeys do
        local name = probeKeys[i]
        local expectedLoc = expectedProbes[name]
        local fn = probeRegistry[name]
        if not fn then
            issues[#issues + 1] = "MISSING_PROBE_" .. name
            probeResults[name] = "missing"
        else
            local actualLoc = fn()
            probeResults[name] = actualLoc
            -- Only fail if debugstack is available and location differs
            if actualLoc ~= "nostack:0" and actualLoc ~= expectedLoc then
                issues[#issues + 1] = "LINE_MISMATCH_" .. name
            end
        end
    end

    -- 5. Verify TOC metadata version/build matches Manifest
    local tocVersion = Compat.GetAddOnMetadata(ADDON_NAME, "Version") or manifest.version or "1.0.0"
    local tocBuild = Compat.GetAddOnMetadata(ADDON_NAME, "X-LootPact-Build") or manifest.build or "1.0.0-forever"
    if manifest.version and tocVersion ~= manifest.version then
        issues[#issues + 1] = "VER_MISMATCH"
    end
    if manifest.build and tocBuild ~= manifest.build then
        issues[#issues + 1] = "BUILD_MISMATCH"
    end

    -- 6. Build deterministic runtime digest covering code probes + database + rules + manifest
    local dataHash = (ns.Data and ns.Data.CanonicalHash) or "NODATA"
    local eligHash = (ns.Eligibility and ns.Eligibility.RulesHash) or "NOELIG"
    local manifestDigest = manifest.manifestDigest or "NOMANIFEST"

    local digestPayload = table.concat({
        tocVersion,
        tocBuild,
        manifestDigest,
        dataHash,
        eligHash,
        Hash.CanonicalSerialize(probeResults),
    }, "|")

    local runtimeDigest = Hash.ShortDigest(digestPayload)
    local isClean = (#issues == 0)

    return isClean, issues, runtimeDigest
end

-- Compute the challenge-response proof sent to the party leader
function Integrity.ComputeChallengeProof(nonce, selectionsHash, playerGUID)
    local isClean, issues, runtimeDigest = Integrity.RunSelfCheck()
    local statusFlags = isClean and "OK" or table.concat(issues, ",")
    local payload = table.concat({
        tostring(nonce or ""),
        tostring(runtimeDigest),
        tostring(selectionsHash or ""),
        tostring(playerGUID or ""),
        statusFlags,
    }, ":")
    local proof = Hash.ShortDigest(payload)
    return proof, statusFlags, runtimeDigest
end

-- Leader verifies a member's challenge-response proof using the LEADER's own
-- unmodified runtimeDigest + the member's stored selectionsHash + memberGUID.
function Integrity.VerifyMemberProof(nonce, memberProof, memberFlags, memberSelectionsHash, memberGUID)
    local _, _, leaderRuntimeDigest = Integrity.RunSelfCheck()

    -- First, if the member's own self-check reported flags, it's tampered
    if memberFlags ~= "OK" then
        return false, "Self-check failed (" .. tostring(memberFlags) .. ")"
    end

    -- Recompute the exact proof an unmodified client MUST produce
    local expectedPayload = table.concat({
        tostring(nonce or ""),
        tostring(leaderRuntimeDigest),
        tostring(memberSelectionsHash or ""),
        tostring(memberGUID or ""),
        "OK",
    }, ":")
    local expectedProof = Hash.ShortDigest(expectedPayload)

    if memberProof ~= expectedProof then
        return false, "Code/database digest mismatch"
    end

    return true, "Verified"
end

-- Expose pristine roll callers internally so RollHandler uses the load-time captured functions
function Integrity.SecureRollOnLoot(rollID, rollType)
    if CAPTURED_ROLL_ON_LOOT then
        return CAPTURED_ROLL_ON_LOOT(rollID, rollType)
    elseif RollOnLoot then
        return RollOnLoot(rollID, rollType)
    end
end

function Integrity.SecureConfirmLootRoll(rollID, rollType)
    if CAPTURED_CONFIRM_LOOT_ROLL then
        return CAPTURED_CONFIRM_LOOT_ROLL(rollID, rollType)
    elseif ConfirmLootRoll then
        return ConfirmLootRoll(rollID, rollType)
    end
end
