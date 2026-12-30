-- Run from the repository root: lua tests/collector_smoke.lua (or texlua).
-- Simulated WoW APIs; this is NOT live collector/persistence acceptance.
local consolePrint = print
local passed = 0
local unpackValues = table.unpack or unpack

local function equal(actual, expected)
    assert(actual == expected, tostring(actual) .. " ~= " .. tostring(expected))
end

local function contains(text, fragment)
    assert(text:find(fragment, 1, true), "missing: " .. fragment .. " in " .. text)
end

local function setup(api)
    local state = {
        now = 100,
        frames = {},
        messages = {},
        slots = {},
        containerItemId = 9001,
        hooks = {},
        cursorSpellId = 13262,
        cursorType = "spell",
        spellCanTargetItem = false,
        mapId = 42,
        parentMapId = 1,
        zoneName = "Test Zone",
        mapName = "Test Zone",
        sourceName = "Test Herb Node",
        itemInfoAvailable = true,
        itemInfoName = "Test Input",
        itemInfoRequests = {},
        tooltipCallbacks = {},
    }
    local FDB = {}
    print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        state.messages[#state.messages + 1] = table.concat(parts, " ")
    end
    GetTime = function() return state.now end
    GetServerTime = function() return 1000 + state.now end
    GetTimePreciseSec, debugprofilestop = nil, nil
    SlashCmdList = {}
    ForeverDB_Saved = { installationId = "offline-fixture", sources = {} }
    ForeverDB_Export = nil
    ForeverDB_ForkArchive = {}
    CreateFrame = function()
        local frame = { events = {}, scripts = {} }
        function frame:RegisterEvent(event) self.events[event] = true end
        function frame:SetScript(scriptType, handler)
            self.scripts[scriptType] = handler
            if scriptType == "OnEvent" then self.handler = handler end
        end
        state.frames[#state.frames + 1] = frame
        return frame
    end
    function state:event(event, ...)
        for _, frame in ipairs(self.frames) do
            if frame.events[event] then frame.handler(frame, event, ...) end
        end
    end
    function state:update(elapsed)
        self.now = self.now + elapsed
        for _, frame in ipairs(self.frames) do
            local handler = frame.scripts.OnUpdate
            if handler then handler(frame, elapsed) end
        end
    end
    strsplit = function(separator, value)
        local parts = {}
        for part in (value .. separator):gmatch("(.-)" .. separator) do
            parts[#parts + 1] = part
        end
        return unpackValues(parts)
    end
    UnitGUID = function(unit)
        return (unit == "npc" or unit == "target") and state.guid or nil
    end
    UnitName = function() return state.sourceName end
    UnitNameFromGUID = function() return state.sourceName end
    GetZoneText = function() return state.zoneName end
    GetSubZoneText = function() return "Test Subzone" end
    C_Map = {
        GetBestMapForUnit = function() return state.mapId end,
        GetMapInfo = function(mapId)
            if mapId == state.mapId then
                return { mapID = mapId, name = state.mapName, mapType = 3, parentMapID = state.parentMapId }
            end
            if mapId == state.parentMapId then
                return { mapID = mapId, name = "Fixture Continent", mapType = 2, parentMapID = 0 }
            end
            return nil
        end,
        GetPlayerMapPosition = function() return { x = 0.421, y = 0.337 } end,
    }
    C_Spell = { GetSpellName = function(spellId)
        return spellId == 7620 and "Fishing" or "Localized gathering spell"
    end }
    GetCursorInfo = function()
        return state.cursorType, nil, nil, state.cursorSpellId
    end
    GetItemInfoInstant = function(item)
        return tonumber(item) or tonumber(type(item) == "string" and item:match("item:(%d+)"))
    end
    local function mockItemId(item)
        return tonumber(item)
            or tonumber(type(item) == "string" and item:match("item:(%d+)"))
    end
    local function mockItemInfo(item)
        if not state.itemInfoAvailable then return nil end
        local itemId = mockItemId(item)
        return state.itemInfoName, itemId and ("item:" .. itemId) or nil
    end
    C_Item = {
        GetItemInfoInstant = function(item)
            if item == "Test Input" then return 9001 end
            return GetItemInfoInstant(item)
        end,
        GetItemInfo = function(item) return mockItemInfo(item) end,
        GetItemNameByID = function(itemId)
            if not state.itemInfoAvailable or tonumber(itemId) ~= mockItemId(itemId) then
                return nil
            end
            return state.itemInfoName
        end,
        RequestLoadItemDataByID = function(itemId)
            itemId = tonumber(itemId)
            state.itemInfoRequests[itemId] = (state.itemInfoRequests[itemId] or 0) + 1
        end,
    }
    SpellTargetItem = function() end
    state.originalSpellTargetItem = SpellTargetItem
    SpellCanTargetItem = function()
        return state.spellCanTargetItem
    end
    SpellCanTargetItemID = function()
        return false
    end
    GetItemInfo = function(item) return mockItemInfo(item) end
    local container = {
        UseContainerItem = function() end,
        GetContainerItemLink = function() return "item:" .. state.containerItemId end,
    }
    state.originalContainerUseItem = container.UseContainerItem
    C_Container, UseContainerItem, GetContainerItemLink = nil, nil, nil
    if api == "legacy" then
        UseContainerItem = container.UseContainerItem
        GetContainerItemLink = container.GetContainerItemLink
    elseif api ~= "missing" then
        C_Container = container
    end
    hooksecurefunc = function(owner, name, callback)
        local hookName = type(owner) == "string" and owner or name
        local hookCallback = type(owner) == "string" and name or callback
        if hookName == "UseContainerItem" then
            state.hooks.use = hookCallback
        elseif hookName == "SpellTargetItem" then
            state.hooks.spellTarget = hookCallback
        end
    end
    GetNumLootItems = function() return #state.slots end
    GetLootSourceInfo = function(slot)
        if state.lootSources then
            local source = state.lootSources[slot]
            if source then return source, 1 end
        end
        if state.afterLootSourceRead then
            local callback = state.afterLootSourceRead
            state.afterLootSourceRead = nil
            callback()
        end
        return state.guid, 1
    end
    GetLootSlotLink = function(slot) return "item:" .. state.slots[slot].id end
    GetLootSlotInfo = function(slot)
        local item = state.slots[slot]
        return nil, item.name or "Test Output", item.qty, nil, nil, nil, false, nil
    end
    for _, file in ipairs({ "Core", "Database", "Exporter", "GeoDiagnostics", "LocationTracker",
        "GatheringTracker", "SkinningTracker", "FishingPoolTracker", "DisenchantTracker", "LootTracker", "Tooltip" }) do
        assert(loadfile("addon/ForeverDB/" .. file .. ".lua"))("ForeverDB", FDB)
    end
    FDB:InitializeDatabase()
    FDB:InitializeGatheringTracker()
    FDB:InitializeSkinningTracker()
    FDB:InitializeFishingPoolTracker()
    FDB:InitializeDisenchantTracker()
    FDB:InitializeLootTracker()
    TooltipDataProcessor = {
        AddTooltipPostCall = function(tooltipType, callback)
            state.tooltipCallbacks[tooltipType] = callback
        end,
    }
    Enum = { TooltipDataType = { Unit = "unit", Item = "item" } }
    IsAltKeyDown = function() return false end
    FDB:InitializeTooltip()
    function state:startDisenchant()
        self:event("CURSOR_CHANGED")
        assert(self.hooks.use, "container hook absent")(0, 1)
    end
    return FDB, state
end

local function test(name, run)
    local ok, err = pcall(run)
    print = consolePrint
    if not ok then error(name .. ": " .. tostring(err)) end
    passed = passed + 1
    consolePrint("PASS (simulated): " .. name)
end

test("addon source never mutates Blizzard StaticPopup globals", function()
    local toc = assert(io.open("addon/ForeverDB/ForeverDB.toc", "r"))
    local tocText = toc:read("*a")
    toc:close()

    local scannedFiles = 0
    for line in tocText:gmatch("[^\r\n]+") do
        local luaFile = line:match("^%s*([^#].-%.lua)%s*$")
        if luaFile then
            local handle = assert(io.open("addon/ForeverDB/" .. luaFile, "r"))
            local source = handle:read("*a")
            handle:close()
            scannedFiles = scannedFiles + 1
            for _, identifier in ipairs({ "StaticPopupDialogs", "StaticPopup_Show", "StaticPopup_Hide" }) do
                assert(not source:find(identifier, 1, true), luaFile .. " references " .. identifier)
            end
        end
    end
    assert(scannedFiles > 0, "no addon Lua files were read from the toc")
end)

test("herbalism identity, item aggregation, status/last and export", function()
    local f, s = setup()
    s.guid = "GameObject-0-0-0-0-1618-0001"
    s.slots = { { id = 2447, qty = 2 }, { id = 2447, qty = 1 }, { id = 765, qty = 1 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s:event("LOOT_READY")
    s:event("LOOT_READY") -- same open window must not count twice
    local b = f.DB.sources["gameobject:1618"].buckets.herbalism
    equal(b.observations, 1)
    equal(b.items["2447"].drops, 1)
    equal(b.items["2447"].quantity, 3)
    equal(b.items["765"].quantity, 1)
    equal(f.DB.lastObservation.itemKinds, 2)
    equal(f.DB.lastObservation.totalQuantity, 4)
    equal(f.DB.lastObservation.location.x, 42)
    equal(f.DB.lastObservation.location.y, 33.5)
    local interactionZone = f.DB.geographicStats.interactionZone
        .zones["42|Test Zone"].sources["gameobject:1618"].buckets.herbalism
    equal(interactionZone.observations, 1)
    equal(interactionZone.items["2447"].drops, 1)
    equal(interactionZone.items["2447"].quantity, 3)
    equal(interactionZone.items["765"].drops, 1)
    equal(interactionZone.locations, nil)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1618"], nil)
    equal(f.DB.snapshotRevision, 2)
    equal(f.PendingGathering, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
    f:PrintStatus(); f:PrintLastObservation()
    contains(table.concat(s.messages, "\n"), "geo-a-tooltip-taint-hotfix-2")
    contains(table.concat(s.messages, "\n"), "herbalism: 1")
    contains(table.concat(s.messages, "\n"), "last: herbalism gameobject 1618")
    contains(ForeverDB_Export, "B|gameobject|1618|0|herbalism|1")
    contains(ForeverDB_Export, "I|gameobject|1618|0|herbalism|2447|Test Output|1|3|0|")
    contains(ForeverDB_Export, "Q|1|2")
    contains(ForeverDB_Export, "Z|interaction_zone|42|Test Zone|gameobject|1618|0|herbalism|1|loot_event")
    contains(ForeverDB_Export, "Y|interaction_zone|42|Test Zone|gameobject|1618|0|herbalism|2447|Test Output|1|3|0|")
    local x, y = ForeverDB_Export:match(
        "L|gameobject|1618|0|herbalism|42|Test Zone|Test Subzone|([^|]+)|([^|]+)|1")
    equal(tonumber(x), 42)
    equal(tonumber(y), 33.5)
    -- Reopening the same physical GameObject instance must not create
    -- another observation or duplicate already-seen outputs.
    s:event("LOOT_CLOSED")
    s.slots = { { id = 765, qty = 1 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast2", 2366)
    s:event("LOOT_READY")
    equal(b.observations, 1)
    equal(b.items["2447"].drops, 1)
    equal(b.items["2447"].quantity, 3)
    equal(b.items["765"].drops, 1)
    equal(b.items["765"].quantity, 1)
    contains(
        table.concat(s.messages, "\n"),
        "duplicate gathering source skipped GameObject-0-0-0-0-1618-0001"
    )

    -- A different physical node with the same GameObject type ID must still
    -- count as a fresh observation.
    s:event("LOOT_CLOSED")
    s.guid = "GameObject-0-0-0-0-1618-0002"
    s.slots = { { id = 2447, qty = 2 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast3", 2366)
    s:event("LOOT_READY")
    equal(b.observations, 2)
    equal(b.items["2447"].drops, 2)
    equal(b.items["2447"].quantity, 5)
end)

test("same-second observations advance the persisted snapshot revision", function()
    local f = setup()
    local before = f.DB.snapshotRevision
    equal(f.DB.updatedAt, 1100)

    f:RecordObservation("mob", "creature", 123, "Test Creature", {
        [501] = { name = "Test Item", quantity = 1 },
    }, 10, nil)
    equal(f.DB.updatedAt, 1100)
    equal(f.DB.snapshotRevision, before + 1)

    f:RecordObservation("mob", "creature", 123, "Test Creature", {
        [501] = { name = "Test Item", quantity = 1 },
    }, 10, nil)
    equal(f.DB.updatedAt, 1100)
    equal(f.DB.snapshotRevision, before + 2)
    contains(ForeverDB_Export, "Q|1|3")
end)

test("saving unchanged SavedVariables does not advance the snapshot revision", function()
    local f = setup()
    f:BuildExportSnapshot()
    local beforeRevision = f.DB.snapshotRevision
    local beforeUpdatedAt = f.DB.updatedAt
    local beforeExport = ForeverDB_Export

    f:PrepareForSave()

    equal(f.DB.snapshotRevision, beforeRevision)
    equal(f.DB.updatedAt, beforeUpdatedAt)
    equal(ForeverDB_Export, beforeExport)

    f:RecordObservation("mob", "creature", 123, "Test Creature", {
        [501] = { name = "Test Item", quantity = 1 },
    }, 10, nil)
    local changedRevision = f.DB.snapshotRevision
    f:PrepareForSave()
    equal(f.DB.snapshotRevision, changedRevision)
end)

test("legacy observations are not retroactively copied into geographic counters", function()
    local f = setup()
    ForeverDB_Saved = {
        schemaVersion = 9,
        installationId = "legacy-installation",
        updatedAt = 900,
        sources = {
            ["creature:987:12"] = {
                sourceType = "creature",
                sourceId = 987,
                sourceLevel = 12,
                name = "Historical Creature",
                buckets = {
                    mob = {
                        observations = 17,
                        items = {
                            ["654"] = {
                                itemId = 654,
                                name = "Historical Item",
                                drops = 4,
                                quantity = 6,
                                questDrops = 0,
                                questIds = {},
                            },
                        },
                    },
                },
            },
        },
    }

    f:InitializeDatabase()
    f:BuildExportSnapshot()
    equal(f.DB.sources["creature:987:12"].buckets.mob.observations, 17)
    equal(next(f.DB.geographicStats.unknown.sources), nil)
    equal(f.DB.snapshotRevision, 1)
    equal(ForeverDB_Export:find("Z|unknown|creature|987|12|mob", 1, true), nil)
end)

test("fork archives history locally and starts a new installation with zero counters", function()
    local f = setup()
    f:RecordObservation("mob", "creature", 987, "Historical Creature", {
        [654] = { name = "Historical Item", quantity = 2 },
    }, 12, nil)
    f.DB.guildbookCapture = { captureId = "local-guildbook-marker", capturedAt = 1001 }
    f.DB.guilds = { legacy = { name = "Local Guild" } }
    local oldId = f.DB.installationId
    local oldSources = f.DB.sources

    local ok, newId = f:ForkInstallation()
    equal(ok, true)
    assert(newId and newId ~= oldId, "fork must create a new installation identity")
    equal(ForeverDB_ForkArchive[oldId].snapshot.sources, oldSources)
    equal(ForeverDB_ForkArchive[oldId].snapshot.sources["creature:987:12"].buckets.mob.observations, 1)
    equal(f.DB.installationId, newId)
    equal(next(f.DB.sources), nil)
    equal(next(f.DB.geographicStats.unknown.sources), nil)
    equal(f.DB.snapshotRevision, 1)
    equal(f.DB.guildbookCapture, nil)
    equal(next(f.DB.guilds), nil)
    equal(ForeverDB_Export:find("Historical Creature", 1, true), nil)
    equal(ForeverDB_Export:find("Local Guild", 1, true), nil)
end)

test("installation fork requires the explicit slash-command confirmation", function()
    local previousDialogs = StaticPopupDialogs
    local previousShow = StaticPopup_Show
    local dialogSentinel = { untouched = true }
    StaticPopupDialogs = dialogSentinel
    local showCalls = 0
    StaticPopup_Show = function() showCalls = showCalls + 1 end
    local f, s = setup()
    f:RecordObservation("mob", "creature", 987, "Historical Creature", {
        [654] = { name = "Historical Item", quantity = 2 },
    }, 12, nil)
    local oldId = f.DB.installationId
    local capturedConfirmation
    f.ShowLocalConfirmation = function(_, message, acceptLabel, cancelLabel, onAccept, onCancel)
        capturedConfirmation = { message = message, acceptLabel = acceptLabel, cancelLabel = cancelLabel,
            onAccept = onAccept, onCancel = onCancel }
    end
    for _, name in ipairs({
        "InitializeDatabase", "InitializeSessionTracker", "InitializeSessionUI",
        "InitializeGuildApiProbe", "InitializeQuestApiProbe", "InitializeQuestKillTracker",
        "InitializeQuestTracker", "InitializeGuildbookTracker", "InitializeGatheringTracker",
        "InitializeSkinningTracker", "InitializeFishingPoolTracker", "InitializeDisenchantTracker",
        "InitializeLootTracker", "InitializeTooltip",
    }) do f[name] = function() end end
    s:event("ADDON_LOADED", "ForeverDB")
    local revisionBeforeDiagnostics = f.DB.snapshotRevision
    local exportBeforeDiagnostics = ForeverDB_Export
    SlashCmdList.FOREVERDB("geodiag")
    contains(table.concat(s.messages, "\n"), "local geography diagnostics (read-only; no reset or sync)")
    equal(f.DB.snapshotRevision, revisionBeforeDiagnostics)
    equal(ForeverDB_Export, exportBeforeDiagnostics)
    SlashCmdList.FOREVERDB("fork")
    assert(capturedConfirmation, "fork must use the local confirmation UI")
    contains(capturedConfirmation.message, "fresh ForeverDB installation")
    equal(capturedConfirmation.acceptLabel, "Start fresh")
    equal(capturedConfirmation.cancelLabel, "Cancel")
    equal(f.DB.installationId, oldId)
    equal(ForeverDB_ForkArchive[oldId], nil)
    equal(showCalls, 0)
    equal(StaticPopupDialogs, dialogSentinel)
    capturedConfirmation.onCancel()
    equal(f.DB.installationId, oldId)
    equal(ForeverDB_ForkArchive[oldId], nil)
    SlashCmdList.FOREVERDB("fork")
    capturedConfirmation.onAccept()
    assert(f.DB.installationId ~= oldId, "accepting confirmation starts a fresh identity")
    equal(ForeverDB_ForkArchive[oldId].snapshot.installationId, oldId)
    StaticPopupDialogs = previousDialogs
    StaticPopup_Show = previousShow
end)

test("restored counters without their installation ID are held until an empty fork", function()
    local f = setup()
    ForeverDB_Saved = {
        schemaVersion = 9,
        updatedAt = 900,
        sources = {
            ["creature:111:8"] = {
                sourceType = "creature", sourceId = 111, sourceLevel = 8,
                name = "Restored mob", buckets = { mob = { observations = 8, items = {} } },
            },
        },
    }
    f:InitializeDatabase()
    equal(f.DB.installationRecoveryRequired, true)
    equal(f.DB.installationId, nil)
    equal(f:BuildExportSnapshot(), "")
    equal(f.DB.sources["creature:111:8"].buckets.mob.observations, 8)
    local ok, newId = f:ForkInstallation()
    equal(ok, true)
    assert(newId and newId ~= "", "confirmed fork creates a new identity")
    assert(next(ForeverDB_ForkArchive) ~= nil, "restored counters are retained in the local fork archive")
    equal(next(f.DB.sources), nil)
end)

test("synthetic observations without eligible interaction-zone evidence remain Unknown", function()
    local f = setup()
    local cases = {
        { "mob", "creature", 11, 4 },
        { "skinning", "creature", 12, 5 },
        { "herbalism", "gameobject", 13, 0 },
        { "mining", "gameobject", 14, 0 },
        { "fishing", "gameobject", 15, 0 },
    }
    for _, case in ipairs(cases) do
        f:RecordObservation(case[1], case[2], case[3], "Synthetic source", {
            [700] = { name = "Synthetic item", quantity = 2 },
        }, case[4], nil)
        local key = f:SourceKey(case[2], case[3], case[4])
        local bucket = f.DB.geographicStats.unknown.sources[key].buckets[case[1]]
        equal(f.DB.sources[key].buckets[case[1]].observations, 1)
        equal(bucket.observations, 1)
        equal(bucket.items["700"].quantity, 2)
        equal(bucket.locations, nil)
        contains(ForeverDB_Export, "Z|unknown|" .. case[2] .. "|" .. case[3])
    end
end)

local function beginFishingCatch(state, castGuid)
    state.guid = nil
    state.sourceName = "Fishing Bobber"
    state:event("UNIT_SPELLCAST_CHANNEL_START", "player", castGuid, 7620)
    state:event("UNIT_SPELLCAST_CHANNEL_START", "player", castGuid, 7620) -- duplicate callback
    state.now = state.now + 2
    state:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", castGuid, 7620)
    state:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", castGuid, 7620) -- duplicate callback
    state.lootSources = { "GameObject-0-0-0-0-999-0001" }
    state.slots = { { id = 159, qty = 1, name = "Old Skull" } }
end

test("completed ordinary fishing channel correlates one bobber catch to zone only", function()
    local f, s = setup()
    s.mapId = 1420
    s.zoneName = "Tirisfal Glades"
    s.mapName = "Tirisfal Glades"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-000001")
    s:event("LOOT_OPENED")
    s:event("LOOT_READY")
    s:event("LOOT_READY")

    local global = f.DB.sources["fishing:1420"].buckets.fishing
    local zone = f.DB.geographicStats.correlatedInteractionZone.zones["1420|Tirisfal Glades"]
    local bucket = zone.sources["fishing:1420"].buckets.fishing
    equal(global.observations, 1)
    equal(global.items["159"].quantity, 1)
    equal(bucket.observations, 1)
    equal(bucket.items["159"].quantity, 1)
    equal(bucket.locations, nil)
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"], nil)
    contains(ForeverDB_Export,
        "Z|correlated_interaction_zone|1420|Tirisfal Glades|fishing|1420|0|fishing|1|cast_loot_correlation")
    equal(f.PendingFishingCorrelation, nil)
end)

test("fishing correlation accepts LOOT_READY before LOOT_OPENED exactly once", function()
    local f, s = setup()
    s.mapId = 1458; s.zoneName = "Undercity"; s.mapName = "Undercity"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0014")
    s:event("LOOT_READY")
    equal(f.DB.sources["fishing:1458"], nil) -- briefly defer ambiguous ordering
    s.now = s.now + 4.9 -- late OPENED is accepted if both real event times stay in bound
    s:event("LOOT_OPENED")
    s:event("LOOT_READY") -- duplicate callback must not double count
    s:event("LOOT_OPENED") -- nor may a duplicate open refresh the timestamp

    equal(f.DB.sources["fishing:1458"].buckets.fishing.observations, 1)
    local zone = f.DB.geographicStats.correlatedInteractionZone.zones["1458|Undercity"]
    equal(zone.sources["fishing:1458"].buckets.fishing.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["fishing:1458"], nil)
end)

test("missing LOOT_OPENED falls back to one Unknown observation after a bounded wait", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0015")
    s:event("LOOT_READY")
    equal(f.DB.sources["fishing:1420"], nil)
    s:update(3)
    s:event("LOOT_READY") -- duplicate must not restart the original deadline
    s:update(2.1)
    s:event("LOOT_READY") -- late duplicate still cannot double count
    equal(f.DB.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("LOOT_CLOSED flushes missing LOOT_OPENED without manufacturing its timestamp", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0016")
    s:event("LOOT_READY")
    s:event("LOOT_CLOSED")
    equal(f.DB.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("missing LOOT_READY never fabricates a fishing observation", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0017")
    s:event("LOOT_OPENED")
    s:event("LOOT_CLOSED")
    equal(next(f.DB.sources), nil)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("reversed fishing loot event order still expires outside the five-second bound", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0018")
    s.now = s.now + 5.1
    s:event("LOOT_READY")
    s:event("LOOT_OPENED")
    equal(f.DB.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("unrelated wand casts do not flood fishing diagnostics", function()
    local f, s = setup()
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-0-wand", 5019)
    s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-wand", 5019)
    s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Cast-0-wand", 5019)
    local output = table.concat(s.messages, "\n")
    assert(not output:find("fishing attribution:", 1, true),
        "unrelated player spells must not emit fishing diagnostics")
    equal(f.PendingFishingCorrelation, nil)
end)

test("legacy fishing channel tuple without a CastGUID correlates only its unique operation", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.sourceName = "Fishing Bobber"
    s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Fishing", nil, nil, 7620)
    s.now = s.now + 2
    s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Fishing", nil, nil, 7620)
    s.lootSources = { "GameObject-0-0-0-0-999-0002" }
    s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
    s:event("LOOT_OPENED"); s:event("LOOT_READY")
    local bucket = f.DB.geographicStats.correlatedInteractionZone.zones["1420|Tirisfal Glades"]
        .sources["fishing:1420"].buckets.fishing
    equal(bucket.observations, 1)
    equal(bucket.locations, nil)
end)

test("fishing rejection diagnostics identify missing channel evidence without identifiers", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.sourceName = "Fishing Bobber"
    -- Model a successful cast callback followed by bobber loot, with no
    -- channel-start/stop callbacks delivered by the client.
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Fishing", nil, nil, 7620)
    s.lootSources = { "GameObject-0-0-0-0-999-0011" }
    s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
    s:event("LOOT_OPENED"); s:event("LOOT_READY")

    equal(f.DB.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
    local output = table.concat(s.messages, "\n")
    contains(output, "fishing attribution: UNIT_SPELLCAST_SUCCEEDED recognized")
    contains(output, "fishing attribution: no completed fishing channel before loot")
    assert(not output:find("GameObject%-0%-0%-0%-0%-999%-0011"),
        "fishing diagnostics must not print source GUIDs")
    assert(not output:find("0%.421") and not output:find("0%.337"),
        "fishing diagnostics must not print coordinates")
end)

test("fishing rejection diagnostics report channel start without a matching stop", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.sourceName = "Fishing Bobber"
    s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-1-2-3-7620-0012", 7620)
    s.lootSources = { "GameObject-0-0-0-0-999-0012" }
    s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
    s:event("LOOT_OPENED"); s:event("LOOT_READY")
    equal(f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing.observations, 1)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
    local output = table.concat(s.messages, "\n")
    contains(output, "fishing attribution: channel start accepted")
    contains(output, "fishing attribution: pending operation is not a completed channel")
    assert(not output:find("Cast%-0%-1%-2%-3%-7620%-0012"),
        "fishing diagnostics must not print cast GUIDs")
    assert(not output:find("GameObject%-0%-0%-0%-0%-999%-0012"),
        "fishing diagnostics must not print source GUIDs")
end)

test("fishing source parse early return reports the missing loot source", function()
    local f, s = setup()
    s.mapId = 1458; s.zoneName = "Undercity"; s.mapName = "Undercity"
    beginFishingCatch(s, "Cast-0-1-2-3-7620-0013")
    s.lootSources = { "unrecognized-source-token" }
    s.guid = nil
    s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
    s:event("LOOT_OPENED"); s:event("LOOT_READY")
    local output = table.concat(s.messages, "\n")
    contains(output, "fishing attribution: loot source could not be parsed before the fishing correlation check")
    assert(not output:find("Cast%-0%-1%-2%-3%-7620%-0013"),
        "fishing diagnostics must not print cast GUIDs")
    assert(not output:find("unrecognized%-source%-token"),
        "fishing diagnostics must not print loot source data")
    equal(f.PendingFishingCorrelation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    equal(next(f.DB.sources), nil)
end)

test("status reports a distinguishable diagnostic build and debug state", function()
    local f, s = setup()
    f:PrintStatus()
    local output = table.concat(s.messages, "\n")
    contains(output, "build: geo-a-tooltip-taint-hotfix-2 debug: on")
    contains(output, "schema: 11")
    contains(output, "0.7.3-alpha")
end)

test("zero-drop fishing retains one Unknown observation with no invented items", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.guid = "GameObject-0-0-0-0-999-0003"
    s.sourceName = "Fishing Bobber"
    s.slots = {}
    s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-1-2-3-7620-000004", 7620)
    s.now = s.now + 2
    s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Cast-0-1-2-3-7620-000004", 7620)
    s:event("LOOT_OPENED"); s:event("LOOT_READY")
    local global = f.DB.sources["fishing:1420"].buckets.fishing
    local unknown = f.DB.geographicStats.unknown.sources["fishing:1420"].buckets.fishing
    equal(global.observations, 1)
    equal(next(global.items), nil)
    equal(unknown.observations, 1)
    equal(next(unknown.items), nil)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("fishing-pool source remains separate from ordinary channel correlation", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.guid = nil; s.sourceName = "Fishing Bobber"
    s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-1-2-3-7620-000005", 7620)
    s.now = s.now + 2
    s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Cast-0-1-2-3-7620-000005", 7620)
    f.ActiveFishingPool = {
        name = "Fishing Pool", sourceId = -123, at = s.now,
        location = { mapId = 1420, zoneName = "Tirisfal Glades", x = 42, y = 33 },
    }
    s.lootSources = { "GameObject-0-0-0-0-999-0005" }
    s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
    s:event("LOOT_OPENED"); s:event("LOOT_READY")
    equal(f.DB.sources["gameobject:-123"].buckets.fishing_pool.observations, 1)
    equal(f.DB.sources["fishing:1420"], nil)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("fishing correlation fails closed for interruption, delay, map change and unrelated loot", function()
    local cases = {
        { name = "interrupted channel", interrupt = true },
        { name = "delayed loot", delay = 6 },
        { name = "map transition", mapChange = true },
        { name = "loot opened before channel stop", openBeforeStop = true },
        { name = "unrelated loot source", unrelated = true },
        { name = "ambiguous source GUIDs", ambiguous = true },
        { name = "overlapping fishing operation", overlap = true },
    }
    for _, case in ipairs(cases) do
        local f, s = setup()
        s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
        local lootAlreadyOpened = false
        if case.openBeforeStop then
            s.guid = nil; s.sourceName = "Fishing Bobber"
            s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-1-2-3-7620-000002", 7620)
            s.now = s.now + 1
            s:event("LOOT_OPENED")
            lootAlreadyOpened = true
            s.now = s.now + 1
            s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Cast-0-1-2-3-7620-000002", 7620)
            s.lootSources = { "GameObject-0-0-0-0-999-0001" }
            s.slots = { { id = 159, qty = 1, name = "Old Skull" } }
        else
            beginFishingCatch(s, "Cast-0-1-2-3-7620-000002")
        end
        if case.overlap then
            s:event("UNIT_SPELLCAST_CHANNEL_START", "player", "Cast-0-1-2-3-7620-000003", 7620)
            s:event("UNIT_SPELLCAST_CHANNEL_STOP", "player", "Cast-0-1-2-3-7620-000003", 7620)
        end
        if case.interrupt then
            s:event("UNIT_SPELLCAST_INTERRUPTED", "player", "Cast-0-1-2-3-7620-000002", 7620)
        end
        if case.delay then s.now = s.now + case.delay end
        if case.mapChange then
            s.mapId = 1430; s.zoneName = "Silverpine Forest"; s.mapName = "Silverpine Forest"
        end
        if case.unrelated then
            s.sourceName = "Unrelated Object"
            s.lootSources = { "GameObject-0-0-0-0-998-0001" }
        elseif case.ambiguous then
            s.slots = { { id = 159, qty = 1 }, { id = 159, qty = 1 } }
            s.lootSources = {
                "GameObject-0-0-0-0-999-0001",
                "GameObject-0-0-0-0-999-0002",
            }
        end
        if not lootAlreadyOpened then s:event("LOOT_OPENED") end
        s:event("LOOT_READY")
        local correlatedZone = f.DB.geographicStats.correlatedInteractionZone.zones["1420|Tirisfal Glades"]
        assert(not correlatedZone or not correlatedZone.sources["fishing:1420"],
            case.name .. " must not correlate a non-qualifying fishing catch")
        if case.ambiguous then
            equal(f.PendingFishingCorrelation, nil)
            assert(f:GetDatabaseStats().unresolvedLootWindows >= 1,
                case.name .. " should remain unresolved")
            equal(next(f.DB.sources), nil)
        elseif case.unrelated then
            equal(f.DB.sources["gameobject:998"].buckets.gameobject.observations, 1)
            equal(f.PendingFishingCorrelation, nil)
        else
            local sourceKey = case.mapChange and "fishing:1430" or "fishing:1420"
            local global = f.DB.sources[sourceKey].buckets.fishing
            equal(global.observations, 1)
            equal(global.items["159"].quantity, 1)
            equal(f.DB.geographicStats.unknown.sources[sourceKey].buckets.fishing.observations, 1)
        end
        equal(f.PendingFishingCorrelation, nil)
    end
end)

test("creature loot on map 1420 records only a verified Tirisfal interaction zone", function()
    local f, s = setup()
    s.mapId = 1420
    s.zoneName = "Tirisfal Glades"
    s.mapName = "Tirisfal Glades"
    s.guid = "Creature-0-0-0-0-656160-0001"
    s.slots = { { id = 700, qty = 1 } }
    s:event("LOOT_READY")

    local zone = f.DB.geographicStats.interactionZone.zones["1420|Tirisfal Glades"]
    local bucket = zone.sources["creature:656160:0"].buckets.mob
    equal(bucket.observations, 1)
    equal(bucket.items["700"].quantity, 1)
    equal(bucket.locations, nil)
    equal(f.DB.geographicStats.unknown.sources["creature:656160:0"], nil)
    contains(ForeverDB_Export, "Z|interaction_zone|1420|Tirisfal Glades|creature|656160|0|mob|1|loot_event")
    assert(not ForeverDB_Export:find("1420|Tirisfal Glades|creature|656160|0|mob|.*40", 1),
        "interaction-zone records do not contain player coordinates")
end)

test("mining SENT to successful cast to unique loot is correlated only to zone", function()
    local f, s = setup()
    local lootSource = "GameObject-0-0-0-0-1731-0001"
    s.guid = nil
    s:event("UNIT_SPELLCAST_SENT", "player", "Mining", "Cast-0-1-2-3-2575-000001", 2575)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-0-1-2-3-2575-000001", 2575)
    equal(f.PendingGathering.kind, "mining")
    equal(f.PendingGathering.guid, nil)

    -- A successful, single cast followed by a unique loot source establishes
    -- zone-only correlation, but does not establish the source's coordinates.
    s.lootSources = { lootSource }
    s.slots = { { id = 700, qty = 1 } }
    s:event("LOOT_READY")

    local source = f.DB.sources["gameobject:1731"]
    equal(source.buckets.mining.observations, 1)
    equal(source.buckets.mining.items["700"].quantity, 1)
    local bucket = f.DB.geographicStats.correlatedInteractionZone.zones["42|Test Zone"]
        .sources["gameobject:1731"].buckets.mining
    equal(bucket.observations, 1)
    equal(bucket.items["700"].quantity, 1)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1731"], nil)
    contains(ForeverDB_Export,
        "Z|correlated_interaction_zone|42|Test Zone|gameobject|1731|0|mining|1|cast_loot_correlation")
    f:PrintGeographyDiagnostics()
    contains(table.concat(s.messages, "\n"),
        "mining events: 1 unknown: 0 interaction-zone: 0 correlated-interaction-zone: 1 source-map: 0 player-context-only: 0 legacy/unclassified: 0")
end)

test("one ordered gathering operation can correlate when cast GUID is unavailable", function()
    local f, s = setup()
    s.guid = nil
    s:event("UNIT_SPELLCAST_SENT", "player", "Mining", 2575)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Mining", 2575)
    s.lootSources = { "GameObject-0-0-0-0-1731-0003" }
    s.slots = { { id = 700, qty = 1 }, { id = 701, qty = 2 } }
    s:event("LOOT_OPENED")
    s:event("LOOT_READY")
    local bucket = f.DB.geographicStats.correlatedInteractionZone.zones["42|Test Zone"]
        .sources["gameobject:1731"].buckets.mining
    equal(bucket.observations, 1)
    equal(bucket.items["700"].drops, 1)
    equal(bucket.items["701"].quantity, 2)
    equal(f.DB.sources["gameobject:1731"].buckets.mining.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1731"], nil)
end)

test("gather correlation preserves nil event arguments and does not invent a CastGUID", function()
    local f, s = setup()
    s.guid = nil
    s:event("UNIT_SPELLCAST_SENT", "player", nil, nil, 2575)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", nil, 2575)
    s.lootSources = { "GameObject-0-0-0-0-1731-0006" }
    s.slots = { { id = 700, qty = 1 } }
    s:event("LOOT_READY")
    local bucket = f.DB.geographicStats.correlatedInteractionZone.zones["42|Test Zone"]
        .sources["gameobject:1731"].buckets.mining
    equal(bucket.observations, 1)
    equal(f.DB.sources["gameobject:1731"].buckets.mining.observations, 1)
end)

test("zero-drop mining with fallback source conserves one Unknown observation", function()
    local f, s = setup()
    s.guid = nil
    s:event("UNIT_SPELLCAST_SENT", "player", "Mining", "Cast-0-1-2-3-2575-000010", 2575)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-0-1-2-3-2575-000010", 2575)
    s.guid = "GameObject-0-0-0-0-1731-0009"
    s.slots = {}
    s:event("LOOT_READY")
    local global = f.DB.sources["gameobject:1731"].buckets.mining
    local bucket = f.DB.geographicStats.unknown.sources["gameobject:1731"].buckets.mining
    equal(global.observations, 1)
    equal(next(global.items), nil)
    equal(bucket.observations, 1)
    equal(next(bucket.items), nil)
    equal(next(f.DB.geographicStats.correlatedInteractionZone.zones), nil)
end)

test("gather cast correlation fails closed for cast mismatch, timeout and map transition", function()
    local cases = {
        { name = "cast GUID mismatch", success = "other-cast" },
        { name = "late loot", advance = 5 },
        { name = "map changed after cast", mapChange = true },
        { name = "cast and success source GUID conflict", sourceConflict = true },
        { name = "loot window opened before successful cast", openedBeforeSuccess = true },
    }
    for _, case in ipairs(cases) do
        local f, s = setup()
        s.guid = case.sourceConflict and "GameObject-0-0-0-0-1731-0007" or nil
        if case.openedBeforeSuccess then
            s.now = s.now - 1
            s:event("LOOT_OPENED")
            s.now = s.now + 1
        end
        s:event("UNIT_SPELLCAST_SENT", "player", "Mining", "Cast-0-1-2-3-2575-000002", 2575)
        if case.sourceConflict then
            s.guid = "GameObject-0-0-0-0-1731-0008"
        end
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player",
            case.success == "other-cast" and "Cast-0-1-2-3-2575-000099"
                or "Cast-0-1-2-3-2575-000002", 2575)
        if case.advance then s.now = s.now + case.advance end
        if case.mapChange then
            s.mapId = 43
            s.parentMapId = 1
            s.zoneName = "Other Zone"
            s.mapName = "Other Zone"
        end
        s.lootSources = { case.sourceConflict
            and "GameObject-0-0-0-0-1731-0007"
            or "GameObject-0-0-0-0-1731-0002" }
        s.slots = { { id = 700, qty = 1 } }
        s:event("LOOT_READY")
        local unknown = f.DB.geographicStats.unknown.sources["gameobject:1731"]
        assert(unknown and unknown.buckets.mining.observations == 1,
            case.name .. " must remain Unknown")
        assert(not f.DB.geographicStats.correlatedInteractionZone.zones["42|Test Zone"],
            case.name .. " must not receive the cast interaction zone")
    end
end)

test("failed, interrupted, unrelated and overlapping casts cannot earn correlated geography", function()
    local cases = {
        { name = "failed", event = "UNIT_SPELLCAST_FAILED" },
        { name = "interrupted", event = "UNIT_SPELLCAST_INTERRUPTED" },
        { name = "unrelated cast", unrelated = true },
        { name = "overlap", overlap = true },
        { name = "overlap without CastGUID", overlapNoGuid = true },
    }
    for _, case in ipairs(cases) do
        local f, s = setup()
        s.guid = nil
        s:event("UNIT_SPELLCAST_SENT", "player", "Mining", "Cast-0-1-2-3-2575-000004", 2575)
        if case.event then
            s:event(case.event, "player", "Cast-0-1-2-3-2575-000004", 2575)
        elseif case.unrelated then
            s:event("UNIT_SPELLCAST_SENT", "player", "Unrelated", "Cast-0-1-2-3-9999-000004", 9999)
            s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-0-1-2-3-2575-000004", 2575)
        elseif case.overlapNoGuid then
            s:event("UNIT_SPELLCAST_SENT", "player", "Mining", 2575)
            s:event("UNIT_SPELLCAST_SENT", "player", "Mining", 2575)
            s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Mining", 2575)
        else
            s:event("UNIT_SPELLCAST_SENT", "player", "Mining", "Cast-0-1-2-3-2575-000005", 2575)
            s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-0-1-2-3-2575-000004", 2575)
        end
        s.lootSources = { "GameObject-0-0-0-0-1731-0005" }
        s.slots = { { id = 700, qty = 1 } }
        s:event("LOOT_READY")
        local correlated = f.DB.geographicStats.correlatedInteractionZone.zones["42|Test Zone"]
        assert(not correlated, case.name .. " unexpectedly earned correlated geography")
        local global = f.DB.sources["gameobject:1731"]
        if global then
            local kind = global.buckets.mining and "mining" or "gameobject"
            equal(global.buckets[kind].observations, 1)
            local unknown = f.DB.geographicStats.unknown.sources["gameobject:1731"]
            local unknownCount = unknown and unknown.buckets[kind]
                and unknown.buckets[kind].observations or 0
            local verifiedCount = 0
            for _, zone in pairs(f.DB.geographicStats.interactionZone.zones) do
                local source = zone.sources["gameobject:1731"]
                verifiedCount = verifiedCount
                    + (source and source.buckets[kind]
                        and source.buckets[kind].observations or 0)
            end
            equal(unknownCount + verifiedCount, 1)
        else
            equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
        end
    end
end)

test("zero-drop mining with a known fallback source conserves one event and deduplicates", function()
    local f, s = setup()
    s.guid = "GameObject-0-0-0-0-1731-0001"
    s.slots = {}

    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "mining-cast", 2575)
    s:event("LOOT_READY")

    local source = f.DB.sources["gameobject:1731"]
    equal(source.buckets.mining.observations, 1)
    equal(next(source.buckets.mining.items), nil)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1731"].buckets.mining.observations, 1)
    equal(next(f.DB.geographicStats.interactionZone.zones), nil)

    s:event("LOOT_CLOSED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "repeat-cast", 2575)
    s:event("LOOT_READY")
    equal(source.buckets.mining.observations, 1)
end)

test("source-matched skinning records interaction-zone totals without source coordinates", function()
    local f, s = setup()
    s.guid = "Creature-0-0-0-0-300-0001"
    s.slots = { { id = 700, qty = 1 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 8613)
    s:event("LOOT_READY")
    local bucket = f.DB.geographicStats.interactionZone.zones["42|Test Zone"]
        .sources["creature:300:0"].buckets.skinning
    equal(bucket.observations, 1)
    equal(bucket.locations, nil)
end)

test("loot interaction remains Unknown for alias conflict or map transition", function()
    local cases = {
        { name = "zone/map disagreement", configure = function(s)
            s.mapId = 1420; s.zoneName = "Crusader's Outpost"; s.mapName = "Tirisfal Glades"
        end },
        { name = "map transition", configure = function(s)
            s.afterLootSourceRead = function() s.mapId = 1430; s.zoneName = "Silverpine Forest"; s.mapName = "Silverpine Forest" end
        end },
    }
    for _, case in ipairs(cases) do
        local f, s = setup()
        s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
        s.guid = "Creature-0-0-0-0-656160-0001"
        if #s.slots == 0 then s.slots = { { id = 700, qty = 1 } } end
        case.configure(s)
        s:event("LOOT_READY")
        local unknown = f.DB.geographicStats.unknown.sources["creature:656160:0"]
        assert(unknown and unknown.buckets.mob.observations == 1,
            case.name .. " must fail closed to Unknown; unknown=" .. tostring(unknown)
                .. ", unresolved=" .. tostring(f.DB.diagnostics.unresolvedLootWindows))
        assert(next(f.DB.geographicStats.interactionZone.zones) == nil,
            case.name .. " unexpectedly created an interaction-zone bucket")
    end
end)

test("multiple loot source GUIDs remain unresolved instead of being guessed", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.slots = { { id = 700, qty = 1 }, { id = 701, qty = 1 } }
    s.lootSources = {
        "Creature-0-0-0-0-656160-0001",
        "Creature-0-0-0-0-656161-0001",
    }
    s:event("LOOT_READY")
    equal(f:GetDatabaseStats().sourceCount, 0)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    assert(next(f.DB.geographicStats.interactionZone.zones) == nil)
    assert(next(f.DB.geographicStats.unknown.sources) == nil)
end)

test("invalid normalized coordinates make the interaction map unusable and leave loot Unknown", function()
    local f, s = setup()
    s.mapId = 1420; s.zoneName = "Tirisfal Glades"; s.mapName = "Tirisfal Glades"
    s.guid = "Creature-0-0-0-0-656160-0001"
    s.slots = { { id = 700, qty = 1 } }
    C_Map.GetPlayerMapPosition = function() return { x = 1.01, y = 0.5 } end
    s:event("LOOT_READY")
    equal(f.DB.geographicStats.unknown.sources["creature:656160:0"].buckets.mob.observations, 1)
    assert(next(f.DB.geographicStats.interactionZone.zones) == nil)
end)

test("mismatched gathering source remains Unknown instead of inheriting herb classification", function()
    local f, s = setup()
    s.guid = "GameObject-0-0-0-0-1618-0001"
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s.guid = "GameObject-0-0-0-0-1619-0001"
    s.slots = { { id = 2447, qty = 1 } }
    s:event("LOOT_READY")
    equal(f.DB.sources["gameobject:1619"].buckets.gameobject.observations, 1)
    assert(next(f.DB.geographicStats.interactionZone.zones) == nil)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1619"].buckets.gameobject.observations, 1)
end)

test("expired gathering context cannot classify or geographically attribute later loot", function()
    local f, s = setup()
    s.guid = "GameObject-0-0-0-0-1618-0001"
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s.now = 113
    s.slots = { { id = 2447, qty = 1 } }
    s:event("LOOT_READY")
    equal(f.DB.sources["gameobject:1618"].buckets.gameobject.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1618"].buckets.gameobject.observations, 1)
    assert(next(f.DB.geographicStats.interactionZone.zones) == nil)
end)

test("legacy herbalism totals are not backfilled; a new loot event is still explicitly classified", function()
    local f, s = setup()
    f.DB.sources["gameobject:1618"] = {
        sourceType = "gameobject", sourceId = 1618, sourceLevel = 0,
        buckets = { herbalism = { observations = 94, items = {}, locations = {} } },
    }
    s.guid = "GameObject-0-0-0-0-1618-0001"
    s.slots = { { id = 2447, qty = 1 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s:event("LOOT_READY")
    equal(f.DB.sources["gameobject:1618"].buckets.herbalism.observations, 95)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1618"], nil)
    equal(f.DB.geographicStats.interactionZone.zones["42|Test Zone"]
        .sources["gameobject:1618"].buckets.herbalism.observations, 1)
    f:PrintGeographyDiagnostics()
    contains(table.concat(s.messages, "\n"), "herbalism events: 95 unknown: 0 interaction-zone: 1 correlated-interaction-zone: 0 source-map: 0 player-context-only: 0 legacy/unclassified: 94")
end)

test("malformed geographic SavedVariables recover before global observation counters change", function()
    local f = setup()
    f.DB.geographicStats.unknown.sources = "invalid"
    f.DB.geographicStats.interactionZone.zones["42|Test Zone"] = "invalid"
    assert(f:RecordObservation("herbalism", "gameobject", 1618, "Herb", {
        [2447] = { name = "Peacebloom", quantity = 1 },
    }, 0, nil))
    equal(f.DB.sources["gameobject:1618"].buckets.herbalism.observations, 1)
    equal(f.DB.geographicStats.unknown.sources["gameobject:1618"].buckets.herbalism.observations, 1)
    assert(f:RecordObservation("mob", "creature", 1, "Mob", {}, 1, nil, {
        class = "verified_interaction_zone", evidence = "loot_event",
        mapId = 42, zoneName = "Test Zone",
    }))
    equal(f.DB.sources["creature:1:1"].buckets.mob.observations, 1)
    equal(f.DB.geographicStats.interactionZone.zones["42|Test Zone"]
        .sources["creature:1:1"].buckets.mob.observations, 1)
end)

test("geography diagnostics expose counts and candidate APIs without changing SavedVariables or export", function()
    local f, s = setup()
    s.guid = "Creature-0-0-0-0-7000-0001"
    UnitGUID = function(unit)
        return (unit == "target" or unit == "npc") and s.guid or nil
    end
    f:RecordObservation("mob", "creature", 7000, "Synthetic mob", {
        [700] = { name = "Synthetic item", quantity = 1 },
    }, 7, { mapId = 42, zoneName = "Fixture", x = 40, y = 50 })
    local beforeRevision = f.DB.snapshotRevision
    local beforeUpdatedAt = f.DB.updatedAt
    local beforeSaved = f.DB.sources["creature:7000:7"].buckets.mob.observations
    local beforeExport = ForeverDB_Export
    f:PrintGeographyDiagnostics()
    local report = table.concat(s.messages, "\n")
    contains(report, "revision:")
    contains(report, "mob events: 1 unknown: 1 interaction-zone: 0 correlated-interaction-zone: 0 source-map: 0 player-context-only: 1 legacy/unclassified: 0 no-location-context: 0")
    contains(report, "api candidate target recognized source guid: creature")
    contains(report, "candidate only; not source-map proof")
    equal(f.DB.snapshotRevision, beforeRevision)
    equal(f.DB.updatedAt, beforeUpdatedAt)
    equal(f.DB.sources["creature:7000:7"].buckets.mob.observations, beforeSaved)
    equal(ForeverDB_Export, beforeExport)
end)

test("herbalism expires; unrelated object is not an herb", function()
    local f, s = setup()
    s:event("UNIT_SPELLCAST_SUCCEEDED", "party1", "cast", 2366)
    equal(f.PendingGathering, nil)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s.now = 113
    equal(f:GetPendingGathering(), nil)
    equal(f:GetLootKind("gameobject", "GameObject-0-0-0-0-9-0001", "Chest"), "chest")
    equal(f:GetDatabaseStats().sourceCount, 0)
end)

test("unresolved herb loot increments diagnostics, not observations", function()
    local f, s = setup()
    s.slots = { { id = 2447, qty = 1 } }
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
    s:event("LOOT_READY")
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    equal(f:GetDatabaseStats().sourceCount, 0)
    equal(f.DB.lastObservation, nil)
end)

test("disenchant combined-bag path captures target from item lock without cursor spell ID", function()
    local f, s = setup("modern")
    s.cursorSpellId = nil
    s.spellCanTargetItem = true
    s.slots = { { id = 10940, qty = 2 } }

    s:event("CURSOR_CHANGED")
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    local b = f.DB.sources["item:9001"].buckets.disenchant
    equal(b.observations, 1)
    equal(b.items["10940"].quantity, 2)
    equal(f.ActiveDisenchant, nil)
    contains(
        table.concat(s.messages, "\n"),
        "disenchant-cursor-candidate-item-targetable"
    )
    contains(
        table.concat(s.messages, "\n"),
        "target-candidate-captured; callback=item-lock"
    )
    contains(
        table.concat(s.messages, "\n"),
        "target-armed-for-loot"
    )
end)

test("disenchant secure item-target path survives cursor-clear-before-target ordering", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    s:event("CURSOR_CHANGED")
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("CURSOR_CHANGED")
    s.hooks.spellTarget("Test Input")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    local b = f.DB.sources["item:9001"].buckets.disenchant
    equal(b.observations, 1)
    equal(b.items["10940"].quantity, 2)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
end)

test("Combined Backpack targeting records one Disenchant observation without replacing secure APIs", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    s:event("CURSOR_CHANGED")

    -- UseContainerItem's original secure call can clear the cursor before its
    -- hooksecurefunc post-hook runs.
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("CURSOR_CHANGED")
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9001"].buckets.disenchant.items["10940"].quantity, 2)
    equal(s.originalContainerUseItem, C_Container.UseContainerItem)
    equal(s.originalSpellTargetItem, SpellTargetItem)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
end)

test("disenchant secure item-target path survives target-before-cursor-clear ordering", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    s:event("CURSOR_CHANGED")
    s.hooks.spellTarget("item:9001")
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("CURSOR_CHANGED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    local b = f.DB.sources["item:9001"].buckets.disenchant
    equal(b.observations, 1)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
end)

test("Disenchant candidate is accepted without any recognized cursor event", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 3 } }
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    -- Some client paths report the secure item target without a usable
    -- CURSOR_CHANGED classification. Exact spell confirmation remains required.
    s.hooks.spellTarget("item:9001")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")
    s:event("LOOT_READY")

    local b = f.DB.sources["item:9001"].buckets.disenchant
    equal(b.observations, 1)
    equal(b.items["10940"].quantity, 3)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
    local messages = table.concat(s.messages, "\n")
    contains(messages, "target-callback=spell-target-item; cursor=not-observed")
    contains(messages, "spell-13262-confirmed; correlation=bounded-fallback; callback=spell-target-item")
    contains(messages, "correlation=bounded-fallback")
end)

test("Disenchant candidate is accepted when cursor API is unavailable", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    GetCursorInfo = nil
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    s:event("CURSOR_CHANGED")
    s.hooks.spellTarget("item:9001")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    contains(table.concat(s.messages, "\n"), "cursor=unavailable")
end)

test("Disenchant candidate survives an unrecognized cursor classification", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    s.cursorSpellId = 7418
    s.spellCanTargetItem = false
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    s:event("CURSOR_CHANGED")
    s.hooks.spellTarget("item:9001")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9001"].buckets.disenchant.items["10940"].quantity, 2)
    contains(table.concat(s.messages, "\n"), "cursor-at-callback=other-spell")
end)

test("cast-aware Disenchant accepts 3134ms and 3178ms target-to-success intervals", function()
    for _, interval in ipairs({ 3.134, 3.178 }) do
        local f, s = setup("modern")
        s.slots = { { id = 10940, qty = 3 } }
        s:startDisenchant()
        s.now = s.now + 0.02
        s:event("UNIT_SPELLCAST_START", "player", "private-cast-token", 13262)
        s.now = s.now + interval - 0.02
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "private-cast-token", 13262)
        s:event("LOOT_READY")

        local b = f.DB.sources["item:9001"].buckets.disenchant
        equal(b.observations, 1)
        equal(b.items["10940"].quantity, 3)
        equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
        contains(table.concat(s.messages, "\n"), "spell-13262-cast-started")
        contains(table.concat(s.messages, "\n"), "correlation=cast-start")
        assert(not table.concat(s.messages, "\n"):find("private-cast-token", 1, true),
            "cast GUID must not appear in diagnostics")
    end
end)

test("cast-aware Disenchant accepts a three-second cast without cursor recognition", function()
    local f, s = setup("modern")
    s.cursorType = nil
    s.cursorSpellId = nil
    s.slots = { { id = 10940, qty = 2 } }
    s.hooks.use(0, 1)
    s.now = s.now + 0.01
    s:event("UNIT_SPELLCAST_START", "player", "cast-no-cursor", 13262)
    s.now = s.now + 3.178
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-no-cursor", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9001"].buckets.disenchant.items["10940"].quantity, 2)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 0)
    contains(table.concat(s.messages, "\n"), "cursor=not-observed")
end)

test("a target callback delivered during an active Disenchant cast joins only that cast", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    s:event("UNIT_SPELLCAST_START", "player", "late-target-cast", 13262)
    s.hooks.use(0, 1)
    s.now = s.now + 3.178
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "late-target-cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9001"].buckets.disenchant.items["10940"].quantity, 2)
    contains(table.concat(s.messages, "\n"), "target-candidate-attached-to-cast")
end)

test("missing cast-start uses the bounded six-second fallback", function()
    for _, interval in ipairs({ 3.178, 6 }) do
        local f, s = setup("modern")
        s.slots = { { id = 10940, qty = 1 } }
        s.hooks.use(0, 1)
        s.now = s.now + interval
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "fallback-cast", 13262)
        s:event("LOOT_READY")

        equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
        contains(table.concat(s.messages, "\n"), "correlation=bounded-fallback")
    end
end)

test("candidate beyond the fallback deadline and 52-second stale candidate are rejected", function()
    for _, age in ipairs({ 6.001, 52.108 }) do
        local f, s = setup("modern")
        s.hooks.use(0, 1)
        s.now = s.now + age
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "late-cast", 13262)
        s.slots = { { id = 10940, qty = 1 } }
        s:event("LOOT_READY")

        equal(f.DB.lastObservation, nil)
        equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
        contains(table.concat(s.messages, "\n"), "candidate-rejected=expired-target-window")
    end
end)

test("cast-start lifetime is bounded independently of target freshness", function()
    local boundary, boundaryState = setup("modern")
    boundaryState.hooks.use(0, 1)
    boundaryState.now = boundaryState.now + 0.05
    boundaryState:event("UNIT_SPELLCAST_START", "player", "boundary-cast", 13262)
    boundaryState.now = boundaryState.now + 8
    boundaryState:event("UNIT_SPELLCAST_SUCCEEDED", "player", "boundary-cast", 13262)
    boundaryState.slots = { { id = 10940, qty = 1 } }
    boundaryState:event("LOOT_READY")
    equal(boundary.DB.sources["item:9001"].buckets.disenchant.observations, 1)

    local f, s = setup("modern")
    s.hooks.use(0, 1)
    s.now = s.now + 0.05
    s:event("UNIT_SPELLCAST_START", "player", "too-long-cast", 13262)
    s.now = s.now + 8.001
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "too-long-cast", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "cast-rejected=expired-cast-lifetime")
end)

test("cast GUID mismatch cannot confirm another Disenchant operation", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s:startDisenchant()
    s:event("UNIT_SPELLCAST_START", "player", "cast-one", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-two", 13262)
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "cast-rejected=cast-identity-mismatch")
end)

test("interrupted, failed, and unrelated spell starts invalidate the input candidate", function()
    for _, case in ipairs({
        { event = "UNIT_SPELLCAST_INTERRUPTED", spellId = 13262 },
        { event = "UNIT_SPELLCAST_FAILED", spellId = 13262 },
        { event = "UNIT_SPELLCAST_FAILED_QUIET", spellId = 13262 },
        { event = "UNIT_SPELLCAST_START", spellId = 7418 },
    }) do
        local f, s = setup("modern")
        s.slots = { { id = 10940, qty = 1 } }
        s.hooks.use(0, 1)
        s:event("UNIT_SPELLCAST_START", "player", "disenchant-start", 13262)
        s:event(case.event, "player", "disenchant-start", case.spellId)
        s:event("ITEM_LOCK_CHANGED", 0, 1)
        equal(f.PendingDisenchant, nil)
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "disenchant-start", 13262)
        s:event("LOOT_READY")

        equal(f.DB.lastObservation, nil)
        equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    end
end)

test("conflicting target callbacks during a cast invalidate that cast", function()
    local f, s = setup("modern")
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "cast-conflict", 13262)
    s.containerItemId = 9002
    s.hooks.use(0, 2)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-conflict", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "cast-rejected=ambiguous-input")
end)

test("late item-lock callback cannot replace a confirmed input", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "confirmed-cast", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "confirmed-cast", 13262)
    s.containerItemId = 9002
    s:event("ITEM_LOCK_CHANGED", 0, 2)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9002"], nil)
    assert(not table.concat(s.messages, "\n"):find(
        "target-callback-rejected=confirmed-operation-pending-loot", 1, true
    ), "ordinary post-confirmation bag callbacks should not produce Disenchant debug")
end)

test("consumed item-lock callback cannot be reused as a later Disenchant candidate", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "first-cast", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "first-cast", 13262)
    s:event("LOOT_READY")
    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)

    s.now = s.now + 0.1
    s:event("LOOT_CLOSED")
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "late-success", 13262)
    equal(f.ActiveDisenchant, nil)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    assert(not table.concat(s.messages, "\n"):find("late-item-lock-after-consumed-operation", 1, true))
end)

test("two consecutive same-type Disenchants are separate input operations", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "first-same-type", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "first-same-type", 13262)
    s:event("LOOT_READY")
    s:event("LOOT_CLOSED")
    local firstOperationId = f.LastConsumedDisenchant.operationId

    s.now = s.now + 0.1
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "second-same-type", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "second-same-type", 13262)
    s:event("LOOT_READY")

    local bucket = f.DB.sources["item:9001"].buckets.disenchant
    equal(bucket.observations, 2)
    equal(bucket.items["10940"].quantity, 2)
    equal(f.PendingDisenchant, nil)
    assert(f.LastConsumedDisenchant.operationId ~= firstOperationId,
        "same-type operations must retain distinct transient identities")
end)

test("late item-lock after a rejected operation cannot seed a later cast", function()
    local f, s = setup("modern")
    s:event("CURSOR_CHANGED")
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "rejected-cast", 13262)
    s:event("UNIT_SPELLCAST_FAILED", "player", "rejected-cast", 13262)
    equal(f.PendingDisenchant, nil)

    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_START", "player", "unrelated-later-cast", 13262)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "unrelated-later-cast", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"], nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    assert(not table.concat(s.messages, "\n"):find("late-item-lock-after-rejected-operation", 1, true))
end)

test("unrelated item-lock with no target operation cannot pair with Disenchant", function()
    local f, s = setup("modern")
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant, nil)

    s:event("UNIT_SPELLCAST_START", "player", "unrelated-item-lock-followup", 13262)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "unrelated-item-lock-followup", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")
    equal(f.DB.sources["item:9001"], nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    assert(not table.concat(s.messages, "\n"):find("item-lock-without-active-target-operation", 1, true))
end)

test("pending candidates expire on update without waiting for another event", function()
    local f, s = setup("modern")
    s.hooks.use(0, 1)
    equal(f.PendingDisenchant.itemId, 9001)
    s:update(6.1)
    equal(f.PendingDisenchant, nil)
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_START", "player", "expired-operation", 13262)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "expired-operation", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")
    equal(f.DB.sources["item:9001"], nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "spell-13262-cast-started; candidate=missing")
end)

test("loot close invalidates an unconfirmed candidate", function()
    local f, s = setup("modern")
    s.hooks.use(0, 1)
    s:event("LOOT_CLOSED")
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "success-after-closed-operation", 13262)
    equal(f.ActiveDisenchant, nil)
    local messages = table.concat(s.messages, "\n")
    assert(not messages:find("target-candidate-cleared-by-loot-close", 1, true))
    contains(messages, "spell-13262-confirmed-without-target-candidate")
end)

test("Forever C_Item API resolves a cached input name with no global GetItemInfo", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    s.containerItemId = 6269
    s.itemInfoName = "Pioneer Trousers"
    s.slots = { { id = 10940, qty = 3 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "named-input", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "named-input", 13262)
    s:event("LOOT_READY")
    equal(f.DB.sources["item:6269"].name, "Pioneer Trousers")
    equal(f.DB.lastObservation.sourceName, "Pioneer Trousers")
    equal(f.DB.sources["item:6269"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:6269"].buckets.disenchant.items["10940"].quantity, 3)
    equal(f.DB.sources["item:9001"], nil)
end)

test("Forever C_Item API resolves Woolen Cape input item 2584 without the global API", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    s.containerItemId = 2584
    s.itemInfoName = "Woolen Cape"
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "woolen-cape", 13262)
    s.now = s.now + 3
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "woolen-cape", 13262)
    s:event("LOOT_READY")
    equal(f.DB.sources["item:2584"].name, "Woolen Cape")
    equal(f.DB.lastObservation.sourceName, "Woolen Cape")
end)

test("GetItemNameByID is used when C_Item.GetItemInfo has no cached name", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    s.containerItemId = 6269
    s.itemInfoName = "Pioneer Trousers"
    C_Item.GetItemInfo = function() return nil end
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    equal(f.PendingDisenchant.name, "Pioneer Trousers")
    equal(s.itemInfoRequests[6269], nil)

    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "name-by-id", 13262)
    s:event("LOOT_READY")
    equal(f.DB.lastObservation.sourceName, "Pioneer Trousers")
end)

test("uncached item requests data and exact GET_ITEM_INFO_RECEIVED ID resolves active candidate", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    s.containerItemId = 6269
    s.itemInfoAvailable = false
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    equal(f.PendingDisenchant.name, nil)
    equal(s.itemInfoRequests[6269], 1)

    s.itemInfoAvailable = true
    s.itemInfoName = "Pioneer Trousers"
    s:event("GET_ITEM_INFO_RECEIVED", 2584, true)
    equal(f.PendingDisenchant.name, nil)
    s:event("UNIT_SPELLCAST_START", "player", "delayed-name-input", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "delayed-name-input", 13262)
    equal(f.ActiveDisenchant.name, nil)
    s:event("GET_ITEM_INFO_RECEIVED", 6269, true)
    equal(f.ActiveDisenchant.name, "Pioneer Trousers")

    s:event("LOOT_READY")
    equal(f.DB.sources["item:6269"].name, "Pioneer Trousers")
    equal(f.DB.lastObservation.sourceName, "Pioneer Trousers")
end)

test("ITEM_DATA_LOAD_RESULT also refreshes only its exact active input ID", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    s.containerItemId = 6269
    s.itemInfoAvailable = false
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "load-result-name", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "load-result-name", 13262)
    s.itemInfoAvailable = true
    s.itemInfoName = "Pioneer Trousers"
    s:event("ITEM_DATA_LOAD_RESULT", 6269, true)
    equal(f.ActiveDisenchant.name, "Pioneer Trousers")
    s:event("LOOT_READY")
    equal(f.DB.lastObservation.sourceName, "Pioneer Trousers")
end)

test("name fallback remains safe when the Forever item cache never resolves", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    C_Item.GetItemInfo = function() return nil end
    C_Item.GetItemNameByID = function() return nil end
    s.containerItemId = 6269
    s.itemInfoAvailable = false
    s.slots = { { id = 10940, qty = 2 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "name-unavailable", 13262)
    s:event("LOOT_READY")
    equal(f.DB.sources["item:6269"].name, "Item 6269")
    equal(f.DB.lastObservation.sourceName, "Item 6269")
    equal(f.DB.sources["item:6269"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:6269"].buckets.disenchant.items["10940"].quantity, 2)
end)

test("item cache link mismatch is rejected without changing captured item ID", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    C_Item.GetItemInfo = function() return "Wrong Item", "item:2584" end
    C_Item.GetItemNameByID = function() return nil end
    s.containerItemId = 6269
    s.itemInfoName = "Pioneer Trousers"
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    equal(f.PendingDisenchant.itemId, 6269)
    equal(f.PendingDisenchant.name, nil)
end)

test("read-time names resolve last observation and tooltip without mutating saved statistics", function()
    local f, s = setup("modern")
    GetItemInfo = nil
    C_Item.GetItemInfo = function() return nil end
    C_Item.GetItemNameByID = function(itemId)
        return tonumber(itemId) == 6269 and "Pioneer Trousers" or nil
    end
    local source = {
        sourceType = "item",
        sourceId = 6269,
        sourceLevel = 0,
        name = "Item 6269",
        buckets = {
            disenchant = {
                observations = 2,
                items = {
                    ["10940"] = {
                        itemId = 10940,
                        name = "Strange Dust",
                        drops = 2,
                        quantity = 6,
                        questDrops = 0,
                        questIds = {},
                    },
                },
            },
        },
    }
    f.DB.sources["item:6269"] = source
    f.DB.lastObservation = {
        kind = "disenchant",
        sourceType = "item",
        sourceId = 6269,
        sourceName = "Item 6269",
        itemKinds = 1,
        totalQuantity = 6,
    }
    f:InvalidateItemSourceIndex()
    local revision = f.DB.snapshotRevision
    local observations = source.buckets.disenchant.observations
    local drops = source.buckets.disenchant.items["10940"].drops
    local quantity = source.buckets.disenchant.items["10940"].quantity
    local materialSources = f:GetDatabaseStats().byKind.disenchant

    f:PrintLastObservation()
    contains(table.concat(s.messages, "\n"), "last: disenchant item 6269 Pioneer Trousers")

    local tooltipLines = {}
    local tooltip = {
        AddLine = function(_, line) tooltipLines[#tooltipLines + 1] = line end,
        AddDoubleLine = function(_, left, right)
            tooltipLines[#tooltipLines + 1] = left .. " " .. right
        end,
    }
    s.tooltipCallbacks.item(tooltip, { id = 10940 })
    contains(table.concat(tooltipLines, "\n"), "Pioneer Trousers [Disenchant]")

    equal(source.name, "Item 6269")
    equal(f.DB.lastObservation.sourceName, "Item 6269")
    equal(f.DB.snapshotRevision, revision)
    equal(source.buckets.disenchant.observations, observations)
    equal(source.buckets.disenchant.items["10940"].drops, drops)
    equal(source.buckets.disenchant.items["10940"].quantity, quantity)
    equal(f:GetDatabaseStats().byKind.disenchant, materialSources)
end)

test("target candidate without successful cast confirmation never records Disenchant", function()
    local f, s = setup("modern")
    s.hooks.use(0, 1)
    s.slots = { { id = 10940, qty = 2 } }
    s:event("LOOT_READY")
    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    equal(f.PendingDisenchant.itemId, 9001)
    s:event("UNIT_SPELLCAST_FAILED", "player", "no-success", 13262)
    equal(f.PendingDisenchant, nil)
    s:event("LOOT_CLOSED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "no-success", 13262)
    equal(f.ActiveDisenchant, nil)
    equal(f.DB.sources["item:9001"], nil)
end)

test("STOP alone does not fabricate success and successful STOP ordering is tolerated", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "stop-first", 13262)
    s.now = s.now + 3
    s:event("UNIT_SPELLCAST_STOP", "player", "stop-first", 13262)
    s:event("LOOT_READY")
    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)

    f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "stop-then-success", 13262)
    s.now = s.now + 3
    s:event("UNIT_SPELLCAST_STOP", "player", "stop-then-success", 13262)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "stop-then-success", 13262)
    s:event("LOOT_READY")
    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    contains(table.concat(s.messages, "\n"), "cast-stop-observed")

    f, s = setup("modern")
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "stopped-cast", 13262)
    s.now = s.now + 3
    s:event("UNIT_SPELLCAST_STOP", "player", "stopped-cast", 13262)
    s.now = s.now + 0.1
    s.containerItemId = 9002
    s.hooks.use(0, 2)
    equal(f.CastingDisenchant, nil)
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "stopped-cast", 13262)
    equal(f.ActiveDisenchant, nil)
end)

test("duplicate callbacks and duplicate loot events record one output observation", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 3 } }
    s.hooks.use(0, 1)
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "one-operation", 13262)
    s.now = s.now + 3.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "one-operation", 13262)
    s:event("LOOT_READY")
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(f.DB.sources["item:9001"].buckets.disenchant.items["10940"].quantity, 3)
end)

test("target callback before cursor classification keeps its recent unique candidate", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")

    s.hooks.spellTarget("item:9001")
    s:event("CURSOR_CHANGED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    contains(table.concat(s.messages, "\n"), "cursor-classification-followed-target-callback")
end)

test("cursorless item target followed by an unrelated spell cannot become Disenchant", function()
    local f, s = setup("modern")
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")
    s.hooks.spellTarget("item:9001")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "enchant", 7418)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "disenchant", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    assert(not table.concat(s.messages, "\n"):find(
        "unrelated-player-spellcast-cleared-target-candidate", 1, true
    ), "unrelated spell interactions must not emit Disenchant debug")
end)

test("candidate expires before unrelated late Disenchant confirmation", function()
    local f, s = setup("modern")
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")
    s.hooks.spellTarget("item:9001")
    s.now = s.now + 6.1
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "late-disenchant", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "candidate-rejected=expired-target-window")
end)

test("target callback is rejected when its recognized cursor window has expired", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s:event("CURSOR_CHANGED")
    s.now = s.now + 10.1
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "late-target", 13262)
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    local messages = table.concat(s.messages, "\n")
    assert(not messages:find("target-callback-rejected=expired-target-window", 1, true))
    contains(messages, "spell-13262-confirmed-without-target-candidate")
end)

test("disenchant diagnostics identify transitions without item or bag data", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 2 } }
    s:event("CURSOR_CHANGED")
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("CURSOR_CHANGED")
    if s.hooks.spellTarget then s.hooks.spellTarget("item:9001") end
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s.slots = { { id = 10940, qty = 2 } }
    s:event("LOOT_READY")

    local messages = table.concat(s.messages, "\n")
    contains(messages, "disenchant:")
    assert(not messages:find("9001", 1, true), "diagnostic leaked item ID")
    assert(not messages:find("10940", 1, true), "diagnostic leaked loot item ID")
    assert(not messages:find("Test Input", 1, true), "diagnostic leaked item name")
    assert(not messages:find("bag", 1, true), "diagnostic leaked bag details")
end)

test("unrelated cursor, NPC, vendor and ordinary inventory callbacks produce no Disenchant debug", function()
    local f, s = setup("modern")
    s.messages = {}
    s.cursorType = nil
    s.cursorSpellId = nil

    -- Repeated empty cursor notifications also occur during ordinary UI use.
    for _ = 1, 8 do s:event("CURSOR_CHANGED") end

    -- Model ordinary vendor, flight-master, quest-NPC and inventory activity
    -- using only the raw UI events consumed by this collector.
    s.hooks.use(0, 1)
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    for _ = 1, 4 do s:event("CURSOR_CHANGED") end

    equal(f.PendingDisenchant ~= nil, true)
    equal(table.concat(s.messages, "\n"):find("disenchant:", 1, true), nil)
end)

test("repeated verified cursor notifications emit one bounded Disenchant message", function()
    local _, s = setup("modern")
    s.messages = {}
    for _ = 1, 8 do s:event("CURSOR_CHANGED") end
    local output = table.concat(s.messages, "\n")
    local _, count = output:gsub("cursor%-classification=spell%-id", "")
    equal(count, 1)
end)

test("Debug OFF stays silent while raw and confirmed Disenchant events still collect", function()
    local f, s = setup("modern")
    s.messages = {}
    f.DEBUG = false
    s.slots = { { id = 10940, qty = 1 } }
    s.hooks.use(0, 1)
    s:event("UNIT_SPELLCAST_START", "player", "quiet-cast", 13262)
    s.now = s.now + 3
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "quiet-cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.sources["item:9001"].buckets.disenchant.observations, 1)
    equal(table.concat(s.messages, "\n"):find("disenchant:", 1, true), nil)
end)

test("disenchant rejects ambiguous multiple input items for one target cursor", function()
    local f, s = setup("modern")
    s:event("CURSOR_CHANGED")
    assert(s.hooks.spellTarget, "SpellTargetItem hook absent")
    s.hooks.spellTarget("item:9001")
    s.hooks.spellTarget("item:9002")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s.slots = { { id = 10940, qty = 1 } }
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "target-callback-rejected=multiple-input-items")
end)

test("disenchant target callback outside cursor-clear grace stays unresolved", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s:event("CURSOR_CHANGED")
    s.cursorType = nil
    s.cursorSpellId = nil
    s:event("CURSOR_CHANGED")
    s.now = s.now + 0.8
    s:event("CURSOR_CHANGED")
    s.now = s.now + 0.3
    s.hooks.spellTarget("item:9001")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")

    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    local messages = table.concat(s.messages, "\n")
    assert(not messages:find("target-callback-rejected=expired-clear-grace", 1, true))
    contains(messages, "spell-13262-confirmed-without-target-candidate")
end)

test("loot ready before disenchant cast confirmation is not retroactively attributed", function()
    local f, s = setup("modern")
    s.slots = { { id = 10940, qty = 1 } }
    s:event("CURSOR_CHANGED")
    s.hooks.spellTarget("item:9001")

    s:event("LOOT_READY")
    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
    contains(table.concat(s.messages, "\n"), "loot-before-cast-confirmation")

    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s:event("LOOT_READY")
    equal(f.DB.lastObservation, nil)
    equal(f:GetDatabaseStats().unresolvedLootWindows, 1)
end)

test("disenchant stale item-target candidate cannot leak into later disenchant", function()
    local f, s = setup("modern")
    s.cursorSpellId = nil
    s.spellCanTargetItem = true

    -- Generic item-target fallback captures a candidate for another spell.
    s:event("CURSOR_CHANGED")
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant.itemId, 9001)

    -- The cursor end can precede the post-hook; a new cursor operation must
    -- invalidate the old candidate before a later Disenchant.
    s.cursorType = nil
    s.spellCanTargetItem = false
    s:event("CURSOR_CHANGED")
    equal(f.PendingDisenchant.itemId, 9001)
    equal(f.DisenchantCursorActiveAt, 100)

    s.cursorSpellId = 13262
    s.cursorType = "spell"
    s:event("CURSOR_CHANGED")
    equal(f.PendingDisenchant, nil)
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "disenchant-cast", 13262)
    equal(f:GetActiveDisenchant(), nil)

    -- Also cover a non-Disenchant item-target flow that completes while the
    -- generic cursor is still active.
    f, s = setup("modern")
    s.cursorSpellId = nil
    s.spellCanTargetItem = true
    s:event("CURSOR_CHANGED")
    s:event("ITEM_LOCK_CHANGED", 0, 1)
    equal(f.PendingDisenchant.itemId, 9001)

    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "enchant-cast", 7418)
    equal(f.PendingDisenchant, nil)
    equal(f.DisenchantCursorActiveAt, nil)

    s.cursorSpellId = 13262
    s.spellCanTargetItem = false
    s:event("CURSOR_CHANGED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "disenchant-cast", 13262)
    equal(f:GetActiveDisenchant(), nil)
    equal(f:GetDatabaseStats().sourceCount, 0)

    contains(
        table.concat(s.messages, "\n"),
        "disenchant-cursor-confirmed-by-spell-id"
    )
end)

for _, api in ipairs({ "modern", "legacy" }) do
    test("disenchant " .. api .. " hook to item source/export", function()
        local f, s = setup(api)
        s.slots = { { id = 10940, qty = 2 }, { id = 10940, qty = 1 } }
        s:startDisenchant()
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
        s:event("LOOT_READY")
        s:event("LOOT_READY")
        local b = f.DB.sources["item:9001"].buckets.disenchant
        equal(b.observations, 1)
        equal(b.items["10940"].drops, 1)
        equal(b.items["10940"].quantity, 3)
        equal(next(b.locations), nil)
        equal(f.DB.sources["item:10940"], nil)
        equal(f.ActiveDisenchant, nil)
        equal(f.DB.lastObservation.sourceLevel, 0)
        equal(f.DB.lastObservation.totalQuantity, 3)
        f:PrintStatus(); f:PrintLastObservation()
        contains(table.concat(s.messages, "\n"), "disenchant: 1")
        contains(table.concat(s.messages, "\n"), "last: disenchant item 9001 Test Input")
        contains(ForeverDB_Export, "B|item|9001|0|disenchant|1")
        contains(ForeverDB_Export, "I|item|9001|0|disenchant|10940|Test Output|1|3|0|")
        -- In-memory save preparation is testable; real disk persistence is not.
        f:PrepareForSave()
        equal(ForeverDB_Saved.sources["item:9001"].buckets.disenchant.observations, 1)
        s:event("LOOT_CLOSED")
        s:startDisenchant()
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast2", 13262)
        s:event("LOOT_READY")
        equal(b.observations, 2)
        equal(b.items["10940"].quantity, 6)
    end)
end

test("failed/interrupted disenchant clears attribution", function()
    for _, event in ipairs({ "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }) do
        local f, s = setup()
        s:startDisenchant()
        s:event(event, "player", "cast", 13262)
        local expected = event == "UNIT_SPELLCAST_INTERRUPTED"
            and "disenchant-cast-interrupted"
            or "disenchant-cast-failed"
        contains(table.concat(s.messages, "\n"), expected)
        equal(f.PendingDisenchant, nil)
        equal(f:GetActiveDisenchant(), nil)
        equal(f.DisenchantCursorActiveAt, nil)
        s.guid = "GameObject-0-0-0-0-1618-0001"
        s.slots = { { id = 2447, qty = 1 } }
        s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2366)
        s:event("LOOT_READY")
        equal(f.DB.lastObservation.kind, "herbalism")
        equal(f:GetDatabaseStats().byKind.disenchant, nil)
    end
end)

test("missing/expired disenchant targets never arm", function()
    local f, s = setup()
    f:ArmDisenchant()
    equal(f:GetActiveDisenchant(), nil)
    contains(table.concat(s.messages, "\n"), "spell-13262-confirmed-without-target-candidate")
    s:startDisenchant()
    s.now = 113
    f:ArmDisenchant()
    equal(f:GetActiveDisenchant(), nil)
    s:startDisenchant()
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    s.now = 134
    equal(f:GetActiveDisenchant(), nil)
    equal(f:GetDatabaseStats().sourceCount, 0)
end)

test("missing container API does not create a target", function()
    local f, s = setup("missing")
    s:event("CURSOR_CHANGED")
    s:event("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    equal(f.PendingDisenchant, nil)
    equal(f:GetActiveDisenchant(), nil)
    equal(f:GetDatabaseStats().sourceCount, 0)
end)

local function protectedTooltipFixture(f, level)
    local sourceLevel = tonumber(level) or 0
    f.DB.sources[f:SourceKey("creature", 765432, sourceLevel)] = {
        sourceType = "creature",
        sourceId = 765432,
        sourceLevel = sourceLevel,
        buckets = {
            mob = { observations = 1, items = {} },
            skinning = { observations = 0, items = {} },
        },
    }
    local tooltip = { lines = {} }
    function tooltip:AddLine(line) self.lines[#self.lines + 1] = line end
    function tooltip:AddDoubleLine(left, right)
        self.lines[#self.lines + 1] = tostring(left) .. " | " .. tostring(right)
    end
    return tooltip
end

test("ParseSourceGuid still parses an ordinary creature GUID", function()
    local f = setup()
    issecretvalue = function() return false end
    local kind, id = f:ParseSourceGuid("Creature-0-42-0-0-765432-0001")
    equal(kind, "creature")
    equal(id, 765432)
end)

test("ParseSourceGuid skips a secret GUID before strsplit", function()
    local f = setup()
    local secretGuid = "Creature-0-42-0-0-765432-0001"
    issecretvalue = function(value) return rawequal(value, secretGuid) end
    local rawStrsplit = strsplit
    local splitCalls = 0
    strsplit = function(separator, value)
        splitCalls = splitCalls + 1
        if issecretvalue(value) then error("secret GUID reached strsplit") end
        return rawStrsplit(separator, value)
    end
    local kind, id = f:ParseSourceGuid(secretGuid)
    equal(kind, nil)
    equal(id, nil)
    equal(splitCalls, 0)
end)

test("GetSourceNameFromGuid skips a secret GUID before API access", function()
    local f = setup()
    local secretGuid = "Creature-0-42-0-0-765432-0001"
    issecretvalue = function(value) return value == secretGuid end
    local nameCalls = 0
    UnitNameFromGUID = function()
        nameCalls = nameCalls + 1
        return "Test Creature"
    end
    equal(f:GetSourceNameFromGuid(secretGuid), nil)
    equal(nameCalls, 0)
end)

test("loot capture skips a secret target GUID before source-name matching", function()
    local f, s = setup()
    local sourceGuid = "Creature-0-42-0-0-765432-0001"
    local secretTargetGuid = setmetatable({}, {
        __eq = function() error("compared secret target GUID") end,
    })
    local checkedSecret = false
    issecretvalue = function(value)
        if rawequal(value, secretTargetGuid) then
            checkedSecret = true
            return true
        end
        return false
    end
    s.guid = sourceGuid
    s.slots = { { id = 700, qty = 1 } }
    UnitGUID = function(unit)
        if unit == "target" then return secretTargetGuid end
        return nil
    end
    UnitName = function() error("secret target must not be used for name lookup") end

    f:CaptureLootWindow()

    assert(checkedSecret, "target GUID should be classified before matching")
    equal(f.DB.sources["creature:765432:0"].buckets.mob.observations, 1)
end)

test("loot capture skips a secret UnitLevel after safe target GUID match", function()
    local f, s = setup()
    local sourceGuid = "Creature-0-42-0-0-765432-0001"
    local secretLevel = setmetatable({}, {
        __lt = function() error("compared secret target level") end,
    })
    local checkedSecret = false
    issecretvalue = function(value)
        if rawequal(value, secretLevel) then
            checkedSecret = true
            return true
        end
        return false
    end
    s.guid = sourceGuid
    s.slots = { { id = 700, qty = 1 } }
    UnitGUID = function(unit)
        if unit == "target" then return sourceGuid end
        return nil
    end
    UnitLevel = function() return secretLevel end

    f:CaptureLootWindow()

    assert(checkedSecret, "target level should be classified before comparison")
    equal(f.DB.sources["creature:765432:0"].buckets.mob.observations, 1)
end)

test("gathering SENT ignores secret spell-name arguments before matching", function()
    local f, s = setup()
    local secretName = setmetatable({}, {
        __eq = function() error("compared secret spell argument") end,
    })
    local checkedSecret = false
    issecretvalue = function(value)
        if rawequal(value, secretName) then
            checkedSecret = true
            return true
        end
        return false
    end
    C_Spell.GetSpellName = function() return secretName end

    s:event("UNIT_SPELLCAST_SENT", "player", "Cast-secret", secretName)

    assert(checkedSecret, "spell event value should be classified before matching")
    equal(f.PendingGathering, nil)
    equal(f.DB.snapshotRevision, 1)
end)

test("missing issecretvalue API preserves ordinary creature GUID parsing", function()
    local f = setup()
    issecretvalue = nil
    local kind, id = f:ParseSourceGuid("Creature-0-42-0-0-765432-0001")
    equal(kind, "creature")
    equal(id, 765432)
end)

test("unit tooltip enriches normal accessible GUID and level data", function()
    local f, s = setup()
    issecretvalue = function() return false end
    local tooltip = protectedTooltipFixture(f, 12)
    s.tooltipCallbacks.unit(tooltip, {
        guid = "Creature-0-42-0-0-765432-0001",
        level = 12,
    })
    contains(table.concat(tooltip.lines, "\n"), "ForeverDB - local observations")
    contains(table.concat(tooltip.lines, "\n"), "Loot - observed n=1")
end)

test("unit tooltip skips a secret GUID before parsing or tooltip mutation", function()
    local f, s = setup()
    local secretGuid = "Creature-0-42-0-0-765432-0001"
    issecretvalue = function(value) return value == secretGuid end
    local tooltip = protectedTooltipFixture(f, 12)
    s.tooltipCallbacks.unit(tooltip, { guid = secretGuid, level = 12 })
    equal(#tooltip.lines, 0)
end)

test("unit tooltip skips an inaccessible data table before reading fields", function()
    local f, s = setup()
    local protectedData = setmetatable({}, {
        __index = function() error("read protected tooltip data") end,
    })
    issecretvalue = function(value) return rawequal(value, protectedData) end
    local tooltip = protectedTooltipFixture(f, 12)
    s.tooltipCallbacks.unit(tooltip, protectedData)
    equal(#tooltip.lines, 0)
end)

test("unit tooltip skips secret level data", function()
    local f, s = setup()
    local secretLevel = setmetatable({}, {
        __lt = function() error("compared secret level") end,
    })
    issecretvalue = function(value) return value == secretLevel end
    local guid = "Creature-0-42-0-0-765432-0001"
    local tooltip = protectedTooltipFixture(f, 12)
    UnitGUID = function(unit) return unit == "mouseover" and guid or nil end
    UnitLevel = function() return 12 end
    s.tooltipCallbacks.unit(tooltip, { guid = guid, level = secretLevel })
    equal(#tooltip.lines, 0)
end)

test("unit tooltip skips secret UnitGUID results before comparing them", function()
    for _, secretUnit in ipairs({ "mouseover", "target" }) do
        local f, s = setup()
        local guid = "Creature-0-42-0-0-765432-0001"
        local secretGuid = setmetatable({}, {
            __eq = function() error("compared secret UnitGUID") end,
        })
        issecretvalue = function(value) return rawequal(value, secretGuid) end
        local tooltip = protectedTooltipFixture(f, 0)
        UnitGUID = function(unit)
            if unit == secretUnit then return secretGuid end
            if unit == "mouseover" then return "Creature-0-42-0-0-111111-0001" end
        end
        UnitLevel = function() return 12 end
        s.tooltipCallbacks.unit(tooltip, { guid = guid })
        equal(#tooltip.lines, 0)
    end
end)

test("unit tooltip skips secret UnitLevel results before comparison", function()
    local f, s = setup()
    local guid = "Creature-0-42-0-0-765432-0001"
    local secretLevel = setmetatable({}, {
        __lt = function() error("compared secret UnitLevel") end,
    })
    issecretvalue = function(value) return value == secretLevel end
    local tooltip = protectedTooltipFixture(f, 0)
    UnitGUID = function(unit) return unit == "mouseover" and guid or nil end
    UnitLevel = function() return secretLevel end
    s.tooltipCallbacks.unit(tooltip, { guid = guid })
    equal(#tooltip.lines, 0)
end)

test("item tooltip skips a secret player GUID before quest journal lookup", function()
    local f, s = setup()
    local secretGuid = setmetatable({}, {})
    issecretvalue = function(value) return rawequal(value, secretGuid) end
    UnitGUID = function(unit)
        if unit == "player" then return secretGuid end
    end
    f.DB.questJournal = setmetatable({}, {
        __index = function(_, key)
            if rawequal(key, secretGuid) then
                error("secret player GUID used as a table key")
            end
        end,
    })
    C_Item.GetItemNameByID = function(itemId)
        return tonumber(itemId) == 6269 and "Test Disenchant Input" or nil
    end
    f.DB.sources["item:6269"] = {
        sourceType = "item",
        sourceId = 6269,
        sourceLevel = 0,
        name = "Item 6269",
        buckets = {
            disenchant = {
                observations = 1,
                items = {
                    ["10940"] = {
                        itemId = 10940,
                        name = "Strange Dust",
                        drops = 1,
                        quantity = 1,
                        questDrops = 1,
                        questIds = { [90001] = true },
                    },
                },
            },
        },
    }
    f:InvalidateItemSourceIndex()
    local tooltip = { lines = {} }
    function tooltip:AddLine(line) self.lines[#self.lines + 1] = line end
    function tooltip:AddDoubleLine(left, right)
        self.lines[#self.lines + 1] = left .. " " .. right
    end
    s.tooltipCallbacks.item(tooltip, { id = 10940 })
    contains(table.concat(tooltip.lines, "\n"), "Test Input [Disenchant]")
end)

test("missing issecretvalue API keeps ordinary tooltip enrichment functional", function()
    local f, s = setup()
    issecretvalue = nil
    local tooltip = protectedTooltipFixture(f, 12)
    s.tooltipCallbacks.unit(tooltip, {
        guid = "Creature-0-42-0-0-765432-0001",
        level = 12,
    })
    contains(table.concat(tooltip.lines, "\n"), "ForeverDB - local observations")
end)

consolePrint(passed .. " simulated checks passed; live WoW E2E remains PENDING")
