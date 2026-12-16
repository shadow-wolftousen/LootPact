-- UI/MinimapButton.lua
-- Requirement 1a: Minimap bauble aligned identically with LibDBIcon-1.0 & DungeonMaster
-- (31x31 button, 53x53 MiniMap-TrackingBorder, radius = Minimap/2 + 5, full GetMinimapShape support).

local _, ns = ...
local LockManager = ns.LockManager
local Integrity = ns.Integrity

local MinimapButton = {}
ns.MinimapButton = MinimapButton

local button
local RADIUS_OFFSET = 5

local MINIMAP_SHAPES = {
    ["ROUND"]                = { true,  true,  true,  true  },
    ["SQUARE"]               = { false, false, false, false },
    ["CORNER-TOPLEFT"]       = { false, false, false, true  },
    ["CORNER-TOPRIGHT"]      = { false, false, true,  false },
    ["CORNER-BOTTOMLEFT"]    = { false, true,  false, false },
    ["CORNER-BOTTOMRIGHT"]   = { true,  false, false, false },
    ["SIDE-LEFT"]            = { false, true,  false, true  },
    ["SIDE-RIGHT"]           = { true,  false, true,  false },
    ["SIDE-TOP"]             = { false, false, true,  true  },
    ["SIDE-BOTTOM"]          = { true,  true,  false, false },
    ["TRICORNER-TOPLEFT"]    = { false, true,  true,  true  },
    ["TRICORNER-TOPRIGHT"]   = { true,  false, true,  true  },
    ["TRICORNER-BOTTOMLEFT"] = { true,  true,  false, true  },
    ["TRICORNER-BOTTOMRIGHT"]= { true,  true,  true,  false },
}

local function UpdatePosition(angleDeg)
    if not button or not Minimap then return end
    local angle = math.rad(angleDeg or (LootPactDB and LootPactDB.minimapAngle) or 225)
    local x, y = math.cos(angle), math.sin(angle)
    local q = 1
    if x < 0 then q = q + 1 end
    if y > 0 then q = q + 2 end

    local shape = (GetMinimapShape and GetMinimapShape()) or "ROUND"
    local quadTable = MINIMAP_SHAPES[shape] or MINIMAP_SHAPES["ROUND"]

    local w = ((Minimap:GetWidth() or 198) / 2) + RADIUS_OFFSET
    local h = ((Minimap:GetHeight() or 198) / 2) + RADIUS_OFFSET

    if quadTable[q] then
        x, y = x * w, y * h
    else
        local diagW = math.sqrt(2 * w * w) - 10
        local diagH = math.sqrt(2 * h * h) - 10
        x = math.max(-w, math.min(x * diagW, w))
        y = math.max(-h, math.min(y * diagH, h))
    end

    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

function MinimapButton.UpdatePosition()
    UpdatePosition()
end

function MinimapButton.Create()
    if button then
        UpdatePosition()
        return button
    end
    if not Minimap then return nil end

    local btn = CreateFrame("Button", "LootPactMinimapButton", Minimap)
    btn:SetSize(31, 31)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel(8)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")
    btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    -- Circular background aligned to MiniMap-TrackingBorder ring (matching LibDBIcon / DungeonMaster)
    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", btn, "TOPLEFT", 7, -5)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    -- Custom LootPact icon aligned inside the tracking border ring
    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(22, 22)
    icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 5, -4)
    icon:SetTexture("Interface\\AddOns\\LootPact\\Media\\LootPactIcon")
    icon:SetTexCoord(0.03, 0.97, 0.03, 0.97)
    if btn.CreateMaskTexture and icon.AddMaskTexture then
        local mask = btn:CreateMaskTexture()
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetAllPoints(icon)
        icon:AddMaskTexture(mask)
    end
    btn.icon = icon

    -- Standard 53x53 minimap tracking border
    local border = btn:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    -- Drag around minimap rim
    btn:SetScript("OnDragStart", function(self)
        self.isDragging = true
        self:LockHighlight()
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            local angle = math.deg(math.atan2(cy - my, cx - mx)) % 360
            if LootPactDB then
                LootPactDB.minimapAngle = angle
            end
            UpdatePosition(angle)
        end)
    end)

    btn:SetScript("OnDragStop", function(self)
        self.isDragging = false
        self:UnlockHighlight()
        self:SetScript("OnUpdate", nil)
    end)

    -- Left-click opens main window, Right-click opens Settings tab
    btn:SetScript("OnClick", function(_, mouseButton)
        if mouseButton == "RightButton" then
            if ns.MainFrame then
                ns.MainFrame.ShowTab(4)
            end
        else
            if ns.MainFrame then
                ns.MainFrame.Toggle(1)
            end
        end
    end)

    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("|cff33ccffLootPact|r", 1, 1, 1)
        GameTooltip:AddLine("Left-Click: Open Dungeon Loot Window", 0.9, 0.9, 0.9)
        GameTooltip:AddLine("Right-Click: Open Settings", 0.9, 0.9, 0.9)
        GameTooltip:AddLine("Drag: Move around minimap rim", 0.6, 0.6, 0.6)

        if LockManager.IsLocked() then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Status: Locked in " .. ns.Compat.GetGroupLabel(), 1, 0.75, 0.2)
        end
        local isClean = Integrity.RunSelfCheck()
        if not isClean then
            GameTooltip:AddLine("Integrity Warning: Local modification detected!", 1, 0.25, 0.25)
        end

        GameTooltip:Show()
    end)

    btn:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    -- Re-anchor automatically if Minimap resizes (e.g. Edit Mode / UI scale changes)
    if Minimap.HookScript then
        Minimap:HookScript("OnSizeChanged", function()
            UpdatePosition()
        end)
    end

    button = btn
    UpdatePosition()
    return btn
end
