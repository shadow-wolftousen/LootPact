-- RollHandler.lua
-- Requirement 6: Disable the normal Greed/Need/Pass window for LootPact tracked items ONLY
--                and automatically execute the player's pre-configured roll.
-- Requirement 4b/4d: Party leader monitors server-reported loot rolls (CHAT_MSG_LOOT) and
--                    executes Kick+PM or Party Message when a member rolls differently
--                    than what they reported when joining.

local _, ns = ...
local Compat = ns.Compat
local Data = ns.Data
local Eligibility = ns.Eligibility
local Integrity = ns.Integrity
local LockManager = ns.LockManager
local Comm = ns.Comm

local RollHandler = {}
ns.RollHandler = RollHandler

-- Active auto-rolled IDs so we suppress ONLY their Blizzard loot roll frames & confirm popups
local suppressedRolls = {}   -- [rollID] = true
local autoRolledInfo  = {}   -- [rollID] = { choice, itemID, itemLink }
local recentRollItems = {}   -- [itemID] = GetTime() (helps leader match rolls for newly discovered Forever drops)

local function Print(msg)
    if ns.Print then
        ns.Print(msg)
    elseif DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff33ccff[LootPact]|r " .. tostring(msg))
    end
end

-- Determine if LootPact should handle & suppress the roll popup for this item
local function ShouldHandleLootRoll(itemID, itemLink, quality, bindOnPickUp)
    if not itemID then return false end

    -- 1. Always handle items explicitly in our dungeon boss database (or previously discovered Forever drops)
    if Data.IsTrackedItem(itemID) then
        return true
    end

    -- 2. Inside a 5-man dungeon OR raid, also handle qualifying drops (BoP, Blue+ BoE, Recipes, Cosmetics)
    --    so brand-new WoW: Forever dungeon and raid boss drops are automatically covered too!
    local instanceName, instanceType = GetInstanceInfo and GetInstanceInfo() or nil, nil
    if instanceType == "party" or instanceType == "raid" then
        local isQualifying, isCached = Data.IsQualifyingItem(itemLink or itemID)
        if not isCached then
            -- Fall back to GetLootRollItemInfo attributes while uncached
            if bindOnPickUp and (not quality or quality >= 2) then
                isQualifying = true
            elseif quality and quality >= 3 then
                isQualifying = true
            end
        end
        if isQualifying then
            local targetBoss = UnitExists("target") and UnitIsDead("target") and UnitName("target") or nil
            Data.RecordDiscoveredDrop(itemID, instanceName, targetBoss)
            return true
        end
    end

    return false
end

-- ---------------------------------------------------------------------------
-- Selective Blizzard GroupLootFrame Suppression (Requirement 6)
-- Cleanly removes & hides frames ONLY for `suppressedRolls[rollID]`, disabling
-- child button mouse hitboxes too so an invisible frame can NEVER eat mouse
-- clicks. Restores normal alpha & mouse state on OnHide and non-tracked rolls.
-- ---------------------------------------------------------------------------
local function SetFrameAndChildrenMouse(frame, enabled)
    if not frame then return end
    if frame.EnableMouse then
        pcall(frame.EnableMouse, frame, enabled)
    end
    if frame.GetChildren then
        local children = { frame:GetChildren() }
        for i = 1, #children do
            local child = children[i]
            if child and child.EnableMouse then
                pcall(child.EnableMouse, child, enabled)
            end
        end
    end
end

local function RestoreGroupLootFrame(frame)
    if not frame then return end
    if frame.GetAlpha and frame:GetAlpha() ~= 1 then
        pcall(frame.SetAlpha, frame, 1)
    end
    SetFrameAndChildrenMouse(frame, true)
end

local function DismissGroupLootFrame(frame)
    if not frame then return end
    -- Disable mouse on both parent and child buttons first (prevents invisible click-eating)
    SetFrameAndChildrenMouse(frame, false)
    pcall(frame.SetAlpha, frame, 0)
    -- Properly remove from Blizzard's GroupLootContainer so the slot is freed cleanly
    if GroupLootContainer and type(GroupLootContainer_RemoveFrame) == "function" then
        pcall(GroupLootContainer_RemoveFrame, GroupLootContainer, frame)
    end
    -- Always hide the frame (GroupLootFrame1..4 are not combat-protected)
    pcall(frame.Hide, frame)
end

local function UpdateGroupLootFrameVisibility(frame)
    if not frame then return end
    local rollID = frame.rollID
    if rollID and suppressedRolls[rollID] then
        DismissGroupLootFrame(frame)
    else
        -- Restore normal visibility & mouse interaction for non-LootPact items
        RestoreGroupLootFrame(frame)
    end
end

local function SweepGroupLootFrames()
    local maxFrames = NUM_GROUP_LOOT_FRAMES or 4
    for i = 1, maxFrames do
        local frame = _G["GroupLootFrame" .. i]
        if frame then
            if frame:IsShown() then
                UpdateGroupLootFrameVisibility(frame)
            else
                RestoreGroupLootFrame(frame)
            end
        end
    end
end

local hooksInstalled = false
function RollHandler.InstallFrameHooks()
    if hooksInstalled then return end
    hooksInstalled = true

    local maxFrames = NUM_GROUP_LOOT_FRAMES or 4
    for i = 1, maxFrames do
        local frame = _G["GroupLootFrame" .. i]
        if frame and frame.HookScript then
            frame:HookScript("OnShow", UpdateGroupLootFrameVisibility)
            frame:HookScript("OnHide", RestoreGroupLootFrame)
        end
    end

    if type(GroupLootFrame_OpenNewFrame) == "function" then
        hooksecurefunc("GroupLootFrame_OpenNewFrame", function(id)
            if id and suppressedRolls[id] then
                SweepGroupLootFrames()
            end
        end)
    end
end

-- Execute auto-roll for a tracked item (sealed against tampering)
function RollHandler.ExecuteAutoRoll(rollID, itemID, itemLink, canNeed, canGreed)
    local rawChoice = LockManager.GetSelection(itemID)
    local choice = LockManager.ResolveEffectiveRollChoice(rawChoice)
    local rollNote = ""

    if rawChoice == LockManager.CHOICE_NEED_ALT then
        local canAlt = Eligibility.CanNeedAlt(itemLink or itemID)
        if not canAlt then
            choice = canGreed and LockManager.CHOICE_GREED or LockManager.CHOICE_PASS
            rollNote = " (Need (Alt) not allowed on BoP -> Greed)"
        elseif LockManager.IsNeedAltAllowed() then
            -- Need (Alt) is allowed by party vote: roll Need if WoW permits Need on this item
            if not canNeed then
                choice = canGreed and LockManager.CHOICE_GREED or LockManager.CHOICE_PASS
                rollNote = " (Need (Alt) ineligible on server; fell back)"
            else
                rollNote = " (Need (Alt) allowed)"
            end
        else
            -- Need (Alt) is NOT allowed by party vote: goes to Greed
            choice = canGreed and LockManager.CHOICE_GREED or LockManager.CHOICE_PASS
            rollNote = " (Need (Alt) not allowed -> Greed)"
        end
    elseif choice == LockManager.CHOICE_NEED then
        -- Enforce Requirement 3a at roll time as well
        local eligible, reason = Eligibility.CanNeed(itemLink or itemID)
        if not canNeed or not eligible then
            choice = canGreed and LockManager.CHOICE_GREED or LockManager.CHOICE_PASS
            Print("Cannot Need on " .. (itemLink or tostring(itemID)) .. " (" .. tostring(reason or "ineligible") .. "); falling back to " .. LockManager.CHOICE_NAMES[choice] .. ".")
        end
    elseif choice == LockManager.CHOICE_GREED and canGreed == false then
        choice = LockManager.CHOICE_PASS
    end

    suppressedRolls[rollID] = true
    autoRolledInfo[rollID] = {
        choice = choice,
        itemID = itemID,
        itemLink = itemLink,
    }
    recentRollItems[itemID] = GetTime and GetTime() or 0

    SweepGroupLootFrames()
    Integrity.SecureRollOnLoot(rollID, choice)
    if C_Timer and C_Timer.After then
        C_Timer.After(0.05, SweepGroupLootFrames)
    end

    Print("Auto-rolled |cffffff00" .. (LockManager.CHOICE_NAMES[choice] or "Greed") .. "|r" .. rollNote .. " on " .. (itemLink or ("Item #" .. tostring(itemID))))
end

-- Event: START_LOOT_ROLL(rollID, rollTime, lootHandle)
function RollHandler.OnStartLootRoll(rollID)
    if not rollID then return end

    local itemLink = GetLootRollItemLink and GetLootRollItemLink(rollID) or nil
    local itemID = itemLink and tonumber(string.match(itemLink, "item:(%d+)")) or nil
    if not itemID then return end

    local _, _, _, quality, bindOnPickUp, canNeed, canGreed = GetLootRollItemInfo(rollID)

    if not ShouldHandleLootRoll(itemID, itemLink, quality, bindOnPickUp) then
        -- Non-tracked item: ensure Blizzard's normal roll frame displays untouched
        suppressedRolls[rollID] = nil
        SweepGroupLootFrames()
        return
    end

    RollHandler.ExecuteAutoRoll(rollID, itemID, itemLink, canNeed, canGreed)
end

-- Event: CONFIRM_LOOT_ROLL(rollID, rollType, confirmReason)
function RollHandler.OnConfirmLootRoll(rollID, rollType)
    if not rollID or not autoRolledInfo[rollID] then return end
    Integrity.SecureConfirmLootRoll(rollID, rollType)
    if StaticPopup_Hide then
        StaticPopup_Hide("CONFIRM_LOOT_ROLL")
    end
end

-- Event: CANCEL_LOOT_ROLL(rollID)
function RollHandler.OnCancelLootRoll(rollID)
    if not rollID then return end
    if suppressedRolls[rollID] then
        SweepGroupLootFrames()
    end
    suppressedRolls[rollID] = nil
    autoRolledInfo[rollID] = nil
end

function RollHandler.OnCancelAllLootRolls()
    SweepGroupLootFrames()
    wipe(suppressedRolls)
    wipe(autoRolledInfo)
end

-- ---------------------------------------------------------------------------
-- Server-Observed Roll Verification (Requirement 4b / 4d & Layer-4 Anti-Tamper)
-- Parses Blizzard's server-broadcast CHAT_MSG_LOOT roll messages so even a
-- fully rewritten client cannot secretly roll Need after reporting Greed/Pass!
-- ---------------------------------------------------------------------------
local function GlobalFormatToPattern(globalStr, fallback)
    local fmt = globalStr or fallback
    local esc = string.gsub(fmt, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    -- Replace %s and positional %1$s / %2$s placeholders with captures
    esc = string.gsub(esc, "%%%%%d+%%%$s", "(.+)")
    esc = string.gsub(esc, "%%%%s", "(.+)")
    return "^" .. esc .. "$"
end

local ROLL_PATTERNS = {
    { pattern = GlobalFormatToPattern(_G.LOOT_ROLL_NEED, "%s has selected Need for: %s"),             choice = LockManager.CHOICE_NEED },
    { pattern = GlobalFormatToPattern(_G.LOOT_ROLL_GREED, "%s has selected Greed for: %s"),           choice = LockManager.CHOICE_GREED },
    { pattern = GlobalFormatToPattern(_G.LOOT_ROLL_PASSED, "%s passed on: %s"),                       choice = LockManager.CHOICE_PASS },
    { pattern = GlobalFormatToPattern(_G.LOOT_ROLL_DISENCHANT, "%s has selected Disenchant for: %s"), choice = LockManager.CHOICE_DISENCHANT },
}

-- Also support roll result lines as backup in case selection lines are filtered
local function ParseLootRollChatMessage(text)
    if not text or text == "" then return nil end
    for i = 1, #ROLL_PATTERNS do
        local entry = ROLL_PATTERNS[i]
        local playerName, itemPart = string.match(text, entry.pattern)
        if playerName and itemPart then
            local itemLink = string.match(itemPart, "(|c%x+|Hitem:.-|h%[.-%]|h|r)")
                or string.match(itemPart, "(|Hitem:.-|h%[.-%]|h)")
            local itemID = itemLink and tonumber(string.match(itemLink, "item:(%d+)")) or nil
            if itemID then
                return playerName, entry.choice, itemID, itemLink
            end
        end
    end
    return nil
end

-- Event: CHAT_MSG_LOOT(text)
-- Runs on ALL party members so even if the party leader (or colluding players)
-- rolls differently than reported, every honest party member is alerted immediately!
function RollHandler.OnChatMsgLoot(text)
    if not IsInGroup or not IsInGroup() then
        return
    end

    local rollerName, actualChoice, itemID, itemLink = ParseLootRollChatMessage(text)
    if not rollerName or not itemID then return end

    -- Ignore self
    local selfShort = UnitName("player")
    if rollerName == selfShort or rollerName == "You" or Compat.NormalizePlayerName(rollerName) == Compat.GetUnitFullName("player") then
        return
    end

    -- Check if item is tracked by LootPact (either in DB or recently auto-rolled in current dungeon)
    local isTracked = Data.IsTrackedItem(itemID)
        or (recentRollItems[itemID] and ((GetTime() - recentRollItems[itemID]) < 120))
    if not isTracked then
        return
    end

    local rec = LockManager.GetMember(rollerName)
    if not rec or not rec.synced then
        return
    end

    local rawExpected = LockManager.GetMemberSelection(rec.name, itemID)
    local expectedChoice = LockManager.ResolveEffectiveRollChoice(rawExpected)
    if actualChoice ~= expectedChoice then
        local expectedStr = LockManager.CHOICE_NAMES[expectedChoice] or tostring(expectedChoice)
        if rawExpected == LockManager.CHOICE_NEED_ALT then
            expectedStr = expectedStr .. " (from Need (Alt))"
        end
        local actualStr = LockManager.CHOICE_NAMES[actualChoice] or tostring(actualChoice)

        Print("|cffff3333ROLL MISMATCH:|r " .. rec.shortName .. " rolled |cffff5555" .. actualStr
            .. "|r on " .. (itemLink or ("Item #" .. tostring(itemID)))
            .. " (reported |cff55ff55" .. expectedStr .. "|r)!")

        -- Leader executes configured enforcement (Kick + PM or Party Message)
        if UnitIsGroupLeader and UnitIsGroupLeader("player") then
            local settings = LootPactDB and LootPactDB.settings or {}
            local action = settings.mismatchAction or "PARTY_MSG"
            local template = settings.mismatchMessage or "{player} rolled {actual} on {item} instead of their reported {expected}!"
            local msg = Comm.FormatActionMessage(template, {
                player = rec.shortName,
                item = itemLink or ("Item #" .. tostring(itemID)),
                expected = expectedStr,
                actual = actualStr,
            })

            Comm.ExecuteEnforcementAction(action, msg, rec.name)
        end
    end
end

-- Seal & Integrity probe
Integrity.SealHandler("RollOnLoot", RollHandler.ExecuteAutoRoll)
Integrity.RegisterProbe("RollHandler", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:RollHandler
end)
