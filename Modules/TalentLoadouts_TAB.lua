local ADDON_NAME = ...

local function GetDB()
    ClickUIDB = ClickUIDB or {}
    return ClickUIDB
end

local function GetLoadoutStore()
    local db = GetDB()
    db.talentLoadouts = db.talentLoadouts or {}
    return db.talentLoadouts
end

local state = {
    isReady = false,
    uiInitialized = false,
    altTabID = nil,
    panel = nil,
    rows = {},
    filterCurrentSpec = true,
    includeSelf = false,
}

local function ShowError(msg)
    UIErrorsFrame:AddMessage(msg, 1.0, 0.2, 0.2)
end

local function GetPlayerIdentity()
    local name = UnitName("player")
    local realm = GetNormalizedRealmName() or GetRealmName() or "Realm"
    local _, classFile = UnitClass("player")
    if not name or not classFile then return nil end
    return name .. "-" .. realm, name, realm, classFile
end

local function GetCurrentSpecID()
    return PlayerUtil.GetCurrentSpecID()
end

local function GetActiveConfigAndTree()
    local configID = C_ClassTalents.GetActiveConfigID()
    local cfgInfo = configID and C_Traits.GetConfigInfo(configID)
    local treeID = cfgInfo and cfgInfo.treeIDs and cfgInfo.treeIDs[1]
    return configID, treeID, cfgInfo
end

local function ResolveActiveBuildName(specID, activeCfgInfo, specName)
    -- Active combat configs report the spec name in GetConfigInfo; query LastSelectedSavedConfigID for the preset name
    local selectedID = C_ClassTalents.GetLastSelectedSavedConfigID(specID)
    if selectedID == Constants.TraitConsts.STARTER_BUILD_TRAIT_CONFIG_ID or C_ClassTalents.GetStarterBuildActive() then
        return "Starter Build"
    end
    if selectedID then
        local selectedInfo = C_Traits.GetConfigInfo(selectedID)
        if selectedInfo and selectedInfo.name ~= "" then
            return selectedInfo.name
        end
    end
    if activeCfgInfo and activeCfgInfo.name ~= "" then
        return activeCfgInfo.name
    end
    return specName or "Custom Build"
end

local function SerializeConfigNodes(configID, treeID)
    local nodes = {}
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID)) do
        local info = C_Traits.GetNodeInfo(configID, nodeID)
        if info then
            local isSubTree = (info.type == Enum.TraitNodeType.SubTreeSelection)
            local isChoice = (info.type == Enum.TraitNodeType.Selection) or isSubTree

            if isChoice then
                -- Hero Talent SubTreeSelection nodes report active state on activeEntry.rank rather than ranksPurchased
                local entryID = info.activeEntry and info.activeEntry.entryID
                local entryRank = (info.activeEntry and info.activeEntry.rank) or 0
                if entryID and (info.ranksPurchased > 0 or (isSubTree and entryRank > 0)) then
                    nodes[#nodes + 1] = {
                        nodeID = nodeID,
                        entryID = entryID,
                        isSelection = true,
                    }
                end
            elseif info.ranksPurchased > 0 then
                nodes[#nodes + 1] = {
                    nodeID = nodeID,
                    ranks = info.ranksPurchased,
                }
            end
        end
    end
    return nodes
end

local function ScanCharacterLoadouts()
    if not state.isReady then return end

    local activeConfigID, activeTreeID, activeCfgInfo = GetActiveConfigAndTree()
    if not activeConfigID then return end

    local charKey, charName, realm, classFile = GetPlayerIdentity()
    if not charKey then return end

    local numSpecs = GetNumSpecializations() or 0
    if numSpecs == 0 then return end

    local store = GetLoadoutStore()
    store[classFile] = store[classFile] or {}
    local existingRecord = store[classFile][charKey]

    -- GetActiveConfigID() only reflects the active spec, so retain prior snapshots for off-specs
    local activeSnapshots = (existingRecord and existingRecord.activeSnapshots) or {}
    local currentSpecID = GetCurrentSpecID()
    local namedLoadouts = {}

    for i = 1, numSpecs do
        local specID, specName, _, specIcon = C_SpecializationInfo.GetSpecializationInfo(i)
        if specID then
            local configIDs = C_ClassTalents.GetConfigIDsBySpecID(specID) or {}
            for _, configID in ipairs(configIDs) do
                local cfgInfo = C_Traits.GetConfigInfo(configID)
                local treeID = cfgInfo and cfgInfo.treeIDs and cfgInfo.treeIDs[1]
                if treeID then
                    namedLoadouts[#namedLoadouts + 1] = {
                        name = cfgInfo.name or "Unnamed",
                        specID = specID,
                        specName = specName or "",
                        specIcon = specIcon or 134400,
                        nodes = SerializeConfigNodes(configID, treeID),
                        exportString = C_Traits.GenerateImportString(configID) or "",
                        isActiveSnapshot = false,
                    }
                end
            end

            if specID == currentSpecID and activeTreeID then
                local nodes = SerializeConfigNodes(activeConfigID, activeTreeID)
                if #nodes > 0 then
                    activeSnapshots[specID] = {
                        name = ResolveActiveBuildName(specID, activeCfgInfo, specName),
                        specID = specID,
                        specName = specName or "",
                        specIcon = specIcon or 134400,
                        nodes = nodes,
                        exportString = C_Traits.GenerateImportString(activeConfigID) or "",
                        isActiveSnapshot = true,
                    }
                end
            end
        end
    end

    store[classFile][charKey] = {
        name = charName,
        realm = realm,
        updatedAt = time(),
        loadouts = namedLoadouts,
        activeSnapshots = activeSnapshots,
    }
end

local function StageNodesIntoCurrentLoadout(sourceNodes)
    if InCombatLockdown() then
        ShowError("Cannot change talents while in combat.")
        return false
    end

    local configID, treeID = GetActiveConfigAndTree()
    if not configID or not treeID then return false end

    local canEdit, err = C_Traits.CanEditConfig(configID)
    if not canEdit then
        ShowError(err or LOADOUT_ERROR_IMPORT_FAILED)
        return false
    end

    if not C_Traits.ResetTree(configID, treeID) then
        ShowError(LOADOUT_ERROR_IMPORT_FAILED)
        return false
    end

    -- Multi-pass purchase resolves row gates and Hero Talent subtrees as parent prerequisites unlock
    local completed = {}
    local completedCount = 0
    local totalCount = #sourceNodes

    for _ = 1, 15 do
        local madeProgress = false

        for idx, item in ipairs(sourceNodes) do
            if not completed[idx] then
                local nodeInfo = C_Traits.GetNodeInfo(configID, item.nodeID)
                if nodeInfo then
                    if item.isSelection then
                        local activeEntryID = nodeInfo.activeEntry and nodeInfo.activeEntry.entryID
                        local activeRank = (nodeInfo.activeEntry and nodeInfo.activeEntry.rank) or 0
                        if activeEntryID == item.entryID and (nodeInfo.ranksPurchased > 0 or activeRank > 0) then
                            completed[idx] = true
                            completedCount = completedCount + 1
                        elseif item.entryID and C_Traits.SetSelection(configID, item.nodeID, item.entryID) then
                            madeProgress = true
                            completed[idx] = true
                            completedCount = completedCount + 1
                        end
                    else
                        local currentRanks = nodeInfo.ranksPurchased or 0
                        while currentRanks < item.ranks do
                            if C_Traits.PurchaseRank(configID, item.nodeID) then
                                currentRanks = currentRanks + 1
                                madeProgress = true
                            else
                                break
                            end
                        end
                        if currentRanks >= item.ranks then
                            completed[idx] = true
                            completedCount = completedCount + 1
                        end
                    end
                end
            end
        end

        if completedCount >= totalCount or not madeProgress then
            break
        end
    end

    return true, completedCount, totalCount
end

local function ApplyLoadoutToCurrent(loadout)
    if loadout.specID ~= GetCurrentSpecID() then
        ShowError(string.format("Switch to %s first to apply this loadout.", loadout.specName))
        return
    end

    if not loadout.nodes or #loadout.nodes == 0 then
        ShowError("No saved talent nodes found in this loadout.")
        return
    end

    local ok, completedCount, totalCount = StageNodesIntoCurrentLoadout(loadout.nodes)
    if not ok then return end

    PlayerSpellsFrame:SetTab(PlayerSpellsFrame.talentsTabID)

    -- Leave CommitConfig to Blizzard's secure Apply Changes button when incomplete, or commit if all nodes succeeded
    if completedCount >= totalCount then
        PlayerSpellsFrame.TalentsFrame:CommitConfig()
        print(string.format("|cff33ff99[TalentLoadouts]|r Applied '%s' from %s.", loadout.name, loadout.ownerLabel))
    else
        print(string.format(
            "|cffffcc00[TalentLoadouts]|r Staged %d/%d nodes from '%s' (%s). Click Apply Changes to finish.",
            completedCount, totalCount, loadout.name, loadout.ownerLabel
        ))
    end
end

local function ImportAsNewLoadout(loadout)
    if InCombatLockdown() then
        ShowError("Cannot import loadouts while in combat.")
        return
    end
    if loadout.exportString == "" then
        ShowError("No export string saved for this loadout.")
        return
    end
    local newName = string.sub(string.format("%s - %s", loadout.charName, loadout.name), 1, 30)
    PlayerSpellsFrame:SetTab(PlayerSpellsFrame.talentsTabID)
    PlayerSpellsFrame.TalentsFrame:ImportLoadout(loadout.exportString, newName)
end

local function ImportStringIntoCurrentLoadout(importText)
    importText = strtrim(importText or "")
    if PlayerSpellsFrame.TalentsFrame:IsInspecting() then
        ShowError(LOADOUT_ERROR_IMPORT_FAILED)
        return false
    end
    if not importText:match("^[A-Za-z0-9+/]+$") then
        ShowError(LOADOUT_ERROR_BAD_STRING)
        return false
    end

    local configID, treeID = GetActiveConfigAndTree()
    if not configID or not treeID then return false end

    local mixin = ClassTalentImportExportMixin
    local stream = ExportUtil.MakeImportDataStream(importText)
    local headerValid, version, specID, treeHash = mixin:ReadLoadoutHeader(stream)
    local expectedVersion = C_Traits.GetLoadoutSerializationVersion and C_Traits.GetLoadoutSerializationVersion() or 1

    if not headerValid then
        ShowError(LOADOUT_ERROR_BAD_STRING)
        return false
    elseif version ~= expectedVersion then
        ShowError(LOADOUT_ERROR_SERIALIZATION_VERSION_MISMATCH)
        return false
    elseif specID ~= GetCurrentSpecID() then
        ShowError(LOADOUT_ERROR_WRONG_SPEC)
        return false
    elseif not mixin:IsHashEmpty(treeHash) and not mixin:HashEquals(treeHash, C_Traits.GetTreeHash(treeID)) then
        ShowError(LOADOUT_ERROR_TREE_CHANGED)
        return false
    end

    local okRead, loadoutContent = pcall(mixin.ReadLoadoutContent, mixin, stream, treeID)
    if not okRead or not loadoutContent then
        ShowError(LOADOUT_ERROR_BAD_STRING)
        return false
    end

    local nodes = {}
    for index, nodeID in ipairs(C_Traits.GetTreeNodes(treeID)) do
        local imported = loadoutContent[index]
        if imported and imported.isNodeSelected and not imported.isNodeGranted then
            local info = C_Traits.GetNodeInfo(configID, nodeID)
            if info then
                local isChoice = (info.type == Enum.TraitNodeType.Selection) or (info.type == Enum.TraitNodeType.SubTreeSelection)
                if isChoice then
                    local choiceIdx = imported.isChoiceNode and imported.choiceNodeSelection or 1
                    nodes[#nodes + 1] = {
                        nodeID = info.ID,
                        entryID = info.entryIDs[choiceIdx],
                        isSelection = true,
                    }
                else
                    nodes[#nodes + 1] = {
                        nodeID = info.ID,
                        ranks = imported.isPartiallyRanked and imported.partialRanksPurchased or info.maxRanks,
                    }
                end
            end
        end
    end

    local ok, completedCount, totalCount = StageNodesIntoCurrentLoadout(nodes)
    if not ok then return false end

    if completedCount < totalCount then
        ShowError("Some talents could not be imported. Review the staged talents before applying.")
    end
    return true
end

local function SetupImportDialogCheckbox()
    local dialog = ClassTalentLoadoutImportDialog
    if not dialog or dialog.importCurrentCheckbox then return end

    local cb = CreateFrame("CheckButton", nil, dialog, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", dialog.NameControl, "BOTTOMLEFT", 0, 20)
    cb:SetSize(24, 24)
    cb:SetChecked(true)
    cb.Text:SetText(string.format("Import into current loadout (click \"%s\" afterwards)", TALENT_FRAME_APPLY_BUTTON_TEXT))
    cb:SetHitRectInsets(-10, -cb.Text:GetStringWidth(), -5, 0)
    dialog.importCurrentCheckbox = cb

    local importBtn = CreateFrame("Button", nil, dialog, "ClassTalentLoadoutDialogButtonTemplate")
    importBtn:SetPoint("BOTTOMRIGHT", dialog.ContentArea, "BOTTOM", -5, 0)
    importBtn:SetText(HUD_CLASS_TALENTS_IMPORT_LOADOUT_ACCEPT_BUTTON)
    importBtn:SetScript("OnClick", function()
        if ImportStringIntoCurrentLoadout(dialog.ImportControl:GetText()) then
            dialog:OnCancel()
        end
    end)

    local function SyncDialogMode()
        local intoCurrent = cb:GetChecked()
        dialog.NameControl:SetShown(not intoCurrent)
        importBtn:SetShown(intoCurrent)
        dialog.AcceptButton:SetShown(not intoCurrent)

        if intoCurrent then
            -- Keep Blizzard's hidden AcceptButton disabled so pressing Enter cannot trigger default OnAccept
            dialog.AcceptButton:SetEnabled(false)
            importBtn:SetEnabled(dialog.ImportControl:HasText())
        else
            dialog:UpdateAcceptButtonEnabledState()
        end
    end

    cb:SetScript("OnClick", SyncDialogMode)

    hooksecurefunc(dialog, "UpdateAcceptButtonEnabledState", function()
        if cb:GetChecked() then
            dialog.AcceptButton:SetEnabled(false)
            importBtn:SetEnabled(dialog.ImportControl:HasText())
        end
    end)

    dialog:HookScript("OnShow", SyncDialogMode)
    SyncDialogMode()
end

local RefreshPanel

local function ShowCopyBox(panel, exportString, titleText)
    if not panel.copyBar then
        local bar = CreateFrame("Frame", nil, panel)
        bar:SetHeight(32)
        bar:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 12, 10)
        bar:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 10)

        local bg = bar:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.08, 0.08, 0.1, 0.95)

        local label = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetPoint("LEFT", bar, "LEFT", 8, 0)
        bar.label = label

        local closeBtn = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
        closeBtn:SetSize(60, 22)
        closeBtn:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
        closeBtn:SetText("Close")
        closeBtn:SetScript("OnClick", function() bar:Hide() end)

        local editBox = CreateFrame("EditBox", nil, bar, "InputBoxTemplate")
        editBox:SetHeight(22)
        editBox:SetPoint("LEFT", label, "RIGHT", 10, 0)
        editBox:SetPoint("RIGHT", closeBtn, "LEFT", -8, 0)
        editBox:SetAutoFocus(false)
        editBox:SetScript("OnEscapePressed", function(self)
            self:ClearFocus()
            bar:Hide()
        end)
        bar.editBox = editBox

        panel.copyBar = bar
    end

    panel.copyBar.label:SetText("Ctrl+C (" .. titleText .. "):")
    panel.copyBar.editBox:SetText(exportString)
    panel.copyBar:Show()
    panel.copyBar.editBox:SetFocus()
    panel.copyBar.editBox:HighlightText()
end

local function DeleteSavedEntry(entry)
    local _, _, _, classFile = GetPlayerIdentity()
    local classDB = classFile and GetLoadoutStore()[classFile]
    local charData = classDB and classDB[entry.charKey]
    if not charData then return end

    if entry.isActiveSnapshot and charData.activeSnapshots then
        charData.activeSnapshots[entry.specID] = nil
    elseif entry.loadoutIndex and charData.loadouts then
        table.remove(charData.loadouts, entry.loadoutIndex)
    end

    RefreshPanel()
end

local function OpenLoadoutMenu(owner, entry)
    local sameSpec = (entry.specID == GetCurrentSpecID())
    local hasExport = (entry.exportString ~= "")
    local activeSuffix = entry.isActiveSnapshot and " |cff33ff99[Active Build]|r" or ""

    MenuUtil.CreateContextMenu(owner, function(_, rootDescription)
        rootDescription:CreateTitle(string.format("%s%s (%s)", entry.name, activeSuffix, entry.ownerLabel))

        local applyLabel = sameSpec
            and "Apply to Current"
            or string.format("Apply to Current (Requires %s)", entry.specName)
        rootDescription:CreateButton(applyLabel, function()
            ApplyLoadoutToCurrent(entry)
        end):SetEnabled(sameSpec)

        rootDescription:CreateButton("Save as New", function()
            ImportAsNewLoadout(entry)
        end):SetEnabled(sameSpec and hasExport)

        rootDescription:CreateButton("Copy String", function()
            ShowCopyBox(state.panel, entry.exportString, entry.name)
        end):SetEnabled(hasExport)

        rootDescription:CreateDivider()

        rootDescription:CreateButton("|cffff5555Delete|r", function()
            DeleteSavedEntry(entry)
        end)
    end)
end

local function CreateRow(scrollChild, index)
    local row = CreateFrame("Button", nil, scrollChild)
    row:SetHeight(40)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.12, 0.12, 0.15, (index % 2 == 0) and 0.75 or 0.45)

    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.12)

    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(28, 28)
    icon:SetPoint("LEFT", row, "LEFT", 10, 0)
    row.icon = icon

    local specBadge = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    specBadge:SetPoint("RIGHT", row, "RIGHT", -12, 0)
    row.specBadge = specBadge

    local title = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, -1)
    title:SetPoint("RIGHT", specBadge, "LEFT", -12, 0)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    row.title = title

    local subtitle = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    subtitle:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 10, 1)
    subtitle:SetPoint("RIGHT", specBadge, "LEFT", -12, 0)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetWordWrap(false)
    row.subtitle = subtitle

    return row
end

local function CollectDisplayLoadouts()
    local entries = {}
    local currentKey, _, _, classFile = GetPlayerIdentity()
    if not classFile then return entries end

    local classDB = GetLoadoutStore()[classFile]
    if not classDB then return entries end

    local currentSpecID = GetCurrentSpecID()

    for charKey, charData in pairs(classDB) do
        if state.includeSelf or (charKey ~= currentKey) then
            local ownerLabel = string.format("%s-%s", charData.name or charKey, charData.realm or "")

            if charData.activeSnapshots then
                for _, snap in pairs(charData.activeSnapshots) do
                    if (not state.filterCurrentSpec) or (snap.specID == currentSpecID) then
                        local cleanName = (snap.name and snap.name ~= "" and snap.name ~= "[Active Build]")
                            and snap.name
                            or (snap.specName or "Custom Build")
                        entries[#entries + 1] = {
                            charKey = charKey,
                            charName = charData.name or charKey,
                            ownerLabel = ownerLabel,
                            name = cleanName,
                            specID = snap.specID,
                            specName = snap.specName or "",
                            specIcon = snap.specIcon or 134400,
                            nodes = snap.nodes or {},
                            exportString = snap.exportString or "",
                            isActiveSnapshot = true,
                        }
                    end
                end
            end

            if charData.loadouts then
                for idx, loadout in ipairs(charData.loadouts) do
                    if (not state.filterCurrentSpec) or (loadout.specID == currentSpecID) then
                        entries[#entries + 1] = {
                            charKey = charKey,
                            charName = charData.name or charKey,
                            ownerLabel = ownerLabel,
                            loadoutIndex = idx,
                            name = loadout.name or "Unnamed",
                            specID = loadout.specID,
                            specName = loadout.specName or "",
                            specIcon = loadout.specIcon or 134400,
                            nodes = loadout.nodes or {},
                            exportString = loadout.exportString or "",
                            isActiveSnapshot = false,
                        }
                    end
                end
            end
        end
    end

    table.sort(entries, function(a, b)
        if a.ownerLabel ~= b.ownerLabel then return a.ownerLabel < b.ownerLabel end
        if a.specName ~= b.specName then return a.specName < b.specName end
        if a.isActiveSnapshot ~= b.isActiveSnapshot then return a.isActiveSnapshot end
        return a.name < b.name
    end)

    return entries
end

RefreshPanel = function()
    local panel = state.panel
    if not panel or not panel:IsShown() then return end

    local entries = CollectDisplayLoadouts()
    local scrollChild = panel.scrollChild
    scrollChild:SetWidth(math.max((panel.scrollFrame:GetWidth() or 600) - 24, 420))

    for _, row in ipairs(state.rows) do
        row:Hide()
    end

    if #entries == 0 then
        panel.emptyText:Show()
        scrollChild:SetHeight(1)
        return
    end

    panel.emptyText:Hide()

    local yOffset = 0
    for i, entry in ipairs(entries) do
        local row = state.rows[i]
        if not row then
            row = CreateRow(scrollChild, i)
            state.rows[i] = row
        end

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -yOffset)
        row:SetPoint("TOPRIGHT", scrollChild, "TOPRIGHT", 0, -yOffset)

        row.icon:SetTexture(entry.specIcon)
        if entry.isActiveSnapshot then
            row.title:SetText(string.format("|cffffd100%s|r  |cff33ff99[Active Build]|r", entry.name))
        else
            row.title:SetText(string.format("|cffffd100%s|r", entry.name))
        end
        row.subtitle:SetText(string.format("%s • %d nodes", entry.ownerLabel, #entry.nodes))
        row.specBadge:SetText(entry.specName)

        row:SetScript("OnClick", function(self)
            OpenLoadoutMenu(self, entry)
        end)

        row:Show()
        yOffset = yOffset + 42
    end

    scrollChild:SetHeight(math.max(yOffset, 1))
end

local function CreateCheckOption(parent, labelText, initialValue, onToggle)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetChecked(initialValue)
    cb.Text:SetText(labelText)
    cb:SetScript("OnClick", function(self)
        onToggle(self:GetChecked())
    end)
    return cb
end

local function InitPlayerSpellsUI()
    if state.uiInitialized then return end
    state.uiInitialized = true

    SetupImportDialogCheckbox()

    local panel = CreateFrame("Frame", "TalentLoadoutsPlayerSpellsPanel", PlayerSpellsFrame)
    panel:SetPoint("TOPLEFT", PlayerSpellsFrame, "TOPLEFT", 10, -62)
    panel:SetPoint("BOTTOMRIGHT", PlayerSpellsFrame, "BOTTOMRIGHT", -10, 10)
    panel:Hide()
    state.panel = panel

    local panelBg = panel:CreateTexture(nil, "BACKGROUND")
    panelBg:SetAllPoints()
    panelBg:SetColorTexture(0.05, 0.05, 0.07, 0.92)

    local header = CreateFrame("Frame", nil, panel)
    header:SetHeight(36)
    header:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -8)
    header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, -8)

    local specFilterCB = CreateCheckOption(header, "Current Spec Only", state.filterCurrentSpec, function(checked)
        state.filterCurrentSpec = checked
        RefreshPanel()
    end)
    specFilterCB:SetPoint("LEFT", header, "LEFT", 0, 0)

    local includeSelfCB = CreateCheckOption(header, "Include Current Character", state.includeSelf, function(checked)
        state.includeSelf = checked
        RefreshPanel()
    end)
    includeSelfCB:SetPoint("LEFT", specFilterCB, "RIGHT", 150, 0)

    local refreshBtn = CreateFrame("Button", nil, header, "UIPanelButtonTemplate")
    refreshBtn:SetSize(90, 24)
    refreshBtn:SetPoint("RIGHT", header, "RIGHT", 0, 0)
    refreshBtn:SetText("Refresh")
    refreshBtn:SetScript("OnClick", function()
        ScanCharacterLoadouts()
        RefreshPanel()
    end)

    local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -6)
    scrollFrame:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -32, 46)
    panel.scrollFrame = scrollFrame

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetSize(600, 1)
    scrollFrame:SetScrollChild(scrollChild)
    panel.scrollChild = scrollChild

    scrollFrame:SetScript("OnSizeChanged", function()
        if panel:IsShown() then
            RefreshPanel()
        end
    end)

    local emptyText = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableLarge")
    emptyText:SetPoint("CENTER", scrollFrame, "CENTER", 0, 0)
    emptyText:SetText("No saved loadouts found for other characters of this class yet.\nLog onto your other characters once (or check 'Include Current Character' to test).")
    panel.emptyText = emptyText

    panel:SetScript("OnShow", function()
        ScanCharacterLoadouts()
        RefreshPanel()
    end)

    state.altTabID = PlayerSpellsFrame:AddNamedTab("Alt Loadouts", panel)

    hooksecurefunc(PlayerSpellsFrame, "SetTab", function(self, tabID)
        if tabID == state.altTabID then
            self:SetTitle("Alt Talent Loadouts")
            ScanCharacterLoadouts()
            RefreshPanel()
        end
    end)
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("PLAYER_TALENT_UPDATE")
eventFrame:RegisterEvent("TRAIT_CONFIG_LIST_UPDATED")
eventFrame:RegisterEvent("TRAIT_CONFIG_UPDATED")
eventFrame:RegisterEvent("TRAIT_CONFIG_CREATED")
eventFrame:RegisterEvent("TRAIT_CONFIG_DELETED")
eventFrame:RegisterEvent("ACTIVE_PLAYER_SPECIALIZATION_CHANGED")

local scanPending = false
local function QueueScan()
    if scanPending then return end
    scanPending = true
    C_Timer.After(0.5, function()
        scanPending = false
        ScanCharacterLoadouts()
        RefreshPanel()
    end)
end

eventFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON_NAME then
            GetLoadoutStore()
            state.isReady = true
            eventFrame:UnregisterEvent("ADDON_LOADED")
        end
    else
        QueueScan()
    end
end)

EventUtil.ContinueOnAddOnLoaded("Blizzard_PlayerSpells", InitPlayerSpellsUI)