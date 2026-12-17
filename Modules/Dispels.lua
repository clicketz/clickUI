local COMBATLOG_OBJECT_AFFILIATION_MINE = COMBATLOG_OBJECT_AFFILIATION_MINE
local COMBATLOG_OBJECT_TYPE_GUARDIAN = COMBATLOG_OBJECT_TYPE_GUARDIAN
local COMBATLOG_OBJECT_REACTION_HOSTILE = COMBATLOG_OBJECT_REACTION_HOSTILE
local bit_band = bit.band
local playerGUID, petGUID, defaultIcon, groundingTotemNameLocalized, msgFrame
local GetSpellLink = C_Spell.GetSpellLink

-- Local ignore list for spells you wish to ignore.
-- TODO: Add to a database
local ignore = {
    [370898] = true, -- Permeating Chill
}

local GetSpellInfo = function(spellID)
    if not spellID then
        return nil
    end

    -- Classic flavors still use old GetSpellInfo
    if GetSpellInfo then
        return GetSpellInfo(spellID)
    end

    local spellInfo = C_Spell.GetSpellInfo(spellID)
    if spellInfo then
        return spellInfo.name, nil, spellInfo.iconID, spellInfo.castTime, spellInfo.minRange, spellInfo.maxRange, spellInfo.spellID, spellInfo.originalIconID
    end
end

-- This will show if the player gets attacked into this type
-- e.g. player immunes a cast with ice block
local MISS_TYPE_DEST = {
    ["ABSORB"] = false,
    ["BLOCK"] = false,
    ["DEFLECT"] = true,
    ["DODGE"] = true,
    ["EVADE"] = true,
    ["IMMUNE"] = true,
    ["MISS"] = true,
    ["PARRY"] = true,
    ["REFLECT"] = true,
    ["RESIST"] = true,
}

-- This will show if the player hitting into this type
-- e.g. player attacks into an iced blocked mage
local MISS_TYPE_SOURCE = {
    ["ABSORB"] = false,
    ["BLOCK"] = false,
    ["DEFLECT"] = true,
    ["DODGE"] = true,
    ["EVADE"] = true,
    ["IMMUNE"] = true,
    ["MISS"] = true,
    ["PARRY"] = true,
    ["REFLECT"] = true,
    ["RESIST"] = true,
}

local ACTION_TYPE = {
    ["SPELL_DISPEL"] = "Dispelled",
    ["SPELL_INTERRUPT"] = "Interrupted",
    ["SPELL_STOLEN"] = "Stole",
}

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
        msgFrame:SetInsertMode(SCROLLING_MESSAGE_FRAME_INSERT_MODE_TOP)
    end
end

EventRegistry:RegisterFrameEventAndCallback("UNIT_SPELLCAST_SUCCEEDED", function(unitTarget, castGUID, spellID, castBarID)
    print("UNIT_SPELLCAST_SUCCEEDED", unitTarget, castGUID, spellID, castBarID)
    -- Show purges
    if castGUID == playerGUID then
        local spellName, _, icon = GetSpellInfo(spellID)
        if spellName and icon then
            msgFrame:AddMessage(format("Purged: " .. "|T" .. icon .. ":0|t" .. "%s", GetSpellLink(spellID)))
        end
    end
end)


EventRegistry:RegisterFrameEventAndCallback("PLAYER_LOGIN", function()
    playerGUID = UnitGUID("player")
    -- petGUID = UnitGUID("pet")
    -- defaultIcon = select(3, GetSpellInfo(5024)) -- Chicken Icon
    -- groundingTotemNameLocalized = GetSpellInfo(204336)
    SetupMessageFrame()
end)
