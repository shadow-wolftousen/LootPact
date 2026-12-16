-- LockManager.lua
-- Manages local loot preferences (Need / Need (Alt) / Greed / Pass, default Greed),
-- party lock state (Requirement 5b), leader/party member selection storage
-- (Requirement 5a), whole-party change-request voting, and the full-party
-- Need (Alt) policy vote.

local _, ns = ...
local Compat = ns.Compat
local Hash = ns.Hash
local Integrity = ns.Integrity

local LockManager = {}
ns.LockManager = LockManager

-- Roll choice constants (0..3 match WoW's RollOnLoot rollType; 4 = Need Alt)
LockManager.CHOICE_PASS       = 0
LockManager.CHOICE_NEED       = 1
LockManager.CHOICE_GREED      = 2 -- Default
LockManager.CHOICE_DISENCHANT = 3
LockManager.CHOICE_NEED_ALT   = 4

LockManager.CHOICE_NAMES = {
    [0] = "Pass",
    [1] = "Need",
    [2] = "Greed",
    [3] = "Disenchant",
    [4] = "Need (Alt)",
}

LockManager.CHOICE_CODES = {
    [0] = "P",
    [1] = "N",
    [2] = "G",
    [4] = "A",
}

LockManager.CODE_TO_CHOICE = {
    P = 0,
    N = 1,
    G = 2,
    A = 4,
}

-- Local state
LockManager.isLocked = false
LockManager.lockedByLeader = nil
LockManager.leaderUnlockedSelf = false
LockManager.draftChanges = {}       -- [itemID] = proposedChoice (when locked)
LockManager.awaitingApproval = false

-- Party Need (Alt) policy state
LockManager.needAltAllowed = false          -- false -> Need (Alt) rolls Greed
LockManager.needAltVoteDecided = false      -- true once a party vote has concluded
LockManager.needAltVoteTriggered = false    -- true once auto-vote triggered for this full party
LockManager.activeNeedAltVote = nil         -- { id, votes = { [fullName] = true|false }, eligible = { [fullName] = true }, totalEligible, startedAt, myVote }

-- Party member records & pending change-request votes (tracked on all party members!)
LockManager.partyMembers = {}       -- [fullName] = memberRecord
LockManager.pendingRequests = {}    -- array of { id, playerName, shortName, changes, votes, eligible, totalEligible, myVote, timestamp }

local listeners = {}
local nextRequestSeq = 1

function LockManager.RegisterListener(callback)
    if type(callback) == "function" then
        listeners[#listeners + 1] = callback
    end
end

function LockManager.NotifyChanged(reason)
    for i = 1, #listeners do
        pcall(listeners[i], reason)
    end
end

-- Ensure character saved selections table exists
local function GetSelectionsTable()
    if not LootPactCharDB then
        LootPactCharDB = {}
    end
    if not LootPactCharDB.selections then
        LootPactCharDB.selections = {}
    end
    return LootPactCharDB.selections
end

-- Get stored choice for an item (default = Greed = 2)
function LockManager.GetSelection(itemID)
    if not itemID then return LockManager.CHOICE_GREED end
    local tbl = GetSelectionsTable()
    local val = tbl[itemID]
    if val == nil then
        return LockManager.CHOICE_GREED
    end
    return val
end

-- Resolve a stored preference to the actual WoW roll type (0=Pass, 1=Need, 2=Greed)
-- taking into account whether Need (Alt) is currently allowed by the party.
function LockManager.ResolveEffectiveRollChoice(choice)
    if choice == LockManager.CHOICE_NEED_ALT then
        if LockManager.IsNeedAltAllowed() then
            return LockManager.CHOICE_NEED
        else
            return LockManager.CHOICE_GREED
        end
    end
    if choice == nil then
        return LockManager.CHOICE_GREED
    end
    return choice
end

function LockManager.IsNeedAltAllowed()
    return LockManager.needAltAllowed == true
end

function LockManager.SetNeedAltAllowed(allowed, decided)
    LockManager.needAltAllowed = (allowed == true)
    if decided ~= nil then
        LockManager.needAltVoteDecided = (decided == true)
    end
    LockManager.NotifyChanged("need_alt_policy")
end

-- Get displayed choice in UI (shows draft choice if user is drafting changes while locked)
function LockManager.GetDisplaySelection(itemID)
    if LockManager.draftChanges[itemID] ~= nil then
        return LockManager.draftChanges[itemID], true
    end
    return LockManager.GetSelection(itemID), false
end

local function IsNonDefaultChoice(choice)
    return choice == LockManager.CHOICE_NEED
        or choice == LockManager.CHOICE_PASS
        or choice == LockManager.CHOICE_NEED_ALT
end

-- Compute deterministic SHA-256 over local non-default selections
function LockManager.ComputeSelectionsHash(selectionsTbl)
    local tbl = selectionsTbl or GetSelectionsTable()
    local canonical = {}
    for itemID, choice in pairs(tbl) do
        if type(itemID) == "number" and IsNonDefaultChoice(choice) then
            canonical[itemID] = choice
        end
    end
    return Hash.ShortDigest(Hash.CanonicalSerialize(canonical))
end

-- Return non-default selections as an array of { itemID, choice } sorted by itemID
function LockManager.GetNonDefaultSelections()
    local tbl = GetSelectionsTable()
    local list = {}
    for itemID, choice in pairs(tbl) do
        if type(itemID) == "number" and IsNonDefaultChoice(choice) then
            list[#list + 1] = { itemID = itemID, choice = choice }
        end
    end
    table.sort(list, function(a, b) return a.itemID < b.itemID end)
    return list
end

-- Validate all local Need / Need(Alt) selections against current eligibility
function LockManager.SanitizeIneligibleNeeds()
    if not ns.Eligibility then return 0 end
    local tbl = GetSelectionsTable()
    local fixed = 0
    for itemID, choice in pairs(tbl) do
        if choice == LockManager.CHOICE_NEED then
            local canNeed = ns.Eligibility.CanNeed(itemID)
            if not canNeed then
                tbl[itemID] = nil -- Revert to default Greed
                fixed = fixed + 1
            end
        elseif choice == LockManager.CHOICE_NEED_ALT and ns.Eligibility.CanNeedAlt then
            local canAlt = ns.Eligibility.CanNeedAlt(itemID)
            if not canAlt then
                tbl[itemID] = nil
                fixed = fixed + 1
            end
        end
    end
    if fixed > 0 then
        LockManager.NotifyChanged("sanitized")
    end
    return fixed
end

-- Set selection for an item (respects eligibility & party lock!)
-- Returns: success (boolean), status ("saved" | "drafted" | "ineligible"), detail (string|nil)
function LockManager.SetSelection(itemID, choice)
    if not itemID then return false, "invalid", "Invalid item" end
    if choice ~= LockManager.CHOICE_PASS
        and choice ~= LockManager.CHOICE_NEED
        and choice ~= LockManager.CHOICE_GREED
        and choice ~= LockManager.CHOICE_NEED_ALT then
        return false, "invalid", "Invalid roll choice"
    end

    -- Enforce eligibility rules
    if choice == LockManager.CHOICE_NEED and ns.Eligibility then
        local canNeed, reason = ns.Eligibility.CanNeed(itemID)
        if not canNeed then
            return false, "ineligible", reason or "You cannot use this item"
        end
    elseif choice == LockManager.CHOICE_NEED_ALT and ns.Eligibility and ns.Eligibility.CanNeedAlt then
        local canAlt, reason = ns.Eligibility.CanNeedAlt(itemID)
        if not canAlt then
            return false, "ineligible", reason or "You cannot Need (Alt) on this item"
        end
    end

    -- If locked in party, store in draftChanges for whole-party vote approval (Requirement 5b)
    if LockManager.IsLocked() then
        local current = LockManager.GetSelection(itemID)
        if choice == current then
            LockManager.draftChanges[itemID] = nil
        else
            LockManager.draftChanges[itemID] = choice
        end
        LockManager.NotifyChanged("draft")
        return true, "drafted", nil
    end

    -- Unlocked: apply directly
    local tbl = GetSelectionsTable()
    if choice == LockManager.CHOICE_GREED then
        tbl[itemID] = nil -- Greed is default
    else
        tbl[itemID] = choice
    end

    LockManager.NotifyChanged("selection")
    return true, "saved", nil
end

-- Apply party-approved changes to local selections while staying locked
function LockManager.ApplyApprovedChanges(changes)
    if not changes then return end
    local tbl = GetSelectionsTable()
    for i = 1, #changes do
        local ch = changes[i]
        if ch.itemID then
            local choice = ch.newChoice
            if choice == LockManager.CHOICE_NEED and ns.Eligibility and not ns.Eligibility.CanNeed(ch.itemID) then
                choice = LockManager.CHOICE_GREED
            elseif choice == LockManager.CHOICE_NEED_ALT and ns.Eligibility and ns.Eligibility.CanNeedAlt and not ns.Eligibility.CanNeedAlt(ch.itemID) then
                choice = LockManager.CHOICE_GREED
            end
            if choice == LockManager.CHOICE_GREED then
                tbl[ch.itemID] = nil
            elseif IsNonDefaultChoice(choice) then
                tbl[ch.itemID] = choice
            end
            LockManager.draftChanges[ch.itemID] = nil
        end
    end
    LockManager.awaitingApproval = false
    LockManager.NotifyChanged("approved")
end

function LockManager.ClearDraftChanges()
    wipe(LockManager.draftChanges)
    LockManager.awaitingApproval = false
    LockManager.NotifyChanged("draft_cleared")
end

function LockManager.HasDraftChanges()
    return next(LockManager.draftChanges) ~= nil
end

function LockManager.GetDraftChangesList()
    local list = {}
    for itemID, newChoice in pairs(LockManager.draftChanges) do
        list[#list + 1] = {
            itemID = itemID,
            oldChoice = LockManager.GetSelection(itemID),
            newChoice = newChoice,
        }
    end
    table.sort(list, function(a, b) return a.itemID < b.itemID end)
    return list
end

function LockManager.HasOtherAddonUsers()
    if not IsInGroup or not IsInGroup() then
        return false
    end
    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and (not UnitIsUnit or not UnitIsUnit(unit, "player")) then
            local fullName = Compat.GetUnitFullName(unit)
            local unitGUID = UnitGUID and UnitGUID(unit) or nil
            local rec = fullName and LockManager.partyMembers[fullName] or nil
            if not rec and unitGUID then
                for _, candidate in pairs(LockManager.partyMembers) do
                    if candidate.guid and candidate.guid == unitGUID then
                        rec = candidate
                        break
                    end
                end
            end
            if rec and not Compat.IsSelf(rec.name, rec.guid) and (rec.hasAddon or rec.synced or rec.verified) then
                return true
            end
        end
    end
    return false
end

function LockManager.IsLocked()
    if not IsInGroup or not IsInGroup() then
        return false
    end
    if UnitIsGroupLeader and UnitIsGroupLeader("player") then
        return false
    end
    if LockManager.leaderUnlockedSelf then
        return false
    end
    if not LockManager.HasOtherAddonUsers() then
        return false
    end
    return true
end

function LockManager.GetPartyLeaderName()
    if not IsInGroup or not IsInGroup() then return nil end
    if UnitIsGroupLeader and UnitIsGroupLeader("player") then
        return Compat.GetUnitFullName("player")
    end
    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and UnitIsGroupLeader(unit) then
            return Compat.GetUnitFullName(unit)
        end
    end
    return nil
end

-- Return a set of all current group members' normalized full names (optionally excluding one)
function LockManager.GetCurrentGroupVoterSet(excludeFullName)
    local voters = {}
    local count = 0
    local excluded = excludeFullName and Compat.NormalizePlayerName(excludeFullName) or nil

    local selfFull = Compat.GetUnitFullName("player")
    if selfFull and selfFull ~= excluded then
        voters[selfFull] = true
        count = count + 1
    end

    if IsInGroup and IsInGroup() then
        local num = GetNumGroupMembers and GetNumGroupMembers() or 0
        local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
        for i = 1, num do
            local unit = prefix .. i
            if UnitExists(unit) then
                local full = Compat.GetUnitFullName(unit)
                if full and full ~= excluded and not voters[full] then
                    voters[full] = true
                    count = count + 1
                end
            end
        end
    end

    return voters, count
end

function LockManager.UpdateGroupLockState()
    local inGroup = IsInGroup and IsInGroup()
    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")

    if not inGroup then
        LockManager.isLocked = false
        LockManager.lockedByLeader = nil
        LockManager.leaderUnlockedSelf = false
        LockManager.needAltAllowed = false
        LockManager.needAltVoteDecided = false
        LockManager.needAltVoteTriggered = false
        LockManager.activeNeedAltVote = nil
        wipe(LockManager.draftChanges)
        LockManager.awaitingApproval = false
        wipe(LockManager.partyMembers)
        wipe(LockManager.pendingRequests)
    elseif isLeader then
        LockManager.isLocked = false
        LockManager.lockedByLeader = nil
        LockManager.leaderUnlockedSelf = false
        wipe(LockManager.draftChanges)
        LockManager.awaitingApproval = false
    else
        local leader = LockManager.GetPartyLeaderName()
        if leader ~= LockManager.lockedByLeader then
            LockManager.leaderUnlockedSelf = false
        end
        LockManager.lockedByLeader = leader
        LockManager.isLocked = LockManager.IsLocked()
        if not LockManager.isLocked then
            wipe(LockManager.draftChanges)
            LockManager.awaitingApproval = false
        end
    end

    LockManager.NotifyChanged("lock_state")
end

function LockManager.SetLeaderUnlockOverride(unlocked)
    LockManager.leaderUnlockedSelf = (unlocked == true)
    LockManager.isLocked = LockManager.IsLocked()
    if unlocked then
        wipe(LockManager.draftChanges)
        LockManager.awaitingApproval = false
    end
    LockManager.NotifyChanged("lock_override")
end

-- ---------------------------------------------------------------------------
-- Party Member Tracking (Requirement 5a)
-- ---------------------------------------------------------------------------
function LockManager.GetOrCreateMember(fullName, unit)
    if unit and UnitIsUnit and UnitIsUnit(unit, "player") then
        return nil
    end
    local unitGUID = unit and UnitGUID(unit) or nil
    if Compat.IsSelf(fullName, unitGUID) then
        return nil
    end
    local normalized = Compat.NormalizePlayerName(fullName)
    if not normalized then return nil end
    local rec = LockManager.partyMembers[normalized]
    if not rec then
        local classFile = unit and select(2, UnitClass(unit)) or nil
        local guid = unitGUID
        rec = {
            name = normalized,
            shortName = Compat.GetShortName(normalized),
            guid = guid,
            classFile = classFile,
            joinedAt = GetTime and GetTime() or 0,
            hasAddon = false,
            synced = false,
            verified = false,
            tampered = false,
            tamperReason = nil,
            version = nil,
            selections = {},
            selectionsHash = nil,
            equippedGear = {},
            gearSynced = false,
            locked = true,
            challengeNonce = nil,
            handshakeActionTaken = false,
            tamperActionTaken = false,
        }
        LockManager.partyMembers[normalized] = rec
    else
        if unit then
            rec.guid = rec.guid or UnitGUID(unit)
            rec.classFile = rec.classFile or select(2, UnitClass(unit))
        end
    end
    return rec
end

function LockManager.GetMember(name)
    if not name then return nil end
    local normalized = Compat.NormalizePlayerName(name)
    if LockManager.partyMembers[normalized] then
        return LockManager.partyMembers[normalized]
    end
    local short = Compat.GetShortName(name)
    for _, rec in pairs(LockManager.partyMembers) do
        if rec.shortName == short then
            return rec
        end
    end
    return nil
end

function LockManager.GetMemberSelection(name, itemID)
    local rec = LockManager.GetMember(name)
    if not rec or not rec.selections then
        return LockManager.CHOICE_GREED
    end
    local val = rec.selections[itemID]
    if val == nil then
        return LockManager.CHOICE_GREED
    end
    return val
end

function LockManager.SetMemberSelections(fullName, selectionsMap, reportedHash)
    local rec = LockManager.GetOrCreateMember(fullName)
    if not rec then return nil end
    rec.selections = selectionsMap or {}
    rec.selectionsHash = reportedHash or LockManager.ComputeSelectionsHash(rec.selections)
    rec.synced = true
    LockManager.NotifyChanged("member_synced")
    return rec
end

function LockManager.SetMemberGear(fullName, gearMap, unit)
    local rec = LockManager.GetOrCreateMember(fullName, unit)
    if not rec then return nil end
    rec.equippedGear = rec.equippedGear or {}
    if gearMap then
        wipe(rec.equippedGear)
        for slotID, entry in pairs(gearMap) do
            if type(entry) == "table" then
                rec.equippedGear[slotID] = { id = entry.id, link = entry.link }
            elseif type(entry) == "number" then
                rec.equippedGear[slotID] = { id = entry, link = nil }
            end
        end
    end
    rec.gearSynced = true
    LockManager.NotifyChanged("member_gear")
    return rec
end

-- Return a member's currently equipped item(s) matching the slot(s) of itemID.
-- Returns: equippedList ({ { slotID, slotName, itemID, itemLink }, ... }), gearSynced, slotLabel
function LockManager.GetMemberEquippedForItem(memberNameOrRec, itemID)
    local rec = type(memberNameOrRec) == "table" and memberNameOrRec or LockManager.GetMember(memberNameOrRec)
    local slots, _, slotLabel = Compat.GetSlotsForItem(itemID)
    if not slots or #slots == 0 then
        return nil, rec and rec.gearSynced == true or false, nil
    end

    local equipped = {}
    local gear = rec and rec.equippedGear or nil
    for i = 1, #slots do
        local slotID = slots[i]
        local entry = gear and gear[slotID] or nil
        equipped[#equipped + 1] = {
            slotID = slotID,
            slotName = Compat.SLOT_NAMES[slotID] or ("Slot " .. tostring(slotID)),
            itemID = entry and entry.id or nil,
            itemLink = entry and entry.link or nil,
        }
    end
    return equipped, rec and rec.gearSynced == true or false, slotLabel
end

-- Return sorted list of competing party/raid members who also chose Need or Need (Alt) on itemID
function LockManager.GetCompetitorsForItem(itemID)
    local competitors = {}
    if not itemID then return competitors end
    for _, rec in pairs(LockManager.partyMembers) do
        if rec and not Compat.IsSelf(rec.name, rec.guid) and rec.selections then
            local ch = rec.selections[itemID]
            if ch == LockManager.CHOICE_NEED or ch == LockManager.CHOICE_NEED_ALT then
                local equipped, gearSynced, slotLabel = LockManager.GetMemberEquippedForItem(rec, itemID)
                competitors[#competitors + 1] = {
                    rec = rec,
                    choice = ch,
                    equipped = equipped,
                    gearSynced = gearSynced,
                    slotLabel = slotLabel,
                }
            end
        end
    end
    table.sort(competitors, function(a, b)
        if a.choice ~= b.choice then
            return a.choice < b.choice -- Need (1) before Need Alt (4)
        end
        return (a.rec.shortName or "") < (b.rec.shortName or "")
    end)
    return competitors
end

-- Return sorted list of your Need & Need (Alt) items for a specific dungeon/raid
function LockManager.GetMyNeedsForDungeon(dungeonID)
    local list = {}
    if not dungeonID or not ns.Data or not ns.Data.GetDungeonByID then
        return list
    end
    local dungeon = ns.Data.GetDungeonByID(dungeonID)
    if not dungeon or not dungeon.bosses then
        return list
    end
    local seen = {}
    for b = 1, #dungeon.bosses do
        local boss = dungeon.bosses[b]
        local items = ns.Data.GetBossItems(dungeon.id, b)
        for i = 1, #items do
            local itemID = items[i]
            if not seen[itemID] then
                seen[itemID] = true
                local choice = LockManager.GetSelection(itemID)
                if choice == LockManager.CHOICE_NEED or choice == LockManager.CHOICE_NEED_ALT then
                    list[#list + 1] = {
                        itemID = itemID,
                        choice = choice,
                        bossName = boss.name,
                        bossIndex = b,
                    }
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.bossIndex ~= b.bossIndex then return a.bossIndex < b.bossIndex end
        if a.choice ~= b.choice then return a.choice < b.choice end
        return a.itemID < b.itemID
    end)
    return list
end

-- Narrow a member's reported non-default selections to a specific dungeon/raid (or all if dungeonID is nil)
function LockManager.GetMemberSelectionsForDungeon(rec, dungeonID)
    local items = {}
    if not rec or not rec.selections then
        return items
    end
    local itemSet = (dungeonID and ns.Data and ns.Data.GetDungeonItemSet) and ns.Data.GetDungeonItemSet(dungeonID) or nil
    for itemID, choice in pairs(rec.selections) do
        if not itemSet or itemSet[itemID] then
            local meta = itemSet and itemSet[itemID] or nil
            items[#items + 1] = {
                itemID = itemID,
                choice = choice,
                bossName = meta and meta.bossName or nil,
                bossIndex = meta and meta.bossIndex or 999,
            }
        end
    end
    table.sort(items, function(a, b)
        if a.choice ~= b.choice then return a.choice < b.choice end
        if a.bossIndex ~= b.bossIndex then return a.bossIndex < b.bossIndex end
        return a.itemID < b.itemID
    end)
    return items
end

function LockManager.CountMemberSelectionsForDungeon(rec, dungeonID)
    local needCnt, altCnt, passCnt = 0, 0, 0
    if not rec or not rec.selections then
        return 0, 0, 0
    end
    local itemSet = (dungeonID and ns.Data and ns.Data.GetDungeonItemSet) and ns.Data.GetDungeonItemSet(dungeonID) or nil
    for itemID, ch in pairs(rec.selections) do
        if not itemSet or itemSet[itemID] then
            if ch == LockManager.CHOICE_NEED then needCnt = needCnt + 1
            elseif ch == LockManager.CHOICE_NEED_ALT then altCnt = altCnt + 1
            elseif ch == LockManager.CHOICE_PASS then passCnt = passCnt + 1 end
        end
    end
    return needCnt, altCnt, passCnt
end

-- Prune players who left the party; returns list of newly joined member records
function LockManager.SyncRosterFromGroup()
    local present = {}
    local newlyJoined = {}

    if not IsInGroup or not IsInGroup() then
        wipe(LockManager.partyMembers)
        wipe(LockManager.pendingRequests)
        LockManager.activeNeedAltVote = nil
        LockManager.NotifyChanged("roster")
        return newlyJoined
    end

    local selfFull = Compat.GetUnitFullName("player")
    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    local unknownText = _G.UNKNOWNOBJECT or "Unknown"
    local hasPendingUnknown = false

    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and (not UnitIsUnit or not UnitIsUnit(unit, "player")) then
            local rawName = UnitName(unit)
            if not rawName or rawName == "" or rawName == unknownText or rawName == "Unknown" then
                hasPendingUnknown = true
            else
                local fullName = Compat.GetUnitFullName(unit)
                if fullName and not Compat.IsSelf(fullName, UnitGUID(unit)) then
                    present[fullName] = true
                    if not LockManager.partyMembers[fullName] then
                        local rec = LockManager.GetOrCreateMember(fullName, unit)
                        if rec then
                            newlyJoined[#newlyJoined + 1] = rec
                        end
                    else
                        LockManager.GetOrCreateMember(fullName, unit)
                    end
                end
            end
        end
    end

    -- Remove members who left (skip pruning while a zoning teammate temporarily shows as Unknown)
    if not hasPendingUnknown then
        for fullName in pairs(LockManager.partyMembers) do
            if not present[fullName] then
                LockManager.partyMembers[fullName] = nil
                for idx = #LockManager.pendingRequests, 1, -1 do
                    if LockManager.pendingRequests[idx].playerName == fullName then
                        table.remove(LockManager.pendingRequests, idx)
                    end
                end
            end
        end
    end

    LockManager.isLocked = LockManager.IsLocked()
    if not LockManager.isLocked then
        wipe(LockManager.draftChanges)
        LockManager.awaitingApproval = false
    end

    LockManager.NotifyChanged("roster")
    return newlyJoined
end

-- ---------------------------------------------------------------------------
-- Whole-Party Change Request Voting (Everyone Except Requester)
-- ---------------------------------------------------------------------------
function LockManager.AddPendingChangeRequest(playerName, reqID, changes)
    local normalized = Compat.NormalizePlayerName(playerName)
    if not normalized or not changes or #changes == 0 then return nil end

    for i = #LockManager.pendingRequests, 1, -1 do
        local r = LockManager.pendingRequests[i]
        if r.playerName == normalized and r.id == reqID then
            table.remove(LockManager.pendingRequests, i)
        end
    end

    local rec = LockManager.GetMember(normalized)
    local enriched = {}
    for i = 1, #changes do
        local ch = changes[i]
        local oldChoice = ch.oldChoice
        if oldChoice == nil then
            oldChoice = LockManager.GetMemberSelection(normalized, ch.itemID)
        end
        enriched[#enriched + 1] = {
            itemID = ch.itemID,
            oldChoice = oldChoice,
            newChoice = ch.newChoice,
        }
    end

    -- Eligible voters = entire party EXCEPT the requester
    local eligible, totalEligible = LockManager.GetCurrentGroupVoterSet(normalized)

    local request = {
        id = reqID or ("req_" .. tostring(nextRequestSeq)),
        playerName = normalized,
        shortName = (rec and rec.shortName) or Compat.GetShortName(normalized),
        changes = enriched,
        votes = {},
        eligible = eligible,
        totalEligible = totalEligible,
        myVote = nil,
        timestamp = GetTime and GetTime() or 0,
    }
    nextRequestSeq = nextRequestSeq + 1
    LockManager.pendingRequests[#LockManager.pendingRequests + 1] = request
    LockManager.NotifyChanged("pending_request")
    return request
end

function LockManager.GetPendingRequest(reqID)
    for i = 1, #LockManager.pendingRequests do
        if LockManager.pendingRequests[i].id == reqID then
            return LockManager.pendingRequests[i], i
        end
    end
    return nil, nil
end

-- Record a party member's vote (yes=true / no=false) on a pending change request.
-- Returns: req, yesCount, noCount, totalEligible, outcome ("approved"|"denied"|nil)
function LockManager.RecordChangeVote(reqID, voterFullName, approved)
    local req = LockManager.GetPendingRequest(reqID)
    if not req then return nil end

    local voter = Compat.NormalizePlayerName(voterFullName)
    if not voter or voter == req.playerName then
        return req -- Requester cannot vote on their own change
    end

    req.votes[voter] = (approved == true)
    if voter == Compat.GetUnitFullName("player") then
        req.myVote = (approved == true)
    end

    -- Re-evaluate against current group members (excluding requester)
    local eligible, totalEligible = LockManager.GetCurrentGroupVoterSet(req.playerName)
    req.eligible = eligible
    req.totalEligible = totalEligible

    local yesCount, noCount = 0, 0
    for name in pairs(eligible) do
        local v = req.votes[name]
        if v == true then
            yesCount = yesCount + 1
        elseif v == false then
            noCount = noCount + 1
        end
    end

    -- Majority (> 50%) required to approve; if majority is no longer mathematically possible, deny
    local needed = math.floor(totalEligible / 2) + 1
    local maxPossibleYes = totalEligible - noCount
    local outcome = nil
    if totalEligible > 0 then
        if yesCount >= needed then
            outcome = "approved"
        elseif maxPossibleYes < needed then
            outcome = "denied"
        end
    end

    LockManager.NotifyChanged("change_vote")
    return req, yesCount, noCount, totalEligible, outcome
end

function LockManager.GetChangeVoteTally(req)
    if not req then return 0, 0, 0 end
    local yesCount, noCount = 0, 0
    local total = req.totalEligible or 0
    for name in pairs(req.eligible or {}) do
        local v = req.votes and req.votes[name]
        if v == true then yesCount = yesCount + 1
        elseif v == false then noCount = noCount + 1 end
    end
    return yesCount, noCount, total
end

function LockManager.ResolvePendingRequest(reqID, approved)
    local req, foundIdx = LockManager.GetPendingRequest(reqID)
    if not req then return nil end

    table.remove(LockManager.pendingRequests, foundIdx)

    if approved then
        local rec = LockManager.GetMember(req.playerName)
        if rec then
            rec.selections = rec.selections or {}
            for i = 1, #req.changes do
                local ch = req.changes[i]
                if ch.newChoice == LockManager.CHOICE_GREED then
                    rec.selections[ch.itemID] = nil
                else
                    rec.selections[ch.itemID] = ch.newChoice
                end
            end
            rec.selectionsHash = LockManager.ComputeSelectionsHash(rec.selections)
        end
    end

    LockManager.NotifyChanged("request_resolved")
    return req
end

-- ---------------------------------------------------------------------------
-- Full-Party Need (Alt) Policy Vote
-- ---------------------------------------------------------------------------
function LockManager.StartNeedAltVote(voteID)
    local eligible, totalEligible = LockManager.GetCurrentGroupVoterSet(nil)
    LockManager.activeNeedAltVote = {
        id = voteID,
        votes = {},
        eligible = eligible,
        totalEligible = totalEligible,
        myVote = nil,
        startedAt = GetTime and GetTime() or 0,
    }
    LockManager.needAltVoteTriggered = true
    LockManager.NotifyChanged("need_alt_vote_started")
    return LockManager.activeNeedAltVote
end

function LockManager.RecordNeedAltVote(voteID, voterFullName, allow)
    local vote = LockManager.activeNeedAltVote
    if not vote or vote.id ~= voteID then return nil end

    local voter = Compat.NormalizePlayerName(voterFullName)
    if not voter then return vote end

    vote.votes[voter] = (allow == true)
    if voter == Compat.GetUnitFullName("player") then
        vote.myVote = (allow == true)
    end

    local eligible, totalEligible = LockManager.GetCurrentGroupVoterSet(nil)
    vote.eligible = eligible
    vote.totalEligible = totalEligible

    local yesCount, noCount = 0, 0
    for name in pairs(eligible) do
        local v = vote.votes[name]
        if v == true then yesCount = yesCount + 1
        elseif v == false then noCount = noCount + 1 end
    end

    local needed = math.floor(totalEligible / 2) + 1
    local maxPossibleYes = totalEligible - noCount
    local outcome = nil
    if totalEligible > 0 then
        if yesCount >= needed then
            outcome = "allowed"
        elseif maxPossibleYes < needed then
            outcome = "disallowed"
        end
    end

    LockManager.NotifyChanged("need_alt_vote_updated")
    return vote, yesCount, noCount, totalEligible, outcome
end

function LockManager.GetNeedAltVoteTally()
    local vote = LockManager.activeNeedAltVote
    if not vote then return 0, 0, 0 end
    local yesCount, noCount = 0, 0
    for name in pairs(vote.eligible or {}) do
        local v = vote.votes and vote.votes[name]
        if v == true then yesCount = yesCount + 1
        elseif v == false then noCount = noCount + 1 end
    end
    return yesCount, noCount, vote.totalEligible or 0
end

function LockManager.FinishNeedAltVote(voteID, allowed)
    if LockManager.activeNeedAltVote and (not voteID or LockManager.activeNeedAltVote.id == voteID) then
        LockManager.activeNeedAltVote = nil
    end
    LockManager.needAltAllowed = (allowed == true)
    LockManager.needAltVoteDecided = true
    LockManager.NotifyChanged("need_alt_policy")
end

-- Integrity probe
Integrity.RegisterProbe("LockManager", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:LockManager
end)
