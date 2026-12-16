-- UI/SettingsPanel.lua
-- Settings page (Requirements 4a, 4b, 4c, 4d + tamper & timeout options).
-- Mounted both in the MainFrame Settings tab and in Blizzard's native Settings panel.

local _, ns = ...
local Compat = ns.Compat

local SettingsPanel = {}
ns.SettingsPanel = SettingsPanel

SettingsPanel.DEFAULTS = {
    noAddonAction          = "PARTY_MSG",  -- "KICK_PM" or "PARTY_MSG" (4a)
    mismatchAction         = "KICK_PM",    -- "KICK_PM" or "PARTY_MSG" (4b)
    noAddonMessage         = "{player}, you do not have {addon} installed. Please install {addon} before joining this group.", -- (4c)
    mismatchMessage        = "{player} rolled {actual} on {item} instead of their reported {expected}!", -- (4d)
    tamperAction           = "KICK_PM",    -- "KICK_PM", "PARTY_MSG", or "WARN_ONLY" (7)
    tamperMessage          = "{player} failed {addon} code integrity verification ({reason}).",
    announceNeedsMessage   = "[LootPact] {dungeon} Needs: {items}",
    announceNoNeedsMessage = "[LootPact] {dungeon} - Not Needing on any boss drops (Greed/Pass only).",
    autoVoteNeedAlt        = "DISALLOW",   -- "DISALLOW" (default), "ALLOW", or "ASK"
    handshakeTimeout       = 10,
}

local refreshCallbacks = {}

function SettingsPanel.EnsureDefaults()
    if not LootPactDB then
        LootPactDB = {}
    end
    if not LootPactDB.settings then
        LootPactDB.settings = {}
    end
    local s = LootPactDB.settings
    for k, v in pairs(SettingsPanel.DEFAULTS) do
        if s[k] == nil then
            s[k] = v
        end
    end
    return s
end

function SettingsPanel.RefreshAll()
    for i = 1, #refreshCallbacks do
        pcall(refreshCallbacks[i])
    end
end

local function CreateSectionHeader(parent, text, yOffset)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, yOffset)
    fs:SetText("|cff33ccff" .. text .. "|r")

    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetHeight(1)
    line:SetPoint("TOPLEFT", fs, "BOTTOMLEFT", 0, -3)
    line:SetPoint("RIGHT", parent, "RIGHT", -16, 0)
    line:SetColorTexture(0.25, 0.45, 0.65, 0.6)
    return fs
end

local function CreateRadioGroup(parent, yOffset, options, getValue, setValue)
    local buttons = {}
    local xOffset = 20

    local function UpdateVisuals()
        local current = getValue()
        for i = 1, #buttons do
            local b = buttons[i]
            local selected = (b.value == current)
            b.dot:SetShown(selected)
            if selected then
                b.box:SetBackdropBorderColor(0.25, 0.78, 1.0, 1.0)
                b.label:SetTextColor(1, 1, 1)
            else
                b.box:SetBackdropBorderColor(0.45, 0.45, 0.55, 0.9)
                b.label:SetTextColor(0.8, 0.8, 0.85)
            end
        end
    end

    for i = 1, #options do
        local opt = options[i]
        local btn = CreateFrame("Button", nil, parent)
        btn:SetSize(opt.width or 175, 22)
        btn:SetPoint("TOPLEFT", parent, "TOPLEFT", xOffset, yOffset)
        btn.value = opt.value

        local box = CreateFrame("Frame", nil, btn, "BackdropTemplate")
        box:SetSize(16, 16)
        box:SetPoint("LEFT", btn, "LEFT", 0, 0)
        box:SetBackdrop({
            bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 10,
            insets = { left = 2, right = 2, top = 2, bottom = 2 },
        })
        box:SetBackdropColor(0.08, 0.08, 0.12, 0.95)
        btn.box = box

        local dot = box:CreateTexture(nil, "OVERLAY")
        dot:SetSize(8, 8)
        dot:SetPoint("CENTER", box, "CENTER", 0, 0)
        dot:SetColorTexture(0.25, 0.80, 1.0, 1.0)
        btn.dot = dot

        local label = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", box, "RIGHT", 6, 0)
        label:SetText(opt.label)
        btn.label = label

        btn:SetScript("OnClick", function()
            setValue(opt.value)
            SettingsPanel.RefreshAll()
        end)

        buttons[#buttons + 1] = btn
        xOffset = xOffset + (opt.width or 175)
    end

    refreshCallbacks[#refreshCallbacks + 1] = UpdateVisuals
    UpdateVisuals()
    return buttons
end

local function CreateMessageBox(parent, labelText, hintText, yOffset, getValue, setValue)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", parent, "TOPLEFT", 20, yOffset)
    label:SetText(labelText)

    local hint = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("LEFT", label, "RIGHT", 8, 0)
    hint:SetText(hintText or "")

    local boxFrame = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    boxFrame:SetPoint("TOPLEFT", parent, "TOPLEFT", 20, yOffset - 16)
    boxFrame:SetPoint("RIGHT", parent, "RIGHT", -24, 0)
    boxFrame:SetHeight(28)
    boxFrame:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    boxFrame:SetBackdropColor(0.06, 0.06, 0.09, 0.9)
    boxFrame:SetBackdropBorderColor(0.35, 0.35, 0.45, 0.9)

    local editBox = CreateFrame("EditBox", nil, boxFrame)
    editBox:SetPoint("TOPLEFT", boxFrame, "TOPLEFT", 6, -4)
    editBox:SetPoint("BOTTOMRIGHT", boxFrame, "BOTTOMRIGHT", -6, 4)
    editBox:SetFontObject("ChatFontNormal")
    editBox:SetAutoFocus(false)
    editBox:SetMaxLetters(240)

    local function SaveText()
        setValue(editBox:GetText() or "")
        editBox:ClearFocus()
    end

    editBox:SetScript("OnEnterPressed", SaveText)
    editBox:SetScript("OnEscapePressed", function(self)
        self:SetText(getValue() or "")
        self:ClearFocus()
    end)
    editBox:SetScript("OnEditFocusLost", function(self)
        setValue(self:GetText() or "")
    end)

    local function UpdateVisuals()
        if not editBox:HasFocus() then
            editBox:SetText(getValue() or "")
        end
    end

    refreshCallbacks[#refreshCallbacks + 1] = UpdateVisuals
    UpdateVisuals()
    return editBox
end

-- Build the complete settings UI inside any parent container frame
function SettingsPanel.BuildContent(container)
    local s = SettingsPanel.EnsureDefaults()

    -- ScrollFrame so settings fit comfortably at any panel height
    local scrollFrame = CreateFrame("ScrollFrame", nil, container, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", container, "TOPLEFT", 4, -4)
    scrollFrame:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -26, 4)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(560, 720)
    scrollFrame:SetScrollChild(content)

    container:HookScript("OnSizeChanged", function(_, w)
        if w and w > 60 then
            content:SetWidth(w - 34)
        end
    end)

    local y = -10

    -- Section 4a + 4c: Missing Addon
    CreateSectionHeader(content, "When a Player Joins Without LootPact", y)
    y = y - 24
    CreateRadioGroup(content, y, {
        { value = "KICK_PM",   label = "Kick and PM",        width = 160 },
        { value = "PARTY_MSG", label = "Send party message", width = 180 },
    }, function()
        return SettingsPanel.EnsureDefaults().noAddonAction
    end, function(val)
        SettingsPanel.EnsureDefaults().noAddonAction = val
    end)

    y = y - 30
    CreateMessageBox(
        content,
        "Message for missing addon (PM on kick / Party notice):",
        "Vars: {player}, {addon}",
        y,
        function() return SettingsPanel.EnsureDefaults().noAddonMessage end,
        function(val) SettingsPanel.EnsureDefaults().noAddonMessage = val end
    )

    -- Section 4b + 4d: Roll Mismatch
    y = y - 62
    CreateSectionHeader(content, "When a Player Rolls Differently Than Reported", y)
    y = y - 24
    CreateRadioGroup(content, y, {
        { value = "KICK_PM",   label = "Kick and PM",        width = 160 },
        { value = "PARTY_MSG", label = "Send party message", width = 180 },
    }, function()
        return SettingsPanel.EnsureDefaults().mismatchAction
    end, function(val)
        SettingsPanel.EnsureDefaults().mismatchAction = val
    end)

    y = y - 30
    CreateMessageBox(
        content,
        "Message for roll mismatch (PM on kick / Party notice):",
        "Vars: {player}, {item}, {expected}, {actual}",
        y,
        function() return SettingsPanel.EnsureDefaults().mismatchMessage end,
        function(val) SettingsPanel.EnsureDefaults().mismatchMessage = val end
    )

    -- Section 7: Tamper Detection
    y = y - 62
    CreateSectionHeader(content, "When Code Tampering / Integrity Failure Is Detected", y)
    y = y - 24
    CreateRadioGroup(content, y, {
        { value = "KICK_PM",   label = "Kick and PM",        width = 150 },
        { value = "PARTY_MSG", label = "Send party message", width = 175 },
        { value = "WARN_ONLY", label = "Warn leader only",   width = 160 },
    }, function()
        return SettingsPanel.EnsureDefaults().tamperAction
    end, function(val)
        SettingsPanel.EnsureDefaults().tamperAction = val
    end)

    y = y - 30
    CreateMessageBox(
        content,
        "Message when tamper is detected:",
        "Vars: {player}, {reason}, {addon}",
        y,
        function() return SettingsPanel.EnsureDefaults().tamperMessage end,
        function(val) SettingsPanel.EnsureDefaults().tamperMessage = val end
    )

    -- Announce Needs Messages
    y = y - 62
    CreateSectionHeader(content, "Announce Needs Messages (Group Chat / Say)", y)
    y = y - 24
    CreateMessageBox(
        content,
        "Message when announcing Need items:",
        "Vars: {dungeon}, {items}",
        y,
        function() return SettingsPanel.EnsureDefaults().announceNeedsMessage end,
        function(val) SettingsPanel.EnsureDefaults().announceNeedsMessage = val end
    )

    y = y - 54
    CreateMessageBox(
        content,
        "Message when Not Needing on any items:",
        "Vars: {dungeon}",
        y,
        function() return SettingsPanel.EnsureDefaults().announceNoNeedsMessage end,
        function(val) SettingsPanel.EnsureDefaults().announceNoNeedsMessage = val end
    )

    -- Need (Alt) Party Vote Auto-Response Setting
    y = y - 62
    CreateSectionHeader(content, "Need (Alt) Party Vote Preference", y)
    y = y - 24
    CreateRadioGroup(content, y, {
        { value = "DISALLOW", label = "Auto-vote Disallow",    width = 165 },
        { value = "ALLOW",    label = "Auto-vote Allow",       width = 150 },
        { value = "ASK",      label = "Ask every time",        width = 140 },
    }, function()
        return SettingsPanel.EnsureDefaults().autoVoteNeedAlt
    end, function(val)
        SettingsPanel.EnsureDefaults().autoVoteNeedAlt = val
    end)

    -- Handshake Timeout Slider
    y = y - 44
    CreateSectionHeader(content, "Party Handshake Settings", y)
    y = y - 32

    local sliderLabel = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sliderLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 20, y + 10)

    local slider = CreateFrame("Slider", nil, content, "BackdropTemplate")
    slider:SetPoint("TOPLEFT", content, "TOPLEFT", 20, y - 10)
    slider:SetSize(220, 16)
    slider:SetOrientation("HORIZONTAL")
    slider:SetMinMaxValues(5, 30)
    slider:SetValueStep(1)
    slider:SetObeyStepOnDrag(true)
    slider:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    slider:SetBackdropColor(0.08, 0.08, 0.12, 0.9)
    slider:SetBackdropBorderColor(0.35, 0.35, 0.45, 0.9)

    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(14, 20)
    thumb:SetColorTexture(0.25, 0.78, 1.0, 0.95)
    slider:SetThumbTexture(thumb)

    local lowFS = slider:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    lowFS:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 0, -2)
    lowFS:SetText("5s")

    local highFS = slider:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    highFS:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", 0, -2)
    highFS:SetText("30s")

    local function UpdateSlider()
        local val = SettingsPanel.EnsureDefaults().handshakeTimeout or 10
        slider:SetValue(val)
        sliderLabel:SetText("Handshake grace timeout before missing-addon action: |cffffff00" .. tostring(val) .. "s|r")
    end

    slider:SetScript("OnValueChanged", function(_, value)
        local rounded = math.floor(value + 0.5)
        SettingsPanel.EnsureDefaults().handshakeTimeout = rounded
        sliderLabel:SetText("Handshake grace timeout before missing-addon action: |cffffff00" .. tostring(rounded) .. "s|r")
    end)

    refreshCallbacks[#refreshCallbacks + 1] = UpdateSlider
    UpdateSlider()

    -- Reset Button
    local resetBtn = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    resetBtn:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 0, -24)
    resetBtn:SetSize(150, 24)
    resetBtn:SetText("Reset to Defaults")
    resetBtn:SetScript("OnClick", function()
        local settings = SettingsPanel.EnsureDefaults()
        for k, v in pairs(SettingsPanel.DEFAULTS) do
            settings[k] = v
        end
        SettingsPanel.RefreshAll()
        if ns.Print then
            ns.Print("Settings reset to defaults.")
        end
    end)

    return content
end

-- Register a standalone panel in Blizzard's Escape -> Options -> AddOns -> LootPact
function SettingsPanel.RegisterBlizzardPanel()
    if SettingsPanel.blizzardCategory then return end

    local panel = CreateFrame("Frame", "LootPactBlizzardSettingsPanel", UIParent)
    panel:Hide()

    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, -16)
    title:SetText("LootPact Settings")

    local holder = CreateFrame("Frame", nil, panel)
    holder:SetPoint("TOPLEFT", title, "BOTTOMLEFT", -4, -8)
    holder:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 12)

    panel:SetScript("OnShow", function()
        if not panel.initialized then
            panel.initialized = true
            SettingsPanel.BuildContent(holder)
        else
            SettingsPanel.RefreshAll()
        end
    end)

    SettingsPanel.blizzardPanel = panel
    SettingsPanel.blizzardCategory = Compat.RegisterSettingsCategory(panel, "LootPact")
end
