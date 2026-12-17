-- Entirely stolen from Verz
-- https://github.com/Verubato/mini-surrender

local function Surrender()
    if not IsActiveBattlefieldArena() then
        return
    end

    if C_PvP.CanSurrenderArena() then
        print("Successfully surrendered arena.")
        SurrenderArena()
    else
        print("Failed to surrender arena.")
    end
end

local function Init()
    SlashCmdList.CHAT_AFK = function(msg)
        if IsActiveBattlefieldArena() then
            Surrender()
        elseif not InCombatLockdown() then
            C_ChatInfo.SendChatMessage(msg, "AFK")
        end
    end

    SLASH_CSURRENDER1 = "/gg"
    SlashCmdList.CSURRENDER = function()
        Surrender()
    end
end

EventRegistry:RegisterFrameEventAndCallback("PLAYER_LOGIN", Init)
