-- Comm.lua
-- Party communication protocol, handshake, chunked selection sync (Requirement 5a),
-- whole-party change-request voting (Requirement 5b), full-party Need (Alt) vote,
-- missing-addon enforcement (Requirement 4a/4c), and challenge-response tamper
-- verification (Requirement 7).

local ADDON_NAME, ns = ...
local Compat = ns.Compat
local Hash = ns.Hash
local Integrity = ns.Integrity
local LockManager = ns.LockManager

local Comm = {}
ns.Comm = Comm

Comm.PREFIX = "LOOTPACT"
local MAX_CHUNK_PAYLOAD = 170 -- safely under WoW's 255-byte addon message limit
local VOTE_TIMEOUT_SECONDS = 30

-- Reassembly buffers for chunked SYNC messages: [senderFullName] = { msgId, total, chunks = {} }
local syncBuffers = {}
local nextSyncMsgID = 1
local nextChangeReqID = 1
local nextNeedAltVoteID = 1
local lastKnownLeader = nil
local wasInGroup = false
local lastSyncBroadcastTime = 0
local lastGearBroadcastTime = 0
local pendingInspectUnit = nil
local pendingInspectGUID = nil
local lastInspectRequestTime = 0

local function Print(msg)
    if ns.Print then
        ns.Print(msg)
    elseif DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff33ccff[LootPact]|r " .. tostring(msg))
    end
end

-- Format message template with placeholders
function Comm.FormatActionMessage(template, vars)
    local msg = tostring(template or "")
    if not vars then return msg end
    for k, v in pairs(vars) do
        local safeVal = string.gsub(tostring(v or ""), "%%", "%%%%")
        msg = string.gsub(msg, "{" .. k .. "}", safeVal)
    end
    return msg
end

-- Execute Kick + PM OR Send Party Message (Requirements 4a, 4b, 4c, 4d, and 7)
function Comm.ExecuteEnforcementAction(actionType, messageText, targetFullName)
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then
        return
    end
    if not targetFullName then return end

    local shortName = Compat.GetShortName(targetFullName)
    local groupChannel = Compat.GetGroupChatChannel()

    if actionType == "KICK_PM" then
        if messageText and messageText ~= "" then
            pcall(SendChatMessage, messageText, "WHISPER", nil, targetFullName)
        end
        Print("|cffff5555Auto-kicking " .. shortName .. ":|r " .. tostring(messageText))
        if C_Timer and C_Timer.After then
            C_Timer.After(0.25, function()
                if UnitIsGroupLeader and UnitIsGroupLeader("player") then
                    pcall(UninviteUnit, targetFullName)
                    if UnitInParty(shortName) or UnitInRaid(shortName) then
                        pcall(UninviteUnit, shortName)
                    end
                end
            end)
        else
            pcall(UninviteUnit, targetFullName)
        end
    elseif actionType == "PARTY_MSG" then
        if groupChannel and messageText and messageText ~= "" then
            pcall(SendChatMessage, messageText, groupChannel)
        end
        Print("|cffffaa00Party notice sent for " .. shortName .. ":|r " .. tostring(messageText))
    else
        Print("|cffffaa00Notice (" .. shortName .. "):|r " .. tostring(messageText))
    end
end

-- Core low-level sender (sealed against runtime replacement)
function Comm.SendDirect(payload)
    local channel = Compat.GetGroupChatChannel()
    if not channel then return false end
    return Compat.SendAddonMessage(Comm.PREFIX, payload, channel)
end

-- Broadcast HELLO + full chunked SYNC of non-default selections to the entire party
function Comm.SendHelloAndSync(force)
    if not IsInGroup or not IsInGroup() then return end

    local now = GetTime and GetTime() or 0
    if not force and (now - lastSyncBroadcastTime) < 1.5 then
        return
    end
    lastSyncBroadcastTime = now

    LockManager.SanitizeIneligibleNeeds()

    local version = Compat.GetAddOnMetadata(ADDON_NAME, "Version") or (ns.Manifest and ns.Manifest.version) or "1.0.0"
    local build = Compat.GetAddOnMetadata(ADDON_NAME, "X-LootPact-Build") or (ns.Manifest and ns.Manifest.build) or "1.0.0-forever"
    local guid = UnitGUID("player") or ""
    local _, classFile = UnitClass("player")

    local helloPayload = table.concat({
        "HELLO",
        version,
        build,
        guid,
        classFile or "",
    }, "|")
    Comm.SendDirect(helloPayload)

    -- Serialize non-default selections (Need=N, Need(Alt)=A, Pass=P) into compact chunks
    local items = LockManager.GetNonDefaultSelections()
    local selHash = LockManager.ComputeSelectionsHash()

    local entries = {}
    for i = 1, #items do
        local code = LockManager.CHOICE_CODES[items[i].choice]
        if code then
            entries[#entries + 1] = tostring(items[i].itemID) .. ":" .. code
        end
    end

    local chunks = {}
    local current = ""
    for i = 1, #entries do
        local part = entries[i]
        if current == "" then
            current = part
        elseif (#current + 1 + #part) <= MAX_CHUNK_PAYLOAD then
            current = current .. "," .. part
        else
            chunks[#chunks + 1] = current
            current = part
        end
    end
    if current ~= "" then
        chunks[#chunks + 1] = current
    end
    if #chunks == 0 then
        chunks[1] = "EMPTY"
    end

    local msgId = tostring(nextSyncMsgID)
    nextSyncMsgID = nextSyncMsgID + 1
    local total = #chunks

    for idx = 1, total do
        local chunkPayload = table.concat({
            "SYNC",
            msgId,
            tostring(idx),
            tostring(total),
            selHash,
            chunks[idx],
        }, "|")
        Comm.SendDirect(chunkPayload)
    end

    -- Share our equipped gear so teammates can compare slot upgrades in My Needs
    Comm.SendEquippedGear(true)
end

-- Broadcast compact equipped gear map (GEAR|1:12345,2:18404,...) so teammates
-- can see what competitors currently wear in each slot even out of inspect range.
function Comm.SendEquippedGear(force)
    if not IsInGroup or not IsInGroup() then return end
    local now = GetTime and GetTime() or 0
    if not force and (now - lastGearBroadcastTime) < 2.0 then
        return
    end
    lastGearBroadcastTime = now

    local gear = Compat.GetUnitEquippedMap("player")
    local entries = {}
    for i = 1, #Compat.EQUIPMENT_SLOTS do
        local slotID = Compat.EQUIPMENT_SLOTS[i]
        local g = gear[slotID]
        if g and g.id then
            entries[#entries + 1] = tostring(slotID) .. ":" .. tostring(g.id)
        end
    end
    local body = (#entries > 0) and table.concat(entries, ",") or "EMPTY"
    Comm.SendDirect("GEAR|" .. body)
end

-- Safe NotifyInspect fallback for nearby group/raid members whose GEAR hasn't arrived yet
function Comm.RequestInspectMissingGear()
    if not IsInGroup or not IsInGroup() then return end
    if InCombatLockdown and InCombatLockdown() then return end
    if not NotifyInspect or not CanInspect then return end

    local now = GetTime and GetTime() or 0
    if (now - lastInspectRequestTime) < 1.5 then return end

    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and (not UnitIsUnit or not UnitIsUnit(unit, "player")) and UnitIsConnected(unit) then
            local fullName = Compat.GetUnitFullName(unit)
            local rec = fullName and LockManager.GetMember(fullName) or nil
            if rec and not rec.gearSynced and CanInspect(unit, false) then
                if not CheckInteractDistance or CheckInteractDistance(unit, 1) then
                    pendingInspectUnit = unit
                    pendingInspectGUID = UnitGUID(unit)
                    lastInspectRequestTime = now
                    pcall(NotifyInspect, unit)
                    return
                end
            end
        end
    end
end

function Comm.OnInspectReady(guid)
    if not guid or guid == "" then return end
    local unit = nil
    if pendingInspectUnit and pendingInspectGUID == guid and UnitExists(pendingInspectUnit) and UnitGUID(pendingInspectUnit) == guid then
        unit = pendingInspectUnit
        pendingInspectUnit = nil
        pendingInspectGUID = nil
    elseif IsInGroup and IsInGroup() then
        local num = GetNumGroupMembers and GetNumGroupMembers() or 0
        local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
        for i = 1, num do
            local candidate = prefix .. i
            if UnitExists(candidate) and UnitGUID(candidate) == guid and (not UnitIsUnit or not UnitIsUnit(candidate, "player")) then
                unit = candidate
                break
            end
        end
    end
    if not unit then return end

    local fullName = Compat.GetUnitFullName(unit)
    if not fullName or Compat.IsSelf(fullName, guid) then return end

    local gear = Compat.GetUnitEquippedMap(unit)
    if next(gear) ~= nil then
        LockManager.SetMemberGear(fullName, gear, unit)
    end
end

-- Any party member can broadcast PING to request fresh HELLO/SYNC from all peers
function Comm.BroadcastPing()
    if not IsInGroup or not IsInGroup() then return end
    local selfFull = Compat.GetUnitFullName("player") or ""
    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")
    local naFlag = LockManager.IsNeedAltAllowed() and "1" or "0"
    local naDecided = (isLeader and LockManager.needAltVoteDecided) and "1" or "0"
    Comm.SendDirect("PING|" .. selfFull .. "|" .. naFlag .. "|" .. naDecided)
end

-- Any party member can send a cryptographic nonce challenge to any peer (mutual verification)
function Comm.SendChallenge(targetFullName)
    if not IsInGroup or not IsInGroup() then return end
    local rec = LockManager.GetMember(targetFullName)
    if not rec then return end

    local nonce = Hash.GenerateNonce(targetFullName .. ":" .. tostring(Compat.GetUnitFullName("player") or ""))
    rec.challengeNonce = nonce
    Comm.SendDirect("CHAL|" .. rec.name .. "|" .. nonce)
end

-- Challenge all synced peers in the party with slight stagger to avoid addon comm bursts
function Comm.ChallengeAllPeers()
    if not IsInGroup or not IsInGroup() then return end
    local delay = 0.1
    for _, rec in pairs(LockManager.partyMembers) do
        if rec.synced then
            local target = rec.name
            if C_Timer and C_Timer.After then
                C_Timer.After(delay, function()
                    if IsInGroup and IsInGroup() and LockManager.GetMember(target) then
                        Comm.SendChallenge(target)
                    end
                end)
                delay = delay + 0.2
            else
                Comm.SendChallenge(target)
            end
        end
    end
end

-- Leader confirms lock / unlock state (and syncs Need (Alt) policy) to a member
function Comm.SendLockState(targetFullName, locked)
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then return end
    local rec = LockManager.GetMember(targetFullName)
    if not rec then return end
    rec.locked = (locked == true)
    local naFlag = LockManager.IsNeedAltAllowed() and "1" or "0"
    local naDecided = LockManager.needAltVoteDecided and "1" or "0"
    Comm.SendDirect("LOCK|" .. rec.name .. "|" .. (locked and "1" or "0") .. "|" .. naFlag .. "|" .. naDecided)
    LockManager.NotifyChanged("member_lock")
end

-- ---------------------------------------------------------------------------
-- Whole-Party Selection Change Voting (Everyone Except Requester)
-- ---------------------------------------------------------------------------
function Comm.SendChangeRequest()
    if not LockManager.IsLocked() then
        Print("Your selections are not currently locked.")
        return false
    end
    local changes = LockManager.GetDraftChangesList()
    if #changes == 0 then
        Print("No pending changes to request.")
        return false
    end

    local reqID = "R" .. tostring(nextChangeReqID) .. "_" .. tostring(math.random(100, 999))
    nextChangeReqID = nextChangeReqID + 1

    -- Encode itemID:oldCode:newCode so every party member sees exact diff when voting
    local encoded = {}
    for i = 1, #changes do
        local ch = changes[i]
        local oldCode = LockManager.CHOICE_CODES[ch.oldChoice] or "G"
        local newCode = LockManager.CHOICE_CODES[ch.newChoice] or "G"
        encoded[#encoded + 1] = tostring(ch.itemID) .. ":" .. oldCode .. ":" .. newCode
    end

    local listStr = table.concat(encoded, ",")
    if #listStr > 180 then
        Print("Please request fewer changes at once (max ~15 items per request).")
        return false
    end

    local selfFull = Compat.GetUnitFullName("player")
    LockManager.awaitingApproval = true
    -- Track our own outgoing request locally so votes from all peers (even when leader is requester) resolve cleanly
    if selfFull then
        LockManager.AddPendingChangeRequest(selfFull, reqID, changes)
    end
    Comm.SendDirect("REQ_CHG|" .. reqID .. "|" .. listStr)
    LockManager.NotifyChanged("request_sent")
    Print("Change vote sent to the " .. string.lower(Compat.GetGroupLabel()) .. " for approval (" .. tostring(#changes) .. " item(s)).")

    -- Fallback timeout on requester in case no single coordinator broadcasts RES_CHG
    if C_Timer and C_Timer.After then
        C_Timer.After(VOTE_TIMEOUT_SECONDS + 1, function()
            local pending = LockManager.GetPendingRequest(reqID)
            if pending and pending.playerName == selfFull then
                local yesCount, noCount = LockManager.GetChangeVoteTally(pending)
                local approved = (yesCount > noCount and yesCount > 0)
                Comm.FinalizeChangeRequest(reqID, approved, yesCount, noCount)
            end
        end)
    end
    return true
end

-- Determine whether THIS client should broadcast RES_CHG for a resolved vote
-- (leader when leader is not the requester; otherwise the requester or first non-requester voter).
local function ShouldBroadcastChangeResult(req)
    if not req then return false end
    local selfFull = Compat.GetUnitFullName("player")
    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")
    if isLeader and req.playerName ~= selfFull then
        return true
    end
    -- If the leader IS the requester (or leader has no addon), let the alphabetically first eligible voter broadcast
    local leaderName = LockManager.GetPartyLeaderName()
    if leaderName == req.playerName or (leaderName and not (LockManager.GetMember(leaderName) and LockManager.GetMember(leaderName).hasAddon)) then
        local firstVoter = nil
        for voterName in pairs(req.eligible or {}) do
            if not firstVoter or voterName < firstVoter then
                firstVoter = voterName
            end
        end
        if firstVoter == selfFull then
            return true
        end
    end
    return false
end

-- Finalize a change-request vote once majority outcome (or timeout) is reached.
-- Works identically whether a regular member OR the party/raid leader requested the change!
function Comm.FinalizeChangeRequest(reqID, approved, yesCount, noCount)
    local req = LockManager.GetPendingRequest(reqID)
    if not req then return end

    if yesCount == nil or noCount == nil then
        yesCount, noCount = LockManager.GetChangeVoteTally(req)
    end

    local shouldBroadcast = ShouldBroadcastChangeResult(req)
    local resolved = LockManager.ResolvePendingRequest(reqID, approved)
    if not resolved then return end

    local encoded = {}
    for i = 1, #resolved.changes do
        local ch = resolved.changes[i]
        local oldCode = LockManager.CHOICE_CODES[ch.oldChoice] or "G"
        local newCode = LockManager.CHOICE_CODES[ch.newChoice] or "G"
        encoded[#encoded + 1] = tostring(ch.itemID) .. ":" .. oldCode .. ":" .. newCode
    end

    if shouldBroadcast then
        local payload = table.concat({
            "RES_CHG",
            resolved.playerName,
            resolved.id,
            approved and "1" or "0",
            tostring(yesCount or 0),
            tostring(noCount or 0),
            table.concat(encoded, ","),
        }, "|")
        Comm.SendDirect(payload)
    end

    local selfFull = Compat.GetUnitFullName("player")
    local tallyText = "(" .. tostring(yesCount or 0) .. "-" .. tostring(noCount or 0) .. ")"

    if resolved.playerName == selfFull then
        if approved then
            LockManager.ApplyApprovedChanges(resolved.changes)
            Print("|cff55ff55Approved " .. tallyText .. ":|r Your loot selection change (" .. tostring(#resolved.changes) .. " item(s)) passed group vote.")
            Comm.SendHelloAndSync(true)
        else
            LockManager.ClearDraftChanges()
            Print("|cffff5555Denied " .. tallyText .. ":|r The group voted down your loot selection change request.")
        end
    else
        local verb = approved and "|cff55ff55Approved|r" or "|cffff5555Denied|r"
        Print("Group vote " .. verb .. " " .. tallyText .. " for " .. resolved.shortName .. "'s change request.")
    end

    if ns.ApprovalDialog and ns.ApprovalDialog.OnChangeRequestResolved then
        ns.ApprovalDialog.OnChangeRequestResolved(reqID)
    end

    if approved and resolved.playerName ~= selfFull and C_Timer and C_Timer.After then
        C_Timer.After(1.0, function()
            if IsInGroup and IsInGroup() and LockManager.GetMember(resolved.playerName) then
                Comm.SendChallenge(resolved.playerName)
            end
        end)
    end
end

-- Any party/raid member (except requester) casts their Approve / Deny vote on a change request
function Comm.SendChangeVote(reqID, approved)
    local req = LockManager.GetPendingRequest(reqID)
    if not req then return end

    local selfFull = Compat.GetUnitFullName("player")
    if selfFull == req.playerName then return end

    Comm.SendDirect("VOTE_CHG|" .. reqID .. "|" .. (approved and "1" or "0"))

    local _, yesCount, noCount, totalEligible, outcome = LockManager.RecordChangeVote(reqID, selfFull, approved)
    Print("Voted " .. (approved and "|cff55ff55Approve|r" or "|cffff5555Deny|r") .. " on " .. req.shortName .. "'s change request (" .. tostring(yesCount) .. "/" .. tostring(totalEligible) .. " approve).")

    if outcome then
        Comm.FinalizeChangeRequest(reqID, outcome == "approved", yesCount, noCount)
    end
end

-- Backwards-compatible alias used by UI buttons
Comm.SendChangeDecision = Comm.SendChangeVote

-- ---------------------------------------------------------------------------
-- Full-Party Need (Alt) Policy Vote (Triggered when party fills to 5)
-- ---------------------------------------------------------------------------
function Comm.FinalizeNeedAltVote(voteID, allowed, yesCount, noCount)
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then return end
    local vote = LockManager.activeNeedAltVote
    if not vote or vote.id ~= voteID then return end

    if yesCount == nil or noCount == nil then
        yesCount, noCount = LockManager.GetNeedAltVoteTally()
    end

    LockManager.FinishNeedAltVote(voteID, allowed)

    Comm.SendDirect(table.concat({
        "RES_NA",
        voteID,
        allowed and "1" or "0",
        tostring(yesCount or 0),
        tostring(noCount or 0),
    }, "|"))

    if ns.ApprovalDialog and ns.ApprovalDialog.OnNeedAltVoteResolved then
        ns.ApprovalDialog.OnNeedAltVoteResolved(voteID)
    end

    if allowed then
        Print("|cffcc88ffNeed (Alt) Vote Passed|r (" .. tostring(yesCount) .. "-" .. tostring(noCount) .. "): Need (Alt) selections will roll |cff55ff55Need|r.")
    else
        Print("|cffffd100Need (Alt) Vote Declined|r (" .. tostring(yesCount) .. "-" .. tostring(noCount) .. "): Need (Alt) selections will roll |cffffd100Greed|r.")
    end
end

function Comm.InitiateNeedAltVote()
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then return false end
    if not IsInGroup or not IsInGroup() then return false end

    local voteID = "NA" .. tostring(nextNeedAltVoteID) .. "_" .. tostring(math.random(100, 999))
    nextNeedAltVoteID = nextNeedAltVoteID + 1

    local vote = LockManager.StartNeedAltVote(voteID)
    Comm.SendDirect("VOTE_NA_START|" .. voteID)

    Print("|cffcc88ffParty Vote Started:|r Allow |cffcc88ffNeed (Alt)|r rolls for this run?")

    local pref = (LootPactDB and LootPactDB.settings and LootPactDB.settings.autoVoteNeedAlt) or "DISALLOW"
    if pref == "ALLOW" or pref == "DISALLOW" then
        local allow = (pref == "ALLOW")
        if C_Timer and C_Timer.After then
            C_Timer.After(0.15, function()
                if LockManager.activeNeedAltVote and LockManager.activeNeedAltVote.id == voteID then
                    Comm.SendNeedAltVote(voteID, allow)
                end
            end)
        else
            Comm.SendNeedAltVote(voteID, allow)
        end
    elseif ns.ApprovalDialog and ns.ApprovalDialog.ShowNeedAltVote then
        ns.ApprovalDialog.ShowNeedAltVote(vote)
    end

    -- Auto-resolve after timeout if any party member hasn't voted
    if C_Timer and C_Timer.After then
        C_Timer.After(VOTE_TIMEOUT_SECONDS, function()
            if UnitIsGroupLeader and UnitIsGroupLeader("player")
                and LockManager.activeNeedAltVote
                and LockManager.activeNeedAltVote.id == voteID then
                local yesCount, noCount = LockManager.GetNeedAltVoteTally()
                local allow = (yesCount > noCount and yesCount > 0)
                Comm.FinalizeNeedAltVote(voteID, allow, yesCount, noCount)
            end
        end)
    end

    return true
end

function Comm.SendNeedAltVote(voteID, allow)
    local vote = LockManager.activeNeedAltVote
    if not vote or vote.id ~= voteID then return end

    local selfFull = Compat.GetUnitFullName("player")
    Comm.SendDirect("VOTE_NA|" .. voteID .. "|" .. (allow and "1" or "0"))

    local _, yesCount, noCount, totalEligible, outcome = LockManager.RecordNeedAltVote(voteID, selfFull, allow)
    Print("Voted " .. (allow and "|cff55ff55Allow|r" or "|cffffd100Disallow (Greed)|r") .. " on Need (Alt) (" .. tostring(yesCount) .. "/" .. tostring(totalEligible) .. " allow).")

    if UnitIsGroupLeader and UnitIsGroupLeader("player") and outcome then
        Comm.FinalizeNeedAltVote(voteID, outcome == "allowed", yesCount, noCount)
    end
end

-- Build the contextual message for a member (missing addon / version mismatch / tampered)
function Comm.BuildMemberActionMessage(rec)
    if not rec then return "" end
    local settings = LootPactDB and LootPactDB.settings or {}
    if rec.tampered then
        local template = settings.tamperMessage or "{player} failed {addon} code integrity verification ({reason})."
        return Comm.FormatActionMessage(template, {
            player = rec.shortName,
            reason = rec.tamperReason or "integrity check failed",
            addon = "LootPact",
        })
    elseif rec.versionMismatch then
        local myVersion = Compat.GetAddOnMetadata(ADDON_NAME, "Version") or (ns.Manifest and ns.Manifest.version) or "1.0.0"
        return string.format("%s, your LootPact version (v%s) does not match the party (v%s). Please update via CurseForge!",
            rec.shortName, tostring(rec.version or "?"), tostring(myVersion))
    else
        local template = settings.noAddonMessage or "{player}, you do not have {addon} installed. Please install {addon} before joining this group."
        return Comm.FormatActionMessage(template, {
            player = rec.shortName,
            addon = "LootPact",
        })
    end
end

function Comm.WhisperMemberFromPopup(rec)
    if not rec or not rec.name then return end
    local msg = Comm.BuildMemberActionMessage(rec)
    if msg and msg ~= "" then
        pcall(SendChatMessage, msg, "WHISPER", nil, rec.name)
        Print("Whispered |cff33ccff" .. rec.shortName .. "|r: " .. msg)
    end
end

function Comm.KickMemberFromPopup(rec)
    if not rec or not rec.name then return end
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then
        Print("Only the party leader can kick party members.")
        return
    end
    local msg = Comm.BuildMemberActionMessage(rec)
    Comm.ExecuteEnforcementAction("KICK_PM", msg, rec.name)
end

function Comm.BuildGroupStatusMessage()
    local missing, outdated, tampered = {}, {}, {}
    for _, rec in pairs(LockManager.partyMembers) do
        if rec.tampered then
            tampered[#tampered + 1] = rec.shortName
        elseif rec.versionMismatch then
            outdated[#outdated + 1] = rec.shortName
        elseif not rec.hasAddon then
            missing[#missing + 1] = rec.shortName
        end
    end
    table.sort(missing)
    table.sort(outdated)
    table.sort(tampered)

    local settings = LootPactDB and LootPactDB.settings or {}
    if #missing > 0 then
        local template = settings.noAddonMessage or "{player}, you do not have {addon} installed. Please install {addon} before joining this group."
        return Comm.FormatActionMessage(template, {
            player = table.concat(missing, ", "),
            addon = "LootPact",
        })
    elseif #tampered > 0 then
        return "[LootPact] Integrity check failed for: " .. table.concat(tampered, ", ") .. ". Please reinstall the official LootPact build."
    elseif #outdated > 0 then
        return "[LootPact] Version mismatch for: " .. table.concat(outdated, ", ") .. ". Please update LootPact via CurseForge!"
    else
        return "[LootPact] All party members have LootPact verified and synced!"
    end
end

function Comm.SendPartyStatusGroupMessage()
    local channel = Compat.GetGroupChatChannel()
    local msg = Comm.BuildGroupStatusMessage()
    if channel and msg and msg ~= "" then
        pcall(SendChatMessage, msg, channel)
    elseif msg and msg ~= "" then
        Print("Not in a group - preview: " .. msg)
    end
end

-- Schedule handshake timeout for a newly joined player (updates leader's Party Status Popup)
local function ScheduleHandshakeCheck(memberFullName)
    local timeout = (LootPactDB and LootPactDB.settings and LootPactDB.settings.handshakeTimeout) or 10
    if timeout < 3 then timeout = 3 end

    if C_Timer and C_Timer.After then
        C_Timer.After(timeout, function()
            if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then return end
            local rec = LockManager.GetMember(memberFullName)
            if not rec then return end
            if rec.hasAddon or rec.handshakeActionTaken then return end

            rec.handshakeActionTaken = true
            LockManager.NotifyChanged("missing_addon")
        end)
    end
end

-- Check if party (5) or raid (10+) has filled up and automatically toss up the Need (Alt) vote
local function CheckPartyFullNeedAltVote()
    if not UnitIsGroupLeader or not UnitIsGroupLeader("player") then return end
    local inRaid = IsInRaid and IsInRaid()
    local threshold = inRaid and 10 or 5
    local numMembers = GetNumGroupMembers and GetNumGroupMembers() or 0
    if numMembers >= threshold and not LockManager.needAltVoteTriggered and not LockManager.activeNeedAltVote then
        LockManager.needAltVoteTriggered = true
        if C_Timer and C_Timer.After then
            C_Timer.After(2.0, function()
                local curRaid = IsInRaid and IsInRaid()
                local curThreshold = curRaid and 10 or 5
                if UnitIsGroupLeader and UnitIsGroupLeader("player")
                    and (GetNumGroupMembers and GetNumGroupMembers() >= curThreshold)
                    and LockManager.HasOtherAddonUsers()
                    and not LockManager.activeNeedAltVote
                    and not LockManager.needAltVoteDecided then
                    Comm.InitiateNeedAltVote()
                end
            end)
        elseif LockManager.HasOtherAddonUsers() then
            Comm.InitiateNeedAltVote()
        end
    end
end

-- Handle GROUP_ROSTER_UPDATE
function Comm.OnGroupRosterUpdate()
    local inGroup = IsInGroup and IsInGroup()
    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")
    local currentLeader = LockManager.GetPartyLeaderName()

    LockManager.UpdateGroupLockState()

    if not inGroup then
        wasInGroup = false
        lastKnownLeader = nil
        wipe(syncBuffers)
        if ns.ApprovalDialog and ns.ApprovalDialog.HideAll then
            ns.ApprovalDialog.HideAll()
        end
        return
    end

    local justJoined = not wasInGroup
    local leaderChanged = (currentLeader ~= nil and currentLeader ~= lastKnownLeader)
    wasInGroup = true
    lastKnownLeader = currentLeader

    if isLeader then
        local newlyJoined = LockManager.SyncRosterFromGroup()
        if justJoined or leaderChanged then
            Comm.BroadcastPing()
            if C_Timer and C_Timer.After then
                C_Timer.After(0.4, function()
                    if IsInGroup and IsInGroup() then
                        Comm.SendHelloAndSync(true)
                    end
                end)
            else
                Comm.SendHelloAndSync(true)
            end
            for _, rec in pairs(LockManager.partyMembers) do
                if not rec.hasAddon then
                    ScheduleHandshakeCheck(rec.name)
                end
            end
            if #newlyJoined > 0 and ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopup then
                ns.ApprovalDialog.ShowPartyPopup(true)
            end
        elseif #newlyJoined > 0 then
            Comm.BroadcastPing()
            Comm.SendHelloAndSync(true)
            for i = 1, #newlyJoined do
                ScheduleHandshakeCheck(newlyJoined[i].name)
            end
            if ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopup then
                ns.ApprovalDialog.ShowPartyPopup(true)
            end
        end

        -- Trigger Need (Alt) party vote automatically once party fills up to 5 players
        CheckPartyFullNeedAltVote()
    else
        local newlyJoined = LockManager.SyncRosterFromGroup()
        if justJoined or leaderChanged then
            if C_Timer and C_Timer.After then
                C_Timer.After(0.5, function()
                    if IsInGroup and IsInGroup() then
                        Comm.SendHelloAndSync(true)
                        Comm.BroadcastPing()
                    end
                end)
            else
                Comm.SendHelloAndSync(true)
                Comm.BroadcastPing()
            end
        elseif #newlyJoined > 0 then
            -- Re-share our selections so newly joined peers can also verify us
            Comm.SendHelloAndSync()
        end
    end
end

-- Parse encoded "itemID:N,itemID:A,itemID:P" string into a map
local function ParseEncodedSelections(str, intoMap)
    if not str or str == "" or str == "EMPTY" then return end
    for pair in string.gmatch(str, "([^,]+)") do
        local idStr, code = string.match(pair, "^(%d+):([NPGA])$")
        if idStr and code then
            local itemID = tonumber(idStr)
            local choice = LockManager.CODE_TO_CHOICE[code]
            if itemID and choice ~= nil then
                if intoMap then
                    if choice ~= LockManager.CHOICE_GREED then
                        intoMap[itemID] = choice
                    end
                end
            end
        end
    end
end

-- Parse "itemID:oldCode:newCode" (or legacy "itemID:newCode") into change list
local function ParseChangeList(str)
    local list = {}
    if not str or str == "" then return list end
    for entry in string.gmatch(str, "([^,]+)") do
        local idStr, oldCode, newCode = string.match(entry, "^(%d+):([NPGA]):([NPGA])$")
        if idStr and oldCode and newCode then
            local itemID = tonumber(idStr)
            local oldChoice = LockManager.CODE_TO_CHOICE[oldCode]
            local newChoice = LockManager.CODE_TO_CHOICE[newCode]
            if itemID and newChoice ~= nil then
                list[#list + 1] = { itemID = itemID, oldChoice = oldChoice, newChoice = newChoice }
            end
        else
            local id2, code2 = string.match(entry, "^(%d+):([NPGA])$")
            if id2 and code2 then
                local itemID = tonumber(id2)
                local choice = LockManager.CODE_TO_CHOICE[code2]
                if itemID and choice ~= nil then
                    list[#list + 1] = { itemID = itemID, newChoice = choice }
                end
            end
        end
    end
    return list
end

-- Handle incoming CHAT_MSG_ADDON
function Comm.OnAddonMessage(prefix, message, channel, sender)
    if prefix ~= Comm.PREFIX then return end
    if not message or message == "" then return end

    local senderUnit, isSelf = Compat.ResolveOtherGroupUnit(sender)
    if isSelf then return end

    local senderFull = (senderUnit and Compat.GetUnitFullName(senderUnit)) or Compat.NormalizePlayerName(sender)
    local selfFull = Compat.GetUnitFullName("player")
    if not senderFull or Compat.IsSelf(senderFull) or senderFull == selfFull then return end

    local parts = {}
    local startIdx = 1
    while true do
        local sep = string.find(message, "|", startIdx, true)
        if not sep then
            parts[#parts + 1] = string.sub(message, startIdx)
            break
        else
            parts[#parts + 1] = string.sub(message, startIdx, sep - 1)
            startIdx = sep + 1
        end
    end

    local msgType = parts[1]
    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")

    -- -----------------------------------------------------------------------
    -- PING: Any peer (or leader) requests fresh HELLO/SYNC from all party members
    -- -----------------------------------------------------------------------
    if msgType == "PING" then
        local senderName, naFlag, naDecided = parts[2], parts[3], parts[4]
        if senderName and Compat.IsSelf(senderName) then return end
        if not senderUnit then return end
        local rec = LockManager.GetOrCreateMember(senderFull, senderUnit)
        if rec and not rec.hasAddon then
            rec.hasAddon = true
            LockManager.UpdateGroupLockState()
        end
        local leaderName = LockManager.GetPartyLeaderName()
        if senderFull == leaderName and naFlag ~= nil and naDecided == "1" then
            LockManager.SetNeedAltAllowed(naFlag == "1", true)
        end
        -- Every member (including the leader!) responds so all peers can mutually verify each other.
        -- Stagger replies in raids to stay comfortably within Blizzard's addon comm throttle.
        if IsInRaid and IsInRaid() and C_Timer and C_Timer.After then
            local jitter = 0.2 + (math.random(0, 220) / 100)
            C_Timer.After(jitter, function()
                if IsInGroup and IsInGroup() then
                    Comm.SendHelloAndSync()
                end
            end)
        else
            Comm.SendHelloAndSync()
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- HELLO: Member introduces themselves (Requirement 5a)
    -- -----------------------------------------------------------------------
    if msgType == "HELLO" then
        local version, build, guid, classFile = parts[2], parts[3], parts[4], parts[5]
        if Compat.IsSelf(senderFull, guid) then return end
        if not senderUnit then
            local resolvedUnit, resolvedSelf = Compat.ResolveOtherGroupUnit(sender, guid)
            if resolvedSelf or not resolvedUnit then return end
            senderUnit = resolvedUnit
            senderFull = Compat.GetUnitFullName(senderUnit) or senderFull
        end
        local rec = LockManager.GetOrCreateMember(senderFull, senderUnit)
        if rec then
            local wasAddon = rec.hasAddon
            rec.hasAddon = true
            rec.version = version
            rec.build = build
            if guid and guid ~= "" then rec.guid = guid end
            if classFile and classFile ~= "" then rec.classFile = classFile end
            if not wasAddon then
                LockManager.UpdateGroupLockState()
            else
                LockManager.NotifyChanged("member_hello")
            end
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- SYNC: Chunked selection transfer (Requirement 5a)
    -- -----------------------------------------------------------------------
    if msgType == "SYNC" then
        if not senderUnit then return end
        local msgId = parts[2]
        local idx = tonumber(parts[3])
        local total = tonumber(parts[4])
        local selHash = parts[5]
        local chunkData = parts[6] or ""

        if not msgId or not idx or not total or total < 1 or idx < 1 or idx > total then
            return
        end

        local buf = syncBuffers[senderFull]
        if not buf or buf.msgId ~= msgId then
            buf = {
                msgId = msgId,
                total = total,
                selHash = selHash,
                received = 0,
                chunks = {},
            }
            syncBuffers[senderFull] = buf
        end

        if not buf.chunks[idx] then
            buf.chunks[idx] = chunkData
            buf.received = buf.received + 1
        end

        if buf.received == buf.total then
            local selectionsMap = {}
            for i = 1, buf.total do
                ParseEncodedSelections(buf.chunks[i], selectionsMap)
            end
            syncBuffers[senderFull] = nil

            local rec = LockManager.SetMemberSelections(senderFull, selectionsMap, buf.selHash)
            if rec and not rec.hasAddon then
                rec.hasAddon = true
                LockManager.UpdateGroupLockState()
            end

            local computedHash = LockManager.ComputeSelectionsHash(selectionsMap)
            if rec and buf.selHash and computedHash ~= buf.selHash then
                rec.tampered = true
                rec.verified = false
                rec.tamperReason = "Selection hash mismatch during sync"
                LockManager.NotifyChanged("tamper_detected")
            end

            -- EVERY party/raid member independently challenges this peer (prevents leader/group collusion!)
            if rec then
                local target = rec.name
                local inRaid = IsInRaid and IsInRaid()
                local jitter = inRaid and (0.30 + (math.random(0, 320) / 100)) or (0.15 + (math.random(0, 60) / 100))
                if C_Timer and C_Timer.After then
                    C_Timer.After(jitter, function()
                        if IsInGroup and IsInGroup() and LockManager.GetMember(target) then
                            Comm.SendChallenge(target)
                        end
                    end)
                else
                    Comm.SendChallenge(target)
                end
            end
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- GEAR: Compact equipped gear snapshot for slot competition comparison
    -- -----------------------------------------------------------------------
    if msgType == "GEAR" then
        if not senderUnit then return end
        local body = parts[2] or ""
        local gearMap = {}
        if body ~= "" and body ~= "EMPTY" then
            for pair in string.gmatch(body, "([^,]+)") do
                local slotStr, itemStr = string.match(pair, "^(%d+):(%d+)$")
                local slotID = slotStr and tonumber(slotStr)
                local itemID = itemStr and tonumber(itemStr)
                if slotID and itemID then
                    gearMap[slotID] = { id = itemID, link = nil }
                end
            end
        end
        local rec = LockManager.SetMemberGear(senderFull, gearMap, senderUnit)
        if rec and not rec.hasAddon then
            rec.hasAddon = true
            LockManager.UpdateGroupLockState()
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- CHAL: Any peer sends nonce challenge -> target computes & replies PROOF to that challenger
    -- -----------------------------------------------------------------------
    if msgType == "CHAL" then
        local targetName, nonce = parts[2], parts[3]
        if targetName ~= selfFull then return end

        local selHash = LockManager.ComputeSelectionsHash()
        local guid = UnitGUID("player") or ""
        local proof, flags = Integrity.ComputeChallengeProof(nonce, selHash, guid)
        local version = Compat.GetAddOnMetadata(ADDON_NAME, "Version") or "1.0.0"

        Comm.SendDirect(table.concat({
            "PROOF",
            senderFull or "",
            nonce or "",
            proof or "",
            flags or "ERR",
            version,
        }, "|"))
        return
    end

    -- -----------------------------------------------------------------------
    -- PROOF: Challenger verifies peer's integrity proof against THIS client's unmodified digest
    -- -----------------------------------------------------------------------
    if msgType == "PROOF" then
        local challengerName, nonce, proof, flags, version = parts[2], parts[3], parts[4], parts[5], parts[6]
        if challengerName ~= selfFull then return end

        local rec = LockManager.GetMember(senderFull)
        if not rec then return end

        if rec.challengeNonce ~= nonce then
            return
        end
        rec.challengeNonce = nil
        rec.version = version or rec.version

        local myVersion = Compat.GetAddOnMetadata(ADDON_NAME, "Version") or (ns.Manifest and ns.Manifest.version) or "1.0.0"

        local ok, reason = Integrity.VerifyMemberProof(nonce, proof, flags, rec.selectionsHash, rec.guid)
        if ok then
            rec.verified = true
            rec.tampered = false
            rec.versionMismatch = false
            rec.tamperReason = nil
            if isLeader then
                Comm.SendLockState(rec.name, rec.locked)
            end
            LockManager.NotifyChanged("member_verified")
        elseif version and version ~= myVersion and flags == "OK" then
            -- Different official CurseForge release version (not necessarily malicious tampering)
            rec.verified = false
            rec.tampered = false
            rec.versionMismatch = true
            rec.tamperReason = "Version mismatch (v" .. tostring(version) .. " vs your v" .. tostring(myVersion) .. ")"
            LockManager.NotifyChanged("member_version_mismatch")

            Print("|cffffaa00VERSION MISMATCH:|r " .. rec.shortName .. " is running LootPact v" .. tostring(version)
                .. " (you have v" .. tostring(myVersion) .. "). Update via CurseForge so integrity checks match!")
        else
            rec.verified = false
            rec.tampered = true
            rec.versionMismatch = false
            rec.tamperReason = reason
            LockManager.NotifyChanged("tamper_detected")

            Print("|cffff3333TAMPER / BUILD MISMATCH DETECTED:|r " .. rec.shortName .. " failed LootPact integrity verification against YOUR client (" .. tostring(reason) .. ")!")

            -- Only party leader executes automated Kick/Party enforcement to avoid duplicate party chat spam
            if isLeader and not rec.tamperActionTaken then
                rec.tamperActionTaken = true
                local settings = LootPactDB and LootPactDB.settings or {}
                local action = settings.tamperAction or "PARTY_MSG"
                local template = settings.tamperMessage or "{player} failed LootPact integrity verification ({reason}) - addon code may be tampered with!"
                local msg = Comm.FormatActionMessage(template, {
                    player = rec.shortName,
                    reason = reason,
                    addon = "LootPact",
                })
                Comm.ExecuteEnforcementAction(action, msg, rec.name)
            end
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- LOCK: Leader notifies member of lock/unlock override & Need(Alt) policy
    -- -----------------------------------------------------------------------
    if msgType == "LOCK" then
        local targetName, lockedFlag, naFlag, naDecided = parts[2], parts[3], parts[4], parts[5]
        if targetName ~= selfFull then return end
        if senderUnit then
            local senderRec = LockManager.GetOrCreateMember(senderFull, senderUnit)
            if senderRec then
                senderRec.hasAddon = true
            end
        end
        local unlocked = (lockedFlag == "0")
        LockManager.SetLeaderUnlockOverride(unlocked)
        if naFlag ~= nil and naDecided == "1" then
            LockManager.SetNeedAltAllowed(naFlag == "1", true)
        end
        if unlocked then
            Print("Party leader unlocked your loot selections.")
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- REQ_CHG: Whole-party change request vote (received by EVERY member except requester)
    -- -----------------------------------------------------------------------
    if msgType == "REQ_CHG" then
        local reqID, encodedList = parts[2], parts[3]
        local changes = ParseChangeList(encodedList)
        if #changes == 0 then return end

        local req = LockManager.AddPendingChangeRequest(senderFull, reqID, changes)
        if req then
            Print("|cff33ff99Party Vote:|r " .. req.shortName .. " requests changing " .. tostring(#req.changes) .. " item selection(s).")
            if ns.ApprovalDialog and ns.ApprovalDialog.ShowRequest then
                ns.ApprovalDialog.ShowRequest(req)
            end

            -- Vote timeout fallback (30s) managed by designated broadcaster (works even if leader is the requester!)
            if C_Timer and C_Timer.After then
                C_Timer.After(VOTE_TIMEOUT_SECONDS, function()
                    local pending = LockManager.GetPendingRequest(reqID)
                    if pending and ShouldBroadcastChangeResult(pending) then
                        local yesCount, noCount = LockManager.GetChangeVoteTally(pending)
                        local approved = (yesCount > noCount and yesCount > 0)
                        Comm.FinalizeChangeRequest(reqID, approved, yesCount, noCount)
                    end
                end)
            end
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- VOTE_CHG: Individual party/raid member casts Approve/Deny vote on a change request
    -- -----------------------------------------------------------------------
    if msgType == "VOTE_CHG" then
        local reqID, voteFlag = parts[2], parts[3]
        local approved = (voteFlag == "1")
        local req, yesCount, noCount, _, outcome = LockManager.RecordChangeVote(reqID, senderFull, approved)
        if req and outcome then
            Comm.FinalizeChangeRequest(reqID, outcome == "approved", yesCount, noCount)
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- RES_CHG: Final group vote result for a change request
    -- -----------------------------------------------------------------------
    if msgType == "RES_CHG" then
        local targetName, reqID, approvedFlag, yesStr, noStr, encodedList = parts[2], parts[3], parts[4], parts[5], parts[6], parts[7]
        local approved = (approvedFlag == "1")
        local tallyText = "(" .. tostring(yesStr or "0") .. "-" .. tostring(noStr or "0") .. ")"
        local changes = ParseChangeList(encodedList)

        local hadPending = LockManager.GetPendingRequest(reqID) ~= nil
        LockManager.ResolvePendingRequest(reqID, approved)
        if ns.ApprovalDialog and ns.ApprovalDialog.OnChangeRequestResolved then
            ns.ApprovalDialog.OnChangeRequestResolved(reqID)
        end
        if not hadPending then
            return
        end

        if targetName == selfFull then
            if approved then
                LockManager.ApplyApprovedChanges(changes)
                Print("|cff55ff55Approved " .. tallyText .. ":|r Your loot selection change (" .. tostring(#changes) .. " item(s)) passed party vote.")
                Comm.SendHelloAndSync(true)
            else
                LockManager.ClearDraftChanges()
                Print("|cffff5555Denied " .. tallyText .. ":|r The party voted down your loot selection change request.")
            end
        else
            local shortTarget = Compat.GetShortName(targetName or "Member")
            local verb = approved and "|cff55ff55Approved|r" or "|cffff5555Denied|r"
            Print("Party vote " .. verb .. " " .. tallyText .. " for " .. shortTarget .. "'s selection change.")
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- VOTE_NA_START: Party filled up -> vote whether to allow Need (Alt)
    -- -----------------------------------------------------------------------
    if msgType == "VOTE_NA_START" then
        local voteID = parts[2]
        if not voteID or voteID == "" then return end

        local vote = LockManager.StartNeedAltVote(voteID)
        local pref = (LootPactDB and LootPactDB.settings and LootPactDB.settings.autoVoteNeedAlt) or "DISALLOW"
        if pref == "ALLOW" or pref == "DISALLOW" then
            local allow = (pref == "ALLOW")
            Print("|cffcc88ffParty Vote:|r Auto-voting " .. (allow and "|cff55ff55Allow|r" or "|cffffd100Disallow (Greed)|r") .. " on Need (Alt).")
            Comm.SendNeedAltVote(voteID, allow)
        else
            Print("|cffcc88ffParty Vote:|r Allow |cffcc88ffNeed (Alt)|r rolls for this run?")
            if ns.ApprovalDialog and ns.ApprovalDialog.ShowNeedAltVote then
                ns.ApprovalDialog.ShowNeedAltVote(vote)
            end
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- VOTE_NA: Party member casts vote on Need (Alt) policy
    -- -----------------------------------------------------------------------
    if msgType == "VOTE_NA" then
        local voteID, allowFlag = parts[2], parts[3]
        local allow = (allowFlag == "1")
        local vote, yesCount, noCount, _, outcome = LockManager.RecordNeedAltVote(voteID, senderFull, allow)
        if vote and isLeader and outcome then
            Comm.FinalizeNeedAltVote(voteID, outcome == "allowed", yesCount, noCount)
        end
        return
    end

    -- -----------------------------------------------------------------------
    -- RES_NA: Final party vote result for Need (Alt) policy
    -- -----------------------------------------------------------------------
    if msgType == "RES_NA" then
        local voteID, allowedFlag, yesStr, noStr = parts[2], parts[3], parts[4], parts[5]
        local allowed = (allowedFlag == "1")
        LockManager.FinishNeedAltVote(voteID, allowed)

        if ns.ApprovalDialog and ns.ApprovalDialog.OnNeedAltVoteResolved then
            ns.ApprovalDialog.OnNeedAltVoteResolved(voteID)
        end

        if allowed then
            Print("|cffcc88ffNeed (Alt) Vote Passed|r (" .. tostring(yesStr or "0") .. "-" .. tostring(noStr or "0") .. "): Need (Alt) selections will roll |cff55ff55Need|r.")
        else
            Print("|cffffd100Need (Alt) Vote Declined|r (" .. tostring(yesStr or "0") .. "-" .. tostring(noStr or "0") .. "): Need (Alt) selections will roll |cffffd100Greed|r.")
        end
        return
    end
end

-- ---------------------------------------------------------------------------
-- Announce Local Need Selections to Group Chat (for teammates without LootPact)
-- ---------------------------------------------------------------------------
local lastAnnounceTime = 0
local MAX_CHAT_LINE_LEN = 240

function Comm.GetDungeonNeedItems(dungeonID)
    local needIDs, altIDs = {}, {}
    local dungeon = ns.Data and ns.Data.GetDungeonByID and ns.Data.GetDungeonByID(dungeonID)
    if not dungeon or not dungeon.bosses then
        return needIDs, altIDs, nil
    end

    local seen = {}
    for b = 1, #dungeon.bosses do
        local items = ns.Data.GetBossItems(dungeon.id, b)
        for i = 1, #items do
            local itemID = items[i]
            if not seen[itemID] then
                seen[itemID] = true
                local choice = LockManager.GetSelection(itemID)
                if choice == LockManager.CHOICE_NEED then
                    needIDs[#needIDs + 1] = itemID
                elseif choice == LockManager.CHOICE_NEED_ALT then
                    altIDs[#altIDs + 1] = itemID
                end
            end
        end
    end

    return needIDs, altIDs, dungeon
end

local function BuildItemLinkLines(firstPrefix, contPrefix, itemIDs, finalSuffix)
    local lines = {}
    local current = firstPrefix
    local hasItemsInCurrent = false
    local suffix = finalSuffix or ""

    for i = 1, #itemIDs do
        local itemID = itemIDs[i]
        local name, link = Compat.GetItemInfo(itemID)
        local token = link or name or ("Item #" .. tostring(itemID))
        local sep = hasItemsInCurrent and ", " or ""
        local reserve = (i == #itemIDs) and #suffix or 0

        if hasItemsInCurrent and (#current + #sep + #token + reserve) > MAX_CHAT_LINE_LEN then
            lines[#lines + 1] = current
            current = contPrefix .. token
            hasItemsInCurrent = true
        else
            current = current .. sep .. token
            hasItemsInCurrent = true
        end
    end

    if hasItemsInCurrent then
        if suffix ~= "" and (#current + #suffix) <= MAX_CHAT_LINE_LEN then
            current = current .. suffix
        end
        lines[#lines + 1] = current
    end
    return lines
end

function Comm.AnnounceNeedsForDungeon(dungeonID)
    local now = GetTime and GetTime() or 0
    if (now - lastAnnounceTime) < 2.0 then
        Print("Please wait a moment before announcing again.")
        return false
    end

    -- Resolve target dungeon/raid: explicit ID -> current instance -> currently selected in UI
    local targetID = dungeonID
    if not targetID and GetInstanceInfo and ns.Data then
        local instName, instType, _, _, _, _, _, instID = GetInstanceInfo()
        if (instType == "party" or instType == "raid") then
            local found = (instID and ns.Data.FindDungeonByInstanceID and ns.Data.FindDungeonByInstanceID(instID))
                or (instName and ns.Data.FindDungeonByInstanceName and ns.Data.FindDungeonByInstanceName(instName))
            if found then targetID = found.id end
        end
    end
    if not targetID and ns.MainFrame and ns.MainFrame.GetSelectedDungeonID then
        targetID = ns.MainFrame.GetSelectedDungeonID()
    end

    local needIDs, altIDs, dungeon = Comm.GetDungeonNeedItems(targetID)
    if not dungeon then
        Print("Select a dungeon or raid first (or enter one) to announce your Needs.")
        return false
    end

    lastAnnounceTime = now

    local includeAlt = (#altIDs > 0) and LockManager.IsNeedAltAllowed()
    local channel = Compat.GetGroupChatChannel() or "SAY"

    local toCache = {}
    for i = 1, #needIDs do
        local _, link = Compat.GetItemInfo(needIDs[i])
        if not link then toCache[#toCache + 1] = needIDs[i] end
    end
    if includeAlt then
        for i = 1, #altIDs do
            local _, link = Compat.GetItemInfo(altIDs[i])
            if not link then toCache[#toCache + 1] = altIDs[i] end
        end
    end

    local dispatched = false
    local function DispatchLines()
        if dispatched then return end
        dispatched = true

        local settings = LootPactDB and LootPactDB.settings or {}
        local needsTpl = settings.announceNeedsMessage or "[LootPact] {dungeon} Needs: {items}"
        local noNeedsTpl = settings.announceNoNeedsMessage or "[LootPact] {dungeon} - Not Needing on any boss drops (Greed/Pass only)."

        local lines = {}
        if #needIDs == 0 and not includeAlt then
            lines[1] = Comm.FormatActionMessage(noNeedsTpl, {
                dungeon = dungeon.name,
                items = "None",
            })
        else
            if #needIDs > 0 then
                -- Split user's customizable template around {items} while preserving 240-byte chunking
                local expanded = Comm.FormatActionMessage(needsTpl, { dungeon = dungeon.name })
                local sPos, ePos = string.find(expanded, "{items}", 1, true)
                local firstPrefix, finalSuffix
                if sPos then
                    firstPrefix = string.sub(expanded, 1, sPos - 1)
                    finalSuffix = string.sub(expanded, ePos + 1)
                else
                    firstPrefix = expanded .. " "
                    finalSuffix = ""
                end

                local needLines = BuildItemLinkLines(
                    firstPrefix,
                    "[LootPact] Needs (cont.): ",
                    needIDs,
                    finalSuffix
                )
                for i = 1, #needLines do lines[#lines + 1] = needLines[i] end
            end
            if includeAlt then
                local altLines = BuildItemLinkLines(
                    "[LootPact] " .. dungeon.name .. " Need (Alt): ",
                    "[LootPact] Need (Alt) (cont.): ",
                    altIDs,
                    ""
                )
                for i = 1, #altLines do lines[#lines + 1] = altLines[i] end
            end
        end

        for i = 1, #lines do
            pcall(SendChatMessage, lines[i], channel)
        end
    end

    -- Sending to /say requires the original hardware click/Enter event (must run synchronously!)
    if #toCache == 0 or channel == "SAY" then
        DispatchLines()
    else
        local remaining = #toCache
        for i = 1, #toCache do
            Compat.ContinueOnItemLoad(toCache[i], function()
                remaining = remaining - 1
                if remaining <= 0 then
                    DispatchLines()
                end
            end)
        end
        if C_Timer and C_Timer.After then
            C_Timer.After(0.75, DispatchLines)
        else
            DispatchLines()
        end
    end

    return true
end

-- Register addon message prefix on init
function Comm.Initialize()
    Compat.RegisterAddonMessagePrefix(Comm.PREFIX)
end

-- Seal & Integrity probe
Integrity.SealHandler("SendMessage", Comm.SendDirect)
Integrity.RegisterProbe("Comm", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:Comm
end)
