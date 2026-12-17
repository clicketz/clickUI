local format = string.format
local GetTime = GetTime
local issecretvalue = issecretvalue
local issecrettable = issecrettable

local playerGUID, petGUID, defaultIcon, msgFrame

local function IsSecret(val)
    return issecretvalue ~= nil and issecretvalue(val)
end

local function IsSecretTable(tbl)
    return issecrettable ~= nil and issecrettable(tbl)
end

local function IsSpellKnownAnyBook(spellID)
    if not spellID then
        return false
    end
    if C_SpellBook then
        local inPlayerBook = C_SpellBook.IsSpellInSpellBook
            and C_SpellBook.IsSpellInSpellBook(spellID, Enum.SpellBookSpellBank.Player, true)
        local inPetBook = C_SpellBook.IsSpellInSpellBook
            and UnitExists("pet")
            and C_SpellBook.IsSpellInSpellBook(spellID, Enum.SpellBookSpellBank.Pet, true)
        local knownPlayer = C_SpellBook.IsSpellKnown
            and C_SpellBook.IsSpellKnown(spellID, Enum.SpellBookSpellBank.Player)
        return BooleanHandle and false or (inPlayerBook or inPetBook or knownPlayer) and true or false
    end
    return false
end

local ignore = {
    [370898] = true, -- Permeating Chill
}

local function IsIgnored(spellID)
    if not spellID or IsSecret(spellID) then
        return false
    end
    return ignore[spellID] == true
end

-- Priest offensive purge / dispel spells
local PRIEST_PURGE_SPELLS = {
    [528]   = "Dispelled", -- Dispel Magic
    [32375] = "Dispelled", -- Mass Dispel
}

local function GetSpellDisplayParts(spellID)
    if not spellID then
        return nil, nil
    end

    local icon, label
    local okInfo, info = pcall(C_Spell.GetSpellInfo, spellID)
    if okInfo and info then
        if info.iconID and not IsSecret(info.iconID) then
            icon = info.iconID
        end
        if info.name and not IsSecret(info.name) then
            label = info.name
        end
    end

    local okLink, link = pcall(C_Spell.GetSpellLink, spellID)
    if okLink and link and not IsSecret(link) then
        label = link
    end

    return icon, label
end

local function DisplaySpellAlert(prefix, primarySpellID, fallbackSpellID)
    if IsIgnored(primarySpellID) or IsIgnored(fallbackSpellID) then
        return
    end

    local icon, label = GetSpellDisplayParts(primarySpellID)
    local fbIcon, fbLabel = GetSpellDisplayParts(fallbackSpellID)

    icon = icon or fbIcon or defaultIcon
    label = label or fbLabel or "Unknown"

    msgFrame:AddMessage(format("%s: |T%s:0|t %s", prefix, icon, label))
end

local function SetupMessageFrame()
    if not msgFrame then
        msgFrame = CreateFrame("ScrollingMessageFrame", "clickUI_MessageFrame", UIParent)
        msgFrame:SetFontObject("NumberFont_Outline_Large")
        msgFrame:SetSize(500, 500)
        msgFrame:SetPoint("CENTER")
        msgFrame:SetFrameStrata("FULLSCREEN_DIALOG")
        msgFrame:SetTimeVisible(4)
        msgFrame:SetMaxLines(5)
        msgFrame:SetIndentedWordWrap(true)
        msgFrame:SetInsertMode(SCROLLING_MESSAGE_FRAME_INSERT_MODE_TOP or "TOP")
    end
end

local lastOwnCastTime = 0
local lastOwnCastSpellID = nil
local activePurge = nil
local lastSWDTime = 0
local activeLoC = {}
local groundingExpireTime = 0
local lastEnemyCastSpellID = nil
local lastEnemyCastTime = 0

local BASE_WATCHED_UNITS = {
    "player", "target", "focus", "mouseover",
    "party1", "party2", "party3", "party4",
    "arena1", "arena2", "arena3",
}
local auraCache = {}

local function IsTrackedUnit(unit)
    if not unit or IsSecret(unit) then
        return false
    end
    if auraCache[unit] then
        return true
    end
    if unit:match("^nameplate%d+$") then
        auraCache[unit] = {}
        return true
    end
    return false
end

local function RefreshUnitAuraCache(unit)
    if not IsTrackedUnit(unit) then
        return
    end
    auraCache[unit] = wipe(auraCache[unit] or {})
    if not UnitExists(unit) then
        return
    end

    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for i = 1, 40 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
            if not ok or not aura or IsSecretTable(aura) then
                break
            end
            local instanceID = aura.auraInstanceID
            local spellID = aura.spellId
            if instanceID and spellID and not IsSecret(instanceID) and not IsSecret(spellID) then
                auraCache[unit][instanceID] = spellID
            end
        end
    end
end

local function FlushPendingPurgeFallback(captured)
    if activePurge == captured and not captured.shown then
        captured.shown = true
        activePurge = nil
        DisplaySpellAlert(captured.label, nil, captured.spellID)
    end
end

local function HandleOwnCastSucceeded(spellID)
    if not spellID or IsSecret(spellID) then
        return
    end
    local now = GetTime()
    lastOwnCastTime = now
    lastOwnCastSpellID = spellID

    local purgeLabel = PRIEST_PURGE_SPELLS[spellID]
    if purgeLabel and IsSpellKnownAnyBook(spellID) then
        local entry = {
            time = now,
            spellID = spellID,
            label = purgeLabel,
            shown = false,
        }
        activePurge = entry

        -- Show purge alert after a brief window even if enemy aura IDs are secret in combat
        C_Timer.After(0.35, function()
            FlushPendingPurgeFallback(entry)
        end)
    end

    if spellID == 32379 then -- Shadow Word: Death
        lastSWDTime = now
    elseif spellID == 204336 then -- Grounding Totem
        groundingExpireTime = now + 3.0
    end
end

local playerCastFrame = CreateFrame("Frame")
playerCastFrame:SetScript("OnEvent", function(_, _, _, _, spellID)
    HandleOwnCastSucceeded(spellID)
end)

local petCastFrame = CreateFrame("Frame")
petCastFrame:SetScript("OnEvent", function(_, _, _, _, spellID)
    HandleOwnCastSucceeded(spellID)
end)

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")

f:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_LOGIN" then
        playerGUID = UnitGUID("player")
        petGUID = UnitGUID("pet")

        local chickIcon = GetSpellDisplayParts(5024)
        defaultIcon = chickIcon or 134400
        SetupMessageFrame()

        for _, u in ipairs(BASE_WATCHED_UNITS) do
            auraCache[u] = {}
            RefreshUnitAuraCache(u)
        end

        playerCastFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        petCastFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "pet")

        self:RegisterEvent("UNIT_PET")
        self:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
        self:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
        self:RegisterEvent("UNIT_SPELLCAST_START")
        self:RegisterEvent("UNIT_AURA")
        self:RegisterEvent("LOSS_OF_CONTROL_ADDED")
        self:RegisterEvent("LOSS_OF_CONTROL_UPDATE")
        self:RegisterEvent("PLAYER_TOTEM_UPDATE")
        self:RegisterEvent("PLAYER_TARGET_CHANGED")
        self:RegisterEvent("PLAYER_FOCUS_CHANGED")
        self:RegisterEvent("NAME_PLATE_UNIT_ADDED")
        self:RegisterEvent("NAME_PLATE_UNIT_REMOVED")

    elseif event == "UNIT_PET" then
        local unit = ...
        if unit == "player" then
            petGUID = UnitGUID("pet")
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        RefreshUnitAuraCache("target")

    elseif event == "PLAYER_FOCUS_CHANGED" then
        RefreshUnitAuraCache("focus")

    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        RefreshUnitAuraCache(unit)

    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        local unit = ...
        if unit and not IsSecret(unit) then
            auraCache[unit] = nil
        end

    elseif event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        local unit, _, spellID, interruptedBy = ...
        if unit == "player" then
            return
        end

        if event == "UNIT_SPELLCAST_CHANNEL_STOP" then
            if interruptedBy == nil or IsSecret(interruptedBy) then
                return
            end
        end

        local now = GetTime()
        local confirmedMine = false

        if interruptedBy ~= nil and not IsSecret(interruptedBy) then
            if (playerGUID and not IsSecret(playerGUID) and interruptedBy == playerGUID)
            or (petGUID and not IsSecret(petGUID) and interruptedBy == petGUID) then
                confirmedMine = true
            end
        elseif (now - lastOwnCastTime) <= 0.35 then
            confirmedMine = true
        end

        if confirmedMine then
            lastOwnCastTime = 0
            DisplaySpellAlert("Interrupted", spellID, lastOwnCastSpellID)
        end

    elseif event == "UNIT_AURA" then
        local unit, updateInfo = ...
        if not IsTrackedUnit(unit) then
            return
        end

        local cache = auraCache[unit]
        local hasSecretInfo = (not updateInfo) or IsSecretTable(updateInfo)
        local fullUpdate = false

        if not hasSecretInfo then
            local rawFull = updateInfo.isFullUpdate
            if IsSecret(rawFull) then
                hasSecretInfo = true
            else
                fullUpdate = rawFull and true or false
            end
        end

        if hasSecretInfo or fullUpdate then
            RefreshUnitAuraCache(unit)
        else
            local addedAuras = updateInfo.addedAuras
            if addedAuras and not IsSecretTable(addedAuras) then
                for _, aura in ipairs(addedAuras) do
                    if aura and not IsSecretTable(aura) then
                        local instanceID = aura.auraInstanceID
                        local spellID = aura.spellId
                        if instanceID and spellID and not IsSecret(instanceID) and not IsSecret(spellID) then
                            cache[instanceID] = spellID
                        end
                    end
                end
            end

            local removedIDs = updateInfo.removedAuraInstanceIDs
            if removedIDs and not IsSecretTable(removedIDs) then
                for _, instanceID in ipairs(removedIDs) do
                    if instanceID and not IsSecret(instanceID) then
                        local removedSpellID = cache[instanceID]
                        cache[instanceID] = nil

                        if activePurge and not activePurge.shown and ((GetTime() - activePurge.time) <= 0.85) then
                            if unit ~= "player" and not UnitInParty(unit) and removedSpellID then
                                activePurge.shown = true
                                local entry = activePurge
                                activePurge = nil
                                DisplaySpellAlert(entry.label, removedSpellID, entry.spellID)
                                return
                            end
                        end
                    end
                end
            end
        end

        -- If a purge is pending and a non-friendly unit's auras changed within 0.85s, upgrade or trigger immediately
        if activePurge and not activePurge.shown and ((GetTime() - activePurge.time) <= 0.85) then
            if unit ~= "player" and not UnitInParty(unit) then
                activePurge.shown = true
                local entry = activePurge
                activePurge = nil
                DisplaySpellAlert(entry.label, nil, entry.spellID)
            end
        end

    elseif event == "LOSS_OF_CONTROL_ADDED" or event == "LOSS_OF_CONTROL_UPDATE" then
        local now = GetTime()
        local count = C_LossOfControl.GetActiveLossOfControlDataCount()
        if not count or IsSecret(count) then
            return
        end

        local stillActive = {}
        for i = 1, count do
            local data = C_LossOfControl.GetActiveLossOfControlData(i)
            if data and not IsSecretTable(data) and data.spellID and not IsSecret(data.spellID) then
                stillActive[data.spellID] = true
                if not activeLoC[data.spellID] then
                    activeLoC[data.spellID] = {
                        startTime = now,
                        duration = (not IsSecret(data.duration) and data.duration) or 0,
                    }
                end
            end
        end

        for spellID, info in pairs(activeLoC) do
            if not stillActive[spellID] then
                activeLoC[spellID] = nil
                if (now - lastSWDTime) <= 1.6 and info.duration > 1.5 and (now - info.startTime) < (info.duration - 0.5) then
                    lastSWDTime = 0
                    DisplaySpellAlert("Deathed", spellID, 32379)
                end
            end
        end

    elseif event == "UNIT_SPELLCAST_START" then
        local unit, _, spellID = ...
        if unit ~= "player" and not IsSecret(unit) and UnitCanAttack("player", unit) then
            if spellID and not IsSecret(spellID) then
                lastEnemyCastSpellID = spellID
                lastEnemyCastTime = GetTime()
            end
        end

    elseif event == "PLAYER_TOTEM_UPDATE" then
        local now = GetTime()
        if groundingExpireTime > 0 and (groundingExpireTime - now) > 0.4 then
            local slot = ...
            local haveTotem, _, _, duration = GetTotemInfo(slot or 1)
            if not haveTotem or (duration and not IsSecret(duration) and duration == 0) then
                groundingExpireTime = 0
                local groundedSpell = ((now - lastEnemyCastTime) <= 2.5) and lastEnemyCastSpellID or nil
                DisplaySpellAlert("Ground", groundedSpell, 204336)
            end
        end
    end
end)