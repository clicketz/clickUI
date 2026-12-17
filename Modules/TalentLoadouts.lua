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
    companionDropdown = nil,
    copyDialog = nil,
    filterCurrentSpec = true,
    filterCurrentClass = true,
}

local CLASS_DISPLAY_NAMES = {}
if LOCALIZED_CLASS_NAMES_MALE then
    for file, localized in pairs(LOCALIZED_CLASS_NAMES_MALE) do
        CLASS_DISPLAY_NAMES[file] = localized
    end
end

local function GetClassDisplayName(classFile)
    return (classFile and CLASS_DISPLAY_NAMES[classFile]) or classFile or "Class"
end

local function IsSpecFilterActive()
    return state.filterCurrentClass and state.filterCurrentSpec
end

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
    -- active combat configs report the spec name in GetConfigInfo
    -- query LastSelectedSavedConfigID for the preset name
    local selectedID = C_ClassTalents.GetLastSelectedSavedConfigID(specID)
    if selectedID == Constants.TraitConsts.STARTER_BUILD_TRAIT_CONFIG_ID or C_ClassTalents.GetStarterBuildActive() then
        return "Starter Build", nil
    end
    if selectedID then
        local selectedInfo = C_Traits.GetConfigInfo(selectedID)
        if selectedInfo and selectedInfo.name ~= "" then
            return selectedInfo.name, selectedID
        end
    end
    if activeCfgInfo and activeCfgInfo.name ~= "" then
        return activeCfgInfo.name, nil
    end
    return specName or "Custom Build", nil
end

local function SerializeConfigNodes(configID, treeID)
    local nodes = {}
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID)) do
        local info = C_Traits.GetNodeInfo(configID, nodeID)
        if info then
            local isSubTree = (info.type == Enum.TraitNodeType.SubTreeSelection)
            local isChoice = (info.type == Enum.TraitNodeType.Selection) or isSubTree

            if isChoice then
                -- hero talent nodes report active state on activeEntry.rank rather than ranksPurchased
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

local function NodesMatch(nodesA, nodesB)
    if not nodesA or not nodesB or #nodesA ~= #nodesB then
        return false
    end

    local lookup = {}
    for _, item in ipairs(nodesA) do
        if item.isSelection then
            lookup[item.nodeID] = "S:" .. tostring(item.entryID or 0)
        else
            lookup[item.nodeID] = "R:" .. tostring(item.ranks or 0)
        end
    end

    for _, item in ipairs(nodesB) do
        local expected = lookup[item.nodeID]
        if not expected then
            return false
        end
        local actual = item.isSelection
            and ("S:" .. tostring(item.entryID or 0))
            or ("R:" .. tostring(item.ranks or 0))
        if expected ~= actual then
            return false
        end
    end

    return true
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
                        configID = configID,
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
                    local resolvedName, selectedConfigID = ResolveActiveBuildName(specID, activeCfgInfo, specName)
                    activeSnapshots[specID] = {
                        name = resolvedName,
                        selectedConfigID = selectedConfigID,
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

local function FormatRequirementTarget(entry, playerClassFile)
    if entry.classFile and entry.classFile ~= playerClassFile then
        local className = GetClassDisplayName(entry.classFile)
        if entry.specName and entry.specName ~= "" then
            return string.format("%s %s", entry.specName, className)
        end
        return className
    end
    return (entry.specName and entry.specName ~= "") and entry.specName or "Matching Spec"
end

local function StageLoadoutToCurrent(loadout)
    local _, _, _, playerClassFile = GetPlayerIdentity()
    if loadout.classFile and loadout.classFile ~= playerClassFile then
        ShowError(string.format("Cannot stage a %s loadout on this character.", FormatRequirementTarget(loadout, playerClassFile)))
        return
    end

    if loadout.specID ~= GetCurrentSpecID() then
        ShowError(string.format("Switch to %s first to stage this loadout.", loadout.specName))
        return
    end

    if not loadout.nodes or #loadout.nodes == 0 then
        ShowError("No saved talent nodes found in this loadout.")
        return
    end

    local ok, completedCount, totalCount = StageNodesIntoCurrentLoadout(loadout.nodes)
    if not ok then return end

    local applyText = TALENT_FRAME_APPLY_BUTTON_TEXT or "Apply Changes"
    if completedCount >= totalCount then
        print(string.format(
            "|cff33ff99[TalentLoadouts]|r Staged '%s' from %s. Click %s to commit.",
            loadout.name, loadout.ownerLabel, applyText
        ))
    else
        print(string.format(
            "|cffffcc00[TalentLoadouts]|r Staged %d/%d nodes from '%s' (%s). Review before clicking %s.",
            completedCount, totalCount, loadout.name, loadout.ownerLabel, applyText
        ))
    end
end

local function ImportAsNewLoadout(loadout)
    if InCombatLockdown() then
        ShowError("Cannot import loadouts while in combat.")
        return
    end
    local _, _, _, playerClassFile = GetPlayerIdentity()
    if loadout.classFile and loadout.classFile ~= playerClassFile then
        ShowError(string.format("Cannot save a %s loadout on this character.", FormatRequirementTarget(loadout, playerClassFile)))
        return
    end
    if loadout.specID ~= GetCurrentSpecID() then
        ShowError(string.format("Switch to %s first to save this loadout.", loadout.specName))
        return
    end
    if not loadout.exportString or loadout.exportString == "" then
        ShowError("No export string saved for this loadout.")
        return
    end
    local newName = string.sub(string.format("%s - %s", loadout.charName, loadout.name), 1, 30)
    PlayerSpellsFrame.TalentsFrame:ImportLoadout(loadout.exportString, newName)
end

local function ShowCopyPopup(exportString, titleText)
    if not exportString or exportString == "" then
        ShowError("No export string saved for this loadout.")
        return
    end

    if not state.copyDialog then
        local dialog = CreateFrame("Frame", "TalentLoadoutsCopyDialog", UIParent, "BackdropTemplate")
        dialog:SetSize(440, 96)
        dialog:SetPoint("CENTER")
        dialog:SetFrameStrata("DIALOG")
        dialog:SetToplevel(true)
        dialog:EnableMouse(true)
        dialog:SetMovable(true)
        dialog:RegisterForDrag("LeftButton")
        dialog:SetScript("OnDragStart", dialog.StartMoving)
        dialog:SetScript("OnDragStop", dialog.StopMovingOrSizing)

        dialog:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true,
            tileSize = 32,
            edgeSize = 24,
            insets = { left = 6, right = 6, top = 6, bottom = 6 },
        })

        local title = dialog:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOPLEFT", dialog, "TOPLEFT", 16, -14)
        title:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -76, -14)
        title:SetJustifyH("LEFT")
        title:SetWordWrap(false)
        dialog.title = title

        local closeBtn = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
        closeBtn:SetSize(60, 22)
        closeBtn:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -12, -11)
        closeBtn:SetText(CLOSE or "Close")
        closeBtn:SetScript("OnClick", function() dialog:Hide() end)

        local editBox = CreateFrame("EditBox", nil, dialog, "InputBoxTemplate")
        editBox:SetHeight(24)
        editBox:SetPoint("BOTTOMLEFT", dialog, "BOTTOMLEFT", 20, 16)
        editBox:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -16, 16)
        editBox:SetAutoFocus(false)
        editBox:SetScript("OnEscapePressed", function(self)
            self:ClearFocus()
            dialog:Hide()
        end)
        editBox:SetScript("OnEditFocusGained", function(self)
            self:HighlightText()
        end)
        dialog.editBox = editBox

        tinsert(UISpecialFrames, "TalentLoadoutsCopyDialog")
        state.copyDialog = dialog
    end

    local dialog = state.copyDialog
    dialog.title:SetText(string.format("Press Ctrl+C to copy (%s):", titleText or "Loadout"))
    dialog.editBox:SetText(exportString)
    dialog.editBox:SetCursorPosition(0)
    dialog:Show()
    dialog.editBox:SetFocus()
    dialog.editBox:HighlightText()
end

local function RebuildDropdown()
    local btn = state.companionDropdown
    if not btn then return end
    C_Timer.After(0, function()
        if btn:IsMenuOpen() then
            btn:GenerateMenu()
        end
    end)
end

local function DeleteSavedEntry(entry)
    local _, _, _, playerClassFile = GetPlayerIdentity()
    local targetClassFile = entry.classFile or playerClassFile
    local classDB = targetClassFile and GetLoadoutStore()[targetClassFile]
    local charData = classDB and classDB[entry.charKey]
    if not charData then return end

    if entry.loadoutRef and charData.loadouts then
        for i, loadout in ipairs(charData.loadouts) do
            if loadout == entry.loadoutRef then
                table.remove(charData.loadouts, i)
                break
            end
        end
    elseif entry.loadoutIndex and charData.loadouts then
        table.remove(charData.loadouts, entry.loadoutIndex)
    end

    -- Also clear the active snapshot if this was a standalone snapshot or a preset merged with an identical active snapshot
    if (entry.isActiveSnapshot or entry.mergedSnapshot) and charData.activeSnapshots then
        charData.activeSnapshots[entry.specID] = nil
    end

    local hasRemaining = (charData.loadouts and #charData.loadouts > 0)
        or (charData.activeSnapshots and next(charData.activeSnapshots) ~= nil)
    if not hasRemaining then
        classDB[entry.charKey] = nil
    end

    print(string.format("|cff33ff99[TalentLoadouts]|r Deleted '%s' (%s).", entry.name, entry.ownerLabel))
    RebuildDropdown()
end

local function DeleteCharacterRecord(classFile, charKey, ownerLabel)
    local classDB = classFile and GetLoadoutStore()[classFile]
    if classDB and classDB[charKey] then
        classDB[charKey] = nil
        print(string.format("|cff33ff99[TalentLoadouts]|r Removed saved loadouts for %s.", ownerLabel))
        RebuildDropdown()
    end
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
            -- keep Blizzard's hidden AcceptButton disabled so pressing Enter cannot trigger default OnAccept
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

local function FormatEntryMenuLabel(name, classFile, specID, specName, specIcon, isActive, playerClassFile, currentSpecID)
    local iconTag = specIcon and string.format("|T%s:14:14:0:0|t ", tostring(specIcon)) or ""
    local activeTag = isActive and " |cff33ff99[Active]|r" or ""
    local specTag = ""

    if not IsSpecFilterActive() then
        local sameClass = (classFile == playerClassFile)
        local sameSpec = sameClass and (specID == currentSpecID)
        local badgeText
        if sameClass then
            badgeText = (specName and specName ~= "") and specName or nil
        else
            local className = GetClassDisplayName(classFile)
            badgeText = (specName and specName ~= "")
                and string.format("%s %s", specName, className)
                or className
        end

        if badgeText then
            local color = sameSpec and "ffaaaaaa" or "ffff8888"
            specTag = string.format(" |c%s(%s)|r", color, badgeText)
        end
    end

    return string.format("%s%s%s%s", iconTag, name, activeTag, specTag)
end

local function FindMatchingPresetForSnapshot(snap, presets)
    if not snap or not snap.nodes then return nil end

    -- prefer matching the exact configID or preset name first when the node selections are identical
    for _, preset in ipairs(presets) do
        if preset.specID == snap.specID and not preset.isActive then
            local idMatch = snap.selectedConfigID and preset.configID and (snap.selectedConfigID == preset.configID)
            local nameMatch = (snap.name == preset.name)
            if (idMatch or nameMatch) and NodesMatch(snap.nodes, preset.nodes) then
                return preset
            end
        end
    end

    -- fallback: match any preset of the same spec where purchased nodes are identical
    for _, preset in ipairs(presets) do
        if preset.specID == snap.specID and not preset.isActive and NodesMatch(snap.nodes, preset.nodes) then
            return preset
        end
    end

    return nil
end

local function CollectAltLoadoutsGroupedByChar()
    local groups = {}
    local currentKey, _, currentRealm, playerClassFile = GetPlayerIdentity()
    if not playerClassFile then return groups end

    local store = GetLoadoutStore()
    local currentSpecID = GetCurrentSpecID()
    local specFilterActive = IsSpecFilterActive()

    local classFiles = {}
    if state.filterCurrentClass then
        if store[playerClassFile] then
            classFiles[1] = playerClassFile
        end
    else
        for classFile in pairs(store) do
            classFiles[#classFiles + 1] = classFile
        end
    end

    for _, classFile in ipairs(classFiles) do
        local classDB = store[classFile]
        if type(classDB) == "table" then
            local isPlayerClass = (classFile == playerClassFile)
            local classColor = (C_ClassColor and C_ClassColor.GetClassColor(classFile)) or RAID_CLASS_COLORS[classFile]

            for charKey, charData in pairs(classDB) do
                if not (isPlayerClass and charKey == currentKey) then
                    local charName = charData.name or charKey
                    local charRealm = charData.realm or ""
                    local displayCharLabel = (charRealm ~= "" and charRealm ~= currentRealm)
                        and string.format("%s-%s", charName, charRealm)
                        or charName
                    local fullOwnerLabel = (charRealm ~= "")
                        and string.format("%s-%s", charName, charRealm)
                        or charName

                    local entries = {}
                    if charData.loadouts then
                        for idx, loadout in ipairs(charData.loadouts) do
                            if loadout and loadout.nodes and #loadout.nodes > 0 then
                                local matchesSpec = isPlayerClass and (loadout.specID == currentSpecID)
                                if (not specFilterActive) or matchesSpec then
                                    local name = loadout.name or "Unnamed"
                                    entries[#entries + 1] = {
                                        classFile = classFile,
                                        charKey = charKey,
                                        charName = charName,
                                        ownerLabel = fullOwnerLabel,
                                        configID = loadout.configID,
                                        loadoutIndex = idx,
                                        loadoutRef = loadout,
                                        name = name,
                                        specID = loadout.specID,
                                        specName = loadout.specName or "",
                                        specIcon = loadout.specIcon or 134400,
                                        nodes = loadout.nodes,
                                        exportString = loadout.exportString or "",
                                        isActive = false,
                                        isActiveSnapshot = false,
                                        mergedSnapshot = false,
                                    }
                                end
                            end
                        end
                    end

                    -- merge active snapshots onto matching saved presets
                    -- only add standalone entries for unsaved/modified builds
                    if charData.activeSnapshots then
                        for _, snap in pairs(charData.activeSnapshots) do
                            if snap and snap.nodes and #snap.nodes > 0 then
                                local matchesSpec = isPlayerClass and (snap.specID == currentSpecID)
                                if (not specFilterActive) or matchesSpec then
                                    local matchedPreset = FindMatchingPresetForSnapshot(snap, entries)
                                    if matchedPreset then
                                        matchedPreset.isActive = true
                                        matchedPreset.mergedSnapshot = true
                                        if (not matchedPreset.exportString or matchedPreset.exportString == "") and snap.exportString then
                                            matchedPreset.exportString = snap.exportString
                                        end
                                    else
                                        local cleanName = (snap.name and snap.name ~= "" and snap.name ~= "[Active Build]")
                                            and snap.name
                                            or (snap.specName or "Custom Build")
                                        entries[#entries + 1] = {
                                            classFile = classFile,
                                            charKey = charKey,
                                            charName = charName,
                                            ownerLabel = fullOwnerLabel,
                                            name = cleanName,
                                            specID = snap.specID,
                                            specName = snap.specName or "",
                                            specIcon = snap.specIcon or 134400,
                                            nodes = snap.nodes,
                                            exportString = snap.exportString or "",
                                            isActive = true,
                                            isActiveSnapshot = true,
                                            mergedSnapshot = false,
                                        }
                                    end
                                end
                            end
                        end
                    end

                    for _, entry in ipairs(entries) do
                        entry.displayLabel = FormatEntryMenuLabel(
                            entry.name, classFile, entry.specID, entry.specName, entry.specIcon,
                            entry.isActive, playerClassFile, currentSpecID
                        )
                    end

                    table.sort(entries, function(a, b)
                        local aMatch = isPlayerClass and (a.specID == currentSpecID)
                        local bMatch = isPlayerClass and (b.specID == currentSpecID)
                        if aMatch ~= bMatch then return aMatch end
                        if a.specName ~= b.specName then return a.specName < b.specName end
                        if a.isActive ~= b.isActive then return a.isActive end
                        return a.name < b.name
                    end)

                    if #entries > 0 then
                        groups[#groups + 1] = {
                            classFile = classFile,
                            classDisplayName = GetClassDisplayName(classFile),
                            isPlayerClass = isPlayerClass,
                            charKey = charKey,
                            ownerLabel = fullOwnerLabel,
                            sortKey = displayCharLabel,
                            coloredLabel = classColor and classColor:WrapTextInColorCode(displayCharLabel) or displayCharLabel,
                            entries = entries,
                        }
                    end
                end
            end
        end
    end

    table.sort(groups, function(a, b)
        if a.isPlayerClass ~= b.isPlayerClass then
            return a.isPlayerClass
        end
        if a.classDisplayName ~= b.classDisplayName then
            return a.classDisplayName < b.classDisplayName
        end
        return a.sortKey < b.sortKey
    end)
    return groups
end

local function BuildLoadoutEntryMenu(parentMenu, entry, playerClassFile, currentSpecID)
    local sameClass = (entry.classFile == playerClassFile)
    local sameSpec = sameClass and (entry.specID == currentSpecID)
    local hasExport = (entry.exportString and entry.exportString ~= "")
    local requiredLabel = FormatRequirementTarget(entry, playerClassFile)

    local entryMenu = parentMenu:CreateButton(entry.displayLabel, function()
        if sameSpec then
            StageLoadoutToCurrent(entry)
        elseif hasExport then
            ShowCopyPopup(entry.exportString, string.format("%s - %s", entry.charName, entry.name))
        else
            ShowError(string.format("Requires %s to stage this loadout.", requiredLabel))
        end
    end)

    entryMenu:CreateTitle(string.format("%s (%s • %d nodes)", entry.name, requiredLabel, #entry.nodes))

    local stageText = sameSpec
        and "Stage into Current Loadout"
        or string.format("Stage into Current (Requires %s)", requiredLabel)
    entryMenu:CreateButton(stageText, function()
        StageLoadoutToCurrent(entry)
    end):SetEnabled(sameSpec)

    local saveText = sameSpec
        and "Save as New Loadout"
        or string.format("Save as New (Requires %s)", requiredLabel)
    entryMenu:CreateButton(saveText, function()
        ImportAsNewLoadout(entry)
    end):SetEnabled(sameSpec and hasExport)

    entryMenu:CreateButton("Copy Export String", function()
        ShowCopyPopup(entry.exportString, string.format("%s - %s", entry.charName, entry.name))
    end):SetEnabled(hasExport)

    entryMenu:CreateDivider()

    entryMenu:CreateButton("|cffff5555Delete Saved Entry|r", function()
        DeleteSavedEntry(entry)
        return MenuResponse.Open
    end)
end

local function PopulateAltDropdownMenu(_, rootDescription)
    local talentsFrame = PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame
    if talentsFrame and talentsFrame.IsInspecting and talentsFrame:IsInspecting() then
        rootDescription:CreateTitle("Unavailable while inspecting")
        return
    end

    local _, _, _, playerClassFile = GetPlayerIdentity()
    local currentSpecID = GetCurrentSpecID()
    local altGroups = CollectAltLoadoutsGroupedByChar()

    rootDescription:CreateTitle("Alt Talent Loadouts")

    if #altGroups == 0 then
        local emptyMsg
        if not state.filterCurrentClass then
            emptyMsg = "No saved alt loadouts found"
        elseif state.filterCurrentSpec then
            emptyMsg = "No saved alt loadouts for this spec"
        else
            emptyMsg = "No saved alt loadouts for this class"
        end
        rootDescription:CreateButton("|cff888888" .. emptyMsg .. "|r"):SetEnabled(false)
    else
        local addedOtherClassDivider = false
        local sawPlayerClass = false

        for _, group in ipairs(altGroups) do
            if group.isPlayerClass then
                sawPlayerClass = true
            elseif sawPlayerClass and not addedOtherClassDivider then
                rootDescription:CreateDivider()
                addedOtherClassDivider = true
            end

            local charMenu = rootDescription:CreateButton(group.coloredLabel)

            for _, entry in ipairs(group.entries) do
                BuildLoadoutEntryMenu(charMenu, entry, playerClassFile, currentSpecID)
            end

            charMenu:CreateDivider()
            charMenu:CreateButton(
                string.format("|cffff5555Remove All for %s|r", group.sortKey),
                function()
                    DeleteCharacterRecord(group.classFile, group.charKey, group.ownerLabel)
                    return MenuResponse.Open
                end
            )
        end
    end

    rootDescription:CreateDivider()

    local specLabel = state.filterCurrentClass
        and "Current Spec Only"
        or "|cff888888Current Spec Only (Requires Current Class)|r"
    local specCheckbox = rootDescription:CreateCheckbox(
        specLabel,
        function() return IsSpecFilterActive() end,
        function()
            if not state.filterCurrentClass then
                return MenuResponse.Open
            end
            state.filterCurrentSpec = not state.filterCurrentSpec
            RebuildDropdown()
            return MenuResponse.Open
        end
    )
    specCheckbox:SetEnabled(state.filterCurrentClass)

    rootDescription:CreateCheckbox(
        "Current Class Only",
        function() return state.filterCurrentClass end,
        function()
            state.filterCurrentClass = not state.filterCurrentClass
            RebuildDropdown()
            return MenuResponse.Open
        end
    )

    rootDescription:CreateButton("Rescan Current Character", function()
        ScanCharacterLoadouts()
        RebuildDropdown()
        return MenuResponse.Open
    end)
end

local function SetupCompanionDropdown()
    local talentsFrame = PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame
    local loadSystem = talentsFrame and talentsFrame.LoadSystem
    if not loadSystem or state.companionDropdown then return end

    local anchorTarget = loadSystem.Dropdown or loadSystem
    local btn = CreateFrame("DropdownButton", nil, talentsFrame, "WowStyle1FilterDropdownTemplate")
    btn:SetText("Alts")
    btn:SetWidth(50)
    btn:SetupMenu(PopulateAltDropdownMenu)
    btn:SetPoint("BOTTOMRIGHT", anchorTarget, "TOPRIGHT", 0, 0)
    state.companionDropdown = btn

    local function UpdateVisibility()
        local inspecting = talentsFrame.IsInspecting and talentsFrame:IsInspecting()
        btn:SetShown(not inspecting)
    end

    if talentsFrame.UpdateInspecting then
        hooksecurefunc(talentsFrame, "UpdateInspecting", UpdateVisibility)
    end
    talentsFrame:HookScript("OnShow", function()
        ScanCharacterLoadouts()
        UpdateVisibility()
    end)
    UpdateVisibility()
end

local function InitPlayerSpellsUI()
    if state.uiInitialized then return end
    state.uiInitialized = true

    SetupImportDialogCheckbox()
    SetupCompanionDropdown()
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