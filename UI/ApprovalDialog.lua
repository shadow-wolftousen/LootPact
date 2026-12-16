-- UI/ApprovalDialog.lua
-- Floating party vote popups:
--   1. Whole-party selection change vote (shown to every party member except requester)
--   2. Full-party Need (Alt) policy vote (shown to all party members when party fills up)

local _, ns = ...
local Compat = ns.Compat
local LockManager = ns.LockManager
local Comm = ns.Comm

local ApprovalDialog = {}
ns.ApprovalDialog = ApprovalDialog

local changeDialog
local currentRequestID
local itemRows = {}

local needAltDialog
local currentNeedAltVoteID

local CHOICE_COLORS = {
    [0] = "|cffaaaaaaPass|r",
    [1] = "|cff55ff55Need|r",
    [2] = "|cffffd100Greed|r",
    [4] = "|cffcc88ffNeed (Alt)|r",
}

-- ---------------------------------------------------------------------------
-- 1. Whole-Party Change Request Vote Dialog
-- ---------------------------------------------------------------------------
local function UpdateChangeDialogTally()
    if not changeDialog or not changeDialog:IsShown() or not currentRequestID then return end
    local req = LockManager.GetPendingRequest(currentRequestID)
    if not req then
        ApprovalDialog.ShowNextOrHide()
        return
    end

    local yesCount, noCount, total = LockManager.GetChangeVoteTally(req)
    if req.myVote == true then
        changeDialog.tallyFS:SetText(string.format("|cff55ff55You voted Approve|r  |cffaaaaaa(%d Approve, %d Deny of %d voters)|r", yesCount, noCount, total))
        changeDialog.approveBtn:Disable()
        changeDialog.denyBtn:Disable()
    elseif req.myVote == false then
        changeDialog.tallyFS:SetText(string.format("|cffff5555You voted Deny|r  |cffaaaaaa(%d Approve, %d Deny of %d voters)|r", yesCount, noCount, total))
        changeDialog.approveBtn:Disable()
        changeDialog.denyBtn:Disable()
    else
        changeDialog.tallyFS:SetText(string.format("Votes: |cff55ff55%d Approve|r / |cffff5555%d Deny|r  (of %d party voters)", yesCount, noCount, total))
        changeDialog.approveBtn:Enable()
        changeDialog.denyBtn:Enable()
    end
end

local function CreateChangeDialog()
    if changeDialog then return changeDialog end

    local f = CreateFrame("Frame", "LootPactApprovalDialog", UIParent, "BackdropTemplate")
    f:SetSize(420, 286)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.08, 0.08, 0.12, 0.96)
    f:Hide()

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    closeBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    closeBtn:SetScript("OnClick", function()
        f:Hide()
    end)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", f, "TOP", 0, -14)
    title:SetText("LootPact - Party Change Vote")
    f.title = title

    local subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    subtitle:SetPoint("TOP", title, "BOTTOM", 0, -6)
    subtitle:SetWidth(380)
    f.subtitle = subtitle

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -62)
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -36, 66)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(360, 140)
    scroll:SetScrollChild(content)
    f.content = content

    local tallyFS = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tallyFS:SetPoint("BOTTOM", f, "BOTTOM", 0, 44)
    tallyFS:SetWidth(380)
    tallyFS:SetJustifyH("CENTER")
    f.tallyFS = tallyFS

    local approveBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    approveBtn:SetSize(130, 26)
    approveBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 48, 12)
    approveBtn:SetText("Vote Approve")
    approveBtn:SetScript("OnClick", function()
        if currentRequestID then
            Comm.SendChangeVote(currentRequestID, true)
            UpdateChangeDialogTally()
        end
    end)
    f.approveBtn = approveBtn

    local denyBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    denyBtn:SetSize(130, 26)
    denyBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -48, 12)
    denyBtn:SetText("Vote Deny")
    denyBtn:SetScript("OnClick", function()
        if currentRequestID then
            Comm.SendChangeVote(currentRequestID, false)
            UpdateChangeDialogTally()
        end
    end)
    f.denyBtn = denyBtn

    changeDialog = f
    return f
end

local function RenderRow(parent, idx, change)
    local row = itemRows[idx]
    if not row then
        row = CreateFrame("Frame", nil, parent)
        row:SetHeight(24)
        row:SetWidth(355)

        local icon = row:CreateTexture(nil, "ARTWORK")
        icon:SetSize(20, 20)
        icon:SetPoint("LEFT", row, "LEFT", 2, 0)
        row.icon = icon

        local nameFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        nameFS:SetPoint("LEFT", icon, "RIGHT", 6, 0)
        nameFS:SetWidth(195)
        nameFS:SetJustifyH("LEFT")
        nameFS:SetWordWrap(false)
        row.nameFS = nameFS

        local diffFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        diffFS:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        diffFS:SetJustifyH("RIGHT")
        row.diffFS = diffFS

        row:EnableMouse(true)
        row:SetScript("OnEnter", function(self)
            if self.itemID then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetItemByID(self.itemID)
                GameTooltip:Show()
            end
        end)
        row:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)

        itemRows[idx] = row
    end

    row.itemID = change.itemID
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((idx - 1) * 26))

    local itemName, itemLink, _, _, _, _, _, _, _, itemTexture = Compat.GetItemInfo(change.itemID)
    row.icon:SetTexture(itemTexture or 134400)
    if itemLink then
        row.nameFS:SetText(itemLink)
    elseif itemName then
        row.nameFS:SetText(itemName)
    else
        row.nameFS:SetText("Item #" .. tostring(change.itemID))
        Compat.ContinueOnItemLoad(change.itemID, function()
            if changeDialog and changeDialog:IsShown() and row.itemID == change.itemID then
                local n, l, _, _, _, _, _, _, _, tex = Compat.GetItemInfo(change.itemID)
                row.icon:SetTexture(tex or 134400)
                row.nameFS:SetText(l or n or ("Item #" .. tostring(change.itemID)))
            end
        end)
    end

    local oldTxt = CHOICE_COLORS[change.oldChoice] or "|cffffd100Greed|r"
    local newTxt = CHOICE_COLORS[change.newChoice] or "|cffffd100Greed|r"
    row.diffFS:SetText(oldTxt .. " -> " .. newTxt)

    row:Show()
    return row
end

function ApprovalDialog.ShowRequest(req)
    if not req then return end
    -- Never show the vote popup to the player who made the change
    if req.playerName == Compat.GetUnitFullName("player") then return end

    local f = CreateChangeDialog()
    currentRequestID = req.id

    f.subtitle:SetText("|cff33ccff" .. req.shortName .. "|r wants to change " .. tostring(#req.changes) .. " loot selection(s):")

    for i = 1, #itemRows do
        itemRows[i]:Hide()
    end
    for i = 1, #req.changes do
        RenderRow(f.content, i, req.changes[i])
    end
    f.content:SetHeight(math.max(120, #req.changes * 26 + 8))

    f:Show()
    UpdateChangeDialogTally()
end

function ApprovalDialog.OnChangeRequestResolved(reqID)
    if currentRequestID == reqID then
        currentRequestID = nil
        ApprovalDialog.ShowNextOrHide()
    end
end

function ApprovalDialog.ShowNextOrHide()
    local selfFull = Compat.GetUnitFullName("player")
    if LockManager.pendingRequests then
        for i = 1, #LockManager.pendingRequests do
            local req = LockManager.pendingRequests[i]
            if req.playerName ~= selfFull and req.myVote == nil then
                ApprovalDialog.ShowRequest(req)
                return
            end
        end
    end
    currentRequestID = nil
    if changeDialog then
        changeDialog:Hide()
    end
end

-- ---------------------------------------------------------------------------
-- 2. Full-Party Need (Alt) Policy Vote Dialog
-- ---------------------------------------------------------------------------
local function UpdateNeedAltDialogTally()
    if not needAltDialog or not needAltDialog:IsShown() then return end
    local vote = LockManager.activeNeedAltVote
    if not vote or vote.id ~= currentNeedAltVoteID then
        needAltDialog:Hide()
        return
    end

    local yesCount, noCount, total = LockManager.GetNeedAltVoteTally()
    if vote.myVote == true then
        needAltDialog.tallyFS:SetText(string.format("|cff55ff55You voted Allow|r  |cffaaaaaa(%d Allow, %d Disallow of %d)|r", yesCount, noCount, total))
        needAltDialog.allowBtn:Disable()
        needAltDialog.disallowBtn:Disable()
    elseif vote.myVote == false then
        needAltDialog.tallyFS:SetText(string.format("|cffffd100You voted Disallow (Greed)|r  |cffaaaaaa(%d Allow, %d Disallow of %d)|r", yesCount, noCount, total))
        needAltDialog.allowBtn:Disable()
        needAltDialog.disallowBtn:Disable()
    else
        needAltDialog.tallyFS:SetText(string.format("Votes: |cff55ff55%d Allow|r / |cffffd100%d Disallow|r  (of %d party members)", yesCount, noCount, total))
        needAltDialog.allowBtn:Enable()
        needAltDialog.disallowBtn:Enable()
    end
end

local function CreateNeedAltDialog()
    if needAltDialog then return needAltDialog end

    local f = CreateFrame("Frame", "LootPactNeedAltVoteDialog", UIParent, "BackdropTemplate")
    f:SetSize(390, 178)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, -40)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.08, 0.07, 0.14, 0.96)
    f:Hide()

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    closeBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    closeBtn:SetScript("OnClick", function()
        f:Hide()
    end)

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(24, 24)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -14)
    icon:SetTexture("Interface\\Buttons\\UI-GroupLoot-Dice-Up")
    icon:SetVertexColor(0.82, 0.52, 1.0)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    title:SetText("|cffcc88ffLootPact - Allow Need (Alt)?|r")

    local desc = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    desc:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -48)
    desc:SetPoint("TOPRIGHT", f, "TOPRIGHT", -20, -48)
    desc:SetJustifyH("CENTER")
    desc:SetText("The party is full! Allow |cffcc88ffNeed (Alt)|r rolls for this run?\nIf disallowed, all Need (Alt) selections will roll |cffffd100Greed|r.")

    local tallyFS = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tallyFS:SetPoint("BOTTOM", f, "BOTTOM", 0, 48)
    tallyFS:SetWidth(350)
    tallyFS:SetJustifyH("CENTER")
    f.tallyFS = tallyFS

    local allowBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    allowBtn:SetSize(145, 26)
    allowBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 32, 14)
    allowBtn:SetText("Allow Need (Alt)")
    allowBtn:SetScript("OnClick", function()
        if currentNeedAltVoteID then
            Comm.SendNeedAltVote(currentNeedAltVoteID, true)
            UpdateNeedAltDialogTally()
        end
    end)
    f.allowBtn = allowBtn

    local disallowBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    disallowBtn:SetSize(145, 26)
    disallowBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 14)
    disallowBtn:SetText("Disallow (Greed)")
    disallowBtn:SetScript("OnClick", function()
        if currentNeedAltVoteID then
            Comm.SendNeedAltVote(currentNeedAltVoteID, false)
            UpdateNeedAltDialogTally()
        end
    end)
    f.disallowBtn = disallowBtn

    needAltDialog = f
    return f
end

function ApprovalDialog.ShowNeedAltVote(vote)
    if not vote then return end
    local f = CreateNeedAltDialog()
    currentNeedAltVoteID = vote.id
    f:Show()
    UpdateNeedAltDialogTally()
end

function ApprovalDialog.OnNeedAltVoteResolved(voteID)
    if not voteID or currentNeedAltVoteID == voteID then
        currentNeedAltVoteID = nil
        if needAltDialog then
            needAltDialog:Hide()
        end
    end
end

-- ---------------------------------------------------------------------------
-- 3. Leader Party Join Status Popup
-- Shows each teammate's portrait/class icon, live addon status icon,
-- per-player Whisper & Kick icon buttons, and a bottom Send Group Message button.
-- ---------------------------------------------------------------------------
local partyPopup
local partyCards = {}
local partyPopupPreviewMode = false

local function GetDismissedMembers()
    if LootPactCharDB then
        LootPactCharDB.dismissedPopupMembers = LootPactCharDB.dismissedPopupMembers or {}
        return LootPactCharDB.dismissedPopupMembers
    end
    return {}
end

local PREVIEW_MEMBERS = {
    {
        name = "Thorgar-Forever",
        shortName = "Thorgar",
        classFile = "WARRIOR",
        hasAddon = true,
        verified = true,
        version = "1.0.0",
        isPreview = true,
        selections = {
            [12940] = LockManager.CHOICE_NEED,      -- Dal'Rend's Sacred Charge
            [12939] = LockManager.CHOICE_NEED,      -- Dal'Rend's Tribal Guardian
            [12927] = LockManager.CHOICE_NEED,      -- Truestrike Shoulders
            [1973]  = LockManager.CHOICE_NEED_ALT,  -- Orb of Deception (BoE)
            [12602] = LockManager.CHOICE_PASS,      -- Draconian Deflector
        },
    },
    {
        name = "Lyra-Forever",
        shortName = "Lyra",
        classFile = "PRIEST",
        hasAddon = false,
        handshakeActionTaken = true,
        isPreview = true,
        selections = {},
    },
    {
        name = "Kaelen-Forever",
        shortName = "Kaelen",
        classFile = "MAGE",
        hasAddon = true,
        versionMismatch = true,
        version = "0.9.0",
        isPreview = true,
        selections = {
            [12930] = LockManager.CHOICE_NEED,      -- Briarwood Reed
            [13937] = LockManager.CHOICE_NEED,      -- Headmaster's Charge
            [14512] = LockManager.CHOICE_NEED_ALT,  -- Pattern: Truefaith Vestments
        },
    },
    {
        name = "Vexx-Forever",
        shortName = "Vexx",
        classFile = "ROGUE",
        hasAddon = true,
        tampered = true,
        tamperReason = "Code/database digest mismatch",
        version = "1.0.0",
        isPreview = true,
        selections = {
            [12590] = LockManager.CHOICE_NEED,      -- Felstriker
            [12587] = LockManager.CHOICE_PASS,      -- Eye of Rend
        },
    },
}

local function FindPartyUnitForMember(fullName)
    if not fullName or not IsInGroup or not IsInGroup() then return nil end
    local num = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, num do
        local unit = prefix .. i
        if UnitExists(unit) and Compat.GetUnitFullName(unit) == fullName then
            return unit
        end
    end
    return nil
end

local function CreateSmallIconButton(parent, texturePath, tintR, tintG, tintB)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(26, 24)

    local border = btn:CreateTexture(nil, "BACKGROUND")
    border:SetAllPoints(btn)
    border:SetColorTexture(tintR * 0.65, tintG * 0.65, tintB * 0.65, 0.9)
    btn.border = border

    local bg = btn:CreateTexture(nil, "BORDER")
    bg:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
    bg:SetColorTexture(0.10, 0.10, 0.14, 0.92)
    btn.bg = bg

    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER", btn, "CENTER", 0, 0)
    icon:SetTexture(texturePath)
    icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)
    btn.icon = icon

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(bg)
    hl:SetColorTexture(1, 1, 1, 0.18)

    return btn
end

local function CreatePartyCard(parent, idx)
    local card = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    card:SetSize(92, 114)
    card:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    card:SetBackdropColor(0.09, 0.09, 0.13, 0.9)
    card:SetBackdropBorderColor(0.28, 0.32, 0.42, 0.85)

    -- Portrait / Class Icon area
    local portraitBtn = CreateFrame("Button", nil, card)
    portraitBtn:SetSize(48, 48)
    portraitBtn:SetPoint("TOP", card, "TOP", 0, -8)

    local portraitBg = portraitBtn:CreateTexture(nil, "BACKGROUND")
    portraitBg:SetSize(46, 46)
    portraitBg:SetPoint("CENTER", portraitBtn, "CENTER", 0, 0)
    portraitBg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local portraitTex = portraitBtn:CreateTexture(nil, "ARTWORK")
    portraitTex:SetSize(42, 42)
    portraitTex:SetPoint("CENTER", portraitBtn, "CENTER", 0, 0)
    if portraitBtn.CreateMaskTexture and portraitTex.AddMaskTexture then
        local mask = portraitBtn:CreateMaskTexture()
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetAllPoints(portraitTex)
        portraitTex:AddMaskTexture(mask)
    end
    card.portraitTex = portraitTex

    -- Status badge icon anchored cleanly at bottom-right of portrait
    local statusBg = portraitBtn:CreateTexture(nil, "OVERLAY")
    statusBg:SetSize(22, 22)
    statusBg:SetPoint("BOTTOMRIGHT", portraitBtn, "BOTTOMRIGHT", 3, -2)
    statusBg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local statusTex = portraitBtn:CreateTexture(nil, "OVERLAY", nil, 2)
    statusTex:SetSize(18, 18)
    statusTex:SetPoint("CENTER", statusBg, "CENTER", 0, 0)
    card.statusTex = statusTex

    portraitBtn:SetScript("OnEnter", function(self)
        local rec = card.memberRec
        if not rec then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(rec.shortName, 1, 1, 1)
        if rec.tampered then
            GameTooltip:AddLine("Status: TAMPERED", 1, 0.25, 0.25)
            if rec.tamperReason then
                GameTooltip:AddLine(rec.tamperReason, 1, 0.7, 0.7, true)
            end
        elseif rec.versionMismatch then
            GameTooltip:AddLine("Status: Version Mismatch (v" .. tostring(rec.version or "?") .. ")", 1, 0.75, 0.2)
            GameTooltip:AddLine("Player needs to update LootPact via CurseForge.", 1, 1, 1, true)
        elseif rec.verified then
            GameTooltip:AddLine("Status: Verified (v" .. tostring(rec.version or "?") .. ")", 0.3, 0.95, 0.45)
        elseif rec.hasAddon then
            GameTooltip:AddLine("Status: Syncing / Verifying...", 1, 0.85, 0.2)
        elseif rec.handshakeActionTaken then
            GameTooltip:AddLine("Status: LootPact Not Detected", 1, 0.35, 0.35)
        else
            GameTooltip:AddLine("Status: Checking for LootPact...", 0.75, 0.75, 0.8)
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Click to view " .. rec.shortName .. "'s loot selections", 0.35, 0.85, 1)
        GameTooltip:Show()
    end)
    portraitBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    portraitBtn:SetScript("OnClick", function()
        if card.memberRec and ApprovalDialog.ShowMemberSelectionsPopup then
            ApprovalDialog.ShowMemberSelectionsPopup(card.memberRec)
        end
    end)

    -- Player Name
    local nameFS = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    nameFS:SetPoint("TOP", portraitBtn, "BOTTOM", 0, -4)
    nameFS:SetWidth(84)
    nameFS:SetJustifyH("CENTER")
    nameFS:SetWordWrap(false)
    card.nameFS = nameFS

    -- Icon buttons under each player: [Send Message (Whisper)] and [Kick]
    local msgBtn = CreateSmallIconButton(card, "Interface\\CHATFRAME\\UI-ChatIcon-Chat-Up", 0.30, 0.75, 1.0)
    msgBtn:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 14, 8)
    msgBtn:SetScript("OnClick", function()
        if card.memberRec then
            if card.memberRec.isPreview then
                if ns.Print then
                    ns.Print("|cffffd100[Preview]|r Would whisper " .. card.memberRec.shortName .. ": " .. Comm.BuildMemberActionMessage(card.memberRec))
                end
            else
                Comm.WhisperMemberFromPopup(card.memberRec)
            end
        end
    end)
    msgBtn:SetScript("OnEnter", function(self)
        local rec = card.memberRec
        if not rec then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Send Whisper to " .. rec.shortName, 0.35, 0.85, 1)
        GameTooltip:AddLine(Comm.BuildMemberActionMessage(rec), 1, 1, 1, true)
        GameTooltip:Show()
    end)
    msgBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.msgBtn = msgBtn

    local kickBtn = CreateSmallIconButton(card, "Interface\\Icons\\Ability_Kick", 1.0, 0.32, 0.32)
    kickBtn:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -14, 8)
    kickBtn:SetScript("OnClick", function()
        if card.memberRec then
            if card.memberRec.isPreview then
                if ns.Print then
                    ns.Print("|cffffd100[Preview]|r Would kick & PM " .. card.memberRec.shortName .. ": " .. Comm.BuildMemberActionMessage(card.memberRec))
                end
            else
                Comm.KickMemberFromPopup(card.memberRec)
            end
        end
    end)
    kickBtn:SetScript("OnEnter", function(self)
        local rec = card.memberRec
        if not rec then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Kick & PM " .. rec.shortName, 1, 0.35, 0.35)
        GameTooltip:AddLine("Whispers message and removes player from the party.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    kickBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.kickBtn = kickBtn

    partyCards[idx] = card
    return card
end

local function CreatePartyPopup()
    if partyPopup then return partyPopup end

    local f = CreateFrame("Frame", "LootPactPartyPopup", UIParent, "BackdropTemplate")
    f:SetSize(412, 204)
    f:SetPoint("TOP", UIParent, "TOP", 0, -110)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.06, 0.06, 0.10, 0.96)
    f:Hide()

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    closeBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    closeBtn:SetScript("OnClick", function()
        if not partyPopupPreviewMode then
            local dismissed = GetDismissedMembers()
            for fullName in pairs(LockManager.partyMembers) do
                dismissed[fullName] = true
            end
        end
        partyPopupPreviewMode = false
        f:Hide()
    end)

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -13)
    icon:SetTexture("Interface\\AddOns\\LootPact\\Media\\LootPactIcon")
    icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    title:SetText("|cff33ccffLootPact|r - Party Status")
    f.titleFS = title

    local cardsScroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    cardsScroll:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -40)
    cardsScroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 46)
    f.cardsScroll = cardsScroll

    local cardsHolder = CreateFrame("Frame", nil, cardsScroll)
    cardsHolder:SetSize(392, 116)
    cardsScroll:SetScrollChild(cardsHolder)
    f.cardsHolder = cardsHolder

    local groupMsgBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    groupMsgBtn:SetSize(184, 24)
    groupMsgBtn:SetPoint("BOTTOM", f, "BOTTOM", 0, 14)
    groupMsgBtn:SetText("Send Group Message")
    groupMsgBtn:SetScript("OnClick", function()
        if partyPopupPreviewMode then
            if ns.Print then
                local settings = LootPactDB and LootPactDB.settings or {}
                local tpl = settings.noAddonMessage or "{player}, you do not have {addon} installed. Please install {addon} before joining this group."
                local sample = Comm.FormatActionMessage(tpl, { player = "Lyra", addon = "LootPact" })
                ns.Print("|cffffd100[Preview]|r Would post to group chat: " .. sample)
            end
        else
            Comm.SendPartyStatusGroupMessage()
        end
    end)
    groupMsgBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Send Group Message", 1, 0.82, 0)
        if partyPopupPreviewMode then
            local settings = LootPactDB and LootPactDB.settings or {}
            local tpl = settings.noAddonMessage or "{player}, you do not have {addon} installed. Please install {addon} before joining this group."
            GameTooltip:AddLine(Comm.FormatActionMessage(tpl, { player = "Lyra", addon = "LootPact" }), 1, 1, 1, true)
        else
            GameTooltip:AddLine(Comm.BuildGroupStatusMessage(), 1, 1, 1, true)
        end
        GameTooltip:Show()
    end)
    groupMsgBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.groupMsgBtn = groupMsgBtn

    partyPopup = f
    return f
end

function ApprovalDialog.RefreshPartyPopup()
    if not partyPopup or not partyPopup:IsShown() then return end

    local members = {}
    if partyPopupPreviewMode then
        partyPopup.titleFS:SetText("|cff33ccffLootPact|r - Party Status |cffffd100(Preview)|r")
        for i = 1, #PREVIEW_MEMBERS do
            members[i] = PREVIEW_MEMBERS[i]
        end
    else
        if not IsInGroup or not IsInGroup() or not UnitIsGroupLeader or not UnitIsGroupLeader("player") then
            partyPopup:Hide()
            return
        end
        local grpLabel = Compat.GetGroupLabel()
        local countTag = (IsInRaid and IsInRaid()) and (" (" .. tostring(GetNumGroupMembers and GetNumGroupMembers() or 1) .. ")") or ""
        partyPopup.titleFS:SetText("|cff33ccffLootPact|r - " .. grpLabel .. " Status" .. countTag)
        for _, rec in pairs(LockManager.partyMembers) do
            if not Compat.IsSelf(rec.name, rec.guid) then
                members[#members + 1] = rec
            end
        end
        table.sort(members, function(a, b) return a.shortName < b.shortName end)

        if #members == 0 then
            partyPopup:Hide()
            return
        end
    end

    local count = #members
    local cols = math.min(count, 4)
    local rows = math.ceil(count / 4)
    local cardW = 92
    local cardH = 114
    local gap = 8
    local totalCardsW = cols * cardW + (cols - 1) * gap
    local totalCardsH = rows * cardH + (rows - 1) * gap
    local visibleRows = math.min(rows, 2)
    local frameH = 40 + (visibleRows * cardH + (visibleRows - 1) * gap) + 50
    local extraScrollW = (rows > 2) and 24 or 0

    partyPopup:SetSize(math.max(260, totalCardsW + 34 + extraScrollW), frameH)
    partyPopup.cardsScroll:ClearAllPoints()
    partyPopup.cardsScroll:SetPoint("TOPLEFT", partyPopup, "TOPLEFT", 16, -40)
    partyPopup.cardsScroll:SetPoint("BOTTOMRIGHT", partyPopup, "BOTTOMRIGHT", (rows > 2) and -32 or -16, 46)
    if partyPopup.cardsScroll.ScrollBar then
        partyPopup.cardsScroll.ScrollBar:SetShown(rows > 2)
    end
    partyPopup.cardsHolder:SetSize(totalCardsW, totalCardsH)

    for i = 1, #partyCards do
        partyCards[i]:Hide()
    end

    for idx = 1, count do
        local rec = members[idx]
        local card = partyCards[idx] or CreatePartyCard(partyPopup.cardsHolder, idx)
        card.memberRec = rec
        local col = (idx - 1) % 4
        local rowIdx = math.floor((idx - 1) / 4)
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", partyPopup.cardsHolder, "TOPLEFT", col * (cardW + gap), -(rowIdx * (cardH + gap)))

        -- Player icon: live portrait when visible, crisp Blizzard Class Icon otherwise
        local unit = FindPartyUnitForMember(rec.name)
        local portraitApplied = false
        if unit and UnitIsVisible and UnitIsVisible(unit) and SetPortraitTexture then
            card.portraitTex:SetTexCoord(0, 1, 0, 1)
            SetPortraitTexture(card.portraitTex, unit)
            portraitApplied = true
        end
        if not portraitApplied then
            local coords = rec.classFile and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[rec.classFile]
            if coords then
                card.portraitTex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
                card.portraitTex:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
            else
                card.portraitTex:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
                card.portraitTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            end
        end

        -- Status icon
        card.statusTex:SetTexCoord(0, 1, 0, 1)
        card.statusTex:SetVertexColor(1, 1, 1)
        if rec.tampered then
            card.statusTex:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")
            card.statusTex:SetVertexColor(1, 0.25, 0.25)
            card:SetBackdropBorderColor(0.95, 0.22, 0.22, 0.95)
        elseif rec.versionMismatch then
            card.statusTex:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
            card:SetBackdropBorderColor(0.95, 0.72, 0.15, 0.95)
        elseif rec.verified then
            card.statusTex:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
            card:SetBackdropBorderColor(0.25, 0.78, 0.35, 0.90)
        elseif rec.hasAddon then
            card.statusTex:SetTexture("Interface\\RaidFrame\\ReadyCheck-Waiting")
            card:SetBackdropBorderColor(0.85, 0.72, 0.20, 0.85)
        elseif rec.handshakeActionTaken then
            card.statusTex:SetTexture("Interface\\RaidFrame\\ReadyCheck-NotReady")
            card:SetBackdropBorderColor(0.90, 0.28, 0.28, 0.90)
        else
            card.statusTex:SetTexture("Interface\\RaidFrame\\ReadyCheck-Waiting")
            card:SetBackdropBorderColor(0.45, 0.48, 0.58, 0.85)
        end

        -- Class-colored player name
        local classColor = rec.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[rec.classFile]
        if classColor then
            card.nameFS:SetTextColor(classColor.r, classColor.g, classColor.b)
        else
            card.nameFS:SetTextColor(1, 1, 1)
        end
        card.nameFS:SetText(rec.shortName)

        card:Show()
    end
end

function ApprovalDialog.ShowPartyPopup(isAuto)
    if not IsInGroup or not IsInGroup() or not UnitIsGroupLeader or not UnitIsGroupLeader("player") then
        return
    end
    local hasOtherMember = false
    for _, rec in pairs(LockManager.partyMembers) do
        if not Compat.IsSelf(rec.name, rec.guid) then
            hasOtherMember = true
            break
        end
    end
    if not hasOtherMember then
        return
    end

    -- When triggered automatically, stay closed if the leader already dismissed the popup
    -- for everyone currently in the party (only reopen when a genuinely new player joins).
    local dismissed = GetDismissedMembers()
    if isAuto then
        local hasUndismissed = false
        for fullName, rec in pairs(LockManager.partyMembers) do
            if not Compat.IsSelf(rec.name, rec.guid) and not dismissed[fullName] then
                hasUndismissed = true
                break
            end
        end
        if not hasUndismissed then
            return
        end
    else
        wipe(dismissed)
    end

    partyPopupPreviewMode = false
    local f = CreatePartyPopup()
    f:Show()
    ApprovalDialog.RefreshPartyPopup()
end

function ApprovalDialog.ShowPartyPopupPreview()
    partyPopupPreviewMode = true
    local f = CreatePartyPopup()
    f:Show()
    ApprovalDialog.RefreshPartyPopup()
end

-- ---------------------------------------------------------------------------
-- 4. Giant & Loud Loot Method / Threshold Change Alert
-- Click-through high-visibility warning banner + Raid Warning + Master channel
-- sound alert whenever the group leader changes the loot method or threshold.
-- ---------------------------------------------------------------------------
local lootAlertFrame
local lootAlertHideAt = 0
local lootAlertStartAt = 0
local lastLootState = nil

local function CreateLootAlertFrame()
    if lootAlertFrame then return lootAlertFrame end

    local f = CreateFrame("Frame", "LootPactLootMethodAlert", UIParent, "BackdropTemplate")
    f:SetSize(640, 134)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 150)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:EnableMouse(false) -- Never block clicks/targeting during combat
    f:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 28,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.28, 0.03, 0.03, 0.94)
    f:SetBackdropBorderColor(1.0, 0.20, 0.15, 1.0)
    f:Hide()

    -- Glowing pulsing inner highlight
    local glow = f:CreateTexture(nil, "BORDER")
    glow:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -6)
    glow:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 6)
    glow:SetColorTexture(1.0, 0.15, 0.10, 0.18)
    f.glow = glow

    -- Twin warning icons on left & right
    local leftIcon = f:CreateTexture(nil, "ARTWORK")
    leftIcon:SetSize(52, 52)
    leftIcon:SetPoint("LEFT", f, "LEFT", 20, 0)
    leftIcon:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
    f.leftIcon = leftIcon

    local rightIcon = f:CreateTexture(nil, "ARTWORK")
    rightIcon:SetSize(52, 52)
    rightIcon:SetPoint("RIGHT", f, "RIGHT", -20, 0)
    rightIcon:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
    f.rightIcon = rightIcon

    local headline = f:CreateFontString(nil, "OVERLAY")
    headline:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 28, "OUTLINE")
    headline:SetPoint("TOP", f, "TOP", 0, -20)
    headline:SetWidth(480)
    headline:SetJustifyH("CENTER")
    headline:SetTextColor(1.0, 0.25, 0.20)
    f.headline = headline

    local detail = f:CreateFontString(nil, "OVERLAY")
    detail:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 18, "OUTLINE")
    detail:SetPoint("TOP", headline, "BOTTOM", 0, -10)
    detail:SetWidth(500)
    detail:SetJustifyH("CENTER")
    detail:SetTextColor(1.0, 0.95, 0.40)
    f.detail = detail

    local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    sub:SetPoint("BOTTOM", f, "BOTTOM", 0, 14)
    sub:SetWidth(500)
    sub:SetJustifyH("CENTER")
    sub:SetTextColor(0.95, 0.85, 0.85)
    f.sub = sub

    f:SetScript("OnUpdate", function(self)
        local now = GetTime and GetTime() or 0
        if now >= lootAlertHideAt then
            self:Hide()
            return
        end
        local remaining = lootAlertHideAt - now
        local pulse = 0.5 + 0.5 * math.sin((now - lootAlertStartAt) * 10)
        if self.isHighRisk then
            self.glow:SetColorTexture(1.0, 0.12, 0.08, 0.12 + pulse * 0.24)
            self:SetBackdropBorderColor(1.0, 0.15 + pulse * 0.55, 0.10, 1.0)
        else
            self.glow:SetColorTexture(1.0, 0.72, 0.10, 0.10 + pulse * 0.18)
            self:SetBackdropBorderColor(1.0, 0.75 + pulse * 0.25, 0.15, 1.0)
        end

        if remaining < 1.5 then
            self:SetAlpha(math.max(0, remaining / 1.5))
        else
            self:SetAlpha(1.0)
        end
    end)

    lootAlertFrame = f
    return f
end

local function PlayLoudLootAlertSounds(isHighRisk)
    if not PlaySound then return end
    local rwKit = SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959
    pcall(PlaySound, rwKit, "Master")

    if isHighRisk and C_Timer and C_Timer.After then
        C_Timer.After(0.35, function()
            local alarmKit = (SOUNDKIT and (SOUNDKIT.ALARM_CLOCK_WARNING_3 or SOUNDKIT.READY_CHECK)) or 8960
            pcall(PlaySound, alarmKit, "Master")
        end)
        C_Timer.After(0.75, function()
            pcall(PlaySound, rwKit, "Master")
        end)
    end
end

function ApprovalDialog.ShowLootMethodAlert(headlineText, detailText, subText, isHighRisk)
    local f = CreateLootAlertFrame()
    f.isHighRisk = (isHighRisk == true)

    if f.isHighRisk then
        f:SetBackdropColor(0.30, 0.03, 0.03, 0.95)
        f.headline:SetTextColor(1.0, 0.22, 0.18)
    else
        f:SetBackdropColor(0.24, 0.16, 0.02, 0.94)
        f.headline:SetTextColor(1.0, 0.82, 0.15)
    end

    f.headline:SetText(headlineText or "! LOOT METHOD CHANGED !")
    f.detail:SetText(detailText or "")
    f.sub:SetText(subText or "")

    local now = GetTime and GetTime() or 0
    lootAlertStartAt = now
    lootAlertHideAt = now + 8.0
    f:SetAlpha(1.0)
    f:Show()

    -- Also push to Blizzard's native Raid Warning frame & chat frame
    if RaidNotice_AddMessage and RaidWarningFrame then
        local color = f.isHighRisk and { r = 1, g = 0.2, b = 0.15 } or { r = 1, g = 0.82, b = 0.1 }
        pcall(RaidNotice_AddMessage, RaidWarningFrame, (headlineText or "LOOT METHOD CHANGED") .. " - " .. (detailText or ""), color)
    end

    if ns.Print then
        ns.Print("|cffff3333" .. (headlineText or "LOOT METHOD CHANGED") .. ":|r |cffffff00" .. (detailText or "") .. "|r")
    end

    PlayLoudLootAlertSounds(f.isHighRisk)
end

local function FormatMethodWithMaster(info)
    if not info then return "Unknown" end
    if info.key == "master" and info.masterLooter then
        return info.display .. " (" .. info.masterLooter .. ")"
    end
    return info.display or "Unknown"
end

function ApprovalDialog.CheckLootMethodChange(isBaselineOnly)
    if not IsInGroup or not IsInGroup() then
        lastLootState = nil
        return
    end

    local current = Compat.GetLootMethodInfo()
    if not current then return end

    if isBaselineOnly or not lastLootState then
        lastLootState = current
        return
    end

    local methodChanged = (current.key ~= lastLootState.key)
    local masterChanged = (current.key == "master" and current.masterLooter ~= lastLootState.masterLooter)
    local thresholdChanged = (current.threshold ~= nil and lastLootState.threshold ~= nil and current.threshold ~= lastLootState.threshold)

    if methodChanged or masterChanged then
        local oldLabel = FormatMethodWithMaster(lastLootState)
        local newLabel = FormatMethodWithMaster(current)
        local isHighRisk = (current.key == "master" or current.key == "freeforall")
        local subMsg = isHighRisk
            and "WARNING: Leader changed group loot rules! Verify before pulling/looting!"
            or "Group loot method updated by the party leader."

        ApprovalDialog.ShowLootMethodAlert(
            "! LOOT METHOD CHANGED !",
            oldLabel .. "  ->  " .. newLabel,
            subMsg,
            isHighRisk
        )
    elseif thresholdChanged then
        local isHighRisk = (current.threshold and lastLootState.threshold and current.threshold > lastLootState.threshold)
        ApprovalDialog.ShowLootMethodAlert(
            "! LOOT THRESHOLD CHANGED !",
            tostring(lastLootState.thresholdName or "?") .. "  ->  " .. tostring(current.thresholdName or "?"),
            "Group loot threshold was changed by the party leader.",
            isHighRisk
        )
    end

    lastLootState = current
end

function ApprovalDialog.TestLootMethodAlert()
    ApprovalDialog.ShowLootMethodAlert(
        "! LOOT METHOD CHANGED !",
        "Group Loot  ->  Master Looter (PartyLeader)",
        "WARNING: Leader changed group loot rules! Verify before pulling/looting! (Test Alert)",
        true
    )
end

-- ---------------------------------------------------------------------------
-- 5. View Member Selections Popup (Real Party Members & Solo Preview)
-- ---------------------------------------------------------------------------
local selectionsPopup
local selectionPopupRows = {}
local inspectedPopupRec = nil

local function CreateSelectionsPopup()
    if selectionsPopup then return selectionsPopup end

    local f = CreateFrame("Frame", "LootPactSelectionsPopup", UIParent, "BackdropTemplate")
    f:SetSize(430, 310)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    f:SetBackdropColor(0.06, 0.06, 0.10, 0.97)
    f:Hide()

    if UISpecialFrames then
        table.insert(UISpecialFrames, "LootPactSelectionsPopup")
    end

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    closeBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    closeBtn:SetScript("OnClick", function()
        f:Hide()
    end)

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -14)
    icon:SetTexture("Interface\\AddOns\\LootPact\\Media\\LootPactIcon")
    icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    f.title = title

    local subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    subtitle:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -38)
    subtitle:SetText("All unlisted boss drops default to Greed. Hover any item for full stats.")
    f.subtitle = subtitle

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -56)
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -34, 16)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(376, 220)
    scroll:SetScrollChild(content)
    f.content = content

    local emptyFS = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    emptyFS:SetPoint("CENTER", scroll, "CENTER", 0, 0)
    emptyFS:SetWidth(340)
    emptyFS:SetJustifyH("CENTER")
    emptyFS:Hide()
    f.emptyFS = emptyFS

    selectionsPopup = f
    return f
end

function ApprovalDialog.RefreshMemberSelectionsPopup()
    if not selectionsPopup or not selectionsPopup:IsShown() or not inspectedPopupRec then return end
    local rec = inspectedPopupRec
    local previewTag = rec.isPreview and " |cffffd100(Preview)|r" or ""
    local dungeonID = (not rec.isPreview) and ns.MainFrame and ns.MainFrame.GetSelectedDungeonID and ns.MainFrame.GetSelectedDungeonID() or nil
    local dungeon = dungeonID and ns.Data and ns.Data.GetDungeonByID and ns.Data.GetDungeonByID(dungeonID) or nil
    local scopeSuffix = dungeon and (" - " .. dungeon.name) or ""
    selectionsPopup.title:SetText("|cff33ccff" .. rec.shortName .. "|r's Selections" .. previewTag)
    if selectionsPopup.subtitle then
        selectionsPopup.subtitle:SetText(dungeon and ("Narrowed to: |cffffd100" .. dungeon.name .. "|r (unlisted = Greed)") or "Non-default selections (all unlisted items = Greed):")
    end

    for i = 1, #selectionPopupRows do
        selectionPopupRows[i]:Hide()
    end

    local items = LockManager.GetMemberSelectionsForDungeon(rec, dungeonID)

    local CHOICE_ORDER = {
        [LockManager.CHOICE_NEED]     = 1,
        [LockManager.CHOICE_NEED_ALT] = 2,
        [LockManager.CHOICE_PASS]     = 3,
    }
    table.sort(items, function(a, b)
        local oa = CHOICE_ORDER[a.choice] or 9
        local ob = CHOICE_ORDER[b.choice] or 9
        if oa ~= ob then return oa < ob end
        return a.itemID < b.itemID
    end)

    if #items == 0 then
        selectionsPopup.emptyFS:SetText(rec.shortName .. " has no non-default selections" .. scopeSuffix .. " (all Greed).")
        selectionsPopup.emptyFS:Show()
        selectionsPopup.content:SetHeight(180)
        return
    end
    selectionsPopup.emptyFS:Hide()

    local parent = selectionsPopup.content
    for idx = 1, #items do
        local entry = items[idx]
        local row = selectionPopupRows[idx]
        if not row then
            row = CreateFrame("Frame", nil, parent)
            row:SetSize(374, 28)
            row:EnableMouse(true)

            local bg = row:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints(row)
            row.bg = bg

            local tex = row:CreateTexture(nil, "ARTWORK")
            tex:SetSize(22, 22)
            tex:SetPoint("LEFT", row, "LEFT", 4, 0)
            row.icon = tex

            local nameFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            nameFS:SetPoint("LEFT", tex, "RIGHT", 6, 0)
            nameFS:SetWidth(240)
            nameFS:SetJustifyH("LEFT")
            nameFS:SetWordWrap(false)
            row.nameFS = nameFS

            local badgeFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            badgeFS:SetPoint("RIGHT", row, "RIGHT", -6, 0)
            badgeFS:SetJustifyH("RIGHT")
            row.badgeFS = badgeFS

            row:SetScript("OnEnter", function(self)
                if self.itemID then
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetItemByID(self.itemID)
                    GameTooltip:Show()
                end
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)

            selectionPopupRows[idx] = row
        end

        row.itemID = entry.itemID
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((idx - 1) * 30))
        row.bg:SetColorTexture(idx % 2 == 0 and 0.11 or 0.08, idx % 2 == 0 and 0.11 or 0.08, 0.14, 0.8)

        local name, link, _, _, _, _, _, _, _, itemTex = Compat.GetItemInfo(entry.itemID)
        row.icon:SetTexture(itemTex or 134400)
        row.nameFS:SetText(link or name or ("Item #" .. tostring(entry.itemID)))
        if not name then
            Compat.ContinueOnItemLoad(entry.itemID, function()
                if selectionsPopup and selectionsPopup:IsShown() and row.itemID == entry.itemID then
                    local n2, l2, _, _, _, _, _, _, _, tex2 = Compat.GetItemInfo(entry.itemID)
                    if n2 or l2 then
                        row.icon:SetTexture(tex2 or 134400)
                        row.nameFS:SetText(l2 or n2)
                    end
                end
            end)
        end

        if entry.choice == LockManager.CHOICE_NEED then
            row.badgeFS:SetText("|cff55ff55NEED|r")
        elseif entry.choice == LockManager.CHOICE_NEED_ALT then
            row.badgeFS:SetText("|cffcc88ffNEED (ALT)|r")
        else
            row.badgeFS:SetText("|cffff6666PASS|r")
        end

        row:Show()
    end
    parent:SetHeight(math.max(200, #items * 30 + 6))
end

function ApprovalDialog.ShowMemberSelectionsPopup(rec)
    if not rec then return end
    inspectedPopupRec = rec
    local f = CreateSelectionsPopup()
    f:Show()
    ApprovalDialog.RefreshMemberSelectionsPopup()
end

function ApprovalDialog.ShowMemberSelectionsPreview()
    ApprovalDialog.ShowMemberSelectionsPopup(PREVIEW_MEMBERS[1])
end

function ApprovalDialog.ShowChangeVotePreview()
    local sampleReq = {
        id = "PREVIEW_VOTE",
        playerName = "Thorgar-Forever",
        shortName = "Thorgar",
        isPreview = true,
        changes = {
            { itemID = 12940, oldChoice = LockManager.CHOICE_GREED, newChoice = LockManager.CHOICE_NEED },
            { itemID = 1973,  oldChoice = LockManager.CHOICE_GREED, newChoice = LockManager.CHOICE_NEED_ALT },
            { itemID = 12602, oldChoice = LockManager.CHOICE_NEED,  newChoice = LockManager.CHOICE_PASS },
        },
        votes = {},
        eligible = { ["Player1"] = true, ["Player2"] = true, ["Player3"] = true, ["Player4"] = true },
        totalEligible = 4,
        myVote = nil,
    }
    local f = CreateChangeDialog()
    currentRequestID = nil
    f.subtitle:SetText("|cff33ccffThorgar|r wants to change 3 loot selection(s): |cffffd100(Preview)|r")
    for i = 1, #itemRows do itemRows[i]:Hide() end
    for i = 1, #sampleReq.changes do
        RenderRow(f.content, i, sampleReq.changes[i])
    end
    f.content:SetHeight(math.max(120, #sampleReq.changes * 26 + 8))
    f.tallyFS:SetText("Votes: |cff55ff551 Approve|r / |cffff55550 Deny|r  (of 4 party voters - Preview)")
    f.approveBtn:Enable()
    f.denyBtn:Enable()
    f:Show()
end

function ApprovalDialog.HideAll()
    currentRequestID = nil
    currentNeedAltVoteID = nil
    partyPopupPreviewMode = false
    inspectedPopupRec = nil
    lastLootState = nil
    wipe(GetDismissedMembers())
    if changeDialog then changeDialog:Hide() end
    if needAltDialog then needAltDialog:Hide() end
    if partyPopup then partyPopup:Hide() end
    if selectionsPopup then selectionsPopup:Hide() end
end

-- Keep live tallies & party status popup updated as events arrive from teammates
LockManager.RegisterListener(function(reason)
    if reason == "change_vote" or reason == "request_resolved" or reason == "roster" then
        UpdateChangeDialogTally()
    end
    if reason == "need_alt_vote_updated" or reason == "need_alt_policy" or reason == "roster" then
        UpdateNeedAltDialogTally()
    end
    if partyPopup and partyPopup:IsShown() then
        ApprovalDialog.RefreshPartyPopup()
    end
end)
