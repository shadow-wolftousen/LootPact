-- Eligibility.lua
-- Requirement 3a: Disable Need on items the player cannot use:
--   - Recipes already known
--   - Recipes for professions the player does not have (low skill level IS allowed!)
--   - Weapons the player's class cannot acquire proficiency in
--   - Armor / Shields / Relics the player's class cannot acquire proficiency in
--   - Items restricted to other classes

local _, ns = ...
local Compat = ns.Compat
local Hash = ns.Hash
local Integrity = ns.Integrity

local Eligibility = {}
ns.Eligibility = Eligibility

-- Item classes
local ITEM_CLASS_WEAPON = (Enum and Enum.ItemClass and Enum.ItemClass.Weapon) or 2
local ITEM_CLASS_ARMOR  = (Enum and Enum.ItemClass and Enum.ItemClass.Armor)  or 4
local ITEM_CLASS_RECIPE = (Enum and Enum.ItemClass and Enum.ItemClass.Recipe) or 9

-- Weapon subclasses (standard WoW Enum.ItemWeaponSubclass)
--  0: Axe1H, 1: Axe2H, 2: Bows, 3: Guns, 4: Mace1H, 5: Mace2H, 6: Polearm,
--  7: Sword1H, 8: Sword2H, 10: Staff, 13: Unarmed (Fist), 14: Generic/Misc,
--  15: Dagger, 16: Thrown, 18: Crossbow, 19: Wand, 20: Fishing Pole
local CLASS_WEAPON_PROFICIENCIES = {
    WARRIOR = { [0]=true, [1]=true, [2]=true, [3]=true, [4]=true, [5]=true, [6]=true, [7]=true, [8]=true, [10]=true, [13]=true, [14]=true, [15]=true, [16]=true, [18]=true, [20]=true },
    PALADIN = { [0]=true, [1]=true, [4]=true, [5]=true, [6]=true, [7]=true, [8]=true, [14]=true, [20]=true },
    HUNTER  = { [0]=true, [1]=true, [2]=true, [3]=true, [6]=true, [7]=true, [8]=true, [10]=true, [13]=true, [14]=true, [15]=true, [16]=true, [18]=true, [20]=true },
    ROGUE   = { [2]=true, [3]=true, [4]=true, [7]=true, [13]=true, [14]=true, [15]=true, [16]=true, [18]=true, [20]=true },
    PRIEST  = { [4]=true, [10]=true, [14]=true, [15]=true, [19]=true, [20]=true },
    SHAMAN  = { [0]=true, [1]=true, [4]=true, [5]=true, [10]=true, [13]=true, [14]=true, [15]=true, [20]=true },
    MAGE    = { [7]=true, [10]=true, [14]=true, [15]=true, [19]=true, [20]=true },
    WARLOCK = { [7]=true, [10]=true, [14]=true, [15]=true, [19]=true, [20]=true },
    DRUID   = { [4]=true, [5]=true, [10]=true, [13]=true, [14]=true, [15]=true, [20]=true },
}

-- Armor subclasses (acquirable by level 60 in Classic / WoW: Forever):
--  0: Generic (Rings/Necks/Trinkets/Offhands/Shirts/Tabards), 1: Cloth,
--  2: Leather, 3: Mail, 4: Plate, 5: Cosmetic, 6: Shield,
--  7: Libram, 8: Idol, 9: Totem
local CLASS_ARMOR_PROFICIENCIES = {
    WARRIOR = { [0]=true, [1]=true, [2]=true, [3]=true, [4]=true, [5]=true, [6]=true },
    PALADIN = { [0]=true, [1]=true, [2]=true, [3]=true, [4]=true, [5]=true, [6]=true, [7]=true },
    HUNTER  = { [0]=true, [1]=true, [2]=true, [3]=true, [5]=true },
    ROGUE   = { [0]=true, [1]=true, [2]=true, [5]=true },
    PRIEST  = { [0]=true, [1]=true, [5]=true },
    SHAMAN  = { [0]=true, [1]=true, [2]=true, [3]=true, [5]=true, [6]=true, [9]=true },
    MAGE    = { [0]=true, [1]=true, [5]=true },
    WARLOCK = { [0]=true, [1]=true, [5]=true },
    DRUID   = { [0]=true, [1]=true, [2]=true, [5]=true, [8]=true },
}

-- Recipe subclass -> profession key
local RECIPE_SUBCLASS_TO_PROF = {
    [1]  = "LEATHERWORKING",
    [2]  = "TAILORING",
    [3]  = "ENGINEERING",
    [4]  = "BLACKSMITHING",
    [5]  = "COOKING",
    [6]  = "ALCHEMY",
    [7]  = "FIRST_AID",
    [8]  = "ENCHANTING",
    [9]  = "FISHING",
    [10] = "JEWELCRAFTING",
    [11] = "INSCRIPTION",
}

-- Canonical hash of eligibility tables (verified by Integrity.lua)
Eligibility.RulesHash = Hash.HashTable({
    weapons = CLASS_WEAPON_PROFICIENCIES,
    armor = CLASS_ARMOR_PROFICIENCIES,
    recipes = RECIPE_SUBCLASS_TO_PROF,
})

-- Cached player professions (refreshed on login / skill change)
local cachedProfessions = nil
local cachedLocalizedProfessions = nil

function Eligibility.RefreshProfessions()
    cachedProfessions, cachedLocalizedProfessions = Compat.GetPlayerProfessions()
    return cachedProfessions, cachedLocalizedProfessions
end

local function GetProfessionsCached()
    if not cachedProfessions then
        Eligibility.RefreshProfessions()
    end
    return cachedProfessions, cachedLocalizedProfessions
end

-- Helper to escape Lua pattern characters from Blizzard global format strings
local function BuildFormatPattern(globalFmt, fallbackPattern)
    if not globalFmt then return fallbackPattern end
    local escaped = string.gsub(globalFmt, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    escaped = string.gsub(escaped, "%%%%s", "(.+)")
    escaped = string.gsub(escaped, "%%%%d", "(%%d+)")
    return "^" .. escaped .. "$"
end

local CLASSES_ALLOWED_PATTERN = BuildFormatPattern(_G.ITEM_CLASSES_ALLOWED, "^Classes: (.+)$")
local REQ_SKILL_PATTERN       = BuildFormatPattern(_G.ITEM_MIN_SKILL, "^Requires (.-) %((%d+)%)$")
local KNOWN_TEXT              = _G.ITEM_SPELL_KNOWN or "Already known"

-- Parse tooltip lines for class restriction, already known, and required profession
local function InspectItemTooltip(itemIDOrLink)
    local lines = Compat.GetItemTooltipLines(itemIDOrLink)
    local info = {
        alreadyKnown = false,
        allowedClasses = nil,
        requiredProfession = nil,
        requiredProfessionRaw = nil,
    }

    for i = 1, #lines do
        local text = lines[i].leftText
        if text and text ~= "" then
            -- 1. Already known check (recipes, pets, mounts, cosmetics)
            if text == KNOWN_TEXT or string.find(text, KNOWN_TEXT, 1, true) or string.find(text, "Already known", 1, true) then
                info.alreadyKnown = true
            end

            -- 2. Class restriction check (e.g. "Classes: Warrior, Paladin")
            local classList = string.match(text, CLASSES_ALLOWED_PATTERN)
            if not classList then
                classList = string.match(text, "^Classes:%s*(.+)$")
            end
            if classList then
                info.allowedClasses = {}
                for cls in string.gmatch(classList, "([^,]+)") do
                    local trimmed = string.lower(strtrim(cls))
                    info.allowedClasses[trimmed] = true
                end
            end

            -- 3. Profession requirement (ignoring numeric skill level!)
            local reqProf = string.match(text, REQ_SKILL_PATTERN)
            if not reqProf then
                reqProf = string.match(text, "^Requires%s+([%a%s]+)%s*%(%d+%)")
            end
            if reqProf then
                local profKey = Compat.NormalizeProfessionName(reqProf)
                if profKey then
                    info.requiredProfession = profKey
                    info.requiredProfessionRaw = strtrim(reqProf)
                end
            end
        end
    end

    return info
end

-- Determine if the local player can select NEED on `itemIDOrLink`.
-- Returns: (canNeed: boolean, reason: string|nil)
function Eligibility.CanNeed(itemIDOrLink)
    if not itemIDOrLink then
        return false, "Invalid item"
    end

    local _, _, _, _, _, _, _, _, equipLoc, _, _, classID, subClassID = Compat.GetItemInfo(itemIDOrLink)
    if not classID then
        -- Fallback to instant info if item isn't fully cached yet
        local _, _, _, instantEquipLoc, _, instantClassID, instantSubClassID = Compat.GetItemInfoInstant(itemIDOrLink)
        equipLoc = instantEquipLoc
        classID = instantClassID
        subClassID = instantSubClassID
    end

    local localizedClass, classFile = UnitClass("player")
    localizedClass = localizedClass and string.lower(localizedClass) or ""

    local tipInfo = InspectItemTooltip(itemIDOrLink)

    -- 1. Already known (recipes, pets, toys, cosmetics)
    if tipInfo.alreadyKnown then
        return false, "Already known"
    end

    -- 2. Class restriction check
    if tipInfo.allowedClasses then
        if not tipInfo.allowedClasses[localizedClass] then
            return false, "Restricted to another class"
        end
    end

    -- 3. Recipe profession check (skill level is intentionally NOT required!)
    if classID == ITEM_CLASS_RECIPE then
        local requiredProf = RECIPE_SUBCLASS_TO_PROF[subClassID] or tipInfo.requiredProfession
        if requiredProf then
            local profs, localizedProfs = GetProfessionsCached()
            local hasProf = profs[requiredProf]
            if not hasProf and tipInfo.requiredProfessionRaw and localizedProfs then
                hasProf = localizedProfs[string.lower(tipInfo.requiredProfessionRaw)]
            end
            if not hasProf then
                local displayName = Compat.PROFESSION_DISPLAY_NAMES[requiredProf] or tipInfo.requiredProfessionRaw or requiredProf
                return false, "Requires profession: " .. displayName
            end
        end
        return true, nil
    end

    -- 4. Weapon proficiency check (acquirable by player's class)
    if classID == ITEM_CLASS_WEAPON and classFile and CLASS_WEAPON_PROFICIENCIES[classFile] then
        if subClassID ~= nil and not CLASS_WEAPON_PROFICIENCIES[classFile][subClassID] then
            return false, "Your class cannot acquire proficiency in this weapon"
        end
        return true, nil
    end

    -- 5. Armor / Shield / Relic proficiency check
    if classID == ITEM_CLASS_ARMOR and classFile and CLASS_ARMOR_PROFICIENCIES[classFile] then
        -- Cloaks, tabards, shirts, trinkets, rings, necks, held-in-offhand are universally wearable unless class-restricted
        if equipLoc == "INVTYPE_CLOAK" or equipLoc == "INVTYPE_TABARD" or equipLoc == "INVTYPE_BODY"
            or equipLoc == "INVTYPE_NECK" or equipLoc == "INVTYPE_FINGER" or equipLoc == "INVTYPE_TRINKET"
            or equipLoc == "INVTYPE_HOLDABLE" then
            return true, nil
        end
        if subClassID ~= nil and not CLASS_ARMOR_PROFICIENCIES[classFile][subClassID] then
            return false, "Your class cannot use this armor type"
        end
        return true, nil
    end

    -- 6. Secondary profession requirement on non-recipe items (e.g., Engineering-only goggles/trinkets)
    if tipInfo.requiredProfession then
        local profs, localizedProfs = GetProfessionsCached()
        local hasProf = profs[tipInfo.requiredProfession]
        if not hasProf and tipInfo.requiredProfessionRaw and localizedProfs then
            hasProf = localizedProfs[string.lower(tipInfo.requiredProfessionRaw)]
        end
        if not hasProf then
            local displayName = Compat.PROFESSION_DISPLAY_NAMES[tipInfo.requiredProfession] or tipInfo.requiredProfessionRaw
            return false, "Requires profession: " .. displayName
        end
    end

    return true, nil
end

-- Determine if the local player can select NEED (ALT) on `itemIDOrLink`.
--   - Only allowed on non-Bind on Pickup items (BoE, BoU, tradeable recipes/gear/cosmetics).
--   - Always disabled on Bind on Pickup items since they cannot be sent to an alt.
local BIND_ON_ACQUIRE = (Enum and Enum.ItemBind and Enum.ItemBind.OnAcquire) or 1
local BOP_TEXT = _G.ITEM_BIND_ON_PICKUP or "Binds when picked up"

function Eligibility.CanNeedAlt(itemIDOrLink)
    if not itemIDOrLink then
        return false, "Invalid item"
    end

    local _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = Compat.GetItemInfo(itemIDOrLink)
    if bindType == BIND_ON_ACQUIRE then
        return false, "Need (Alt) is disabled on Bind on Pickup items"
    end

    -- Secondary tooltip check in case an item's bindType is missing or uncached
    local lines = Compat.GetItemTooltipLines(itemIDOrLink)
    for i = 1, #lines do
        local text = lines[i].leftText
        if text and (text == BOP_TEXT or string.find(text, BOP_TEXT, 1, true) or string.find(text, "Binds when picked up", 1, true)) then
            return false, "Need (Alt) is disabled on Bind on Pickup items"
        end
    end

    if bindType == nil and #lines == 0 then
        -- Not cached yet; wait for item load (will sanitize once cached)
        return false, "Loading item bind info..."
    end

    return true, nil
end

-- Integrity probe & seal
Integrity.SealHandler("CanNeed", Eligibility.CanNeed)
Integrity.RegisterProbe("Eligibility", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:Eligibility
end)
