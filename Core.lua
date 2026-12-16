-- Core.lua
-- Addon bootstrap, SavedVariables initialization, event dispatching,
-- and slash commands (/lootpact and /lp) (Requirement 1b).

local ADDON_NAME, ns = ...
local Compat = ns.Compat
local Data = ns.Data
local Eligibility = ns.Eligibility
local Integrity = ns.Integrity
local LockManager = ns.LockManager
local Comm = ns.Comm
local RollHandler = ns.RollHandler
local SettingsPanel = ns.SettingsPanel
local MainFrame = ns.MainFrame
local MinimapButton = ns.MinimapButton

local Core = {}
ns.Core = Core

function ns.Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff33ccff[LootPact]|r " .. tostring(msg))
    end
end

local function InitSavedVariables()
    if not LootPactDB then
        LootPactDB = {}
    end
    if LootPactDB.minimapAngle == nil then
        LootPactDB.minimapAngle = 225
    end
    if not LootPactDB.discoveredDrops then
        LootPactDB.discoveredDrops = {}
    end
    SettingsPanel.EnsureDefaults()

    if not LootPactCharDB then
        LootPactCharDB = {}
    end
    if not LootPactCharDB.selections then
        LootPactCharDB.selections = {}
    end
end

-- ---------------------------------------------------------------------------
-- Slash Commands (Requirement 1b): /lootpact and /lp
-- ---------------------------------------------------------------------------
local function HandleSlashCommand(input)
    local cmd = string.lower(strtrim(input or ""))

    if cmd == "" or cmd == "open" or cmd == "show" then
        MainFrame.Toggle(1)
    elseif cmd == "needs" or cmd == "myneeds" or cmd == "compete" or cmd == "competition" then
        MainFrame.ShowTab(2)
    elseif cmd == "testneeds" or cmd == "previewneeds" then
        MainFrame.ShowNeedsPreview()
    elseif cmd == "party" or cmd == "raid" or cmd == "group" or cmd == "status" then
        MainFrame.ShowTab(3)
    elseif cmd == "settings" or cmd == "config" or cmd == "options" then
        MainFrame.ShowTab(4)
    elseif cmd == "check" or cmd == "verify" then
        local isClean, issues, digest = Integrity.RunSelfCheck()
        if isClean then
            ns.Print("|cff44ee66Integrity Verified|r (Digest: " .. tostring(digest) .. ")")
        else
            ns.Print("|cffff3333Integrity Check Failed:|r " .. table.concat(issues, ", "))
        end
        if IsInGroup and IsInGroup() then
            Comm.BroadcastPing()
            Comm.ChallengeAllPeers()
            ns.Print("Sent mutual verification challenge to all party members.")
        end
    elseif cmd == "announce" or cmd == "say" or cmd == "post" then
        Comm.AnnounceNeedsForDungeon()
    elseif cmd == "testselections" or cmd == "previewselections" or cmd == "selections" then
        if ns.ApprovalDialog and ns.ApprovalDialog.ShowMemberSelectionsPreview then
            ns.ApprovalDialog.ShowMemberSelectionsPreview()
        end
    elseif cmd == "testvote" or cmd == "previewvote" then
        if ns.ApprovalDialog and ns.ApprovalDialog.ShowChangeVotePreview then
            ns.ApprovalDialog.ShowChangeVotePreview()
        end
    elseif cmd == "testalert" or cmd == "alert" then
        if ns.ApprovalDialog and ns.ApprovalDialog.TestLootMethodAlert then
            ns.ApprovalDialog.TestLootMethodAlert()
        end
    elseif cmd == "preview" or cmd == "popup preview" or cmd == "testpopup" then
        if ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopupPreview then
            ns.ApprovalDialog.ShowPartyPopupPreview()
        end
    elseif cmd == "popup" then
        if UnitIsGroupLeader and UnitIsGroupLeader("player") and ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopup then
            ns.ApprovalDialog.ShowPartyPopup()
        else
            ns.Print("Not party leader in a group - opening Preview instead (use /lp preview anytime).")
            if ns.ApprovalDialog and ns.ApprovalDialog.ShowPartyPopupPreview then
                ns.ApprovalDialog.ShowPartyPopupPreview()
            end
        end
    elseif cmd == "needalt" or cmd == "altvote" then
        if UnitIsGroupLeader and UnitIsGroupLeader("player") then
            Comm.InitiateNeedAltVote()
        else
            ns.Print("Only the party leader can manually start a Need (Alt) vote.")
        end
    elseif cmd == "lockdebug" then
        local inGrp = IsInGroup and IsInGroup() or false
        local isLdr = UnitIsGroupLeader and UnitIsGroupLeader("player") or false
        local hasOthers = LockManager.HasOtherAddonUsers()
        local locked = LockManager.IsLocked()
        ns.Print(string.format("Lock Debug: inGroup=%s, isLeader=%s, otherAddonUsers=%s, isLocked=%s, self=%s",
            tostring(inGrp), tostring(isLdr), tostring(hasOthers), tostring(locked), tostring(Compat.GetUnitFullName("player"))))
        for k, rec in pairs(LockManager.partyMembers) do
            ns.Print(string.format("  member[%s]: hasAddon=%s synced=%s verified=%s",
                tostring(k), tostring(rec.hasAddon), tostring(rec.synced), tostring(rec.verified)))
        end
    elseif cmd == "help" then
        ns.Print("Commands:")
        ns.Print("  /lp or /lootpact   - Toggle dungeon & raid loot window")
        ns.Print("  /lp needs          - Open My Needs & Competition tab")
        ns.Print("  /lp testneeds      - Preview My Needs & competitor equipped gear")
        ns.Print("  /lp party or raid  - Open Group / Raid Status tab")
        ns.Print("  /lp settings       - Open Settings tab")
        ns.Print("  /lp announce       - Post your Need items for this instance to group/raid chat (or /say)")
        ns.Print("  /lp popup          - Open Leader Group Status Popup (or preview when solo)")
        ns.Print("  /lp preview        - Preview the Leader Group Status Popup with sample players")
        ns.Print("  /lp testselections - Preview viewing another player's loot selections popup")
        ns.Print("  /lp testvote       - Preview the group change-request vote popup")
        ns.Print("  /lp testalert      - Preview the giant loot method change alert & sound")
        ns.Print("  /lp needalt        - Start a group vote on allowing Need (Alt) (leader)")
        ns.Print("  /lp verify         - Run local & group/raid integrity verification")
    else
        MainFrame.ShowTab(1)
    end
end

SLASH_LOOTPACT1 = "/lootpact"
SLASH_LOOTPACT2 = "/lp"
SlashCmdList["LOOTPACT"] = HandleSlashCommand

-- ---------------------------------------------------------------------------
-- Event Frame
-- ---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame", "LootPactEventFrame")

local function SafeRegisterEvent(frame, eventName)
    pcall(frame.RegisterEvent, frame, eventName)
end

local CORE_EVENTS = {
    "ADDON_LOADED",
    "PLAYER_ENTERING_WORLD",
    "ZONE_CHANGED_NEW_AREA",
    "GROUP_ROSTER_UPDATE",
    "PARTY_LOOT_METHOD_CHANGED",
    "PLAYER_EQUIPMENT_CHANGED",
    "INSPECT_READY",
    "CHAT_MSG_ADDON",
    "START_LOOT_ROLL",
    "CONFIRM_LOOT_ROLL",
    "CANCEL_LOOT_ROLL",
    "CANCEL_ALL_LOOT_ROLLS",
    "CHAT_MSG_LOOT",
    "SPELLS_CHANGED",
    "SKILL_LINES_CHANGED",
    "LEARNED_SPELL_IN_TAB",
    "TRADE_SKILL_LIST_UPDATE",
}

for i = 1, #CORE_EVENTS do
    SafeRegisterEvent(eventFrame, CORE_EVENTS[i])
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        if loadedAddon == ADDON_NAME then
            InitSavedVariables()
            Comm.Initialize()
            RollHandler.InstallFrameHooks()
            SettingsPanel.RegisterBlizzardPanel()
            MinimapButton.Create()
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        MinimapButton.UpdatePosition()
        Eligibility.RefreshProfessions()
        LockManager.SanitizeIneligibleNeeds()
        LockManager.UpdateGroupLockState()
        Comm.OnGroupRosterUpdate()
        if MainFrame and MainFrame.AutoSelectCurrentInstance then
            MainFrame.AutoSelectCurrentInstance()
        end
        if ns.ApprovalDialog and ns.ApprovalDialog.CheckLootMethodChange then
            ns.ApprovalDialog.CheckLootMethodChange(true)
        end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if MainFrame and MainFrame.AutoSelectCurrentInstance then
            MainFrame.AutoSelectCurrentInstance()
        end
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        Comm.SendEquippedGear()
    elseif event == "INSPECT_READY" then
        local guid = ...
        Comm.OnInspectReady(guid)
    elseif event == "GROUP_ROSTER_UPDATE" then
        Comm.OnGroupRosterUpdate()
        if ns.ApprovalDialog and ns.ApprovalDialog.CheckLootMethodChange then
            ns.ApprovalDialog.CheckLootMethodChange(true)
        end
    elseif event == "PARTY_LOOT_METHOD_CHANGED" then
        if ns.ApprovalDialog and ns.ApprovalDialog.CheckLootMethodChange then
            ns.ApprovalDialog.CheckLootMethodChange(false)
        end
    elseif event == "CHAT_MSG_ADDON" then
        Comm.OnAddonMessage(...)
    elseif event == "START_LOOT_ROLL" then
        RollHandler.OnStartLootRoll(...)
    elseif event == "CONFIRM_LOOT_ROLL" then
        RollHandler.OnConfirmLootRoll(...)
    elseif event == "CANCEL_LOOT_ROLL" then
        RollHandler.OnCancelLootRoll(...)
    elseif event == "CANCEL_ALL_LOOT_ROLLS" then
        RollHandler.OnCancelAllLootRolls()
    elseif event == "CHAT_MSG_LOOT" then
        RollHandler.OnChatMsgLoot(...)
    elseif event == "SPELLS_CHANGED" or event == "SKILL_LINES_CHANGED" or event == "LEARNED_SPELL_IN_TAB" or event == "TRADE_SKILL_LIST_UPDATE" then
        Eligibility.RefreshProfessions()
        LockManager.SanitizeIneligibleNeeds()
    end
end)

-- Integrity probe
Integrity.RegisterProbe("Core", function()
    return Integrity.ParseStackFrame(debugstack and debugstack(1, 1, 0)) -- @LP_PROBE:Core
end)

-- Expose public namespace reference for diagnostics (read-only recommended)
_G.LootPact = ns
