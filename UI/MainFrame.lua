-- UI/MainFrame.lua
-- Main LootPact window:
--   Shared Top Bar: Dungeon / Raid dropdown (with level & raid size in name) + Announce Needs
--   Tab 1: Loot         - Full-width boss portrait, details, drops, Need/Alt/Greed/Pass icons, pagination
--   Tab 2: My Needs     - All your Needs for the selected dungeon/raid, competing players, and their equipped slot item(s)
--   Tab 3: Group Status - Party & Raid (10/20/40m) member status & selections narrowed to the selected dungeon/raid
--   Tab 4: Settings     - Enforcement, messages, Need (Alt) vote preference, timeout

local _, ns = ...
local Compat = ns.Compat
local Data = ns.Data
local Eligibility = ns.Eligibility
local Integrity = ns.Integrity
local LockManager = ns.LockManager
local Comm = ns.Comm
local SettingsPanel = ns.SettingsPanel

local MainFrame = {}
ns.MainFrame = MainFrame

local mainFrame
local dropdownMenu
local activeTab = 1
local selectedDungeonID = nil
local selectedBossIndex = 1
local dropdownSearchText = ""
local inspectedMemberName = nil
local needsPreviewMode = false

local dropdownOptionButtons = {}
local lootRows = {}
local partyRows = {}
local inspectRows = {}
local pendingReqRows = {}
local needsCardPool = {}

-- Coalesced, single-shot item-load refresh (prevents O(2^N) callback storms on large bosses like Onyxia)
local requestedItemLoads = {}
local pendingRefreshTimer = false

local function ScheduleCoalescedRefresh()
    if pendingRefreshTimer then return end
    pendingRefreshTimer = true
    local function doRefresh()
        pendingRefreshTimer = false
        if mainFrame and mainFrame:IsShown() then
            MainFrame.RefreshActiveTab()
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0.12, doRefresh)
    else
        doRefresh()
    end
end

local function RequestItemLoadOnce(itemID)
    if not itemID or requestedItemLoads[itemID] then return end
    requestedItemLoads[itemID] = true
    Compat.ContinueOnItemLoad(itemID, function()
        ScheduleCoalescedRefresh()
    end)
end

local QUALITY_COLORS = {
    [0] = "|cff9d9d9d",
    [1] = "|cffffffff",
    [2] = "|cff1eff00",
    [3] = "|cff0070dd",
    [4] = "|cffa335ee",
    [5] = "|cffff8000",
}

local CHOICE_ICONS = {
    [LockManager.CHOICE_NEED]     = "Interface\\Buttons\\UI-GroupLoot-Dice-Up",
    [LockManager.CHOICE_NEED_ALT] = "Interface\\Buttons\\UI-GroupLoot-Dice-Up",
    [LockManager.CHOICE_GREED]    = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
    [LockManager.CHOICE_PASS]     = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",
}

local CHOICE_TOOLTIP_TITLES = {
    [LockManager.CHOICE_NEED]     = "Need",
    [LockManager.CHOICE_NEED_ALT] = "Need (Alt)",
    [LockManager.CHOICE_GREED]    = "Greed (Default)",
    [LockManager.CHOICE_PASS]     = "Pass",
}

-- ---------------------------------------------------------------------------
-- Boss Portrait Resolver (uses displayID directly or resolves npcID via hidden PlayerModel)
-- ---------------------------------------------------------------------------
local displayIDCache = {}
local portraitModel
local pendingPortraitNpcID = nil
local pendingPortraitCallback = nil

local function GetPortraitModel()
    if not portraitModel then
        portraitModel = CreateFrame("PlayerModel", nil, UIParent)
        portraitModel:SetSize(1, 1)
        portraitModel:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -200, 200)
        portraitModel:SetAlpha(0)
        portraitModel:SetScript("OnModelLoaded", function(self)
            local display = self.GetDisplayInfo and self:GetDisplayInfo() or nil
            if display and display > 0 and pendingPortraitNpcID then
                displayIDCache[pendingPortraitNpcID] = display
                local cb = pendingPortraitCallback
                pendingPortraitNpcID = nil
                pendingPortraitCallback = nil
                if cb then
                    pcall(cb, display)
                end
            end
        end)
    end
    return portraitModel
end

local function ApplyBossPortrait(tex, boss)
    if not tex then return end

    local function ShowDisplay(displayID)
        if displayID and displayID > 0 and SetPortraitTextureFromCreatureDisplayID then
            tex:SetTexCoord(0, 1, 0, 1)
            SetPortraitTextureFromCreatureDisplayID(tex, displayID)
            return true
        end
        return false
    end

    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    tex:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")

    if not boss then return end
    if boss.display and ShowDisplay(boss.display) then
        return
    end

    local npcID = boss.npcID
    if not npcID then return end
    if displayIDCache[npcID] and ShowDisplay(displayIDCache[npcID]) then
        return
    end

    local model = GetPortraitModel()
    if model and model.SetCreature then
        pendingPortraitNpcID = npcID
        pendingPortraitCallback = function(resolvedDisplay)
            if mainFrame and mainFrame:IsShown() and activeTab == 1 then
                local d = Data.GetDungeonByID(selectedDungeonID)
                local currentBoss = d and d.bosses[selectedBossIndex]
                if currentBoss and currentBoss.npcID == npcID then
                    ShowDisplay(resolvedDisplay)
                end
            end
        end
        model:ClearModel()
        model:SetCreature(npcID)
        local immediate = model.GetDisplayInfo and model:GetDisplayInfo() or nil
        if immediate and immediate > 0 then
            displayIDCache[npcID] = immediate
            pendingPortraitNpcID = nil
            pendingPortraitCallback = nil
            ShowDisplay(immediate)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Helper: Ensure a valid selected dungeon/raid (auto-detect current instance if inside one)
-- ---------------------------------------------------------------------------
local function EnsureSelectedDungeon()
    if selectedDungeonID and Data.GetDungeonByID(selectedDungeonID) then
        return Data.GetDungeonByID(selectedDungeonID)
    end

    if GetInstanceInfo then
        local instName, instType, _, _, _, _, _, instID = GetInstanceInfo()
        if instType == "party" or instType == "raid" then
            local found = (instID and Data.FindDungeonByInstanceID and Data.FindDungeonByInstanceID(instID))
                or (instName and Data.FindDungeonByInstanceName and Data.FindDungeonByInstanceName(instName))
            if found then
                selectedDungeonID = found.id
                return found
            end
        end
    end

    local dungeons = Data.GetDungeons()
    if #dungeons > 0 then
        selectedDungeonID = dungeons[1].id
        return dungeons[1]
    end
    return nil
end

function MainFrame.SetSelectedDungeon(dungeonID, resetBoss)
    local d = Data.GetDungeonByID(dungeonID)
    if not d then return end
    if selectedDungeonID ~= d.id then
        selectedDungeonID = d.id
        selectedBossIndex = 1
    elseif resetBoss then
        selectedBossIndex = 1
    end
    if mainFrame then
        if mainFrame.dropdownTextFS then
            mainFrame.dropdownTextFS:SetText(Data.FormatDungeonLabel(d, true))
        end
        if mainFrame:IsShown() then
            MainFrame.RefreshActiveTab()
        end
    end
end

function MainFrame.AutoSelectCurrentInstance()
    if not GetInstanceInfo then return end
    local instName, instType, _, _, _, _, _, instID = GetInstanceInfo()
    if instType == "party" or instType == "raid" then
        local found = (instID and Data.FindDungeonByInstanceID and Data.FindDungeonByInstanceID(instID))
            or (instName and Data.FindDungeonByInstanceName and Data.FindDungeonByInstanceName(instName))
        if found then
            MainFrame.SetSelectedDungeon(found.id, true)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Custom Dungeon / Raid Dropdown Menu (Includes Level & Raid Size in Name)
-- ---------------------------------------------------------------------------
local function HideDropdownMenu()
    if dropdownMenu and dropdownMenu:IsShown() then
        dropdownMenu:Hide()
    end
end

local function RefreshDropdownMenuOptions()
    if not dropdownMenu then return end
    local listContent = dropdownMenu.listContent
    local dungeons = Data.GetDungeons()
    local filter = string.lower(strtrim(dropdownSearchText or ""))

    for i = 1, #dropdownOptionButtons do
        dropdownOptionButtons[i]:Hide()
    end

    local shown = 0
    for i = 1, #dungeons do
        local d = dungeons[i]
        local labelPlain = string.lower(Data.FormatDungeonLabel(d, false))
        local match = (filter == "")
            or string.find(labelPlain, filter, 1, true)
            or string.find(string.lower(d.zone or ""), filter, 1, true)
            or (d.isForever and string.find("forever", filter, 1, true))
            or (d.isRaid and string.find("raid", filter, 1, true))

        if match then
            shown = shown + 1
            local btn = dropdownOptionButtons[shown]
            if not btn then
                btn = CreateFrame("Button", nil, listContent)
                btn:SetHeight(24)
                btn:SetWidth(372)

                local bg = btn:CreateTexture(nil, "BACKGROUND")
                bg:SetAllPoints(btn)
                btn.bg = bg

                local labelFS = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                labelFS:SetPoint("LEFT", btn, "LEFT", 8, 0)
                labelFS:SetPoint("RIGHT", btn, "RIGHT", -8, 0)
                labelFS:SetJustifyH("LEFT")
                labelFS:SetWordWrap(false)
                btn.labelFS = labelFS

                btn:SetScript("OnEnter", function(self)
                    if self.dungeonID ~= selectedDungeonID then
                        self.bg:SetColorTexture(0.20, 0.28, 0.42, 0.85)
                    end
                end)
                btn:SetScript("OnLeave", function(self)
                    if self.dungeonID == selectedDungeonID then
                        self.bg:SetColorTexture(0.18, 0.38, 0.58, 0.95)
                    else
                        self.bg:SetColorTexture(0.08, 0.09, 0.13, 0.75)
                    end
                end)
                btn:SetScript("OnClick", function(self)
                    HideDropdownMenu()
                    MainFrame.SetSelectedDungeon(self.dungeonID, true)
                end)

                dropdownOptionButtons[shown] = btn
            end

            btn.dungeonID = d.id
            btn:ClearAllPoints()
            btn:SetPoint("TOPLEFT", listContent, "TOPLEFT", 0, -((shown - 1) * 25))
            btn:SetPoint("TOPRIGHT", listContent, "TOPRIGHT", 0, -((shown - 1) * 25))
            btn.labelFS:SetText(Data.FormatDungeonLabel(d, true))

            if d.id == selectedDungeonID then
                btn.bg:SetColorTexture(0.18, 0.38, 0.58, 0.95)
            else
                btn.bg:SetColorTexture(0.08, 0.09, 0.13, 0.75)
            end
            btn:Show()
        end
    end

    listContent:SetHeight(math.max(260, shown * 25 + 6))
end

local function ToggleDropdownMenu(anchorBtn)
    if not dropdownMenu then
        local menu = CreateFrame("Frame", "LootPactDungeonDropdownMenu", mainFrame, "BackdropTemplate")
        menu:SetSize(410, 340)
        menu:SetFrameStrata("DIALOG")
        menu:SetFrameLevel(mainFrame:GetFrameLevel() + 30)
        menu:EnableMouse(true)
        menu:SetClampedToScreen(true)
        menu:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        menu:SetBackdropColor(0.06, 0.07, 0.10, 0.98)
        menu:SetBackdropBorderColor(0.45, 0.55, 0.72, 0.95)
        menu:Hide()

        local searchBox = CreateFrame("EditBox", nil, menu, "InputBoxTemplate")
        searchBox:SetSize(376, 22)
        searchBox:SetPoint("TOPLEFT", menu, "TOPLEFT", 18, -10)
        searchBox:SetAutoFocus(false)
        searchBox:SetScript("OnTextChanged", function(self)
            dropdownSearchText = self:GetText() or ""
            RefreshDropdownMenuOptions()
        end)
        searchBox:SetScript("OnEscapePressed", function(self)
            self:ClearFocus()
            menu:Hide()
        end)
        menu.searchBox = searchBox

        local placeholder = searchBox:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        placeholder:SetPoint("LEFT", searchBox, "LEFT", 4, 0)
        placeholder:SetText("Filter by name, level, or 'raid'...")
        searchBox:HookScript("OnTextChanged", function(self)
            placeholder:SetShown((self:GetText() or "") == "")
        end)

        local scroll = CreateFrame("ScrollFrame", nil, menu, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", menu, "TOPLEFT", 8, -38)
        scroll:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", -28, 8)

        local listContent = CreateFrame("Frame", nil, scroll)
        listContent:SetSize(372, 260)
        scroll:SetScrollChild(listContent)
        menu.listContent = listContent

        dropdownMenu = menu
    end

    if dropdownMenu:IsShown() then
        dropdownMenu:Hide()
    else
        dropdownMenu:ClearAllPoints()
        dropdownMenu:SetPoint("TOPLEFT", anchorBtn, "BOTTOMLEFT", 0, -2)
        dropdownMenu:Show()
        RefreshDropdownMenuOptions()
    end
end

-- ---------------------------------------------------------------------------
-- Roll Choice Icon Buttons (Need / Need (Alt) / Greed / Pass)
-- ---------------------------------------------------------------------------
local function StyleChoiceIconButton(btn, isSelected, isDisabled, isDrafted, choiceType)
    if isDisabled then
        btn:Disable()
        btn:SetAlpha(0.32)
        btn.bg:SetColorTexture(0.10, 0.10, 0.12, 0.7)
        btn.border:SetColorTexture(0.25, 0.25, 0.28, 0.8)
        if btn.icon.SetDesaturated then
            btn.icon:SetDesaturated(true)
        end
        btn.icon:SetVertexColor(0.6, 0.6, 0.6)
        if btn.badge then btn.badge:SetTextColor(0.5, 0.5, 0.5) end
        return
    end

    btn:Enable()
    btn:SetAlpha(1.0)

    if isSelected then
        if btn.icon.SetDesaturated then
            btn.icon:SetDesaturated(false)
        end
        if choiceType == LockManager.CHOICE_NEED then
            btn.icon:SetVertexColor(1, 1, 1)
            btn.bg:SetColorTexture(0.10, 0.42, 0.16, 0.95)
            btn.border:SetColorTexture(0.35, 0.95, 0.45, 1.0)
        elseif choiceType == LockManager.CHOICE_NEED_ALT then
            btn.icon:SetVertexColor(0.86, 0.55, 1.0)
            btn.bg:SetColorTexture(0.32, 0.12, 0.48, 0.95)
            btn.border:SetColorTexture(0.80, 0.48, 1.0, 1.0)
            if btn.badge then btn.badge:SetTextColor(1, 0.95, 0.6) end
        elseif choiceType == LockManager.CHOICE_GREED then
            btn.icon:SetVertexColor(1, 1, 1)
            btn.bg:SetColorTexture(0.46, 0.35, 0.06, 0.95)
            btn.border:SetColorTexture(1.0, 0.82, 0.20, 1.0)
        else
            btn.icon:SetVertexColor(1, 1, 1)
            btn.bg:SetColorTexture(0.40, 0.14, 0.14, 0.95)
            btn.border:SetColorTexture(0.95, 0.38, 0.38, 1.0)
        end
        if isDrafted then
            btn.border:SetColorTexture(0.25, 0.85, 1.0, 1.0)
        end
    else
        if btn.icon.SetDesaturated then
            btn.icon:SetDesaturated(true)
        end
        if choiceType == LockManager.CHOICE_NEED_ALT then
            btn.icon:SetVertexColor(0.62, 0.48, 0.72)
            if btn.badge then btn.badge:SetTextColor(0.70, 0.60, 0.80) end
        else
            btn.icon:SetVertexColor(0.55, 0.55, 0.60)
        end
        btn.bg:SetColorTexture(0.10, 0.10, 0.14, 0.8)
        btn.border:SetColorTexture(0.26, 0.26, 0.34, 0.75)
    end
end

local function CreateChoiceIconButton(parent, choiceType)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(28, 26)
    btn.choiceType = choiceType

    local border = btn:CreateTexture(nil, "BACKGROUND")
    border:SetAllPoints(btn)
    border:SetColorTexture(0.26, 0.26, 0.34, 0.75)
    btn.border = border

    local bg = btn:CreateTexture(nil, "BORDER")
    bg:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
    bg:SetColorTexture(0.10, 0.10, 0.14, 0.8)
    btn.bg = bg

    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER", btn, "CENTER", 0, 0)
    icon:SetTexture(CHOICE_ICONS[choiceType])
    btn.icon = icon

    if choiceType == LockManager.CHOICE_NEED_ALT then
        local badge = btn:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
        badge:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
        badge:SetText("A")
        btn.badge = badge
    end

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(bg)
    hl:SetColorTexture(1, 1, 1, 0.15)

    btn:SetMotionScriptsWhileDisabled(true)
    btn:SetScript("OnEnter", function(self)
        local parentRow = self:GetParent()
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        if self.choiceType == LockManager.CHOICE_NEED and parentRow.needDisabledReason then
            GameTooltip:SetText("Need Disabled", 1, 0.3, 0.3)
            GameTooltip:AddLine(parentRow.needDisabledReason, 1, 1, 1, true)
        elseif self.choiceType == LockManager.CHOICE_NEED_ALT and parentRow.needAltDisabledReason then
            GameTooltip:SetText("Need (Alt) Disabled", 1, 0.3, 0.3)
            GameTooltip:AddLine(parentRow.needAltDisabledReason, 1, 1, 1, true)
        else
            GameTooltip:SetText(CHOICE_TOOLTIP_TITLES[self.choiceType] or "Roll", 1, 0.82, 0)
            if self.choiceType == LockManager.CHOICE_NEED_ALT then
                GameTooltip:AddLine("Rolls Need if the group votes to allow Need (Alt); otherwise rolls Greed.", 0.9, 0.85, 1, true)
                if LockManager.IsNeedAltAllowed() then
                    GameTooltip:AddLine("Group Policy: Allowed (will roll Need)", 0.35, 1, 0.45)
                else
                    GameTooltip:AddLine("Group Policy: Not Allowed (will roll Greed)", 1, 0.82, 0.2)
                end
            end
            if LockManager.IsLocked() then
                GameTooltip:AddLine("Selections are locked. Clicking drafts a group vote request.", 0.3, 0.8, 1, true)
            end
        end
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    return btn
end

-- ---------------------------------------------------------------------------
-- TAB 1: DUNGEON / RAID LOOT
-- ---------------------------------------------------------------------------
local function RenderLootRow(parent, idx, itemID)
    local row = lootRows[idx]
    if not row then
        row = CreateFrame("Frame", nil, parent)
        row:SetHeight(34)

        local bg = row:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(row)
        row.bg = bg

        local passBtn = CreateChoiceIconButton(row, LockManager.CHOICE_PASS)
        passBtn:SetPoint("RIGHT", row, "RIGHT", -6, 0)
        row.passBtn = passBtn

        local greedBtn = CreateChoiceIconButton(row, LockManager.CHOICE_GREED)
        greedBtn:SetPoint("RIGHT", passBtn, "LEFT", -4, 0)
        row.greedBtn = greedBtn

        local needAltBtn = CreateChoiceIconButton(row, LockManager.CHOICE_NEED_ALT)
        needAltBtn:SetPoint("RIGHT", greedBtn, "LEFT", -4, 0)
        row.needAltBtn = needAltBtn

        local needBtn = CreateChoiceIconButton(row, LockManager.CHOICE_NEED)
        needBtn:SetPoint("RIGHT", needAltBtn, "LEFT", -4, 0)
        row.needBtn = needBtn

        local itemBtn = CreateFrame("Button", nil, row)
        itemBtn:SetPoint("TOPLEFT", row, "TOPLEFT", 6, -2)
        itemBtn:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 6, 2)
        itemBtn:SetPoint("RIGHT", needBtn, "LEFT", -8, 0)
        row.itemBtn = itemBtn

        local icon = itemBtn:CreateTexture(nil, "ARTWORK")
        icon:SetSize(26, 26)
        icon:SetPoint("LEFT", itemBtn, "LEFT", 2, 0)
        row.icon = icon

        local nameFS = itemBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        nameFS:SetPoint("LEFT", icon, "RIGHT", 8, 0)
        nameFS:SetPoint("RIGHT", itemBtn, "RIGHT", -4, 0)
        nameFS:SetJustifyH("LEFT")
        nameFS:SetWordWrap(false)
        row.nameFS = nameFS

        itemBtn:SetScript("OnEnter", function(self)
            local id = self:GetParent().itemID
            if id then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetItemByID(id)
                GameTooltip:Show()
            end
        end)
        itemBtn:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)
        itemBtn:SetScript("OnClick", function(self)
            local id = self:GetParent().itemID
            if id and IsModifiedClick("CHATLINK") then
                local _, link = Compat.GetItemInfo(id)
                if link then
                    ChatEdit_InsertLink(link)
                end
            end
        end)

        local function OnChoiceClick(self)
            local id = self:GetParent().itemID
            if not id then return end
            local ok, _, detail = LockManager.SetSelection(id, self.choiceType)
            if not ok and detail and ns.Print then
                ns.Print("|cffff5555" .. detail .. "|r")
            end
            MainFrame.RefreshDungeonTab()
        end

        needBtn:SetScript("OnClick", OnChoiceClick)
        needAltBtn:SetScript("OnClick", OnChoiceClick)
        greedBtn:SetScript("OnClick", OnChoiceClick)
        passBtn:SetScript("OnClick", OnChoiceClick)

        lootRows[idx] = row
    end

    row.itemID = itemID
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((idx - 1) * 36))
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -((idx - 1) * 36))

    if idx % 2 == 0 then
        row.bg:SetColorTexture(0.11, 0.11, 0.15, 0.75)
    else
        row.bg:SetColorTexture(0.08, 0.08, 0.11, 0.75)
    end

    local itemName, _, quality, _, _, _, _, _, _, itemTexture = Compat.GetItemInfo(itemID)
    if itemName then
        local color = QUALITY_COLORS[quality or 1] or "|cffffffff"
        row.icon:SetTexture(itemTexture or 134400)
        row.nameFS:SetText(color .. itemName .. "|r")
    else
        local _, _, _, _, iconInstant = Compat.GetItemInfoInstant(itemID)
        row.icon:SetTexture(iconInstant or 134400)
        row.nameFS:SetText("|cff888888Loading item #" .. tostring(itemID) .. "...|r")
        RequestItemLoadOnce(itemID)
    end

    local canNeed, reason = true, nil
    local canNeedAlt, altReason = false, "Loading item bind info..."
    if itemName then
        canNeed, reason = Eligibility.CanNeed(itemID)
        canNeedAlt, altReason = Eligibility.CanNeedAlt(itemID)
    end
    row.needDisabledReason = (not canNeed) and reason or nil
    row.needAltDisabledReason = (not canNeedAlt) and altReason or nil

    local displayedChoice, isDrafted = LockManager.GetDisplaySelection(itemID)
    if itemName and ((not canNeed and displayedChoice == LockManager.CHOICE_NEED)
        or (not canNeedAlt and displayedChoice == LockManager.CHOICE_NEED_ALT)) then
        LockManager.SanitizeIneligibleNeeds()
        displayedChoice, isDrafted = LockManager.GetDisplaySelection(itemID)
    end

    StyleChoiceIconButton(row.needBtn,    displayedChoice == LockManager.CHOICE_NEED,     not canNeed,    isDrafted, LockManager.CHOICE_NEED)
    StyleChoiceIconButton(row.needAltBtn, displayedChoice == LockManager.CHOICE_NEED_ALT, not canNeedAlt, isDrafted, LockManager.CHOICE_NEED_ALT)
    StyleChoiceIconButton(row.greedBtn,   displayedChoice == LockManager.CHOICE_GREED,    false,          isDrafted, LockManager.CHOICE_GREED)
    StyleChoiceIconButton(row.passBtn,    displayedChoice == LockManager.CHOICE_PASS,     false,          isDrafted, LockManager.CHOICE_PASS)

    row:Show()
end

function MainFrame.RefreshBossDrops()
    if not mainFrame then return end

    local dungeon = EnsureSelectedDungeon()
    if not dungeon then return end

    if mainFrame.dropdownTextFS then
        mainFrame.dropdownTextFS:SetText(Data.FormatDungeonLabel(dungeon, true))
    end

    local numBosses = #dungeon.bosses
    if selectedBossIndex < 1 then selectedBossIndex = 1 end
    if selectedBossIndex > numBosses then selectedBossIndex = math.max(1, numBosses) end

    local boss = dungeon.bosses[selectedBossIndex]

    local badges = ""
    if dungeon.isRaid then
        badges = badges .. "  |cffff9933[" .. tostring(dungeon.raidSize or 20) .. "-Player Raid]|r"
    end
    if dungeon.isForever then
        badges = badges .. "  |cff33ccff[WoW: Forever]|r"
    end
    mainFrame.dungeonTitleFS:SetText(dungeon.name .. badges)

    local lvlRange = (dungeon.minLevel == dungeon.maxLevel)
        and tostring(dungeon.maxLevel)
        or (tostring(dungeon.minLevel) .. " - " .. tostring(dungeon.maxLevel))
    local typeSuffix = dungeon.isRaid
        and ("  |cffff9933(" .. tostring(dungeon.raidSize or 20) .. "-Player Raid)|r")
        or "  |cffaaaaaa(5-Player Dungeon)|r"
    mainFrame.dungeonLevelFS:SetText("|cffaaaaaaLevel:|r  " .. lvlRange .. typeSuffix)
    mainFrame.dungeonLocationFS:SetText("|cffaaaaaaLocation:|r  " .. tostring(dungeon.zone or "Unknown"))

    ApplyBossPortrait(mainFrame.bossPortraitTex, boss)
    mainFrame.bossNameFS:SetText(boss and boss.name or "No Bosses")

    mainFrame.bossCountFS:SetText(string.format("Boss %d of %d", selectedBossIndex, numBosses))
    mainFrame.prevBossBtn:SetEnabled(selectedBossIndex > 1)
    mainFrame.nextBossBtn:SetEnabled(selectedBossIndex < numBosses)

    for i = 1, #lootRows do
        lootRows[i]:Hide()
    end

    local rawItems = Data.GetBossItems(dungeon.id, selectedBossIndex)
    local qualifyingItems = {}
    for i = 1, #rawItems do
        local itemID = rawItems[i]
        if Compat.DoesItemExist(itemID) and not Compat.IsItemLoadFailed(itemID) then
            local isQualifying, isCached = Data.IsQualifyingItem(itemID)
            if isQualifying or not isCached then
                qualifyingItems[#qualifyingItems + 1] = itemID
            end
        end
    end

    if #qualifyingItems == 0 then
        if dungeon.isRaid then
            mainFrame.emptyLootFS:SetText("No cataloged drops for this raid boss yet. Drops encountered in-raid are recorded automatically.")
        else
            mainFrame.emptyLootFS:SetText("No qualifying drops (BoP, Blue+ BoE, Recipes, Cosmetics) for this boss.")
        end
        mainFrame.emptyLootFS:Show()
    else
        mainFrame.emptyLootFS:Hide()
        for i = 1, #qualifyingItems do
            RenderLootRow(mainFrame.lootListContent, i, qualifyingItems[i])
        end
    end

    mainFrame.lootListContent:SetHeight(math.max(210, #qualifyingItems * 36 + 8))
end

local function RefreshTopStatusBar()
    if not mainFrame then return end

    local isClean, issues = Integrity.RunSelfCheck()
    if isClean then
        mainFrame.integrityFS:SetText("|cff44ee66Integrity: Verified|r")
    else
        mainFrame.integrityFS:SetText("|cffff4444Integrity: TAMPERED (" .. tostring(#issues) .. ")|r")
    end

    local dungeon = EnsureSelectedDungeon()
    if dungeon and mainFrame.dropdownTextFS then
        mainFrame.dropdownTextFS:SetText(Data.FormatDungeonLabel(dungeon, true))
    end

    local grpLabel = Compat.GetGroupLabel()
    if LockManager.IsLocked() then
        local draftList = LockManager.GetDraftChangesList()
        if LockManager.awaitingApproval then
            mainFrame.lockBannerFS:SetText("|cff33ccffSelections Locked|r - Waiting for " .. string.lower(grpLabel) .. " vote...")
        elseif #draftList > 0 then
            mainFrame.lockBannerFS:SetText("|cffffd100Selections Locked|r - " .. tostring(#draftList) .. " drafted change(s) ready for " .. string.lower(grpLabel) .. " vote:")
        else
            mainFrame.lockBannerFS:SetText("|cffffaa33Selections Locked in " .. grpLabel .. "|r - Click any roll icon to draft a vote request.")
        end
        mainFrame.lockBanner:Show()
        mainFrame.submitDraftBtn:SetShown(#draftList > 0 and not LockManager.awaitingApproval)
        mainFrame.cancelDraftBtn:SetShown(#draftList > 0)
        if mainFrame.detailsBox then
            mainFrame.detailsBox:ClearAllPoints()
            mainFrame.detailsBox:SetPoint("TOPLEFT", mainFrame.tabPanels[1], "TOPLEFT", 6, -40)
            mainFrame.detailsBox:SetPoint("BOTTOMRIGHT", mainFrame.tabPanels[1], "BOTTOMRIGHT", -6, 6)
        end
    else
        mainFrame.lockBanner:Hide()
        if mainFrame.detailsBox then
            mainFrame.detailsBox:ClearAllPoints()
            mainFrame.detailsBox:SetPoint("TOPLEFT", mainFrame.tabPanels[1], "TOPLEFT", 6, -6)
            mainFrame.detailsBox:SetPoint("BOTTOMRIGHT", mainFrame.tabPanels[1], "BOTTOMRIGHT", -6, 6)
        end
    end
end

function MainFrame.RefreshDungeonTab()
    if not mainFrame then return end
    RefreshTopStatusBar()
    MainFrame.RefreshBossDrops()
end

-- ---------------------------------------------------------------------------
-- TAB 2 (NEW): MY NEEDS & COMPETITION (with Competitors' Equipped Slot Gear)
-- ---------------------------------------------------------------------------
local function BuildNeedsPreviewData(dungeon)
    -- Build sample Needs + Competitors using real items from the selected dungeon (or Onyxia/UBRS fallback)
    local sampleItems = {}
    if dungeon and dungeon.bosses then
        for b = 1, #dungeon.bosses do
            local boss = dungeon.bosses[b]
            local items = Data.GetBossItems(dungeon.id, b)
            for i = 1, #items do
                local id = items[i]
                local slots = Compat.GetSlotsForItem(id)
                if slots and #slots > 0 then
                    sampleItems[#sampleItems + 1] = { itemID = id, bossName = boss.name, choice = (#sampleItems == 2) and LockManager.CHOICE_NEED_ALT or LockManager.CHOICE_NEED }
                    if #sampleItems >= 3 then break end
                end
            end
            if #sampleItems >= 3 then break end
        end
    end
    if #sampleItems == 0 then
        sampleItems = {
            { itemID = 16900, bossName = "Onyxia", choice = LockManager.CHOICE_NEED },
            { itemID = 17075, bossName = "Onyxia", choice = LockManager.CHOICE_NEED },
            { itemID = 18813, bossName = "Onyxia", choice = LockManager.CHOICE_NEED_ALT },
        }
    end

    local sampleGear = {
        [1]  = { id = 16731 }, [2]  = { id = 18404 }, [3]  = { id = 16733 }, [5]  = { id = 16730 },
        [6]  = { id = 16736 }, [7]  = { id = 16732 }, [8]  = { id = 16734 }, [9]  = { id = 16735 },
        [10] = { id = 16737 }, [11] = { id = 18500 }, [12] = { id = 17713 }, [13] = { id = 11815 },
        [14] = { id = 13965 }, [15] = { id = 13340 }, [16] = { id = 12940 }, [17] = { id = 12939 },
        [18] = { id = 17069 },
    }
    local sampleGear2 = {
        [1]  = { id = 12587 }, [2]  = { id = 15411 }, [3]  = { id = 12927 }, [5]  = { id = 11726 },
        [6]  = { id = 13959 }, [7]  = { id = 14554 }, [8]  = { id = 14616 }, [9]  = { id = 13951 },
        [10] = { id = 15063 }, [11] = { id = 13098 }, [12] = { id = 12548 }, [13] = { id = 12930 },
        [14] = { id = 19120 }, [15] = { id = 13386 }, [16] = { id = 12590 }, [17] = { id = 12602 },
        [18] = { id = 13138 },
    }

    local mock1 = { name = "Valkyra-Forever", shortName = "Valkyra", classFile = "WARRIOR", equippedGear = sampleGear, gearSynced = true }
    local mock2 = { name = "Thalor-Forever",  shortName = "Thalor",  classFile = "PALADIN", equippedGear = sampleGear2, gearSynced = true }

    local out = {}
    for i = 1, #sampleItems do
        local entry = sampleItems[i]
        local comps = {}
        if i == 1 then
            local eq1, gs1, sl1 = LockManager.GetMemberEquippedForItem(mock1, entry.itemID)
            local eq2, gs2, sl2 = LockManager.GetMemberEquippedForItem(mock2, entry.itemID)
            comps[#comps + 1] = { rec = mock1, choice = LockManager.CHOICE_NEED, equipped = eq1, gearSynced = gs1, slotLabel = sl1 }
            comps[#comps + 1] = { rec = mock2, choice = LockManager.CHOICE_NEED_ALT, equipped = eq2, gearSynced = gs2, slotLabel = sl2 }
        elseif i == 2 then
            local eq1, gs1, sl1 = LockManager.GetMemberEquippedForItem(mock1, entry.itemID)
            comps[#comps + 1] = { rec = mock1, choice = LockManager.CHOICE_NEED, equipped = eq1, gearSynced = gs1, slotLabel = sl1 }
        end
        out[#out + 1] = {
            itemID = entry.itemID,
            choice = entry.choice,
            bossName = entry.bossName,
            competitors = comps,
        }
    end
    return out
end

local function GetOrCreateEquippedChip(parent, idx)
    parent.eqChips = parent.eqChips or {}
    local chip = parent.eqChips[idx]
    if not chip then
        chip = CreateFrame("Button", nil, parent)
        chip:SetHeight(20)
        chip:EnableMouse(true)

        local icon = chip:CreateTexture(nil, "ARTWORK")
        icon:SetSize(16, 16)
        icon:SetPoint("LEFT", chip, "LEFT", 0, 0)
        chip.icon = icon

        local fs = chip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("LEFT", icon, "RIGHT", 4, 0)
        fs:SetPoint("RIGHT", chip, "RIGHT", -2, 0)
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(false)
        chip.fs = fs

        chip:SetScript("OnEnter", function(self)
            if self.itemLink or self.itemID then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                if self.itemLink then
                    GameTooltip:SetHyperlink(self.itemLink)
                else
                    GameTooltip:SetItemByID(self.itemID)
                end
                GameTooltip:Show()
            end
        end)
        chip:SetScript("OnLeave", function() GameTooltip:Hide() end)
        chip:SetScript("OnClick", function(self)
            if IsModifiedClick("CHATLINK") and (self.itemLink or self.itemID) then
                local link = self.itemLink or select(2, Compat.GetItemInfo(self.itemID))
                if link then ChatEdit_InsertLink(link) end
            end
        end)

        parent.eqChips[idx] = chip
    end
    return chip
end

local function GetOrCreateCompRow(card, idx)
    card.compRows = card.compRows or {}
    local crow = card.compRows[idx]
    if not crow then
        crow = CreateFrame("Frame", nil, card)
        crow:SetHeight(22)

        local bg = crow:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(crow)
        bg:SetColorTexture(0.05, 0.06, 0.09, 0.65)
        crow.bg = bg

        local playerFS = crow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        playerFS:SetPoint("LEFT", crow, "LEFT", 10, 0)
        playerFS:SetWidth(168)
        playerFS:SetJustifyH("LEFT")
        playerFS:SetWordWrap(false)
        crow.playerFS = playerFS

        local wearingFS = crow:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        wearingFS:SetPoint("LEFT", playerFS, "RIGHT", 4, 0)
        wearingFS:SetWidth(54)
        wearingFS:SetJustifyH("LEFT")
        wearingFS:SetText("Wearing:")
        crow.wearingFS = wearingFS

        local fallbackFS = crow:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        fallbackFS:SetPoint("LEFT", wearingFS, "RIGHT", 4, 0)
        fallbackFS:SetPoint("RIGHT", crow, "RIGHT", -8, 0)
        fallbackFS:SetJustifyH("LEFT")
        fallbackFS:SetWordWrap(false)
        crow.fallbackFS = fallbackFS

        card.compRows[idx] = crow
    end
    return crow
end

local function GetOrCreateNeedsCard(parent, idx)
    local card = needsCardPool[idx]
    if not card then
        card = CreateFrame("Frame", nil, parent, "BackdropTemplate")
        card:SetBackdrop({
            bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 10,
            insets = { left = 2, right = 2, top = 2, bottom = 2 },
        })
        card:SetBackdropColor(0.09, 0.10, 0.14, 0.90)
        card:SetBackdropBorderColor(0.28, 0.34, 0.46, 0.85)

        local itemBtn = CreateFrame("Button", nil, card)
        itemBtn:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -6)
        itemBtn:SetPoint("TOPRIGHT", card, "TOPRIGHT", -190, -6)
        itemBtn:SetHeight(24)
        card.itemBtn = itemBtn

        local icon = itemBtn:CreateTexture(nil, "ARTWORK")
        icon:SetSize(22, 22)
        icon:SetPoint("LEFT", itemBtn, "LEFT", 0, 0)
        card.icon = icon

        local itemFS = itemBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        itemFS:SetPoint("LEFT", icon, "RIGHT", 8, 0)
        itemFS:SetPoint("RIGHT", itemBtn, "RIGHT", -4, 0)
        itemFS:SetJustifyH("LEFT")
        itemFS:SetWordWrap(false)
        card.itemFS = itemFS

        itemBtn:SetScript("OnEnter", function(self)
            local id = self:GetParent().itemID
            if id then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetItemByID(id)
                GameTooltip:Show()
            end
        end)
        itemBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
        itemBtn:SetScript("OnClick", function(self)
            local id = self:GetParent().itemID
            if id and IsModifiedClick("CHATLINK") then
                local _, link = Compat.GetItemInfo(id)
                if link then ChatEdit_InsertLink(link) end
            end
        end)

        local badgeFS = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        badgeFS:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -10)
        badgeFS:SetWidth(175)
        badgeFS:SetJustifyH("RIGHT")
        card.badgeFS = badgeFS

        local subMetaFS = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        subMetaFS:SetPoint("TOPLEFT", card, "TOPLEFT", 38, -28)
        subMetaFS:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -28)
        subMetaFS:SetJustifyH("LEFT")
        card.subMetaFS = subMetaFS

        needsCardPool[idx] = card
    end
    return card
end

function MainFrame.RefreshNeedsTab()
    if not mainFrame then return end
    RefreshTopStatusBar()

    local dungeon = EnsureSelectedDungeon()
    local parent = mainFrame.needsListContent

    for i = 1, #needsCardPool do
        needsCardPool[i]:Hide()
    end

    if not dungeon then
        mainFrame.needsHeaderFS:SetText("|cffaaaaaaSelect a dungeon or raid above to view your Needs.|r")
        mainFrame.needsEmptyFS:Hide()
        return
    end

    -- Trigger gentle background inspect for any nearby teammates missing gear sync
    if not needsPreviewMode and IsInGroup and IsInGroup() then
        Comm.RequestInspectMissingGear()
    end

    local entries = {}
    if needsPreviewMode then
        entries = BuildNeedsPreviewData(dungeon)
        mainFrame.previewNeedsBtn:SetText("Exit Preview")
    else
        mainFrame.previewNeedsBtn:SetText("Preview")
        local myNeeds = LockManager.GetMyNeedsForDungeon(dungeon.id)
        for i = 1, #myNeeds do
            local n = myNeeds[i]
            entries[#entries + 1] = {
                itemID = n.itemID,
                choice = n.choice,
                bossName = n.bossName,
                competitors = LockManager.GetCompetitorsForItem(n.itemID),
            }
        end
    end

    local needCnt, altCnt, contestedCnt = 0, 0, 0
    for i = 1, #entries do
        if entries[i].choice == LockManager.CHOICE_NEED then needCnt = needCnt + 1 else altCnt = altCnt + 1 end
        if #entries[i].competitors > 0 then contestedCnt = contestedCnt + 1 end
    end

    local previewTag = needsPreviewMode and "  |cffffd100[PREVIEW]|r" or ""
    mainFrame.needsHeaderFS:SetText(string.format(
        "|cff33ccffMy Needs:|r %s%s  |cffaaaaaa(%d Need, %d Alt  -  %d Contested)|r",
        dungeon.name, previewTag, needCnt, altCnt, contestedCnt
    ))

    if #entries == 0 then
        mainFrame.needsEmptyFS:SetText(
            "You have no Need or Need (Alt) items selected for |cffffd100" .. dungeon.name .. "|r.\n"
            .. "Switch to the |cff33ccffLoot|r tab to mark items you want, or click |cffffd100Preview|r to see competition."
        )
        mainFrame.needsEmptyFS:Show()
        parent:SetHeight(160)
        return
    end

    mainFrame.needsEmptyFS:Hide()

    local yCursor = -4
    for idx = 1, #entries do
        local entry = entries[idx]
        local card = GetOrCreateNeedsCard(parent, idx)
        card.itemID = entry.itemID

        local itemName, itemLink, quality, _, _, _, _, _, _, tex = Compat.GetItemInfo(entry.itemID)
        local _, _, slotLabel = Compat.GetSlotsForItem(entry.itemID)
        if itemName then
            local color = QUALITY_COLORS[quality or 1] or "|cffffffff"
            card.icon:SetTexture(tex or 134400)
            card.itemFS:SetText(color .. itemName .. "|r")
        else
            local _, _, _, _, iconInstant = Compat.GetItemInfoInstant(entry.itemID)
            card.icon:SetTexture(iconInstant or 134400)
            card.itemFS:SetText("|cff888888Loading item #" .. tostring(entry.itemID) .. "...|r")
            RequestItemLoadOnce(entry.itemID)
        end

        local myTag = (entry.choice == LockManager.CHOICE_NEED) and "|cff55ff55NEED|r" or "|cffcc88ffNEED (ALT)|r"
        local comps = entry.competitors or {}
        local compTag
        if #comps == 0 then
            compTag = "|cff44ee66Uncontested|r"
            card:SetBackdropBorderColor(0.24, 0.55, 0.34, 0.85)
        else
            compTag = "|cffff7733" .. tostring(#comps) .. " Competing|r"
            card:SetBackdropBorderColor(0.75, 0.42, 0.18, 0.90)
        end
        card.badgeFS:SetText(myTag .. "  |cff666666|||r  " .. compTag)

        local slotInfo = slotLabel and ("  |cff88aacc[" .. slotLabel .. "]|r") or ""
        card.subMetaFS:SetText("Boss: " .. tostring(entry.bossName or "Unknown") .. slotInfo)

        -- Hide old competitor rows on this pooled card
        if card.compRows then
            for c = 1, #card.compRows do
                card.compRows[c]:Hide()
            end
        end

        local cardHeight = 48
        if #comps > 0 then
            local rowY = -46
            for cIdx = 1, #comps do
                local comp = comps[cIdx]
                local crow = GetOrCreateCompRow(card, cIdx)
                crow:ClearAllPoints()
                crow:SetPoint("TOPLEFT", card, "TOPLEFT", 6, rowY)
                crow:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, rowY)

                local classColor = comp.rec.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[comp.rec.classFile]
                local hexName = comp.rec.shortName or "Player"
                if classColor then
                    hexName = string.format("|cff%02x%02x%02x%s|r",
                        math.floor(classColor.r * 255),
                        math.floor(classColor.g * 255),
                        math.floor(classColor.b * 255),
                        hexName)
                end
                local chTag = (comp.choice == LockManager.CHOICE_NEED) and "|cff55ff55(Need)|r" or "|cffcc88ff(Alt)|r"
                crow.playerFS:SetText(hexName .. " " .. chTag)

                -- Hide previous equipped item chips
                if crow.eqChips then
                    for k = 1, #crow.eqChips do crow.eqChips[k]:Hide() end
                end

                local eqList = comp.equipped
                if not eqList or #eqList == 0 then
                    crow.wearingFS:Show()
                    crow.fallbackFS:SetText("|cff888888Non-equipment item|r")
                    crow.fallbackFS:Show()
                elseif not comp.gearSynced then
                    crow.wearingFS:Show()
                    crow.fallbackFS:SetText("|cffaaaaaaWaiting for gear sync...|r")
                    crow.fallbackFS:Show()
                else
                    local equippedNonEmpty = {}
                    for e = 1, #eqList do
                        if eqList[e].itemID then
                            equippedNonEmpty[#equippedNonEmpty + 1] = eqList[e]
                        end
                    end
                    if #equippedNonEmpty == 0 then
                        crow.wearingFS:Show()
                        crow.fallbackFS:SetText("|cff888888Empty slot|r")
                        crow.fallbackFS:Show()
                    else
                        crow.wearingFS:Show()
                        crow.fallbackFS:Hide()
                        local numChips = math.min(2, #equippedNonEmpty)
                        local chipWidth = (numChips == 2) and 205 or 420
                        for e = 1, numChips do
                            local slotEntry = equippedNonEmpty[e]
                            local chip = GetOrCreateEquippedChip(crow, e)
                            chip.itemID = slotEntry.itemID
                            chip.itemLink = slotEntry.itemLink
                            chip:ClearAllPoints()
                            chip:SetWidth(chipWidth)
                            if e == 1 then
                                chip:SetPoint("LEFT", crow.wearingFS, "RIGHT", 4, 0)
                            else
                                chip:SetPoint("LEFT", crow.eqChips[e - 1], "RIGHT", 8, 0)
                            end

                            local eName, eLink, eQual, eIlvl, _, _, _, _, _, eTex = Compat.GetItemInfo(slotEntry.itemLink or slotEntry.itemID)
                            if eName then
                                local qCol = QUALITY_COLORS[eQual or 1] or "|cffffffff"
                                local ilvlTag = (eIlvl and eIlvl > 0) and (" |cffaaaaaa(i" .. tostring(eIlvl) .. ")|r") or ""
                                chip.icon:SetTexture(eTex or 134400)
                                chip.fs:SetText(qCol .. eName .. "|r" .. ilvlTag)
                            else
                                local _, _, _, _, eInstantIcon = Compat.GetItemInfoInstant(slotEntry.itemID)
                                chip.icon:SetTexture(eInstantIcon or 134400)
                                chip.fs:SetText("|cff888888Loading #" .. tostring(slotEntry.itemID) .. "...|r")
                                RequestItemLoadOnce(slotEntry.itemID)
                            end
                            chip:Show()
                        end
                    end
                end

                crow:Show()
                rowY = rowY - 24
            end
            cardHeight = 46 + (#comps * 24) + 6
        end

        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, yCursor)
        card:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -2, yCursor)
        card:SetHeight(cardHeight)
        card:Show()

        yCursor = yCursor - cardHeight - 8
    end

    parent:SetHeight(math.max(260, math.abs(yCursor) + 8))
end

-- ---------------------------------------------------------------------------
-- TAB 3: GROUP / RAID STATUS (Narrowed to Selected Dungeon/Raid)
-- ---------------------------------------------------------------------------
function MainFrame.RefreshPartyTab()
    if not mainFrame then return end
    RefreshTopStatusBar()

    local isLeader = UnitIsGroupLeader and UnitIsGroupLeader("player")
    local inGroup = IsInGroup and IsInGroup()
    local inRaid = IsInRaid and IsInRaid()
    local grpLabel = Compat.GetGroupLabel()
    local dungeon = EnsureSelectedDungeon()
    local dungeonID = dungeon and dungeon.id or nil
    local dungeonName = dungeon and dungeon.name or "Selected Instance"

    mainFrame.recheckPartyBtn:SetShown(inGroup)
    mainFrame.needAltVoteBtn:SetShown(inGroup and isLeader)

    for i = 1, #partyRows do partyRows[i]:Hide() end
    for i = 1, #pendingReqRows do pendingReqRows[i]:Hide() end
    for i = 1, #inspectRows do inspectRows[i]:Hide() end

    if not inGroup then
        mainFrame.partyHeaderFS:SetText("|cffaaaaaaNot currently in a party or raid.|r Join or form a group to sync loot selections.")
        mainFrame.needAltPolicyFS:SetText("|cff88aaccShowing counts & selections for:|r |cffffd100" .. dungeonName .. "|r")
        mainFrame.inspectHeaderFS:SetText("")
        return
    end

    local numTotal = GetNumGroupMembers and GetNumGroupMembers() or 1
    local sizeTag = inRaid and (" (" .. tostring(numTotal) .. " raiders)") or ""

    if isLeader then
        if LockManager.IsLocked() then
            mainFrame.partyHeaderFS:SetText("|cff33ccff" .. grpLabel .. " Leader" .. sizeTag .. "|r  -  Locked (group vote to change)  |cffaaaaaa(" .. dungeonName .. ")|r")
        else
            mainFrame.partyHeaderFS:SetText("|cff33ccff" .. grpLabel .. " Leader" .. sizeTag .. "|r  -  |cff55ff55Unlocked|r (only LootPact user)  |cffaaaaaa(" .. dungeonName .. ")|r")
        end
    else
        local leader = Compat.GetShortName(LockManager.lockedByLeader or "Leader")
        if not LockManager.HasOtherAddonUsers() then
            mainFrame.partyHeaderFS:SetText(grpLabel .. " led by |cffffd100" .. leader .. "|r" .. sizeTag .. "  -  |cff55ff55Unlocked|r (only LootPact user).")
        elseif not LockManager.IsLocked() then
            mainFrame.partyHeaderFS:SetText(grpLabel .. " led by |cffffd100" .. leader .. "|r" .. sizeTag .. "  -  |cff55ff55Unlocked by leader|r.")
        else
            mainFrame.partyHeaderFS:SetText(grpLabel .. " led by |cffffd100" .. leader .. "|r" .. sizeTag .. "  -  Locked (group vote to change).")
        end
    end

    -- Need (Alt) policy status display
    if LockManager.activeNeedAltVote then
        local y, n, t = LockManager.GetNeedAltVoteTally()
        mainFrame.needAltPolicyFS:SetText(string.format("|cffcc88ffNeed (Alt) Vote Active:|r %d Allow / %d Disallow (of %d)", y, n, t))
    elseif LockManager.IsNeedAltAllowed() then
        mainFrame.needAltPolicyFS:SetText("|cffcc88ffNeed (Alt) Policy:|r |cff55ff55Allowed (rolls Need)|r  |cff666666|||r  |cffaaaaaaFiltered to:|r " .. dungeonName)
    elseif LockManager.needAltVoteDecided then
        mainFrame.needAltPolicyFS:SetText("|cffcc88ffNeed (Alt) Policy:|r |cffffd100Disallowed (rolls Greed)|r  |cff666666|||r  |cffaaaaaaFiltered to:|r " .. dungeonName)
    else
        mainFrame.needAltPolicyFS:SetText("|cffcc88ffNeed (Alt) Policy:|r |cffaaaaaaPending vote (rolls Greed)|r  |cff666666|||r  |cffaaaaaaFiltered to:|r " .. dungeonName)
    end

    local members = {}
    for _, rec in pairs(LockManager.partyMembers) do
        if rec and not Compat.IsSelf(rec.name, rec.guid) then
            members[#members + 1] = rec
        end
    end
    table.sort(members, function(a, b) return a.shortName < b.shortName end)

    local parent = mainFrame.partyListContent
    for idx = 1, #members do
        local rec = members[idx]
        local row = partyRows[idx]
        if not row then
            row = CreateFrame("Frame", nil, parent)
            row:SetHeight(28)

            local bg = row:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints(row)
            row.bg = bg

            local nameFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            nameFS:SetPoint("LEFT", row, "LEFT", 8, 0)
            nameFS:SetWidth(145)
            nameFS:SetJustifyH("LEFT")
            row.nameFS = nameFS

            local statusFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            statusFS:SetPoint("LEFT", nameFS, "RIGHT", 6, 0)
            statusFS:SetWidth(175)
            statusFS:SetJustifyH("LEFT")
            row.statusFS = statusFS

            local countFS = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            countFS:SetPoint("LEFT", statusFS, "RIGHT", 6, 0)
            countFS:SetWidth(145)
            countFS:SetJustifyH("LEFT")
            row.countFS = countFS

            local viewBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            viewBtn:SetSize(96, 22)
            viewBtn:SetPoint("RIGHT", row, "RIGHT", -96, 0)
            viewBtn:SetText("Selections")
            row.viewBtn = viewBtn

            local lockBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            lockBtn:SetSize(84, 22)
            lockBtn:SetPoint("RIGHT", row, "RIGHT", -6, 0)
            row.lockBtn = lockBtn

            partyRows[idx] = row
        end

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((idx - 1) * 30))
        row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -((idx - 1) * 30))
        row.bg:SetColorTexture(idx % 2 == 0 and 0.11 or 0.08, idx % 2 == 0 and 0.11 or 0.08, 0.14, 0.75)

        local classColor = rec.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[rec.classFile]
        if classColor then
            row.nameFS:SetTextColor(classColor.r, classColor.g, classColor.b)
        else
            row.nameFS:SetTextColor(1, 1, 1)
        end
        row.nameFS:SetText(rec.shortName)

        if rec.tampered then
            row.statusFS:SetText("|cffff3333TAMPERED!|r " .. (rec.tamperReason or ""))
        elseif rec.versionMismatch then
            row.statusFS:SetText("|cffffaa00Version v" .. tostring(rec.version or "?") .. " (Update)|r")
        elseif rec.verified then
            row.statusFS:SetText("|cff44ee66Verified (v" .. tostring(rec.version or "?") .. ")|r")
        elseif rec.hasAddon then
            row.statusFS:SetText("|cffffd100Syncing / Checking...|r")
        elseif rec.handshakeActionTaken then
            row.statusFS:SetText("|cffff5555No Addon Detected|r")
        else
            row.statusFS:SetText("|cffaaaaaaWaiting for handshake...|r")
        end

        -- Counts narrowed strictly to the selected dungeon/raid!
        local needCnt, altCnt, passCnt = LockManager.CountMemberSelectionsForDungeon(rec, dungeonID)
        row.countFS:SetText(string.format("N:%d  Alt:%d  P:%d", needCnt, altCnt, passCnt))

        row.viewBtn:SetScript("OnClick", function()
            inspectedMemberName = rec.name
            MainFrame.RefreshPartyTab()
        end)

        if isLeader then
            row.lockBtn:Show()
            row.lockBtn:SetText(rec.locked and "Unlock" or "Lock")
            row.lockBtn:SetScript("OnClick", function()
                Comm.SendLockState(rec.name, not rec.locked)
                MainFrame.RefreshPartyTab()
            end)
        else
            row.lockBtn:Hide()
        end

        row:Show()
    end

    parent:SetHeight(math.max(120, #members * 30 + 6))

    -- Pending Change Votes
    local reqParent = mainFrame.pendingReqContent
    local reqs = LockManager.pendingRequests or {}
    local selfFull = Compat.GetUnitFullName("player")
    if #reqs > 0 then
        mainFrame.pendingReqHeaderFS:SetText("|cffffd100Active " .. grpLabel .. " Change Votes (" .. tostring(#reqs) .. "):|r")
        for idx = 1, #reqs do
            local req = reqs[idx]
            local rRow = pendingReqRows[idx]
            if not rRow then
                rRow = CreateFrame("Frame", nil, reqParent)
                rRow:SetSize(690, 26)

                local txt = rRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                txt:SetPoint("LEFT", rRow, "LEFT", 6, 0)
                txt:SetWidth(440)
                txt:SetJustifyH("LEFT")
                rRow.txt = txt

                local okBtn = CreateFrame("Button", nil, rRow, "UIPanelButtonTemplate")
                okBtn:SetSize(74, 20)
                okBtn:SetPoint("RIGHT", rRow, "RIGHT", -84, 0)
                okBtn:SetText("Approve")
                rRow.okBtn = okBtn

                local noBtn = CreateFrame("Button", nil, rRow, "UIPanelButtonTemplate")
                noBtn:SetSize(74, 20)
                noBtn:SetPoint("RIGHT", rRow, "RIGHT", -6, 0)
                noBtn:SetText("Deny")
                rRow.noBtn = noBtn

                pendingReqRows[idx] = rRow
            end

            rRow:SetPoint("TOPLEFT", reqParent, "TOPLEFT", 0, -((idx - 1) * 28))
            local yesCount, noCount, total = LockManager.GetChangeVoteTally(req)
            rRow.txt:SetText(string.format("%s requests %d item change(s)  |cffaaaaaa(%d Approve / %d Deny of %d)|r", req.shortName, #req.changes, yesCount, noCount, total))

            local canVote = (req.playerName ~= selfFull and req.myVote == nil)
            rRow.okBtn:SetEnabled(canVote)
            rRow.noBtn:SetEnabled(canVote)
            rRow.okBtn:SetScript("OnClick", function()
                Comm.SendChangeVote(req.id, true)
                MainFrame.RefreshPartyTab()
            end)
            rRow.noBtn:SetScript("OnClick", function()
                Comm.SendChangeVote(req.id, false)
                MainFrame.RefreshPartyTab()
            end)
            rRow:Show()
        end
    else
        mainFrame.pendingReqHeaderFS:SetText("|cff888888No active change votes.|r")
    end

    -- Inspected Member Selections panel (narrowed to selected dungeon/raid!)
    local inspParent = mainFrame.inspectListContent
    local targetRec = inspectedMemberName and LockManager.GetMember(inspectedMemberName) or nil
    if targetRec then
        local items = LockManager.GetMemberSelectionsForDungeon(targetRec, dungeonID)
        mainFrame.inspectHeaderFS:SetText("|cff33ccff" .. targetRec.shortName .. "'s Selections for " .. dungeonName .. "|r (" .. tostring(#items) .. " non-Greed):")

        for idx = 1, #items do
            local entry = items[idx]
            local iRow = inspectRows[idx]
            if not iRow then
                iRow = CreateFrame("Frame", nil, inspParent)
                iRow:SetHeight(22)
                iRow:EnableMouse(true)

                local icon = iRow:CreateTexture(nil, "ARTWORK")
                icon:SetSize(18, 18)
                icon:SetPoint("LEFT", iRow, "LEFT", 4, 0)
                iRow.icon = icon

                local nameFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                nameFS:SetPoint("LEFT", icon, "RIGHT", 6, 0)
                nameFS:SetPoint("RIGHT", iRow, "RIGHT", -190, 0)
                nameFS:SetJustifyH("LEFT")
                nameFS:SetWordWrap(false)
                iRow.nameFS = nameFS

                local bossFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                bossFS:SetPoint("RIGHT", iRow, "RIGHT", -90, 0)
                bossFS:SetWidth(96)
                bossFS:SetJustifyH("RIGHT")
                bossFS:SetWordWrap(false)
                iRow.bossFS = bossFS

                local choiceFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                choiceFS:SetPoint("RIGHT", iRow, "RIGHT", -8, 0)
                choiceFS:SetWidth(76)
                choiceFS:SetJustifyH("RIGHT")
                iRow.choiceFS = choiceFS

                iRow:SetScript("OnEnter", function(self)
                    if self.itemID then
                        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                        GameTooltip:SetItemByID(self.itemID)
                        GameTooltip:Show()
                    end
                end)
                iRow:SetScript("OnLeave", function() GameTooltip:Hide() end)

                inspectRows[idx] = iRow
            end

            iRow.itemID = entry.itemID
            iRow:ClearAllPoints()
            iRow:SetPoint("TOPLEFT", inspParent, "TOPLEFT", 0, -((idx - 1) * 24))
            iRow:SetPoint("TOPRIGHT", inspParent, "TOPRIGHT", 0, -((idx - 1) * 24))

            local name, link, _, _, _, _, _, _, _, tex = Compat.GetItemInfo(entry.itemID)
            iRow.icon:SetTexture(tex or 134400)
            iRow.nameFS:SetText(link or name or ("Item #" .. tostring(entry.itemID)))
            iRow.bossFS:SetText(entry.bossName or "")
            if not name then
                RequestItemLoadOnce(entry.itemID)
            end

            if entry.choice == LockManager.CHOICE_NEED then
                iRow.choiceFS:SetText("|cff55ff55NEED|r")
            elseif entry.choice == LockManager.CHOICE_NEED_ALT then
                iRow.choiceFS:SetText("|cffcc88ffNEED (ALT)|r")
            else
                iRow.choiceFS:SetText("|cffff6666PASS|r")
            end
            iRow:Show()
        end
        inspParent:SetHeight(math.max(90, #items * 24 + 6))
    else
        mainFrame.inspectHeaderFS:SetText("|cff888888Click 'Selections' on any member above to inspect their Need/Pass items for " .. dungeonName .. ".|r")
    end
end

-- ---------------------------------------------------------------------------
-- Switch Tabs & Refresh Active Tab
-- ---------------------------------------------------------------------------
function MainFrame.RefreshActiveTab()
    if not mainFrame then return end
    if activeTab == 1 then
        MainFrame.RefreshDungeonTab()
    elseif activeTab == 2 then
        MainFrame.RefreshNeedsTab()
    elseif activeTab == 3 then
        MainFrame.RefreshPartyTab()
    elseif activeTab == 4 then
        SettingsPanel.RefreshAll()
    end
end

function MainFrame.SelectTab(tabIndex)
    if not mainFrame then return end
    HideDropdownMenu()
    activeTab = tabIndex or 1

    for i = 1, 4 do
        local isSelected = (i == activeTab)
        mainFrame.tabPanels[i]:SetShown(isSelected)
    end

    -- Show shared Dungeon/Raid selector bar on Loot, My Needs, and Group Status tabs
    local showSelector = (activeTab ~= 4)
    if mainFrame.selectorBar then
        mainFrame.selectorBar:SetShown(showSelector)
    end
    for i = 1, 4 do
        mainFrame.tabPanels[i]:ClearAllPoints()
        mainFrame.tabPanels[i]:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", 14, (i == 4) and -42 or -78)
        mainFrame.tabPanels[i]:SetPoint("BOTTOMRIGHT", mainFrame, "BOTTOMRIGHT", -14, 14)
    end

    if PanelTemplates_SetTab then
        PanelTemplates_SetTab(mainFrame, activeTab)
    end

    MainFrame.RefreshActiveTab()
end

-- ---------------------------------------------------------------------------
-- Construct Main Window
-- ---------------------------------------------------------------------------
function MainFrame.Create()
    if mainFrame then return mainFrame end

    local f = CreateFrame("Frame", "LootPactMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(760, 600)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    f:SetFrameStrata("HIGH")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetScript("OnHide", HideDropdownMenu)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.06, 0.06, 0.09, 0.96)
    f:Hide()

    if UISpecialFrames then
        table.insert(UISpecialFrames, "LootPactMainFrame")
    end

    -- Title Bar
    local titleIcon = f:CreateTexture(nil, "ARTWORK")
    titleIcon:SetSize(22, 22)
    titleIcon:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -12)
    titleIcon:SetTexture("Interface\\AddOns\\LootPact\\Media\\LootPactIcon")
    titleIcon:SetTexCoord(0.06, 0.94, 0.06, 0.94)

    local titleFS = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleFS:SetPoint("LEFT", titleIcon, "RIGHT", 8, 0)
    titleFS:SetText("|cff33ccffLootPact|r |cffaaaaaa- WoW: Forever|r")

    local integrityBtn = CreateFrame("Button", nil, f)
    integrityBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -38, -12)
    integrityBtn:SetSize(160, 20)

    local integrityFS = integrityBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    integrityFS:SetPoint("RIGHT", integrityBtn, "RIGHT", 0, 0)
    f.integrityFS = integrityFS

    integrityBtn:SetScript("OnEnter", function(self)
        local isClean, issues, digest = Integrity.RunSelfCheck()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        if isClean then
            GameTooltip:SetText("LootPact Integrity: Verified", 0.3, 0.95, 0.45)
            GameTooltip:AddLine("All code probes, roll hooks, and loot tables match the official build.", 1, 1, 1, true)
            GameTooltip:AddLine("Runtime Digest: " .. tostring(digest), 0.7, 0.7, 0.7)
        else
            GameTooltip:SetText("LootPact Integrity Warning (" .. tostring(#issues) .. ")", 1, 0.3, 0.3)
            GameTooltip:AddLine("The following checks did not match:", 1, 1, 1)
            for i = 1, #issues do
                GameTooltip:AddLine(" - " .. tostring(issues[i]), 1, 0.6, 0.6)
            end
        end
        GameTooltip:Show()
    end)
    integrityBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    closeBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    closeBtn:SetScript("OnClick", function()
        HideDropdownMenu()
        f:Hide()
    end)

    -- Shared Top Dungeon / Raid Dropdown Selector Bar (narrows Loot, My Needs, and Group Status tabs)
    local selectorBar = CreateFrame("Frame", nil, f, "BackdropTemplate")
    selectorBar:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -40)
    selectorBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -40)
    selectorBar:SetHeight(34)
    selectorBar:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    selectorBar:SetBackdropColor(0.08, 0.09, 0.14, 0.92)
    selectorBar:SetBackdropBorderColor(0.30, 0.36, 0.48, 0.85)
    f.selectorBar = selectorBar

    local selLabelFS = selectorBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    selLabelFS:SetPoint("LEFT", selectorBar, "LEFT", 10, 0)
    selLabelFS:SetText("Dungeon / Raid:")

    local dropdownBtn = CreateFrame("Button", nil, selectorBar, "BackdropTemplate")
    dropdownBtn:SetPoint("LEFT", selLabelFS, "RIGHT", 8, 0)
    dropdownBtn:SetSize(410, 24)
    dropdownBtn:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    dropdownBtn:SetBackdropColor(0.05, 0.06, 0.09, 0.95)
    dropdownBtn:SetBackdropBorderColor(0.42, 0.50, 0.66, 0.95)

    local dropdownTextFS = dropdownBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    dropdownTextFS:SetPoint("LEFT", dropdownBtn, "LEFT", 8, 0)
    dropdownTextFS:SetPoint("RIGHT", dropdownBtn, "RIGHT", -24, 0)
    dropdownTextFS:SetJustifyH("LEFT")
    dropdownTextFS:SetWordWrap(false)
    f.dropdownTextFS = dropdownTextFS

    local arrowTex = dropdownBtn:CreateTexture(nil, "ARTWORK")
    arrowTex:SetSize(16, 16)
    arrowTex:SetPoint("RIGHT", dropdownBtn, "RIGHT", -5, 0)
    arrowTex:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")

    dropdownBtn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(0.35, 0.78, 1.0, 1.0)
    end)
    dropdownBtn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(0.42, 0.50, 0.66, 0.95)
    end)
    dropdownBtn:SetScript("OnClick", function(self)
        ToggleDropdownMenu(self)
    end)
    f.dropdownBtn = dropdownBtn

    local announceBtn = CreateFrame("Button", nil, selectorBar, "UIPanelButtonTemplate")
    announceBtn:SetSize(124, 22)
    announceBtn:SetPoint("RIGHT", selectorBar, "RIGHT", -8, 0)
    announceBtn:SetText("Announce Needs")
    announceBtn:SetScript("OnClick", function()
        Comm.AnnounceNeedsForDungeon(selectedDungeonID)
    end)
    announceBtn:SetScript("OnEnter", function(self)
        local needIDs, altIDs, dungeon = Comm.GetDungeonNeedItems(selectedDungeonID)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Announce Needs", 1, 0.82, 0)
        GameTooltip:AddLine("Posts your Need items for this dungeon or raid to Party/Raid/Instance chat (or /say when solo). Customizable in Settings.", 1, 1, 1, true)
        if dungeon then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(string.format("%s: %d Need, %d Need (Alt)", dungeon.name, #needIDs, #altIDs), 0.5, 0.9, 1)
        end
        GameTooltip:Show()
    end)
    announceBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.announceBtn = announceBtn

    -- 4 Native In-Game Bottom Panel Tabs
    local tabNames = { "Loot", "My Needs", "Group Status", "Settings" }
    f.tabButtons = {}
    f.tabPanels = {}

    local tabTemplate = "PanelTabButtonTemplate"
    local isModernTab = true
    if C_XMLUtil and C_XMLUtil.GetTemplateInfo and not C_XMLUtil.GetTemplateInfo("PanelTabButtonTemplate") then
        tabTemplate = "CharacterFrameTabButtonTemplate"
        isModernTab = false
    end

    for i = 1, 4 do
        local ok, tb = pcall(CreateFrame, "Button", "LootPactMainFrameTab" .. i, f, tabTemplate)
        if not ok or not tb then
            tabTemplate = "CharacterFrameTabButtonTemplate"
            isModernTab = false
            tb = CreateFrame("Button", "LootPactMainFrameTab" .. i, f, tabTemplate)
        end

        tb:SetID(i)
        tb:SetText(tabNames[i])
        if i == 1 then
            tb:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 16, 4)
        else
            tb:SetPoint("LEFT", f.tabButtons[i - 1], "RIGHT", isModernTab and 4 or -14, 0)
        end

        if PanelTemplates_TabResize then
            PanelTemplates_TabResize(tb, 0)
        end

        tb:SetScript("OnClick", function()
            if PlaySound and SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_TAB then
                PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
            end
            MainFrame.SelectTab(i)
        end)

        f.tabButtons[i] = tb

        local panel = CreateFrame("Frame", nil, f, "BackdropTemplate")
        panel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -78)
        panel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 14)
        panel:SetBackdrop({
            bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        panel:SetBackdropColor(0.05, 0.05, 0.08, 0.85)
        panel:SetBackdropBorderColor(0.30, 0.35, 0.45, 0.85)
        panel:Hide()
        f.tabPanels[i] = panel
    end

    if PanelTemplates_SetNumTabs then
        PanelTemplates_SetNumTabs(f, 4)
    end

    -- =======================================================================
    -- TAB 1: LOOT (Full-width Dungeon / Raid Boss Drops)
    -- =======================================================================
    local tab1 = f.tabPanels[1]

    local lockBanner = CreateFrame("Frame", nil, tab1, "BackdropTemplate")
    lockBanner:SetPoint("TOPLEFT", tab1, "TOPLEFT", 6, -6)
    lockBanner:SetPoint("TOPRIGHT", tab1, "TOPRIGHT", -6, -6)
    lockBanner:SetHeight(30)
    lockBanner:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    lockBanner:SetBackdropColor(0.22, 0.14, 0.04, 0.9)
    lockBanner:SetBackdropBorderColor(0.85, 0.62, 0.15, 0.9)
    lockBanner:Hide()
    f.lockBanner = lockBanner

    local lockBannerFS = lockBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lockBannerFS:SetPoint("LEFT", lockBanner, "LEFT", 8, 0)
    f.lockBannerFS = lockBannerFS

    local cancelDraftBtn = CreateFrame("Button", nil, lockBanner, "UIPanelButtonTemplate")
    cancelDraftBtn:SetSize(74, 20)
    cancelDraftBtn:SetPoint("RIGHT", lockBanner, "RIGHT", -6, 0)
    cancelDraftBtn:SetText("Cancel")
    cancelDraftBtn:SetScript("OnClick", function()
        LockManager.ClearDraftChanges()
        MainFrame.RefreshDungeonTab()
    end)
    f.cancelDraftBtn = cancelDraftBtn

    local submitDraftBtn = CreateFrame("Button", nil, lockBanner, "UIPanelButtonTemplate")
    submitDraftBtn:SetSize(130, 20)
    submitDraftBtn:SetPoint("RIGHT", cancelDraftBtn, "LEFT", -6, 0)
    submitDraftBtn:SetText("Request Approval")
    submitDraftBtn:SetScript("OnClick", function()
        Comm.SendChangeRequest()
        MainFrame.RefreshDungeonTab()
    end)
    f.submitDraftBtn = submitDraftBtn

    local detailsBox = CreateFrame("Frame", nil, tab1, "BackdropTemplate")
    detailsBox:SetPoint("TOPLEFT", tab1, "TOPLEFT", 6, -6)
    detailsBox:SetPoint("BOTTOMRIGHT", tab1, "BOTTOMRIGHT", -6, 6)
    detailsBox:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    detailsBox:SetBackdropColor(0.06, 0.06, 0.09, 0.85)
    detailsBox:SetBackdropBorderColor(0.25, 0.28, 0.36, 0.85)
    f.detailsBox = detailsBox

    local dungeonTitleFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    dungeonTitleFS:SetPoint("TOPLEFT", detailsBox, "TOPLEFT", 14, -10)
    dungeonTitleFS:SetPoint("TOPRIGHT", detailsBox, "TOPRIGHT", -14, -10)
    dungeonTitleFS:SetJustifyH("LEFT")
    dungeonTitleFS:SetWordWrap(false)
    f.dungeonTitleFS = dungeonTitleFS

    local dungeonLevelFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    dungeonLevelFS:SetPoint("TOPLEFT", dungeonTitleFS, "BOTTOMLEFT", 0, -4)
    dungeonLevelFS:SetJustifyH("LEFT")
    f.dungeonLevelFS = dungeonLevelFS

    local dungeonLocationFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    dungeonLocationFS:SetPoint("TOPLEFT", dungeonLevelFS, "BOTTOMLEFT", 0, -2)
    dungeonLocationFS:SetJustifyH("LEFT")
    f.dungeonLocationFS = dungeonLocationFS

    local headerDivider = detailsBox:CreateTexture(nil, "ARTWORK")
    headerDivider:SetHeight(1)
    headerDivider:SetPoint("TOPLEFT", dungeonLocationFS, "BOTTOMLEFT", 0, -6)
    headerDivider:SetPoint("RIGHT", detailsBox, "RIGHT", -14, 0)
    headerDivider:SetColorTexture(0.28, 0.34, 0.45, 0.7)

    -- Boss Portrait above Boss Name
    local portraitFrame = CreateFrame("Frame", nil, detailsBox)
    portraitFrame:SetSize(64, 64)
    portraitFrame:SetPoint("TOP", headerDivider, "BOTTOM", 0, -6)

    local portraitBg = portraitFrame:CreateTexture(nil, "BACKGROUND")
    portraitBg:SetSize(56, 56)
    portraitBg:SetPoint("CENTER", portraitFrame, "CENTER", 0, 0)
    portraitBg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local bossPortraitTex = portraitFrame:CreateTexture(nil, "ARTWORK")
    bossPortraitTex:SetSize(54, 54)
    bossPortraitTex:SetPoint("CENTER", portraitFrame, "CENTER", 0, 0)
    if portraitFrame.CreateMaskTexture and bossPortraitTex.AddMaskTexture then
        local pMask = portraitFrame:CreateMaskTexture()
        pMask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        pMask:SetAllPoints(bossPortraitTex)
        bossPortraitTex:AddMaskTexture(pMask)
    end
    f.bossPortraitTex = bossPortraitTex

    local portraitRing = portraitFrame:CreateTexture(nil, "OVERLAY")
    portraitRing:SetSize(64, 64)
    portraitRing:SetPoint("CENTER", portraitFrame, "CENTER", 0, 0)
    portraitRing:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    portraitRing:SetTexCoord(0.0, 0.62, 0.0, 0.62)

    local bossNameFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    bossNameFS:SetPoint("TOP", portraitFrame, "BOTTOM", 0, -2)
    bossNameFS:SetPoint("LEFT", detailsBox, "LEFT", 14, 0)
    bossNameFS:SetPoint("RIGHT", detailsBox, "RIGHT", -14, 0)
    bossNameFS:SetJustifyH("CENTER")
    bossNameFS:SetWordWrap(false)
    f.bossNameFS = bossNameFS

    -- Full-width Boss Loot Scroll List
    local lootScroll = CreateFrame("ScrollFrame", nil, detailsBox, "UIPanelScrollFrameTemplate")
    lootScroll:SetPoint("TOPLEFT", bossNameFS, "BOTTOMLEFT", -6, -8)
    lootScroll:SetPoint("BOTTOMRIGHT", detailsBox, "BOTTOMRIGHT", -28, 38)

    local lootListContent = CreateFrame("Frame", nil, lootScroll)
    lootListContent:SetSize(680, 210)
    lootScroll:SetScrollChild(lootListContent)
    lootScroll:SetScript("OnSizeChanged", function(self, width)
        if width and width > 100 and math.abs((lootListContent:GetWidth() or 0) - width) > 1 then
            lootListContent:SetWidth(width)
        end
    end)
    f.lootListContent = lootListContent

    local emptyLootFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    emptyLootFS:SetPoint("CENTER", lootScroll, "CENTER", 0, 0)
    emptyLootFS:SetWidth(540)
    emptyLootFS:SetJustifyH("CENTER")
    emptyLootFS:Hide()
    f.emptyLootFS = emptyLootFS

    -- Bottom Boss Pagination Bar
    local bottomDivider = detailsBox:CreateTexture(nil, "ARTWORK")
    bottomDivider:SetHeight(1)
    bottomDivider:SetPoint("BOTTOMLEFT", detailsBox, "BOTTOMLEFT", 12, 34)
    bottomDivider:SetPoint("BOTTOMRIGHT", detailsBox, "BOTTOMRIGHT", -12, 34)
    bottomDivider:SetColorTexture(0.28, 0.34, 0.45, 0.6)

    local prevBossBtn = CreateFrame("Button", nil, detailsBox, "UIPanelButtonTemplate")
    prevBossBtn:SetSize(78, 22)
    prevBossBtn:SetPoint("BOTTOMLEFT", detailsBox, "BOTTOMLEFT", 12, 7)
    prevBossBtn:SetText("< Prev")
    prevBossBtn:SetScript("OnClick", function()
        selectedBossIndex = math.max(1, selectedBossIndex - 1)
        MainFrame.RefreshBossDrops()
    end)
    f.prevBossBtn = prevBossBtn

    local nextBossBtn = CreateFrame("Button", nil, detailsBox, "UIPanelButtonTemplate")
    nextBossBtn:SetSize(78, 22)
    nextBossBtn:SetPoint("BOTTOMRIGHT", detailsBox, "BOTTOMRIGHT", -12, 7)
    nextBossBtn:SetText("Next >")
    nextBossBtn:SetScript("OnClick", function()
        local d = Data.GetDungeonByID(selectedDungeonID)
        if d then
            selectedBossIndex = math.min(#d.bosses, selectedBossIndex + 1)
            MainFrame.RefreshBossDrops()
        end
    end)
    f.nextBossBtn = nextBossBtn

    local bossCountFS = detailsBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bossCountFS:SetPoint("LEFT", prevBossBtn, "RIGHT", 8, 0)
    bossCountFS:SetPoint("RIGHT", nextBossBtn, "LEFT", -8, 0)
    bossCountFS:SetJustifyH("CENTER")
    f.bossCountFS = bossCountFS

    -- =======================================================================
    -- TAB 2: MY NEEDS & COMPETITION (NEW!)
    -- =======================================================================
    local tab2 = f.tabPanels[2]

    local needsHeaderFS = tab2:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    needsHeaderFS:SetPoint("TOPLEFT", tab2, "TOPLEFT", 12, -12)
    needsHeaderFS:SetPoint("RIGHT", tab2, "RIGHT", -225, 0)
    needsHeaderFS:SetJustifyH("LEFT")
    needsHeaderFS:SetWordWrap(false)
    f.needsHeaderFS = needsHeaderFS

    local previewNeedsBtn = CreateFrame("Button", nil, tab2, "UIPanelButtonTemplate")
    previewNeedsBtn:SetSize(88, 22)
    previewNeedsBtn:SetPoint("TOPRIGHT", tab2, "TOPRIGHT", -10, -8)
    previewNeedsBtn:SetText("Preview")
    previewNeedsBtn:SetScript("OnClick", function()
        needsPreviewMode = not needsPreviewMode
        MainFrame.RefreshNeedsTab()
    end)
    f.previewNeedsBtn = previewNeedsBtn

    local refreshGearBtn = CreateFrame("Button", nil, tab2, "UIPanelButtonTemplate")
    refreshGearBtn:SetSize(112, 22)
    refreshGearBtn:SetPoint("RIGHT", previewNeedsBtn, "LEFT", -6, 0)
    refreshGearBtn:SetText("Refresh Gear")
    refreshGearBtn:SetScript("OnClick", function()
        if IsInGroup and IsInGroup() then
            Comm.SendEquippedGear(true)
            Comm.BroadcastPing()
            Comm.RequestInspectMissingGear()
            if ns.Print then
                ns.Print("Requested fresh gear & selection sync from group/raid.")
            end
        end
        MainFrame.RefreshNeedsTab()
    end)
    f.refreshGearBtn = refreshGearBtn

    local needsSubHintFS = tab2:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    needsSubHintFS:SetPoint("TOPLEFT", needsHeaderFS, "BOTTOMLEFT", 0, -4)
    needsSubHintFS:SetText("Shows all items you marked Need / Need (Alt) for this instance, who else wants them, and what they currently wear in that slot.")

    local needsScroll = CreateFrame("ScrollFrame", nil, tab2, "UIPanelScrollFrameTemplate")
    needsScroll:SetPoint("TOPLEFT", tab2, "TOPLEFT", 10, -48)
    needsScroll:SetPoint("BOTTOMRIGHT", tab2, "BOTTOMRIGHT", -30, 10)

    local needsListContent = CreateFrame("Frame", nil, needsScroll)
    needsListContent:SetSize(688, 360)
    needsScroll:SetScrollChild(needsListContent)
    needsScroll:SetScript("OnSizeChanged", function(self, width)
        if width and width > 100 and math.abs((needsListContent:GetWidth() or 0) - width) > 1 then
            needsListContent:SetWidth(width)
        end
    end)
    f.needsListContent = needsListContent

    local needsEmptyFS = tab2:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    needsEmptyFS:SetPoint("CENTER", needsScroll, "CENTER", 0, 10)
    needsEmptyFS:SetWidth(540)
    needsEmptyFS:SetJustifyH("CENTER")
    needsEmptyFS:Hide()
    f.needsEmptyFS = needsEmptyFS

    -- =======================================================================
    -- TAB 3: GROUP / RAID STATUS (Narrowed to Selected Dungeon/Raid)
    -- =======================================================================
    local tab3 = f.tabPanels[3]

    local partyHeaderFS = tab3:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    partyHeaderFS:SetPoint("TOPLEFT", tab3, "TOPLEFT", 12, -10)
    partyHeaderFS:SetPoint("RIGHT", tab3, "RIGHT", -390, 0)
    partyHeaderFS:SetJustifyH("LEFT")
    partyHeaderFS:SetWordWrap(false)
    f.partyHeaderFS = partyHeaderFS

    local needAltPolicyFS = tab3:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    needAltPolicyFS:SetPoint("TOPLEFT", partyHeaderFS, "BOTTOMLEFT", 0, -3)
    f.needAltPolicyFS = needAltPolicyFS

    local recheckPartyBtn = CreateFrame("Button", nil, tab3, "UIPanelButtonTemplate")
    recheckPartyBtn:SetSize(88, 22)
    recheckPartyBtn:SetPoint("TOPRIGHT", tab3, "TOPRIGHT", -10, -8)
    recheckPartyBtn:SetText("Re-Verify")
    recheckPartyBtn:SetScript("OnClick", function()
        Comm.BroadcastPing()
        Comm.ChallengeAllPeers()
        if ns.Print then
            ns.Print("Requested fresh sync & mutual integrity verification from all group/raid members.")
        end
    end)
    f.recheckPartyBtn = recheckPartyBtn

    local needAltVoteBtn = CreateFrame("Button", nil, tab3, "UIPanelButtonTemplate")
    needAltVoteBtn:SetSize(112, 22)
    needAltVoteBtn:SetPoint("RIGHT", recheckPartyBtn, "LEFT", -5, 0)
    needAltVoteBtn:SetText("Vote: Need (Alt)")
    needAltVoteBtn:SetScript("OnClick", function()
        Comm.InitiateNeedAltVote()
        MainFrame.RefreshPartyTab()
    end)
    f.needAltVoteBtn = needAltVoteBtn

    local previewPopupBtn = CreateFrame("Button", nil, tab3, "UIPanelButtonTemplate")
    previewPopupBtn:SetSize(96, 22)
    previewPopupBtn:SetPoint("RIGHT", needAltVoteBtn, "LEFT", -5, 0)
    previewPopupBtn:SetText("Preview Popup")
    previewPopupBtn:SetScript("OnClick", function()
        if ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopupPreview then
            ns.ApprovalDialog.ShowPartyPopupPreview()
        end
    end)
    f.previewPopupBtn = previewPopupBtn

    local previewSelBtn = CreateFrame("Button", nil, tab3, "UIPanelButtonTemplate")
    previewSelBtn:SetSize(108, 22)
    previewSelBtn:SetPoint("RIGHT", previewPopupBtn, "LEFT", -5, 0)
    previewSelBtn:SetText("Preview Picks")
    previewSelBtn:SetScript("OnClick", function()
        if ns.ApprovalDialog and ns.ApprovalDialog.ShowMemberSelectionsPreview then
            ns.ApprovalDialog.ShowMemberSelectionsPreview()
        end
    end)
    f.previewSelBtn = previewSelBtn

    local partyScroll = CreateFrame("ScrollFrame", nil, tab3, "UIPanelScrollFrameTemplate")
    partyScroll:SetPoint("TOPLEFT", tab3, "TOPLEFT", 10, -46)
    partyScroll:SetPoint("TOPRIGHT", tab3, "TOPRIGHT", -30, -46)
    partyScroll:SetHeight(148)

    local partyListContent = CreateFrame("Frame", nil, partyScroll)
    partyListContent:SetSize(688, 150)
    partyScroll:SetScrollChild(partyListContent)
    partyScroll:SetScript("OnSizeChanged", function(self, width)
        if width and width > 100 and math.abs((partyListContent:GetWidth() or 0) - width) > 1 then
            partyListContent:SetWidth(width)
        end
    end)
    f.partyListContent = partyListContent

    local pendingReqHeaderFS = tab3:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    pendingReqHeaderFS:SetPoint("TOPLEFT", tab3, "TOPLEFT", 12, -200)
    f.pendingReqHeaderFS = pendingReqHeaderFS

    local pendingReqContent = CreateFrame("Frame", nil, tab3)
    pendingReqContent:SetPoint("TOPLEFT", tab3, "TOPLEFT", 10, -216)
    pendingReqContent:SetSize(695, 62)
    f.pendingReqContent = pendingReqContent

    local inspectHeaderFS = tab3:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    inspectHeaderFS:SetPoint("TOPLEFT", tab3, "TOPLEFT", 12, -284)
    f.inspectHeaderFS = inspectHeaderFS

    local inspectScroll = CreateFrame("ScrollFrame", nil, tab3, "UIPanelScrollFrameTemplate")
    inspectScroll:SetPoint("TOPLEFT", tab3, "TOPLEFT", 10, -302)
    inspectScroll:SetPoint("BOTTOMRIGHT", tab3, "BOTTOMRIGHT", -30, 10)

    local inspectListContent = CreateFrame("Frame", nil, inspectScroll)
    inspectListContent:SetSize(688, 120)
    inspectScroll:SetScrollChild(inspectListContent)
    inspectScroll:SetScript("OnSizeChanged", function(self, width)
        if width and width > 100 and math.abs((inspectListContent:GetWidth() or 0) - width) > 1 then
            inspectListContent:SetWidth(width)
        end
    end)
    f.inspectListContent = inspectListContent

    -- =======================================================================
    -- TAB 4: SETTINGS
    -- =======================================================================
    local tab4 = f.tabPanels[4]
    SettingsPanel.BuildContent(tab4)

    mainFrame = f

    LockManager.RegisterListener(function()
        if mainFrame and mainFrame:IsShown() then
            MainFrame.RefreshActiveTab()
        end
    end)

    EnsureSelectedDungeon()
    return f
end

function MainFrame.GetSelectedDungeonID()
    EnsureSelectedDungeon()
    return selectedDungeonID
end

function MainFrame.ShowNeedsPreview()
    needsPreviewMode = true
    MainFrame.ShowTab(2)
end

function MainFrame.Toggle(tabIndex)
    local f = MainFrame.Create()
    if f:IsShown() and (not tabIndex or tabIndex == activeTab) then
        HideDropdownMenu()
        f:Hide()
    else
        f:Show()
        MainFrame.SelectTab(tabIndex or activeTab or 1)
    end
end

function MainFrame.ShowTab(tabIndex)
    local f = MainFrame.Create()
    f:Show()
    MainFrame.SelectTab(tabIndex or 1)
end
