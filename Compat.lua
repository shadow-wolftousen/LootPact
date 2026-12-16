-- Compat.lua
-- WoW: Forever (Interface 16001 / modern 12.x client architecture) compatibility layer
-- with safe fallbacks for Classic Era / Retail API differences.

local ADDON_NAME, ns = ...
local Compat = {}
ns.Compat = Compat

-- ---------------------------------------------------------------------------
-- Addon Metadata
-- ---------------------------------------------------------------------------
function Compat.GetAddOnMetadata(addon, field)
    if C_AddOns and C_AddOns.GetAddOnMetadata then
        return C_AddOns.GetAddOnMetadata(addon, field)
    elseif GetAddOnMetadata then
        return GetAddOnMetadata(addon, field)
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Item Info APIs
-- ---------------------------------------------------------------------------
function Compat.GetItemInfo(item)
    if C_Item and C_Item.GetItemInfo then
        return C_Item.GetItemInfo(item)
    elseif GetItemInfo then
        return GetItemInfo(item)
    end
    return nil
end

function Compat.GetItemInfoInstant(item)
    if C_Item and C_Item.GetItemInfoInstant then
        return C_Item.GetItemInfoInstant(item)
    elseif GetItemInfoInstant then
        return GetItemInfoInstant(item)
    end
    return nil
end

function Compat.RequestLoadItemDataByID(itemID)
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(itemID)
    end
end

function Compat.IsCosmeticItem(item)
    if C_Item and C_Item.IsCosmeticItem then
        local ok, res = pcall(C_Item.IsCosmeticItem, item)
        if ok then
            return res == true
        end
    elseif IsCosmeticItem then
        local ok, res = pcall(IsCosmeticItem, item)
        if ok then
            return res == true
        end
    end
    return false
end

local pendingItemCallbacks = {}
local failedItemLoads = {}
local itemLoadQueue = {}
local itemLoadQueuedSet = {}
local itemLoadRetries = {}
local itemQueueTicker = nil
local itemEventFrame = nil

function Compat.DoesItemExist(itemID)
    if not itemID then return false end
    if failedItemLoads[itemID] then return false end
    if C_Item and C_Item.DoesItemExistByID then
        local ok, exists = pcall(C_Item.DoesItemExistByID, itemID)
        if ok and exists == false then
            failedItemLoads[itemID] = true
            return false
        end
    end
    return true
end

function Compat.IsItemLoadFailed(itemID)
    return itemID ~= nil and failedItemLoads[itemID] == true
end

local function FireItemCallbacks(itemID)
    local q = pendingItemCallbacks[itemID]
    pendingItemCallbacks[itemID] = nil
    itemLoadQueuedSet[itemID] = nil
    itemLoadRetries[itemID] = nil
    if not q then return end
    local function runAll()
        for i = 1, #q do
            pcall(q[i], itemID)
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, runAll)
    else
        runAll()
    end
end

local function EnsureItemEventFrame()
    if itemEventFrame then return end
    itemEventFrame = CreateFrame("Frame")
    pcall(itemEventFrame.RegisterEvent, itemEventFrame, "ITEM_DATA_LOAD_RESULT")
    pcall(itemEventFrame.RegisterEvent, itemEventFrame, "GET_ITEM_INFO_RECEIVED")
    itemEventFrame:SetScript("OnEvent", function(_, event, itemID, success)
        if not itemID or not pendingItemCallbacks[itemID] then return end
        if event == "ITEM_DATA_LOAD_RESULT" then
            if success == false then
                failedItemLoads[itemID] = true
            end
            FireItemCallbacks(itemID)
        elseif event == "GET_ITEM_INFO_RECEIVED" then
            if success == false then
                failedItemLoads[itemID] = true
            end
            FireItemCallbacks(itemID)
        end
    end)
end

local function PumpItemLoadQueue()
    if #itemLoadQueue == 0 then
        if itemQueueTicker then
            itemQueueTicker:Cancel()
            itemQueueTicker = nil
        end
        return
    end

    -- Request up to 6 items per 0.15s tick so WoW's server never throttles/drops a 29-item burst
    local batch = math.min(6, #itemLoadQueue)
    for _ = 1, batch do
        local id = table.remove(itemLoadQueue, 1)
        itemLoadQueuedSet[id] = nil
        if pendingItemCallbacks[id] then
            local name = Compat.GetItemInfo(id)
            if name then
                FireItemCallbacks(id)
            elseif not Compat.DoesItemExist(id) then
                failedItemLoads[id] = true
                FireItemCallbacks(id)
            else
                Compat.RequestLoadItemDataByID(id)
                -- Schedule a gentle retry/timeout check in case the server silently drops the query
                local attempt = (itemLoadRetries[id] or 0) + 1
                itemLoadRetries[id] = attempt
                if C_Timer and C_Timer.After then
                    C_Timer.After(1.8, function()
                        if not pendingItemCallbacks[id] then return end
                        if Compat.GetItemInfo(id) then
                            FireItemCallbacks(id)
                        elseif attempt < 2 then
                            if not itemLoadQueuedSet[id] then
                                itemLoadQueuedSet[id] = true
                                itemLoadQueue[#itemLoadQueue + 1] = id
                                if not itemQueueTicker and C_Timer.NewTicker then
                                    itemQueueTicker = C_Timer.NewTicker(0.15, PumpItemLoadQueue)
                                end
                            end
                        else
                            -- Still unresolvable after retry -> mark failed so UI never hangs on "Loading..."
                            failedItemLoads[id] = true
                            FireItemCallbacks(id)
                        end
                    end)
                end
            end
        end
    end
end

function Compat.ContinueOnItemLoad(itemID, callback)
    if not itemID or not callback then return end
    if failedItemLoads[itemID] or not Compat.DoesItemExist(itemID) then
        failedItemLoads[itemID] = true
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function() pcall(callback, itemID) end)
        end
        return
    end

    if Compat.GetItemInfo(itemID) then
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function() pcall(callback, itemID) end)
        end
        return
    end

    EnsureItemEventFrame()

    if pendingItemCallbacks[itemID] then
        local q = pendingItemCallbacks[itemID]
        q[#q + 1] = callback
        return
    end

    pendingItemCallbacks[itemID] = { callback }
    if not itemLoadQueuedSet[itemID] then
        itemLoadQueuedSet[itemID] = true
        itemLoadQueue[#itemLoadQueue + 1] = itemID
    end

    if C_Timer and C_Timer.NewTicker then
        if not itemQueueTicker then
            PumpItemLoadQueue()
            if #itemLoadQueue > 0 then
                itemQueueTicker = C_Timer.NewTicker(0.15, PumpItemLoadQueue)
            end
        end
    else
        PumpItemLoadQueue()
    end
end

-- ---------------------------------------------------------------------------
-- Chat / Addon Messaging APIs
-- ---------------------------------------------------------------------------
function Compat.RegisterAddonMessagePrefix(prefix)
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        return C_ChatInfo.RegisterAddonMessagePrefix(prefix)
    elseif RegisterAddonMessagePrefix then
        return RegisterAddonMessagePrefix(prefix)
    end
    return false
end

function Compat.SendAddonMessage(prefix, text, channel, target)
    if C_ChatInfo and C_ChatInfo.SendAddonMessage then
        return C_ChatInfo.SendAddonMessage(prefix, text, channel, target)
    elseif SendAddonMessage then
        return SendAddonMessage(prefix, text, channel, target)
    end
    return false
end

function Compat.GetGroupChatChannel()
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        return "INSTANCE_CHAT"
    elseif IsInRaid and IsInRaid() then
        return "RAID"
    elseif IsInGroup and IsInGroup() then
        return "PARTY"
    end
    return nil
end

local function CleanRealmName(realm)
    if not realm or realm == "" then return "" end
    return (string.gsub(realm, "[^%w]", ""))
end

function Compat.NormalizePlayerName(name)
    if not name or name == "" then return nil end
    local dash = string.find(name, "-", 1, true)
    if not dash then
        local realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName()
        realm = CleanRealmName(realm)
        if realm ~= "" then
            return name .. "-" .. realm
        end
        return name
    end
    local base = string.sub(name, 1, dash - 1)
    local realm = CleanRealmName(string.sub(name, dash + 1))
    if realm ~= "" then
        return base .. "-" .. realm
    end
    return base
end

function Compat.GetShortName(name)
    if not name then return "" end
    local dash = string.find(name, "-", 1, true)
    if dash then
        return string.sub(name, 1, dash - 1)
    end
    return name
end

function Compat.GetUnitFullName(unit)
    local name, realm = UnitFullName(unit)
    if not name then
        name = UnitName(unit)
    end
    if not name then return nil end
    if not realm or realm == "" then
        realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName()
    end
    realm = CleanRealmName(realm)
    if realm ~= "" then
        return name .. "-" .. realm
    end
    return name
end

function Compat.IsSelf(nameOrFull, guid)
    if guid and guid ~= "" and UnitGUID then
        local myGUID = UnitGUID("player")
        if myGUID and guid == myGUID then
            return true
        end
    end
    if not nameOrFull or nameOrFull == "" then
        return false
    end
    if UnitIsUnit then
        local ok, same = pcall(UnitIsUnit, nameOrFull, "player")
        if ok and same then
            return true
        end
    end
    local myFull = Compat.GetUnitFullName("player")
    local norm = Compat.NormalizePlayerName(nameOrFull)
    if myFull and norm and string.lower(norm) == string.lower(myFull) then
        return true
    end
    local myShort = UnitName and UnitName("player")
    if myShort and string.lower(Compat.GetShortName(nameOrFull)) == string.lower(myShort) then
        -- If realm is missing or matches our realm, it's definitely us
        local dash = string.find(nameOrFull, "-", 1, true)
        if not dash then
            return true
        end
        local myRealm = CleanRealmName((GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or "")
        local theirRealm = CleanRealmName(string.sub(nameOrFull, dash + 1))
        if myRealm == "" or theirRealm == "" or string.lower(myRealm) == string.lower(theirRealm) then
            return true
        end
    end
    return false
end

-- Resolve a sender name/GUID to a live non-self party/raid unit.
-- Returns: unitToken (string|nil), isSelf (boolean)
function Compat.ResolveOtherGroupUnit(senderName, senderGUID)
    if Compat.IsSelf(senderName, senderGUID) then
        return nil, true
    end
    if not IsInGroup or not IsInGroup() then
        return nil, false
    end

    local senderNorm = senderName and Compat.NormalizePlayerName(senderName) or nil
    local senderShort = senderName and Compat.GetShortName(senderName) or nil
    local senderShortLow = senderShort and string.lower(senderShort) or nil
    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"

    local shortMatchUnit = nil
    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and (not UnitIsUnit or not UnitIsUnit(unit, "player")) then
            if senderGUID and senderGUID ~= "" and UnitGUID and UnitGUID(unit) == senderGUID then
                return unit, false
            end
            if senderName and UnitIsUnit then
                local ok, same = pcall(UnitIsUnit, unit, senderName)
                if ok and same then
                    return unit, false
                end
            end
            local unitFull = Compat.GetUnitFullName(unit)
            if unitFull and senderNorm and string.lower(unitFull) == string.lower(senderNorm) then
                return unit, false
            end
            local unitShort = UnitName and UnitName(unit)
            if unitShort and senderShortLow and string.lower(unitShort) == senderShortLow then
                shortMatchUnit = unit
            end
        end
    end

    if shortMatchUnit then
        return shortMatchUnit, false
    end

    -- If no other group member matches and the short name matches ours, it is our own echoed message
    local myShort = UnitName and UnitName("player")
    if myShort and senderShortLow and string.lower(myShort) == senderShortLow then
        return nil, true
    end

    return nil, false
end

-- ---------------------------------------------------------------------------
-- Tooltip Data Scanning (C_TooltipInfo with hidden GameTooltip fallback)
-- ---------------------------------------------------------------------------
local scanTooltip

local function GetScanTooltip()
    if not scanTooltip then
        scanTooltip = CreateFrame("GameTooltip", "LootPactScanTooltip", nil, "GameTooltipTemplate")
        scanTooltip:SetOwner(WorldFrame, "ANCHOR_NONE")
    end
    return scanTooltip
end

function Compat.GetItemTooltipLines(itemIDOrLink)
    local lines = {}
    if not itemIDOrLink then return lines end

    if C_TooltipInfo then
        local data
        if type(itemIDOrLink) == "number" and C_TooltipInfo.GetItemByID then
            data = C_TooltipInfo.GetItemByID(itemIDOrLink)
        elseif type(itemIDOrLink) == "string" and C_TooltipInfo.GetHyperlink then
            data = C_TooltipInfo.GetHyperlink(itemIDOrLink)
        end
        if data and data.lines then
            for i = 1, #data.lines do
                local line = data.lines[i]
                if line then
                    lines[#lines + 1] = {
                        leftText = line.leftText,
                        rightText = line.rightText,
                        leftColor = line.leftColor,
                        rightColor = line.rightColor,
                    }
                end
            end
            if #lines > 0 then
                return lines
            end
        end
    end

    -- Fallback: hidden GameTooltip scan
    local tip = GetScanTooltip()
    tip:ClearLines()
    if type(itemIDOrLink) == "number" then
        tip:SetItemByID(itemIDOrLink)
    else
        tip:SetHyperlink(itemIDOrLink)
    end

    local numLines = tip:NumLines() or 0
    for i = 1, numLines do
        local leftFS = _G["LootPactScanTooltipTextLeft" .. i]
        local rightFS = _G["LootPactScanTooltipTextRight" .. i]
        local leftText = leftFS and leftFS:GetText()
        local rightText = rightFS and rightFS:GetText()
        local lr, lg, lb
        if leftFS and leftFS.GetTextColor then
            lr, lg, lb = leftFS:GetTextColor()
        end
        lines[#lines + 1] = {
            leftText = leftText,
            rightText = rightText,
            leftColor = lr and { r = lr, g = lg, b = lb } or nil,
        }
    end

    return lines
end

-- ---------------------------------------------------------------------------
-- Profession Detection (WoW Forever 16001 compatible: no GetSkillLineInfo crash)
-- ---------------------------------------------------------------------------
-- Standard Classic / Forever profession skill line IDs & spell IDs
local PROFESSION_SPELL_MAP = {
    -- Alchemy
    [2259]  = "ALCHEMY", [3101]  = "ALCHEMY", [3464]  = "ALCHEMY", [11611] = "ALCHEMY",
    -- Blacksmithing
    [2018]  = "BLACKSMITHING", [3100] = "BLACKSMITHING", [3538] = "BLACKSMITHING", [9785] = "BLACKSMITHING",
    -- Enchanting
    [7411]  = "ENCHANTING", [7412] = "ENCHANTING", [7413] = "ENCHANTING", [13920] = "ENCHANTING",
    -- Engineering
    [4036]  = "ENGINEERING", [4037] = "ENGINEERING", [4038] = "ENGINEERING", [12656] = "ENGINEERING",
    -- Herbalism
    [2366]  = "HERBALISM", [2368] = "HERBALISM", [3570] = "HERBALISM", [11993] = "HERBALISM", [2383] = "HERBALISM",
    -- Leatherworking
    [2108]  = "LEATHERWORKING", [3104] = "LEATHERWORKING", [3811] = "LEATHERWORKING", [10662] = "LEATHERWORKING",
    -- Mining
    [2575]  = "MINING", [2576] = "MINING", [3564] = "MINING", [10248] = "MINING", [2656] = "MINING", [2580] = "MINING",
    -- Skinning
    [8613]  = "SKINNING", [8617] = "SKINNING", [8618] = "SKINNING", [10768] = "SKINNING",
    -- Tailoring
    [3908]  = "TAILORING", [3909] = "TAILORING", [3910] = "TAILORING", [12180] = "TAILORING",
    -- Cooking
    [2550]  = "COOKING", [3102] = "COOKING", [3413] = "COOKING", [18260] = "COOKING",
    -- First Aid
    [3273]  = "FIRST_AID", [3274] = "FIRST_AID", [7924] = "FIRST_AID", [10846] = "FIRST_AID",
    -- Fishing
    [7620]  = "FISHING", [7731] = "FISHING", [7732] = "FISHING", [18248] = "FISHING",
    -- Jewelcrafting (in case Forever adds it)
    [25229] = "JEWELCRAFTING", [25230] = "JEWELCRAFTING", [28894] = "JEWELCRAFTING",
    -- Inscription (in case Forever adds it)
    [45357] = "INSCRIPTION", [45358] = "INSCRIPTION", [45359] = "INSCRIPTION",
}

local SKILL_LINE_ID_MAP = {
    [171] = "ALCHEMY",
    [164] = "BLACKSMITHING",
    [333] = "ENCHANTING",
    [202] = "ENGINEERING",
    [182] = "HERBALISM",
    [165] = "LEATHERWORKING",
    [186] = "MINING",
    [393] = "SKINNING",
    [197] = "TAILORING",
    [185] = "COOKING",
    [129] = "FIRST_AID",
    [356] = "FISHING",
    [755] = "JEWELCRAFTING",
    [773] = "INSCRIPTION",
}

local NAME_TO_PROF_KEY = {
    ["alchemy"]        = "ALCHEMY",
    ["blacksmithing"]  = "BLACKSMITHING",
    ["enchanting"]     = "ENCHANTING",
    ["engineering"]    = "ENGINEERING",
    ["herbalism"]      = "HERBALISM",
    ["leatherworking"] = "LEATHERWORKING",
    ["mining"]         = "MINING",
    ["skinning"]       = "SKINNING",
    ["tailoring"]      = "TAILORING",
    ["cooking"]        = "COOKING",
    ["first aid"]      = "FIRST_AID",
    ["fishing"]        = "FISHING",
    ["jewelcrafting"]  = "JEWELCRAFTING",
    ["inscription"]    = "INSCRIPTION",
}

Compat.PROFESSION_DISPLAY_NAMES = {
    ALCHEMY        = "Alchemy",
    BLACKSMITHING  = "Blacksmithing",
    ENCHANTING     = "Enchanting",
    ENGINEERING    = "Engineering",
    HERBALISM      = "Herbalism",
    LEATHERWORKING = "Leatherworking",
    MINING         = "Mining",
    SKINNING       = "Skinning",
    TAILORING      = "Tailoring",
    COOKING        = "Cooking",
    FIRST_AID      = "First Aid",
    FISHING        = "Fishing",
    JEWELCRAFTING  = "Jewelcrafting",
    INSCRIPTION    = "Inscription",
}

local function IsSpellKnownSafe(spellID)
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local ok, known = pcall(C_SpellBook.IsSpellKnown, spellID)
        if ok and known then return true end
    end
    if IsPlayerSpell then
        local ok, known = pcall(IsPlayerSpell, spellID)
        if ok and known then return true end
    end
    if IsSpellKnown then
        local ok, known = pcall(IsSpellKnown, spellID)
        if ok and known then return true end
    end
    return false
end

function Compat.NormalizeProfessionName(name)
    if not name then return nil end
    local lower = string.lower(strtrim(name))
    return NAME_TO_PROF_KEY[lower]
end

function Compat.GetPlayerProfessions()
    local known = {}
    local localizedNames = {}

    -- Method 1: Modern Retail / Forever GetProfessions()
    if type(GetProfessions) == "function" and type(GetProfessionInfo) == "function" then
        local profIndices = { GetProfessions() }
        for i = 1, 6 do
            local idx = profIndices[i]
            if idx then
                local ok, name, _, _, _, _, _, skillLine = pcall(GetProfessionInfo, idx)
                if ok then
                    if skillLine and SKILL_LINE_ID_MAP[skillLine] then
                        known[SKILL_LINE_ID_MAP[skillLine]] = true
                    end
                    if name then
                        localizedNames[string.lower(name)] = true
                        local key = Compat.NormalizeProfessionName(name)
                        if key then
                            known[key] = true
                        end
                    end
                end
            end
        end
    end

    -- Method 2: Spellbook / Known Profession Spells (reliable on 16001 even if GetProfessions differs)
    for spellID, profKey in pairs(PROFESSION_SPELL_MAP) do
        if not known[profKey] and IsSpellKnownSafe(spellID) then
            known[profKey] = true
        end
    end

    -- Method 3: Legacy Classic GetSkillLineInfo fallback (guarded so it never errors on 16001)
    if type(GetNumSkillLines) == "function" and type(GetSkillLineInfo) == "function" then
        local num = GetNumSkillLines() or 0
        for i = 1, num do
            local skillName, isHeader = GetSkillLineInfo(i)
            if skillName and not isHeader then
                localizedNames[string.lower(skillName)] = true
                local key = Compat.NormalizeProfessionName(skillName)
                if key then
                    known[key] = true
                end
            end
        end
    end

    return known, localizedNames
end

-- ---------------------------------------------------------------------------
-- Settings Registration (Modern Settings API with Legacy Fallback)
-- ---------------------------------------------------------------------------
function Compat.RegisterSettingsCategory(panel, title)
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, title)
        Settings.RegisterAddOnCategory(category)
        return category
    elseif InterfaceOptions_AddCategory then
        panel.name = title
        InterfaceOptions_AddCategory(panel)
        return panel
    end
    return nil
end

function Compat.OpenSettingsCategory(category)
    if Settings and Settings.OpenToCategory and category then
        local id = type(category) == "table" and category.GetID and category:GetID() or category
        if id then
            Settings.OpenToCategory(id)
            return true
        end
    elseif InterfaceOptionsFrame_OpenToCategory and category then
        InterfaceOptionsFrame_OpenToCategory(category)
        InterfaceOptionsFrame_OpenToCategory(category)
        return true
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Secure Variable & Stack Helpers
-- ---------------------------------------------------------------------------
function Compat.IsSecureGlobal(name)
    if issecurevariable then
        local isSec = issecurevariable(name)
        return isSec == true
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Group Loot Method & Threshold Inspection (16001 C_PartyInfo + Legacy Fallback)
-- ---------------------------------------------------------------------------
local LOOT_METHOD_ENUM_KEYS = {
    [0] = "freeforall",
    [1] = "roundrobin",
    [2] = "master",
    [3] = "group",
    [4] = "needbeforegreed",
    [5] = "personal",
}

local LOOT_METHOD_DISPLAY = {
    freeforall      = "Free for All",
    roundrobin      = "Round Robin",
    master          = "Master Looter",
    group           = "Group Loot",
    needbeforegreed = "Need Before Greed",
    personal        = "Personal Loot",
}

local LOOT_THRESHOLD_NAMES = {
    [2] = "Uncommon (Green)",
    [3] = "Rare (Blue)",
    [4] = "Epic (Purple)",
    [5] = "Legendary (Orange)",
}

function Compat.GetLootMethodInfo()
    local methodRaw, masterPartyID, masterRaidID
    if C_PartyInfo and C_PartyInfo.GetLootMethod then
        methodRaw, masterPartyID, masterRaidID = C_PartyInfo.GetLootMethod()
    elseif GetLootMethod then
        methodRaw, masterPartyID, masterRaidID = GetLootMethod()
    end

    if methodRaw == nil then
        return nil
    end

    local methodKey
    if type(methodRaw) == "number" then
        methodKey = LOOT_METHOD_ENUM_KEYS[methodRaw] or tostring(methodRaw)
    else
        methodKey = string.lower(tostring(methodRaw))
        if methodKey == "masterlooter" then methodKey = "master" end
    end

    local display = LOOT_METHOD_DISPLAY[methodKey] or tostring(methodKey)

    local masterName = nil
    if methodKey == "master" then
        if masterRaidID and UnitExists("raid" .. masterRaidID) then
            masterName = UnitName("raid" .. masterRaidID)
        elseif masterPartyID ~= nil then
            if masterPartyID == 0 then
                masterName = UnitName("player")
            elseif UnitExists("party" .. masterPartyID) then
                masterName = UnitName("party" .. masterPartyID)
            end
        end
    end

    local threshold = GetLootThreshold and GetLootThreshold() or nil
    local thresholdName = threshold and (LOOT_THRESHOLD_NAMES[threshold] or ("Quality " .. tostring(threshold))) or nil

    return {
        key = methodKey,
        display = display,
        masterLooter = masterName,
        threshold = threshold,
        thresholdName = thresholdName,
    }
end

-- ---------------------------------------------------------------------------
-- Raid / Party Labeling & Equipped Gear Slot Mapping
-- ---------------------------------------------------------------------------
function Compat.GetGroupLabel()
    if IsInRaid and IsInRaid() then
        return "Raid"
    end
    return "Party"
end

Compat.EQUIPMENT_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }

Compat.SLOT_NAMES = {
    [1]  = "Head",
    [2]  = "Neck",
    [3]  = "Shoulder",
    [5]  = "Chest",
    [6]  = "Waist",
    [7]  = "Legs",
    [8]  = "Feet",
    [9]  = "Wrist",
    [10] = "Hands",
    [11] = "Ring 1",
    [12] = "Ring 2",
    [13] = "Trinket 1",
    [14] = "Trinket 2",
    [15] = "Back",
    [16] = "Main Hand",
    [17] = "Off Hand",
    [18] = "Ranged / Relic",
}

Compat.EQUIP_LOC_TO_SLOTS = {
    INVTYPE_HEAD           = { 1 },
    INVTYPE_NECK           = { 2 },
    INVTYPE_SHOULDER       = { 3 },
    INVTYPE_CHEST          = { 5 },
    INVTYPE_ROBE           = { 5 },
    INVTYPE_WAIST          = { 6 },
    INVTYPE_LEGS           = { 7 },
    INVTYPE_FEET           = { 8 },
    INVTYPE_WRIST          = { 9 },
    INVTYPE_HAND           = { 10 },
    INVTYPE_FINGER         = { 11, 12 },
    INVTYPE_TRINKET        = { 13, 14 },
    INVTYPE_CLOAK          = { 15 },
    INVTYPE_WEAPON         = { 16, 17 },
    INVTYPE_2HWEAPON       = { 16 },
    INVTYPE_WEAPONMAINHAND = { 16 },
    INVTYPE_WEAPONOFFHAND  = { 17 },
    INVTYPE_SHIELD         = { 17 },
    INVTYPE_HOLDABLE       = { 17 },
    INVTYPE_RANGED         = { 18 },
    INVTYPE_RANGEDRIGHT    = { 18 },
    INVTYPE_THROWN         = { 18 },
    INVTYPE_RELIC          = { 18 },
}

local EQUIP_LOC_LABELS = {
    INVTYPE_HEAD           = "Head",
    INVTYPE_NECK           = "Neck",
    INVTYPE_SHOULDER       = "Shoulder",
    INVTYPE_CHEST          = "Chest",
    INVTYPE_ROBE           = "Chest",
    INVTYPE_WAIST          = "Waist",
    INVTYPE_LEGS           = "Legs",
    INVTYPE_FEET           = "Feet",
    INVTYPE_WRIST          = "Wrist",
    INVTYPE_HAND           = "Hands",
    INVTYPE_FINGER         = "Ring",
    INVTYPE_TRINKET        = "Trinket",
    INVTYPE_CLOAK          = "Back",
    INVTYPE_WEAPON         = "One-Hand",
    INVTYPE_2HWEAPON       = "Two-Hand",
    INVTYPE_WEAPONMAINHAND = "Main Hand",
    INVTYPE_WEAPONOFFHAND  = "Off Hand",
    INVTYPE_SHIELD         = "Shield",
    INVTYPE_HOLDABLE       = "Held in Off-hand",
    INVTYPE_RANGED         = "Ranged",
    INVTYPE_RANGEDRIGHT    = "Ranged",
    INVTYPE_THROWN         = "Thrown",
    INVTYPE_RELIC          = "Relic",
}

function Compat.GetSlotsForItem(itemIDOrLink)
    if not itemIDOrLink then return nil, nil, nil end
    local _, _, _, equipLoc = Compat.GetItemInfoInstant(itemIDOrLink)
    if (not equipLoc or equipLoc == "") then
        local _, _, _, _, _, _, _, _, eq2 = Compat.GetItemInfo(itemIDOrLink)
        equipLoc = eq2
    end
    if not equipLoc or equipLoc == "" then
        return nil, nil, nil
    end
    return Compat.EQUIP_LOC_TO_SLOTS[equipLoc], equipLoc, EQUIP_LOC_LABELS[equipLoc] or equipLoc
end

function Compat.GetUnitEquippedMap(unit)
    local gear = {}
    if not unit or not UnitExists(unit) then
        return gear
    end
    for i = 1, #Compat.EQUIPMENT_SLOTS do
        local slotID = Compat.EQUIPMENT_SLOTS[i]
        local itemLink = GetInventoryItemLink and GetInventoryItemLink(unit, slotID) or nil
        local itemID = GetInventoryItemID and GetInventoryItemID(unit, slotID) or nil
        if not itemID and itemLink then
            itemID = tonumber(string.match(itemLink, "item:(%d+)"))
        end
        if itemID then
            gear[slotID] = { id = itemID, link = itemLink }
        end
    end
    return gear
end
