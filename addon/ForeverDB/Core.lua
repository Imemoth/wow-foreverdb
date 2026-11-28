local addonName, FDB = ...

FDB = FDB or {}
_G[addonName] = FDB

FDB.VERSION = "0.7.3-alpha"
FDB.BUILD_ID = "geo-a-disenchant-correlation-4"
FDB.SCHEMA_VERSION = 11
-- The Companion's public ingestion contract remains schema 9; Geo A records
-- are optional addon-export extensions until a later Companion phase parses them.
FDB.EXPORT_SCHEMA_VERSION = 9
FDB.DEBUG = true

local PREFIX = "|cff7dd3fcForeverDB|r"

function FDB:Debug(...)
    if not self.DEBUG then return end
    print(PREFIX, ...)
end

function FDB:PrintStatus()
    local db = self.DB
    if not db then
        print(PREFIX, "database not initialized")
        return
    end

    local stats = self:GetDatabaseStats()

    print(PREFIX, self.VERSION)
    print("build:", self.BUILD_ID or "unknown", "debug:", self.DEBUG and "on" or "off")
    print("schema:", db.schemaVersion, "sources:", stats.sourceCount)
    print(
        "mob:", stats.byKind.mob or 0,
        "skinning:", stats.byKind.skinning or 0,
        "mining:", stats.byKind.mining or 0,
        "herbalism:", stats.byKind.herbalism or 0,
        "fishing:", stats.byKind.fishing or 0,
        "pools:", stats.byKind.fishing_pool or 0,
        "chest:", stats.byKind.chest or 0,
        "disenchant:", stats.byKind.disenchant or 0
    )
    print("unresolved loot windows:", stats.unresolvedLootWindows)
    print("installation:", db.installationId or "missing")
    if db.installationRecoveryRequired then
        print("installation recovery required: export paused; review /fdb fork confirmation")
    end
    print("export bytes:", type(ForeverDB_Export) == "string" and #ForeverDB_Export or 0)
end

function FDB:PrintLastObservation()
    local last = self.DB and self.DB.lastObservation
    if not last then
        print(PREFIX, "no observation recorded yet")
        return
    end

    print(
        PREFIX,
        "last:",
        last.kind or "?",
        last.sourceType or "?",
        last.sourceId or "?",
        last.sourceName or ""
    )
    print(
        "items:", last.itemKinds or 0,
        "quest items:", last.questItemKinds or 0,
        "quantity:", last.totalQuantity or 0,
        "level:", (last.sourceLevel and last.sourceLevel > 0) and last.sourceLevel or "?"
    )
end

local function registerSlashCommands()
    SLASH_FOREVERDB1 = "/fdb"
    SlashCmdList.FOREVERDB = function(message)
        local rawCommand =
            (message or ""):match("^%s*(.-)%s*$")
        local command =
            rawCommand:lower()

        if command == "" or command == "status" then
            FDB:PrintStatus()
        elseif command == "last" then
            FDB:PrintLastObservation()
        elseif command == "export" then
            FDB:BuildExportSnapshot()
            print(PREFIX, "export snapshot rebuilt:", #ForeverDB_Export, "bytes")
        elseif command == "geodiag" then
            FDB:PrintGeographyDiagnostics()
        elseif command == "fork" then
            if not FDB:ShowInstallationForkConfirmation() then
                print(PREFIX, "installation fork confirmation is unavailable")
            end
        elseif command:match("^item%s+") then
            local argument = command:match("^item%s+(.+)$")
            local itemId = tonumber(argument or "")
            if not itemId and argument then
                itemId = tonumber(argument:match("item:(%d+)"))
            end

            if itemId then
                FDB:PrintItemSources(itemId, 20)
            else
                print(PREFIX, "usage: /fdb item <itemID or item link>")
            end
        elseif command == "guildapi"
            or command == "guild" then
            FDB:RunGuildApiProbe()
        elseif command == "guildbook refresh" then
            FDB:RefreshGuildbook("manual-command")
            print(PREFIX, "guildbook refresh requested")
        elseif command == "guildbook" then
            print(PREFIX, "usage: /fdb guildbook refresh")
        elseif command == "questapi"
            or command == "quests" then
            FDB:RunQuestApiProbe()
        elseif command == "quest mobs debug" then
            FDB:QuestDeathDebug()
        elseif command:match("^quest%s+mobs%s+") then
            FDB:PrintQuestMobs(command:match("^quest%s+mobs%s+(%d+)$"))
        elseif command == "quest debug" then
            FDB:QuestDebug()
        elseif command == "quest"
            or command:match("^quest%s+") then
            FDB:PrintTrackedQuest(rawCommand:match("^%S+%s*(.-)$"))
        elseif command == "recipe"
            or command == "guildrecipe"
            or command == "gr" then
            FDB:PrintGuildRecipeHelp()
        elseif command:match("^recipe%s+")
            or command:match("^guildrecipe%s+")
            or command:match("^gr%s+") then
            local argument =
                rawCommand:match("^%S+%s+(.+)$")

            FDB:RunGuildRecipeCommand(
                argument
            )
        elseif command == "debug status" then
            print(PREFIX, "debug:", FDB.DEBUG and "on" or "off")
        elseif command == "debug on" then
            FDB.DEBUG = true
            print(PREFIX, "debug:", "on")
        elseif command == "debug off" then
            FDB.DEBUG = false
            print(PREFIX, "debug:", "off")
        elseif command == "debug" then
            FDB.DEBUG = not FDB.DEBUG
            print(PREFIX, "debug:", FDB.DEBUG and "on" or "off")
        elseif command == "session" or command:match("^session%s+") then
            local sessionArgs = rawCommand:match("^%S+%s*(.-)$") or ""
            FDB:HandleSessionCommand(sessionArgs)
        else
            print(PREFIX, "commands: /fdb status, /fdb last, /fdb geodiag, /fdb export, /fdb fork, /fdb item <id/link>, /fdb guild, /fdb guildbook refresh, /fdb questapi, /fdb quest [id|status|debug], /fdb recipe <profession>, /fdb recipe <member> <profession>, /fdb session [pause|resume|reset|hud|lock|timeout <min>|idle <min>], /fdb debug [status|on|off]")
        end
    end
end

function FDB:ShowInstallationForkConfirmation()
    if not self.ShowLocalConfirmation then return false end
    return self:ShowLocalConfirmation(
        "Start a fresh ForeverDB installation? Existing local observation history will be archived on this character and will not be re-uploaded. Guildbook data will be cleared from the active installation.",
        "Start fresh", "Cancel",
        function()
            local ok = FDB:ForkInstallation()
            if ok then print(PREFIX, "started a fresh installation; previous history is archived locally") end
        end,
        function() end)
end

local frame = CreateFrame("Frame")
FDB.EventFrame = frame

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")

frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        if loadedAddon ~= addonName then return end

        FDB:InitializeDatabase()
        FDB:InitializeSessionTracker()
        FDB:InitializeSessionUI()
        FDB:InitializeGuildApiProbe()
        FDB:InitializeQuestApiProbe()
        FDB:InitializeQuestKillTracker()
        FDB:InitializeQuestTracker()
        FDB:InitializeGuildbookTracker()
        FDB:InitializeGatheringTracker()
        FDB:InitializeSkinningTracker()
        FDB:InitializeFishingPoolTracker()
        FDB:InitializeDisenchantTracker()
        FDB:InitializeLootTracker()
        FDB:InitializeTooltip()
        registerSlashCommands()
        FDB:BuildExportSnapshot()

        FDB:Debug("loaded", FDB.VERSION, "schema", FDB.SCHEMA_VERSION)
    elseif event == "PLAYER_LOGIN" then
        FDB:EnsureInstallationId()
        FDB:SessionPlayerReady()
        if FDB.SyncSessionHUDForActiveCharacter then
            FDB:SyncSessionHUDForActiveCharacter()
        end

        if C_Map and C_Map.GetBestMapForUnit then
            local mapId =
                C_Map.GetBestMapForUnit("player")

            if mapId and FDB.CaptureMapMetadata then
                FDB:CaptureMapMetadata(mapId)
            end
        end

        FDB:BuildExportSnapshot()
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- SessionPlayerReady() may not have succeeded yet at PLAYER_LOGIN
        -- (the player GUID can be briefly unavailable during a slow
        -- character-select handoff); SessionTracker.lua's own fallback
        -- listener retries it here. Both calls are idempotent/safe to
        -- repeat on every subsequent PLAYER_ENTERING_WORLD (zone change,
        -- reload): SessionPlayerReady() no-ops once a session is active,
        -- and this only re-applies already-persisted HUD settings.
        FDB:SessionPlayerReady()
        if FDB.SyncSessionHUDForActiveCharacter then
            FDB:SyncSessionHUDForActiveCharacter()
        end
    elseif event == "PLAYER_LOGOUT" then
        FDB:SessionBeforeLogout()
        FDB:PrepareForSave()
    end
end)
