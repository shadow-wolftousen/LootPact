-- Data/Dungeons.lua
-- Complete WoW: Forever dungeon & boss loot database (Classic + 9 Forever dungeons),
-- ordered by level descending, plus drop filtering (BoP, Blue+ BoE, Recipes, Cosmetics)
-- and runtime discovery for newly added Forever items.

local _, ns = ...
local Compat = ns.Compat
local Hash = ns.Hash

local Data = {}
ns.Data = Data

-- Item class / subclass constants (with safe fallbacks for all client flavors)
local ITEM_CLASS_WEAPON = (Enum and Enum.ItemClass and Enum.ItemClass.Weapon) or 2
local ITEM_CLASS_ARMOR  = (Enum and Enum.ItemClass and Enum.ItemClass.Armor)  or 4
local ITEM_CLASS_RECIPE = (Enum and Enum.ItemClass and Enum.ItemClass.Recipe) or 9
local ITEM_CLASS_MISC   = (Enum and Enum.ItemClass and Enum.ItemClass.Miscellaneous) or 15

local ARMOR_SUBCLASS_COSMETIC = (Enum and Enum.ItemArmorSubclass and Enum.ItemArmorSubclass.Cosmetic) or 5
local MISC_SUBCLASS_PET       = (Enum and Enum.ItemMiscellaneousSubclass and Enum.ItemMiscellaneousSubclass.CompanionPet) or 2
local MISC_SUBCLASS_MOUNT     = (Enum and Enum.ItemMiscellaneousSubclass and Enum.ItemMiscellaneousSubclass.Mount) or 5

local BIND_ON_ACQUIRE = (Enum and Enum.ItemBind and Enum.ItemBind.OnAcquire) or 1
local BIND_ON_EQUIP   = (Enum and Enum.ItemBind and Enum.ItemBind.OnEquip)   or 2
local BIND_ON_USE     = (Enum and Enum.ItemBind and Enum.ItemBind.OnUse)     or 3

local QUALITY_RARE = (Enum and Enum.ItemQuality and Enum.ItemQuality.Rare) or 3

-- ---------------------------------------------------------------------------
-- Drop Qualification Filter (Requirement 2):
--   - Bind on Pickup (BoP)
--   - Blue (Rare) Bind on Equip and higher (quality >= 3 and BoE/BoU)
--   - Recipes (classID == Recipe)
--   - Cosmetics (IsCosmeticItem, Cosmetic armor subclass, shirts/tabards/pets/mounts)
-- ---------------------------------------------------------------------------
function Data.IsQualifyingItemInfo(itemID, quality, classID, subClassID, equipLoc, bindType)
    if not itemID then return false end

    -- Recipes (any quality / bind type)
    if classID == ITEM_CLASS_RECIPE then
        return true
    end

    -- Cosmetics (native flag, cosmetic armor subclass, tabards/shirts, pets/mounts)
    if Compat.IsCosmeticItem(itemID) then
        return true
    end
    if classID == ITEM_CLASS_ARMOR and subClassID == ARMOR_SUBCLASS_COSMETIC then
        return true
    end
    if equipLoc == "INVTYPE_TABARD" or equipLoc == "INVTYPE_BODY" then
        return true
    end
    if classID == ITEM_CLASS_MISC and (subClassID == MISC_SUBCLASS_PET or subClassID == MISC_SUBCLASS_MOUNT) then
        return true
    end

    -- Bind on Pickup (any quality >= Uncommon, or any BoP gear/drop)
    if bindType == BIND_ON_ACQUIRE then
        if not quality or quality >= 2 then
            return true
        end
    end

    -- Blue (Rare) Bind on Equip and higher
    if (bindType == BIND_ON_EQUIP or bindType == BIND_ON_USE) and quality and quality >= QUALITY_RARE then
        return true
    end

    return false
end

-- Check live item by ID or Link; returns (isQualifying, isCached)
function Data.IsQualifyingItem(itemIDOrLink)
    if not itemIDOrLink then return false, false end
    local itemID = type(itemIDOrLink) == "number" and itemIDOrLink or tonumber(string.match(tostring(itemIDOrLink), "item:(%d+)"))
    if not itemID then return false, false end

    local _, _, quality, _, _, _, _, _, equipLoc, _, _, classID, subClassID, bindType = Compat.GetItemInfo(itemIDOrLink)
    if quality == nil then
        -- Not yet cached by client; allow display if curated in DB (paced loader handles server query)
        return Data.IsTrackedItem(itemID), false
    end

    return Data.IsQualifyingItemInfo(itemID, quality, classID, subClassID, equipLoc, bindType), true
end

-- ---------------------------------------------------------------------------
-- Canonical Dungeon & Raid Boss Loot Table (Classic + WoW: Forever Dungeons & Raids)
-- ---------------------------------------------------------------------------
local RAW_DUNGEONS = {
    {
        id = "onyxia",
        instanceID = 249,
        name = "Onyxia's Lair",
        zone = "Dustwallow Marsh",
        minLevel = 60,
        maxLevel = 60,
        isRaid = true,
        raidSize = 40,
        isForever = false,
        bosses = {
            { name = "Onyxia", npcID = 10184, display = 8570, items = { 17966, 18422, 18423, 18705, 17075, 17068, 17064, 16900, 16908, 16914, 16921, 16929, 16939, 16947, 16955, 16963, 17067, 17078, 18205, 18813, 228166, 278551, 228162, 228165, 278550, 279047, 278548, 278552, 278549 } },
        },
    },
    {
        id = "hyjal_summit",
        instanceID = 2981,
        name = "Hyjal Summit",
        zone = "Mount Hyjal",
        minLevel = 60,
        maxLevel = 60,
        isRaid = true,
        raidSize = 20,
        isForever = true,
        bosses = {
            { name = "Bandalar", npcID = 249790, items = { 278202, 278208 } },
            { name = "Ancient of Decay", npcID = 250076, items = { 278271, 279486 } },
            { name = "Time-Lost Battalion", npcID = 3339, items = { 278218, 278269 } },
            { name = "Sylvestris Dusksong", npcID = 257638, items = { 278220, 278219 } },
            { name = "Old Gloomlurker", npcID = 250070, items = { 278227, 278419 } },
            { name = "Gharalis the Abyssal", npcID = 250075, items = { 280206, 278228 } },
            { name = "Kathris the Haunted", npcID = 250077, items = { 278229, 278450 } },
            { name = "Anara Chillwind", npcID = 249787, items = { 278221, 278304 } },
            { name = "Elder Minderel", npcID = 253861, items = { 278317, 278313 } },
            { name = "Tracker Stillwind", npcID = 250074, items = { 278412, 278390 } },
            { name = "Council of Thorns", npcID = 250082, items = { 278443, 278456 } },
            { name = "Nythus the Dreambound", npcID = 250078, items = { 278405, 278475 } },
            { name = "The Wild King", npcID = 250079, items = { 278477, 280213 } },
        },
    },
    {
        id = "barrow_deeps",
        instanceID = 3052,
        name = "The Barrow Deeps",
        zone = "Mount Hyjal",
        minLevel = 60,
        maxLevel = 60,
        isRaid = true,
        raidSize = 10,
        isForever = true,
        bosses = {
            { name = "Chillhowl", npcID = 259867, items = {} },
            { name = "Khalith the Dreadspinner", npcID = 259902, items = {} },
            { name = "Amethrax", npcID = 259907, items = {} },
            { name = "Ravus and Darlissa", npcID = 259905, items = {} },
            { name = "Elder Tangleclaw", npcID = 259904, items = {} },
            { name = "Well of Sorrow", npcID = 259866, items = {} },
            { name = "Del'lynar Songwood", npcID = 259911, items = {} },
            { name = "Sonya Darkhallow", npcID = 259912, items = {} },
        },
    },
    {
        id = "ubrs",
        instanceID = 229,
        name = "Upper Blackrock Spire",
        zone = "Blackrock Mountain",
        minLevel = 59,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Pyroguard Emberseer", npcID = 9816, display = 2172, items = { 17322, 21988, 12905, 12926, 12927, 12929, 16672, 249520 } },
            { name = "Solakar Flamewreath", npcID = 10264, display = 9581, items = { 12589, 12603, 12606, 12609, 16695, 18657 } },
            { name = "Jed Runewatcher", npcID = 10509, display = 9686, items = { 12604, 12605, 12930 } },
            { name = "Goraluk Anvilcrack", npcID = 10899, display = 10222, items = { 13498, 13502, 18047, 18048, 12728, 12834, 12837, 18779 } },
            { name = "Gyth", npcID = 10339, items = { 12952, 12953, 12960, 16669, 22225, 12871, 13522 } },
            { name = "Warchief Rend Blackhand", npcID = 10429, display = 9778, items = { 12630, 12590, 12583, 12587, 12935, 12936, 12939, 12940, 16733, 18102, 18103, 18104, 22247 } },
            { name = "The Beast", npcID = 10430, display = 10193, items = { 19227, 12709, 12963, 12964, 12965, 12966, 12967, 12968, 12969, 16729, 22311, 273109 } },
            { name = "General Drakkisath", npcID = 10363, display = 10115, items = { 16663, 12592, 16666, 16674, 16688, 16690, 16700, 16706, 16721, 16726, 16730, 12602, 13098, 13141, 13142, 22253, 22267, 22268, 22269, 272017 } },
            { name = "Lord Valthalak", npcID = 16042, display = 14308, items = { 22302, 22337, 22342, 22343, 22336, 22340, 22339, 22335 } },
        },
    },
    {
        id = "scholomance",
        instanceID = 289,
        name = "Scholomance",
        zone = "Western Plaguelands",
        minLevel = 58,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Kirtonos", npcID = 10506, display = 7534, items = { 12843, 13955, 13956, 13957, 13960, 13967, 13969, 13983, 14024, 16734 } },
            { name = "Jandice Barov", npcID = 10503, display = 11073, items = { 12843, 13725, 16701, 12808, 18335, 14541, 14545, 14548, 18689, 18690, 22394, 14543 } },
            { name = "Rattlegore", npcID = 11622, display = 12073, items = { 18782, 16711, 12808, 18335, 14528, 14531, 14537, 14538, 14539, 18686 } },
            { name = "Marduk Blackpool", npcID = 10433, display = 10248, items = { 12843, 18692, 14576, 276069, 276071 } },
            { name = "Vectus", npcID = 10432, display = 2606, items = { 12843, 14577, 18691, 273121, 273130, 276072, 276073 } },
            { name = "Kormok", npcID = 16118, display = 16020, items = { 22303, 22326, 22331, 22332, 22333 } },
            { name = "Ras Frostwhisperer", npcID = 10508, display = 7919, items = { 12843, 13626, 12808, 13314, 18335, 20400, 18694, 14487, 18696, 18695, 18693, 14502, 14503, 14522, 13952, 14340, 14525, 16689, 273112, 273125, 2801, 18699 } },
            { name = "Instructor Malicia", npcID = 10505, display = 11069, items = { 12843, 12753, 16710, 18335, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201 } },
            { name = "Doctor Theolen Krastinov", npcID = 11261, display = 10901, items = { 12843, 16684, 18335, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201, 273118, 14617 } },
            { name = "Lorekeeper Polkelt", npcID = 10901, display = 11492, items = { 22206, 12753, 16705, 12808, 18335, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201 } },
            { name = "The Ravenian", npcID = 10507, display = 10433, items = { 12843, 12753, 16716, 12808, 18335, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201 } },
            { name = "Lord Alexei Barov", npcID = 10504, display = 11072, items = { 12843, 16722, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201 } },
            { name = "Lady Illucia Barov", npcID = 10502, display = 11835, items = { 12843, 12753, 12808, 18335, 14611, 14612, 14614, 14615, 14616, 14620, 14621, 14622, 14623, 14624, 14626, 14629, 14631, 14632, 14633, 14636, 14637, 14638, 14640, 14641, 18680, 18681, 18682, 18683, 18684, 23200, 23201 } },
            { name = "Darkmaster Gandling", npcID = 1853, display = 11070, items = { 12843, 21525, 19276, 13937, 13398, 13938, 13944, 13951, 13953, 13964, 16667, 16677, 16686, 16693, 16698, 16707, 16720, 16727, 16731, 22433 } },
        },
    },
    {
        id = "stratholme",
        instanceID = 329,
        name = "Stratholme",
        zone = "Eastern Plaguelands",
        minLevel = 58,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Skul", npcID = 10393, display = 2606, items = { 12843, 13394, 13395, 13396 } },
            { name = "Hearthsinger Forresten", npcID = 10558, display = 10482, items = { 12843, 13378, 13379, 13383, 13384, 16682 } },
            { name = "Postmaster Malown", npcID = 11143, display = 10669, items = { 12843, 13390, 13388, 13389, 13391, 13392, 13393 } },
            { name = "The Unforgiven", npcID = 10516, display = 10771, items = { 12843, 13404, 13405, 13408, 13409, 16717 } },
            { name = "Timmy the Cruel", npcID = 10808, display = 571, items = { 12843, 13400, 13401, 13402, 13403, 16724 } },
            { name = "Malor the Zealous", npcID = 11032, display = 10458, items = { 18335, 19282, 19233, 19236, 19273, 19284, 19281, 19272, 19265, 18745, 18742, 276397, 276398, 276399 } },
            { name = "Crimson Hammersmith", npcID = 11120, display = 10637, items = { 13351, 18781, 276403, 276404, 276419 } },
            { name = "Cannon Master Willey", npcID = 10997, display = 10674, items = { 13377, 21524, 13380, 13381, 13382, 16708, 18721, 22403, 22404, 22405, 22406, 22407 } },
            { name = "Archivist Galford", npcID = 10811, display = 10544, items = { 22206, 13385, 13386, 13387, 16692, 18716 } },
            { name = "Balnazzar", npcID = 10813, display = 10691, items = { 13250, 13353, 12103, 13348, 13358, 13359, 13360, 13369, 16725, 18717, 18718, 18720 } },
            { name = "Jarien and Sothos", npcID = 16101, items = { 22327, 22301, 22329, 22334, 22328, 21984, 22046 } },
            { name = "Ezra Grimm", npcID = 11058, items = { 276394, 276395, 276396, 273117, 273129 } },
            { name = "Nerub'enkan", npcID = 10437, display = 9793, items = { 12843, 13508, 13529, 13530, 13531, 13532, 13533, 16675, 18738, 18739, 18740 } },
            { name = "Stonespine", npcID = 10809, display = 7856, items = { 12843, 13397, 13399, 13954 } },
            { name = "Baroness Anastari", npcID = 10436, display = 10698, items = { 12843, 13514, 13534, 13535, 13537, 13538, 13539, 16704, 18728, 18729, 18730, 273124, 273131 } },
            { name = "Black Guard Swordsmith", npcID = 11121, display = 775, items = { 13350, 18783, 276434, 276455, 276456 } },
            { name = "Maleki the Pallid", npcID = 10438, display = 10546, items = { 12843, 13509, 13524, 13525, 13526, 13527, 13528, 16691, 18734, 18735, 18737 } },
            { name = "Magistrate Barthilas", npcID = 10435, display = 10433, items = { 12382, 12843, 13376, 18722, 18725, 18726, 18727, 23198 } },
            { name = "Ramstein the Gorger", npcID = 10439, display = 12818, items = { 12735, 12843, 15880, 16737, 13372, 13373, 13374, 13375, 13515, 18723 } },
            { name = "Baron Rivendare", npcID = 10440, display = 10729, items = { 12843, 13251, 13335, 13505, 16668, 16678, 16687, 16694, 16699, 16709, 16719, 16728, 16732, 13340, 13344, 13345, 13346, 13349, 13361, 13368, 22408, 22409, 22410, 22411, 22412 } },
        },
    },
    {
        id = "the_shaper_s_terrace",
        instanceID = 3001,
        name = "The Shaper's Terrace",
        zone = "Un'Goro Crater",
        minLevel = 58,
        maxLevel = 60,
        isForever = true,
        bosses = {
            { name = "Titanosaur", npcID = 253201, items = { 280009, 280011, 280010 } },
            { name = "Ravasaur Hunters", npcID = 261811, items = { 280014, 280013, 280012 } },
            { name = "Thunderhoof", npcID = 261812, items = { 280018, 280020, 280019 } },
            { name = "Venomridge", npcID = 261813, items = { 280015, 280017, 280016 } },
            { name = "Direhorn Matriarch", npcID = 262127, items = { 280045, 280022, 280021 } },
            { name = "Cinder", npcID = 261974, items = { 280029, 280028 } },
            { name = "King Op", items = { 280026 } },
            { name = "Snowtalon", npcID = 262297, items = { 280026, 280027 } },
            { name = "Bolt", npcID = 262081, items = { 280031, 280032 } },
            { name = "Vitrix", npcID = 272561, items = { 280032, 280026, 280031, 280029, 280027, 280028 } },
            { name = "Nanaya", npcID = 261809, items = { 280023, 280025, 280024, 273128, 273116 } },
        },
    },
    {
        id = "dire_maul_north",
        instanceID = 429,
        name = "Dire Maul (North)",
        zone = "Feralas",
        minLevel = 56,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Guard Mol'dar", npcID = 14326, display = 11561, items = { 18250, 18450, 18451, 18458, 18459, 18460, 18462, 18463, 18464, 18493, 18494, 18496, 18497, 18498 } },
            { name = "Stomper Kreeg", npcID = 14322, display = 11545, items = { 18425 } },
            { name = "Guard Fengus", npcID = 14321, display = 11561, items = { 18250, 18450, 18451, 18458, 18459, 18460, 18462, 18463, 18464 } },
            { name = "Guard Slip'kik", npcID = 14323, display = 11561, items = { 18250, 18450, 18451, 18458, 18459, 18460, 18462, 18463, 18464, 18493, 18494, 18496, 18497, 18498 } },
            { name = "Captain Kromcrush", npcID = 14325, display = 11564, items = { 18250, 18502, 18503, 18505, 18507 } },
            { name = "Cho'Rush the Observer", npcID = 14324, display = 11537, items = { 18483, 18484, 18485, 18490 } },
            { name = "King Gordok", npcID = 11501, display = 11583, items = { 18780, 19258, 18520, 18521, 18522, 18523, 18524, 18525, 18526, 18527, 272022 } },
            { name = "Lord Hel'nurath", npcID = 14506, display = 14556, items = { 18754, 18755, 18756, 18757 } },
        },
    },
    {
        id = "dire_maul_west",
        instanceID = 429,
        name = "Dire Maul (West)",
        zone = "Feralas",
        minLevel = 56,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Tendris Warpwood", npcID = 11489, display = 14383, items = { 18352, 18353, 18390, 18393, 273120 } },
            { name = "Illyanna Ravenoak", npcID = 11488, display = 11270, items = { 22206, 18347, 18349, 18383, 18386 } },
            { name = "Magister Kalendris", npcID = 11487, display = 14384, items = { 18374, 18397, 18350, 18351, 18371 } },
            { name = "Tsu'zee", npcID = 11467, display = 11250, items = { 18345, 18346, 18387 } },
            { name = "Immol'thar", npcID = 11496, display = 14173, items = { 18370, 18372, 18377, 18379, 18381, 18384, 18385, 18389, 18391, 18394 } },
            { name = "Prince Tortheldrin", npcID = 11486, display = 11256, items = { 21525, 18373, 18375, 18376, 18378, 18380, 18382, 18388, 18392, 18395, 18396, 272021 } },
        },
    },
    {
        id = "blackmaw_hold",
        instanceID = 2974,
        name = "Blackmaw Hold",
        zone = "Azshara",
        minLevel = 55,
        maxLevel = 60,
        isForever = true,
        bosses = {
            { name = "Withermaw", npcID = 247195, items = { 280062, 280063, 280064, 249697 } },
            { name = "Impaan the Imprisoner", npcID = 247206, items = { 280056, 280057, 280058 } },
            { name = "Elder Shaman Bloodmane", npcID = 247209, items = { 280068, 280069, 280070, 276893 } },
            { name = "Bonesnout the Unbroken", npcID = 247198, items = { 280059, 280060, 280061, 249696 } },
            { name = "Varrox Bleakhoof", npcID = 247234, items = { 280074, 280075, 280076, 249692 } },
            { name = "Blackmaw Behemoth", npcID = 247207, items = { 280065, 280066, 280067 } },
            { name = "Unbound Spirit", npcID = 247231, items = { 280071, 280072, 280073 } },
            { name = "Moontouched Wanderer", npcID = 269104, items = { 280079, 280080 } },
            { name = "Tunnelweb Matriarch", npcID = 250034, items = { 280085, 280086 } },
            { name = "Mopes", npcID = 247412, items = { 280081, 280082 } },
            { name = "Sabella No-Eyes", npcID = 269151, items = { 280083, 280084 } },
            { name = "Gortek the Apprentice", npcID = 269111, items = { 280078, 280077 } },
        },
    },
    {
        id = "lbrs",
        instanceID = 229,
        name = "Lower Blackrock Spire",
        zone = "Blackrock Mountain",
        minLevel = 55,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Highlord Omokk", npcID = 9196, display = 11565, items = { 12336, 13166, 13167, 13168, 13169, 13170, 16670 } },
            { name = "Shadow Hunter Vosh'gajin", npcID = 9236, display = 9732, items = { 13352, 12654, 12651, 12653, 12626, 13255, 13257, 16712 } },
            { name = "War Master Voone", npcID = 9237, display = 9733, items = { 13173, 21524, 12335, 12582, 13177, 13179, 16676, 22231 } },
            { name = "Mother Smolderweb", npcID = 10596, display = 9929, items = { 13183, 16715, 13213, 13244, 249521 } },
            { name = "Urok Doomhowl", npcID = 10584, display = 11583, items = { 18784, 13178, 13258, 13259, 22232 } },
            { name = "Quartermaster Zigris", npcID = 9736, display = 9738, items = { 13252, 13253, 273115 } },
            { name = "Halycon", npcID = 10220, display = 9567, items = { 13210, 13211, 13212, 22313 } },
            { name = "Gizrul the Slavener", npcID = 10268, display = 9564, items = { 16718, 13205, 13206, 13208 } },
            { name = "Overlord Wyrmthalak", npcID = 9568, display = 8711, items = { 12780, 12337, 13143, 13161, 13162, 13163, 16679, 22321, 13164, 272018 } },
        },
    },
    {
        id = "dire_maul_east",
        instanceID = 429,
        name = "Dire Maul (East)",
        zone = "Feralas",
        minLevel = 54,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Pusillin", npcID = 14354, display = 7552, items = { 18261, 18316, 18320 } },
            { name = "Zevrim Thornhoof", npcID = 11490, display = 11335, items = { 18313, 18323, 18306, 18308, 18319 } },
            { name = "Hydrospawn", npcID = 13280, display = 5489, items = { 18299, 18317, 18322, 7080, 18324, 19268, 18305, 18307, 18401 } },
            { name = "Lethtendris", npcID = 14327, display = 14378, items = { 18426, 18311, 18301, 18302, 18325, 18354 } },
            { name = "Alzzin the Wildshaper", npcID = 11492, display = 14416, items = { 18309, 18310, 18312, 18314, 18315, 18318, 18321, 18326, 18327, 18328, 272020 } },
            { name = "Isalien", npcID = 16097, items = { 22304, 22314, 22315, 22345, 22401, 22472, 21984, 22046 } },
        },
    },
    {
        id = "blackrock_depths",
        instanceID = 230,
        name = "Blackrock Depths",
        zone = "Blackrock Mountain",
        minLevel = 52,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "High Interrogator Gerstahn", npcID = 9018, display = 8761, items = { 11446, 11624, 11625, 11626, 22240 } },
            { name = "Lord Roccor", npcID = 9025, display = 5781, items = { 11446, 11630, 11631, 11632, 22234, 22397 } },
            { name = "Houndmaster Grebmar", npcID = 9319, display = 9212, items = { 11446, 11628, 11629, 11623, 11627 } },
            { name = "Ring of Law", items = { 11633, 11634, 11635, 11662, 11665, 11675, 11677, 11678, 11679, 11685, 11686, 11702, 11703, 11722, 11726, 11728, 11729, 11730, 11731, 11824, 22257, 22266, 22270, 22271, 22305, 22317, 22318, 22330, 277117 } },
            { name = "Pyromancer Loregrain", npcID = 9024, display = 8762, items = { 11446, 11750, 11747, 11748, 11749 } },
            { name = "Lord Incendius", npcID = 9017, display = 1204, items = { 11126, 21987, 11446, 19268, 11764, 11765, 11766, 11767 } },
            { name = "Warder Stilgiss", npcID = 9041, display = 9089, items = { 11446, 11782, 11783, 11784, 22241 } },
            { name = "Fineous Darkvire", npcID = 9056, display = 8704, items = { 10999, 11446, 11839, 11841, 11842, 22223 } },
            { name = "Bael'Gar", npcID = 9016, display = 12162, items = { 11446, 11805, 11807, 11802, 11803 } },
            { name = "General Angerforge", npcID = 9033, display = 8756, items = { 11464, 11446, 11810, 11816, 11817, 11820, 11821 } },
            { name = "Golem Lord Argelmach", npcID = 8983, display = 8759, items = { 11268, 11465, 11446, 11819, 11669, 11822, 11823, 273113, 273127 } },
            { name = "Hurley Blackbreath", npcID = 9537, display = 8658, items = { 11312, 11446, 11735, 18043, 18044, 22275 } },
            { name = "Phalanx", npcID = 9502, display = 8177, items = { 11446, 11744, 11745, 22212, 276879 } },
            { name = "Ribbly Screwspigot", npcID = 9543, display = 8667, items = { 11313, 11446, 2662, 2663, 11742 } },
            { name = "Plugger Spazzring", npcID = 9499, display = 8652, items = { 11446, 12791, 12793, 276877 } },
            { name = "The Vault", items = {} },
            { name = "Ambassador Flamelash", npcID = 9156, display = 8329, items = { 11446, 11809, 11832, 11808, 11812, 11814, 273122 } },
            { name = "The Seven", items = { 11920, 11921, 11922, 11923, 11925, 11926, 11927, 11929 } },
            { name = "Magmus", npcID = 9938, display = 12162, items = { 11446, 11746, 11935, 22208, 22395, 22400 } },
            { name = "Princess Moira Bronzebeard", npcID = 8929, display = 8705, items = { 22206, 11446, 12553, 12554, 12556, 12557 } },
            { name = "Emperor Dagran Thaurissan", npcID = 9019, display = 8807, items = { 21524, 11446, 11684, 11815, 11924, 11928, 11930, 11931, 11932, 11933, 11934, 22204, 22207 } },
        },
    },
    {
        id = "sunken_temple",
        instanceID = 109,
        name = "Sunken Temple",
        zone = "Swamp of Sorrows",
        minLevel = 50,
        maxLevel = 60,
        isForever = false,
        bosses = {
            { name = "Atal'alarion", npcID = 8580, display = 7873, items = { 10799, 10800, 10798 } },
            { name = "Atal'ai Defenders", items = { 10783, 10784, 10785, 10786, 10787, 10788 } },
            { name = "Jammal'an the Prophet", npcID = 5710, display = 6708, items = { 6212, 10808, 10806, 10807, 273119 } },
            { name = "Ogom the Wretched", npcID = 5711, items = { 10803, 10804, 10805 } },
            { name = "Weaver", npcID = 5720, display = 6375, items = { 10795, 10796, 10797, 12243, 12463, 12464, 12465, 12466 } },
            { name = "Dreamscythe", npcID = 5721, display = 7553, items = { 10795, 10796, 10797, 12243, 12463, 12464, 12465, 12466 } },
            { name = "Hazzas", npcID = 5722, display = 9584, items = { 10795, 10796, 10797, 12243, 12463, 12464, 12465, 12466 } },
            { name = "Morphaz", npcID = 5719, display = 7975, items = { 20025, 10795, 10796, 10797, 12243, 12463, 12464, 12465, 12466 } },
            { name = "Shade of Eranikus", npcID = 5709, display = 7806, items = { 10454, 10837, 10828, 10847, 10836, 10835, 10833, 10829 } },
            { name = "Avatar of Hakkar", npcID = 8443, display = 8053, items = { 10844, 10838, 12462, 10846, 10845, 10843, 10842 } },
        },
    },
    {
        id = "alcaz_prison",
        instanceID = 2994,
        name = "Alcaz Prison",
        zone = "Dustwallow Marsh",
        minLevel = 48,
        maxLevel = 55,
        isForever = true,
        bosses = {
            { name = "Overseer Wrex", npcID = 255391, items = { 276732, 276733, 276734, 263992 } },
            { name = "Tidemistress Ca'zass", npcID = 255997, items = { 276735, 276736, 276737, 273883 } },
            { name = "Katerina the Cleaner", npcID = 257016, items = { 276738, 276739, 276740 } },
            { name = "The Questioner", npcID = 256236, items = { 276741, 276742, 276743, 274029 } },
            { name = "Blazeroar", npcID = 255702, items = { 276744, 276745, 276746, 276890 } },
        },
    },
    {
        id = "maraudon",
        instanceID = 349,
        name = "Maraudon",
        zone = "Desolace",
        minLevel = 46,
        maxLevel = 55,
        isForever = false,
        bosses = {
            { name = "Noxxion", npcID = 13282, display = 11172, items = { 17702, 17745, 17744, 17746 } },
            { name = "Razorlash", npcID = 12258, display = 12389, items = { 17748, 17749, 17750, 17751 } },
            { name = "Tinkerer Gizlock", npcID = 13601, display = 7125, items = { 17717, 17718, 17719 } },
            { name = "Lord Vyletongue", npcID = 12236, display = 12334, items = { 17703, 17752, 17754, 17755, 275864 } },
            { name = "Celebras the Cursed", npcID = 12225, display = 12350, items = { 17738, 17739, 17740 } },
            { name = "Landslide", npcID = 12203, display = 12293, items = { 17734, 17736, 17737, 17943 } },
            { name = "Rotgrip", npcID = 13596, display = 13589, items = { 17730, 17728, 17732 } },
            { name = "Princess Theradras", npcID = 12201, display = 12292, items = { 17713, 17714, 17780, 17766, 17715, 17711, 17710, 17707 } },
            { name = "Meshlok the Harvester", npcID = 12237, display = 9014, items = { 17741, 17742, 17767 } },
        },
    },
    {
        id = "zul_farrak",
        instanceID = 209,
        name = "Zul'Farrak",
        zone = "Tanaris",
        minLevel = 44,
        maxLevel = 54,
        isForever = false,
        bosses = {
            { name = "Hydromancer Velratha", npcID = 7795, display = 6685, items = { 10661, 9234, 8623, 9243, 274651, 274652, 274653 } },
            { name = "Gahz'rilla", npcID = 7273, display = 7271, items = { 8707, 9467, 9469, 274657 } },
            { name = "Antu'sul", npcID = 8127, display = 7353, items = { 9639, 9379, 9243, 9640, 9641 } },
            { name = "Theka the Martyr", npcID = 7272, display = 6696, items = { 10660, 8623, 9243, 274641, 274638, 274639 } },
            { name = "Witch Doctor Zum'rah", npcID = 7271, display = 6434, items = { 18083, 18082, 9243, 274642 } },
            { name = "Nekrum Gutchewer", npcID = 7796, display = 6690, items = { 9471, 8623, 9243, 274643, 274644, 274645 } },
            { name = "Shadowpriest Sezz'ziz", npcID = 7275, display = 6441, items = { 9243, 9475, 9474, 9470, 9473 } },
            { name = "Chief Ukorz Sandscalp", npcID = 7267, display = 6439, items = { 9476, 11086, 9243, 9477, 9478, 9479 } },
            { name = "Zerillis", npcID = 10082, items = { 274658, 12470 } },
            { name = "Sandarr Dunereaver", npcID = 10080, items = { 274660, 274659 } },
            { name = "Dustwraith", npcID = 10081, items = { 12471, 12469 } },
        },
    },
    {
        id = "uldaman",
        instanceID = 70,
        name = "Uldaman",
        zone = "Badlands",
        minLevel = 41,
        maxLevel = 51,
        isForever = false,
        bosses = {
            { name = "Revelosh", npcID = 6910, display = 5945, items = { 9387, 9388, 9389, 9390 } },
            { name = "The Lost Dwarves", npcID = 6906, items = { 9401, 9400, 9399, 9404, 9403, 9394, 9398 } },
            { name = "Ironaya", npcID = 7228, display = 6089, items = { 9408, 9407, 9409, 274484 } },
            { name = "Obsidian Sentinel", npcID = 7023, display = 5285, items = { 8053, 274430, 274428, 274425, 274485, 251400 } },
            { name = "Ancient Stone Keeper", npcID = 7206, display = 10798, items = { 9410, 9411, 274431 } },
            { name = "Galgann Firehammer", npcID = 7291, display = 6059, items = { 11311, 9412, 9419, 11310 } },
            { name = "Grimlok", npcID = 4854, display = 11165, items = { 7670, 9416, 9414, 9415 } },
            { name = "Archaedas", npcID = 2748, display = 5988, items = { 7672, 11118, 9413, 9418, 274432 } },
        },
    },
    {
        id = "krol_dok_stronghold",
        instanceID = 3039,
        name = "Krol'dok Stronghold",
        zone = "The Riverglades",
        minLevel = 40,
        maxLevel = 47,
        isForever = true,
        bosses = {
            { name = "Slavecrusher Grox", npcID = 258966, items = { 274996, 274997, 274995, 273101 } },
            { name = "Twilight Commander Zarmok", npcID = 258972, items = { 274999, 274998, 275000 } },
            { name = "Handler Ashka", npcID = 259281, items = { 275001, 275002, 275003 } },
            { name = "Nar'gurk", npcID = 258964, items = { 267104, 275004, 275006, 275005 } },
            { name = "Bossman Toof", npcID = 264773, items = { 286429, 286428, 286430 } },
            { name = "Kroog", npcID = 262716, items = { 279863, 279857 } },
            { name = "Overseer Mugg", npcID = 258968, items = { 275007, 275009, 275008, 267086, 271721, 275010 } },
        },
    },
    {
        id = "sm_cathedral",
        instanceID = 189,
        name = "Scarlet Monastery (Cathedral)",
        zone = "Tirisfal Glades",
        minLevel = 38,
        maxLevel = 46,
        isForever = false,
        bosses = {
            { name = "High Inquisitor Fairbanks", npcID = 4542, display = 2605, items = { 19507, 19508, 19509 } },
            { name = "Scarlet Commander Mograine", npcID = 3976, items = { 7724, 7726, 7723, 10330 } },
            { name = "High Inquisitor Whitemane", npcID = 3977, display = 2043, items = { 7721, 7720, 7722 } },
        },
    },
    {
        id = "razorfen_downs",
        instanceID = 129,
        name = "Razorfen Downs",
        zone = "Thousand Needles",
        minLevel = 37,
        maxLevel = 46,
        isForever = false,
        bosses = {
            { name = "Tuten'kash", npcID = 7355, display = 7845, items = { 10775, 10776, 10777 } },
            { name = "Plaguemaw the Rotting", npcID = 7356, display = 6124, items = { 10760, 10766, 274380 } },
            { name = "Mordresh Fire Eye", npcID = 7357, display = 8055, items = { 10769, 10770, 10771 } },
            { name = "Ragglesnout", npcID = 7354, display = 11382, items = { 10758, 10767, 10768 } },
            { name = "Glutton", npcID = 8567, display = 7864, items = { 10772, 10774, 274385 } },
            { name = "Amnennar the Coldbringer", npcID = 7358, display = 7971, items = { 10420, 10761, 10762, 10763, 10764, 10765, 274381 } },
        },
    },
    {
        id = "sm_armory",
        instanceID = 189,
        name = "Scarlet Monastery (Armory)",
        zone = "Tirisfal Glades",
        minLevel = 36,
        maxLevel = 44,
        isForever = false,
        bosses = {
            { name = "Herod", npcID = 3975, display = 2041, items = { 10330, 7717, 7718, 7719, 274295 } },
        },
    },
    {
        id = "the_drowned_city",
        instanceID = 2970,
        name = "The Drowned City",
        zone = "Stranglethorn Vale",
        minLevel = 35,
        maxLevel = 42,
        isForever = true,
        bosses = {
            { name = "Zul'Alai", npcID = 258905, items = { 274600, 274599, 274598, 271718 } },
            { name = "Var'Taka", npcID = 258924, items = { 274602, 274613, 274601, 271718 } },
            { name = "Captain Dreadrise", npcID = 260042, items = { 274605, 274603, 274604, 271718 } },
            { name = "Primeval Elemental", npcID = 263886, items = { 274612, 274615, 274611, 271718 } },
            { name = "Deathless Marrow", npcID = 260202, items = { 274606, 274614, 274607, 271718 } },
            { name = "Min'loth the Serpent", npcID = 260243, items = { 274609, 274608, 274610, 271718 } },
            { name = "Umbra", npcID = 264172, items = { 286662, 286658, 271718 } },
            { name = "Gill", npcID = 264177, items = { 286649, 286646, 271718 } },
            { name = "\"Pyromancer\" Braxton", npcID = 260468, items = { 286650, 286651, 271718 } },
            { name = "Deathless Guardians", items = {} },
        },
    },
    {
        id = "sm_library",
        instanceID = 189,
        name = "Scarlet Monastery (Library)",
        zone = "Tirisfal Glades",
        minLevel = 33,
        maxLevel = 41,
        isForever = false,
        bosses = {
            { name = "Houndmaster Loksey", npcID = 3974, display = 2040, items = { 7756, 3456, 7710, 274292, 273109 } },
            { name = "Arcanist Doan", npcID = 6487, display = 5266, items = { 7711, 7712, 7713, 7714, 274293, 274294 } },
        },
    },
    {
        id = "sm_graveyard",
        instanceID = 189,
        name = "Scarlet Monastery (Graveyard)",
        zone = "Tirisfal Glades",
        minLevel = 30,
        maxLevel = 38,
        isForever = false,
        bosses = {
            { name = "Interrogator Vishas", npcID = 3983, display = 2044, items = { 7682, 7683, 274290 } },
            { name = "Bloodmage Thalnos", npcID = 4543, display = 11396, items = { 7684, 7685, 274291 } },
            { name = "Azshir the Sleepless", npcID = 6490, display = 5534, items = { 7709, 7708, 7731 } },
            { name = "Fallen Champion", npcID = 6488, display = 5230, items = { 7691, 7690, 7689 } },
            { name = "Ironspine", npcID = 6489, display = 5231, items = { 7688, 7687, 7686 } },
        },
    },
    {
        id = "gnomeregan",
        instanceID = 90,
        name = "Gnomeregan",
        zone = "Dun Morogh",
        minLevel = 29,
        maxLevel = 38,
        isForever = false,
        bosses = {
            { name = "Grubbis", npcID = 7361, display = 6533, items = { 9445, 274043, 274042 } },
            { name = "Viscous Fallout", npcID = 7079, display = 5497, items = { 9454, 9453, 9452 } },
            { name = "Electrocutioner 6000", npcID = 6235, display = 6915, items = { 9447, 9448, 9446, 9327 } },
            { name = "Crowd Pummeler 9-60", npcID = 6229, display = 6774, items = { 9450, 9449, 9327, 274068, 274049 } },
            { name = "Mekgineer Thermaplugg", npcID = 7800, display = 6980, items = { 9461, 9458, 9459, 9492, 9327 } },
            { name = "Dark Iron Ambassador", npcID = 6228, display = 6669, items = { 9455, 9456, 9457 } },
        },
    },
    {
        id = "razorfen_kraul",
        instanceID = 47,
        name = "Razorfen Kraul",
        zone = "The Barrens",
        minLevel = 29,
        maxLevel = 38,
        isForever = false,
        bosses = {
            { name = "Roogug", npcID = 6168, display = 6110, items = { 274155, 274152, 274149 } },
            { name = "Aggem Thorncurse", npcID = 4424, display = 6097, items = { 274158, 6681, 274159 } },
            { name = "Razorfen Spearhide", npcID = 4438, items = { 6679 } },
            { name = "Death Speaker Jargba", npcID = 4428, display = 4644, items = { 6682, 6685, 2816 } },
            { name = "Overlord Ramtusk", npcID = 4420, display = 4652, items = { 6686, 6687, 274161 } },
            { name = "Agathelos the Raging", npcID = 4422, display = 2450, items = { 6690, 6691, 274160 } },
            { name = "Charlga Razorflank", npcID = 4421, display = 4642, items = { 5792, 5793, 17008, 6693, 6694, 6692, 273103 } },
            { name = "Blind Hunter", npcID = 4425, display = 4735, items = { 6695, 6697, 6696 } },
            { name = "Earthcaller Halmgar", npcID = 4842, display = 6102, items = { 6689, 6688 } },
        },
    },
    {
        id = "city_of_dalaran",
        instanceID = 2959,
        name = "City of Dalaran",
        zone = "Alterac Mountains",
        minLevel = 28,
        maxLevel = 35,
        isForever = true,
        bosses = {
            { name = "Atrexis the Grave Knight", npcID = 247126, display = 145787, items = { 273036, 273032, 273033 } },
            { name = "Lyn the Ignored", npcID = 247032, display = 130235, items = { 273054, 273053, 273055 } },
            { name = "Arcane Anomaly", npcID = 245999, display = 129891, items = { 273031, 273034, 273035 } },
            { name = "Mana Devourer", npcID = 246008, display = 129895, items = { 273040, 273042, 273041 } },
            { name = "Fel Ancient", npcID = 246003, display = 129894, items = { 273039, 273038, 273037 } },
            { name = "Unstable Sentinel", npcID = 246017, display = 129954, items = { 273046, 273048, 273047, 273099 } },
            { name = "Arcanic Enigma", npcID = 246016, display = 129900, items = { 273045, 273044, 273043 } },
            { name = "Shade of the Archmage", npcID = 246020, display = 130061, items = { 273052, 273051, 273049, 273103 } },
            { name = "Mana Elemental", npcID = 14689, display = 14253, items = {} },
            { name = "Mana Wraith", items = {} },
        },
    },
    {
        id = "excavation_site_wetlands",
        instanceID = 2998,
        name = "Excavation Site: Wetlands",
        zone = "Wetlands",
        minLevel = 26,
        maxLevel = 33,
        isForever = true,
        bosses = {
            { name = "Saltspine", npcID = 260322, items = { 273023, 273024, 273022 } },
            { name = "Shadetooth", npcID = 260325, items = { 273025, 273026, 273106, 273027 } },
            { name = "Relic Guardian", npcID = 260326, items = { 273030, 273029, 273028, 273097, 270865, 270866 } },
            { name = "Highland Horror", items = {} },
        },
    },
    {
        id = "blackfathom_deeps",
        instanceID = 48,
        name = "Blackfathom Deeps",
        zone = "Ashenvale",
        minLevel = 24,
        maxLevel = 32,
        isForever = false,
        bosses = {
            { name = "Ghamoo-ra", npcID = 4887, display = 5027, items = { 6908, 6907, 273839 } },
            { name = "Lady Sarevess", npcID = 4831, display = 4979, items = { 888, 11121, 3078 } },
            { name = "Gelihast", npcID = 6243, display = 1773, items = { 6905, 6906, 273840, 273141, 1470 } },
            { name = "Lorgus Jett", npcID = 12902, display = 12822, items = { 273843, 273841, 273842 } },
            { name = "Baron Aquanis", npcID = 12876, items = { 16782 } },
            { name = "Old Serra'kis", npcID = 4830, display = 1816, items = { 6901, 6902, 6904 } },
            { name = "Twilight Lord Kelris", npcID = 4832, display = 4939, items = { 5881, 1155, 6903, 273846 } },
            { name = "Aku'mai", npcID = 4829, display = 2837, items = { 6910, 6911, 6909 } },
        },
    },
    {
        id = "stormwind_stockades",
        instanceID = 34,
        name = "Stormwind Stockades",
        zone = "Stormwind City",
        minLevel = 24,
        maxLevel = 32,
        isForever = false,
        bosses = {
            { name = "Targorr the Dread", npcID = 1696, display = 517, items = { 3630, 273804, 273805, 273806 } },
            { name = "Kam Deepfury", npcID = 1666, display = 825, items = { 3640, 2280, 273808, 273807 } },
            { name = "Hamhock", npcID = 1717, display = 3250, items = { 273809, 273810, 273811 } },
            { name = "Dextren Ward", npcID = 1663, display = 2149, items = { 3628, 273817, 273819, 273820 } },
            { name = "Bazil Thredd", npcID = 1716, display = 1621, items = { 2926, 273824, 273825, 273827, 273829 } },
            { name = "Bruegal Ironknuckle", npcID = 1720, display = 2142, items = { 3228, 2941, 2942 } },
        },
    },
    {
        id = "shadowfang_keep",
        instanceID = 33,
        name = "Shadowfang Keep",
        zone = "Silverpine Forest",
        minLevel = 20,
        maxLevel = 30,
        isForever = false,
        bosses = {
            { name = "Rethilgore", npcID = 3914, display = 524, items = { 273456, 273457, 5254 } },
            { name = "Razorclaw the Butcher", npcID = 3886, display = 524, items = { 6226, 6633, 1292, 273096 } },
            { name = "Baron Silverlaine", npcID = 3887, display = 3222, items = { 6323, 6321, 273637 } },
            { name = "Commander Springvale", npcID = 4278, display = 3223, items = { 3191, 6320, 273643, 273105 } },
            { name = "Odo the Blindwatcher", npcID = 4279, display = 522, items = { 6319, 6318, 273645 } },
            { name = "Fenrus the Devourer", npcID = 4274, display = 2352, items = { 6340, 3230, 273646 } },
            { name = "Wolf Master Nandos", npcID = 3927, display = 11179, items = { 3748, 6314, 273647 } },
            { name = "Archmage Arugal", npcID = 4275, display = 2353, items = { 5442, 6324, 6392, 6220 } },
            { name = "Deathsworn Captain", npcID = 3872, display = 3224, items = { 6642, 6641 } },
        },
    },
    {
        id = "deadmines",
        instanceID = 36,
        name = "Deadmines",
        zone = "Westfall",
        minLevel = 17,
        maxLevel = 26,
        isForever = false,
        bosses = {
            { name = "Rhahk'Zor", npcID = 644, display = 14403, items = { 872, 5187, 273289, 251363 } },
            { name = "Sneed", npcID = 643, display = 7125, items = { 5195, 5194, 2169, 1937, 273293, 285292, 273092 } },
            { name = "Miner Johnson", npcID = 3586, display = 556, items = { 5443, 5444 } },
            { name = "Gilnid", npcID = 1763, display = 7124, items = { 5199, 1156, 273297, 273086 } },
            { name = "Captain Greenskin", npcID = 647, display = 7113, items = { 5201, 5200, 10403 } },
            { name = "Mr. Smite", npcID = 646, display = 2026, items = { 5192, 5196, 7230, 284715 } },
            { name = "Cookie", npcID = 645, display = 1305, items = { 5197, 5198, 11982, 273298, 273102 } },
            { name = "Edwin VanCleef", npcID = 639, display = 2029, items = { 2874, 3637, 5193, 5202, 5191, 10399, 253940 } },
        },
    },
    {
        id = "wailing_caverns",
        instanceID = 43,
        name = "Wailing Caverns",
        zone = "The Barrens",
        minLevel = 15,
        maxLevel = 24,
        isForever = false,
        bosses = {
            { name = "Lady Anacondra", npcID = 3671, display = 4313, items = { 9739, 10412, 5404, 273088, 6446, 273098 } },
            { name = "Lord Cobrahn", npcID = 3669, display = 4213, items = { 9738, 6465, 6460, 10410, 253908, 252778 } },
            { name = "Kresh", npcID = 3653, display = 5126, items = { 13245, 6447, 273084 } },
            { name = "Lord Pythas", npcID = 3670, display = 4214, items = { 9740, 6473, 6472, 273089, 253938 } },
            { name = "Skum", npcID = 3674, display = 4203, items = { 6448, 6449, 273137, 253944 } },
            { name = "Lord Serpentis", npcID = 3673, display = 4215, items = { 9741, 5970, 6459, 6469, 10411, 273087 } },
            { name = "Verdan the Everliving", npcID = 5775, display = 4256, items = { 6630, 6631, 6629, 253938 } },
            { name = "Mutanus the Devourer", npcID = 3654, display = 4088, items = { 10441, 6461, 6463, 6627 } },
            { name = "Deviate Faerie Dragon", npcID = 5912, items = { 5243, 6632 } },
        },
    },
    {
        id = "ruins_of_lordaeron",
        instanceID = 2999,
        name = "Ruins of Lordaeron",
        zone = "Tirisfal Glades",
        minLevel = 15,
        maxLevel = 22,
        isForever = true,
        bosses = {
            { name = "Witherfang", npcID = 250483, items = { 271201, 271203, 271202 } },
            { name = "The Baron", npcID = 250660, items = { 268518, 271204, 271205, 271206, 280438 } },
            { name = "Viktor the Vile", npcID = 256035, items = { 271218, 271212, 271211 } },
            { name = "The Abandoned", npcID = 250631, items = { 271216, 271208, 271207 } },
            { name = "Bjork", npcID = 256097, items = { 271217, 271209, 271210 } },
            { name = "Lordaeron Captain", npcID = 255699, items = { 6641, 6642 } },
            { name = "Rath'mael", npcID = 250657, items = { 271213, 271215, 271214, 273085, 273103 } },
            { name = "The Butcher", items = {} },
        },
    },
    {
        id = "hall_of_thanes",
        instanceID = 3065,
        name = "Hall of Thanes",
        zone = "Dun Morogh (Old Ironforge)",
        minLevel = 13,
        maxLevel = 20,
        isForever = true,
        bosses = {
            { name = "Faldrim Anvilmar", npcID = 261306, items = { 271097, 270227, 271096 } },
            { name = "Magmatus", npcID = 261316, items = { 270230, 270231, 271095 } },
            { name = "Plunder", npcID = 261311, items = { 270228, 271098, 270229 } },
            { name = "Durgen Dirgehammer", npcID = 261319, items = { 270256, 270260, 270261, 274286 } },
            { name = "Infurnus", items = {} },
        },
    },
    {
        id = "ragefire_chasm",
        instanceID = 389,
        name = "Ragefire Chasm",
        zone = "Orgrimmar",
        minLevel = 13,
        maxLevel = 18,
        isForever = false,
        bosses = {
            { name = "Oggleflint", npcID = 11517, display = 11611, items = { 272999, 272996, 272998 } },
            { name = "Taragaman the Hungerer", npcID = 11520, display = 7970, items = { 14540, 14148, 14149, 14145 } },
            { name = "Jergosh the Invoker", npcID = 11518, display = 11429, items = { 14147, 14150, 14151 } },
            { name = "Bazzalan", npcID = 11519, display = 2007, items = { 273007, 273003, 273005 } },
        },
    },
}
-- Sort strictly by level descending (maxLevel desc, then minLevel desc, then name asc)
table.sort(RAW_DUNGEONS, function(a, b)
    if a.maxLevel ~= b.maxLevel then
        return a.maxLevel > b.maxLevel
    end
    local aRaid = a.isRaid and 1 or 0
    local bRaid = b.isRaid and 1 or 0
    if aRaid ~= bRaid then
        return aRaid > bRaid
    end
    if a.isRaid and b.isRaid and (a.raidSize or 0) ~= (b.raidSize or 0) then
        return (a.raidSize or 0) > (b.raidSize or 0)
    end
    if a.minLevel ~= b.minLevel then
        return a.minLevel > b.minLevel
    end
    return a.name < b.name
end)

Data.Dungeons = RAW_DUNGEONS

-- Build fast lookup indexes
Data.DungeonByID = {}
Data.DungeonByLowerName = {}
Data.DungeonByInstanceID = {}
Data.TrackedItemMap = {} -- [itemID] = { dungeonID = ..., bossName = ... }

local function RebuildIndexes()
    wipe(Data.DungeonByID)
    wipe(Data.DungeonByLowerName)
    wipe(Data.DungeonByInstanceID)
    wipe(Data.TrackedItemMap)

    for i = 1, #Data.Dungeons do
        local d = Data.Dungeons[i]
        Data.DungeonByID[d.id] = d
        Data.DungeonByLowerName[string.lower(d.name)] = d
        if d.instanceID and not Data.DungeonByInstanceID[d.instanceID] then
            Data.DungeonByInstanceID[d.instanceID] = d
        end
        for b = 1, #d.bosses do
            local boss = d.bosses[b]
            for j = 1, #boss.items do
                local itemID = boss.items[j]
                if not Data.TrackedItemMap[itemID] then
                    Data.TrackedItemMap[itemID] = {
                        dungeonID = d.id,
                        dungeonName = d.name,
                        bossName = boss.name,
                    }
                end
            end
        end
    end
end

RebuildIndexes()

-- Canonical checksum of the static database (used by Integrity tamper checks!)
Data.CanonicalHash = Hash.HashTable(Data.Dungeons)

function Data.GetDungeons()
    return Data.Dungeons
end

function Data.GetDungeonByID(id)
    return id and Data.DungeonByID[id] or nil
end

function Data.FormatDungeonLabel(dungeon, withColor)
    if not dungeon then return "Select Dungeon / Raid..." end
    local lvlStr
    if dungeon.minLevel == dungeon.maxLevel then
        lvlStr = tostring(dungeon.maxLevel)
    else
        lvlStr = tostring(dungeon.minLevel) .. "-" .. tostring(dungeon.maxLevel)
    end
    if dungeon.isRaid then
        local sizeStr = dungeon.raidSize and (tostring(dungeon.raidSize) .. "m ") or ""
        if withColor then
            return string.format("|cffff9933[%s %sRaid]|r %s", lvlStr, sizeStr, dungeon.name)
        end
        return string.format("[%s %sRaid] %s", lvlStr, sizeStr, dungeon.name)
    end
    if withColor then
        local lvlColor = dungeon.isForever and "|cff33ccff" or "|cffffd100"
        return string.format("%s[%s]|r %s", lvlColor, lvlStr, dungeon.name)
    end
    return string.format("[%s] %s", lvlStr, dungeon.name)
end

-- Build a map [itemID] = { bossName = ..., bossIndex = ... } for all items in a dungeon/raid
function Data.GetDungeonItemSet(dungeonID)
    local set = {}
    local dungeon = Data.DungeonByID[dungeonID]
    if not dungeon or not dungeon.bosses then
        return set
    end
    for b = 1, #dungeon.bosses do
        local boss = dungeon.bosses[b]
        local items = Data.GetBossItems(dungeonID, b)
        for i = 1, #items do
            local itemID = items[i]
            if not set[itemID] then
                set[itemID] = {
                    bossName = boss.name,
                    bossIndex = b,
                }
            end
        end
    end
    return set
end

function Data.FindDungeonByInstanceID(instanceID)
    return instanceID and Data.DungeonByInstanceID[instanceID] or nil
end

function Data.FindDungeonByInstanceName(instanceName)
    if not instanceName then return nil end
    local lower = string.lower(instanceName)
    if Data.DungeonByLowerName[lower] then
        return Data.DungeonByLowerName[lower]
    end
    local stripped = string.gsub(lower, "^the ", "")
    for i = 1, #Data.Dungeons do
        local d = Data.Dungeons[i]
        local dLower = string.lower(d.name)
        local dStripped = string.gsub(dLower, "^the ", "")
        if dStripped == stripped or string.find(dLower, lower, 1, true) or string.find(lower, dLower, 1, true) then
            return d
        end
    end
    return nil
end

function Data.IsTrackedItem(itemID)
    if not itemID then return false end
    if Data.TrackedItemMap[itemID] then
        return true
    end
    -- Also check locally discovered Forever drops (saved per account)
    if LootPactDB and LootPactDB.discoveredDrops and LootPactDB.discoveredDrops[itemID] then
        return true
    end
    return false
end

-- Get combined list of items for a boss (canonical + locally discovered drops in Forever)
function Data.GetBossItems(dungeonID, bossIndex)
    local dungeon = Data.DungeonByID[dungeonID]
    if not dungeon or not dungeon.bosses[bossIndex] then
        return {}
    end
    local boss = dungeon.bosses[bossIndex]
    local result = {}
    local seen = {}

    for i = 1, #boss.items do
        local itemID = boss.items[i]
        if not seen[itemID] then
            seen[itemID] = true
            result[#result + 1] = itemID
        end
    end

    -- Include any dynamically discovered items mapped to this dungeon+boss
    if LootPactDB and LootPactDB.discoveredDrops then
        for itemID, info in pairs(LootPactDB.discoveredDrops) do
            if not seen[itemID] and info.dungeonID == dungeonID and info.bossName == boss.name then
                seen[itemID] = true
                result[#result + 1] = itemID
            end
        end
    end

    return result
end

-- Record a newly encountered qualifying Forever boss drop in-game (does NOT mutate canonical table hash)
function Data.RecordDiscoveredDrop(itemID, instanceName, bossName)
    if not itemID or Data.TrackedItemMap[itemID] then return false end
    if not LootPactDB then return false end
    LootPactDB.discoveredDrops = LootPactDB.discoveredDrops or {}
    if LootPactDB.discoveredDrops[itemID] then return false end

    local dungeon = Data.FindDungeonByInstanceName(instanceName)
    if not dungeon then return false end

    local matchedBoss = dungeon.bosses[1] and dungeon.bosses[1].name or "Dungeon Drops"
    if bossName and bossName ~= "" then
        local bLower = string.lower(bossName)
        for i = 1, #dungeon.bosses do
            if string.lower(dungeon.bosses[i].name) == bLower then
                matchedBoss = dungeon.bosses[i].name
                break
            end
        end
    end

    LootPactDB.discoveredDrops[itemID] = {
        dungeonID = dungeon.id,
        bossName = matchedBoss,
        discoveredAt = time and time() or 0,
    }
    return true
end
