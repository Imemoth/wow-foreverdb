local _, FDB = ...

local SOURCE_LABELS = {
    mob = "Mob",
    skinning = "Skinning",
    mining = "Mining",
    herbalism = "Herbalism",
    chest = "Chest",
    fishing = "Fishing",
    fishing_pool = "Fishing Pool",
    disenchant = "Disenchant",
    gameobject = "Object",
    unknown = "Unknown",
}

local function isSecretValue(value)
    if type(FDB.IsSecretValue) == "function" then
        return FDB:IsSecretValue(value)
    end
    if type(issecretvalue) ~= "function" then return false end
    return issecretvalue(value) == true
end

local function sortedItems(bucket)
    local result = {}
    local observations = bucket and bucket.observations or 0
    if observations <= 0 then return result end

    for _, item in pairs(bucket.items or {}) do
        result[#result + 1] = {
            itemId = item.itemId,
            name = item.name,
            drops = item.drops or 0,
            rate = ((item.drops or 0) / observations) * 100,
            questDrops = item.questDrops or 0,
            questIds = item.questIds or {},
        }
    end

    table.sort(result, function(a, b)
        if (a.questDrops > 0) ~= (b.questDrops > 0) then
            return a.questDrops > 0
        end
        if a.rate == b.rate then
            return (a.name or tostring(a.itemId)) <
                (b.name or tostring(b.itemId))
        end
        return a.rate > b.rate
    end)

    return result
end

local function questLabel(item)
    if (item.questDrops or 0) <= 0 then return "" end
    local ids = {}
    for id in pairs(item.questIds or {}) do ids[#ids+1] = tostring(id) end
    table.sort(ids)
    local labels = {}
    local guid
    if type(UnitGUID) == "function" then
        local playerGuid = UnitGUID("player")
        if not isSecretValue(playerGuid)
            and type(playerGuid) == "string" then
            guid = playerGuid
        end
    end
    local journal = guid
        and FDB.DB
        and FDB.DB.questJournal
        and FDB.DB.questJournal[guid]
    for i=1,math.min(#ids,3) do
        local id=ids[i]
        local record=journal and journal.entries and journal.entries[id]
        labels[#labels+1] = record and record.title and (record.title .. " (#" .. id .. ")") or ("#" .. id)
    end
    local suffix = #labels > 0 and (" - " .. table.concat(labels, ", ")) or ""
    if #ids > 3 then suffix=suffix .. " +" .. tostring(#ids-3) end
    return " [Quest item]" .. suffix
end

local function addBucket(tooltip, title, bucket)
    if not bucket or (bucket.observations or 0) <= 0 then return end

    tooltip:AddLine(title .. " - observed n=" .. tostring(bucket.observations))

    local items = sortedItems(bucket)
    local limit = math.min(#items, 5)

    for i = 1, limit do
        local item = items[i]
        local label = item.name or ("Item #" .. tostring(item.itemId))
        label = label .. questLabel(item)

        tooltip:AddDoubleLine(
            label,
            string.format("%.1f%% (%d)", item.rate, item.drops)
        )
    end

    if #items > limit then
        tooltip:AddLine("+" .. tostring(#items - limit) .. " more observed items")
    end
end

local function wilsonLowerBound(successes, trials)
    if not trials or trials <= 0 then return 0 end

    local z = 1.96
    local p = successes / trials
    local z2 = z * z
    local denominator = 1 + z2 / trials
    local centre = p + z2 / (2 * trials)
    local margin = z * math.sqrt(
        (p * (1 - p) / trials) + (z2 / (4 * trials * trials))
    )

    return (centre - margin) / denominator
end

function FDB:InvalidateItemSourceIndex()
    self.ItemSourceIndex = nil
end

function FDB:BuildItemSourceIndex()
    local index = {}

    for _, source in pairs((self.DB and self.DB.sources) or {}) do
        for kind, bucket in pairs(source.buckets or {}) do
            local observations = bucket.observations or 0

            if observations > 0 then
                for _, item in pairs(bucket.items or {}) do
                    local itemId = tonumber(item.itemId)
                    if itemId then
                        local list = index[itemId]
                        if not list then
                            list = {}
                            index[itemId] = list
                        end

                        local drops = item.drops or 0
                        list[#list + 1] = {
                            sourceType = source.sourceType,
                            sourceId = source.sourceId,
                            sourceLevel = source.sourceLevel or 0,
                            sourceName = source.name,
                            kind = kind,
                            observations = observations,
                            drops = drops,
                            quantity = item.quantity or 0,
                            questDrops = item.questDrops or 0,
                            questIds = item.questIds or {},
                            rate = drops / observations,
                            score = wilsonLowerBound(drops, observations),
                        }
                    end
                end
            end
        end
    end

    for itemId, list in pairs(index) do
        local exactCreature = {}

        for _, source in ipairs(list) do
            if source.sourceType == "creature"
                and source.sourceLevel
                and source.sourceLevel > 0 then
                local key = tostring(source.sourceId)
                    .. ":" .. tostring(source.kind)
                exactCreature[key] = true
            end
        end

        local filtered = {}
        for _, source in ipairs(list) do
            local historicalKey = tostring(source.sourceId)
                .. ":" .. tostring(source.kind)

            local hideHistorical =
                source.sourceType == "creature"
                and (not source.sourceLevel or source.sourceLevel == 0)
                and exactCreature[historicalKey]

            if not hideHistorical then
                filtered[#filtered + 1] = source
            end
        end

        index[itemId] = filtered
    end

    for _, list in pairs(index) do
        table.sort(list, function(a, b)
            if a.score == b.score then
                if a.rate == b.rate then
                    return a.observations > b.observations
                end
                return a.rate > b.rate
            end
            return a.score > b.score
        end)
    end

    self.ItemSourceIndex = index
    return index
end

function FDB:GetItemSources(itemId)
    itemId = tonumber(itemId)
    if not itemId then return {} end

    local index = self.ItemSourceIndex or self:BuildItemSourceIndex()
    return index[itemId] or {}
end

local function sourceDisplayName(source)
    if source.kind == "fishing" then
        local zone = source.sourceName
        if not zone or zone == "" then zone = "Unknown zone" end
        return "Fishing - " .. zone
    end

    if source.kind == "fishing_pool" then
        local pool = source.sourceName
        if not pool or pool == "" then pool = "Fishing Pool" end
        return pool .. " [Fishing Pool]"
    end

    if source.kind == "disenchant" then
        local item = FDB:ResolveItemName(source.sourceId, nil, true)
            or source.sourceName
        if not item or item == "" then
            item = "Item #" .. tostring(source.sourceId)
        end
        return item .. " [Disenchant]"
    end

    local name = source.sourceName
    if not name or name == "" then
        if source.sourceType == "creature" then
            name = "Creature #" .. tostring(source.sourceId)
        elseif source.sourceType == "item" then
            name = "Item #" .. tostring(source.sourceId)
        else
            name = "Object #" .. tostring(source.sourceId)
        end
    end

    local kind = SOURCE_LABELS[source.kind] or source.kind or "Source"

    if source.sourceType == "creature" then
        local levelText = (source.sourceLevel and source.sourceLevel > 0)
            and ("Lvl " .. tostring(source.sourceLevel))
            or "Lvl ?"
        return name .. " (" .. levelText .. ") [" .. kind .. "]"
    end

    return name .. " [" .. kind .. "]"
end

function FDB:PrintItemSources(itemId, limit)
    local sources = self:GetItemSources(itemId)
    limit = limit or 20

    print("|cff7dd3fcForeverDB|r item", itemId, "- observed sources:", #sources)

    if #sources == 0 then
        print("No local observations yet.")
        return
    end

    for i = 1, math.min(#sources, limit) do
        local source = sources[i]
        print(
            i .. ".",
            sourceDisplayName(source)
                .. questLabel(source),
            string.format("%.1f%%", source.rate * 100),
            "n=" .. tostring(source.observations),
            "drops=" .. tostring(source.drops)
        )
    end
end

local function resolveItemId(tooltip, data)
    if data then
        if type(data.id) == "number" and data.id > 0 then
            return data.id
        end

        if type(data.hyperlink) == "string" then
            local id = tonumber(data.hyperlink:match("item:(%d+)"))
            if id then return id end
        end
    end

    if tooltip and tooltip.GetItem then
        local _, link = tooltip:GetItem()
        if type(link) == "string" then
            return tonumber(link:match("item:(%d+)"))
        end
    end

    return nil
end

local function enrichItemTooltip(tooltip, data)
    if not FDB.DB then return end

    local itemId = resolveItemId(tooltip, data)
    if not itemId then return end

    local sources = FDB:GetItemSources(itemId)
    if #sources == 0 then return end

    local limit = IsAltKeyDown and IsAltKeyDown() and 5 or 3
    limit = math.min(limit, #sources)

    tooltip:AddLine(" ")
    tooltip:AddLine("ForeverDB - local sources")

    for i = 1, limit do
        local source = sources[i]
        tooltip:AddDoubleLine(
            sourceDisplayName(source) .. questLabel(source),
            string.format("%.1f%%  n=%d", source.rate * 100, source.observations)
        )
    end

    if #sources > limit then
        if limit < 5 then
            tooltip:AddLine("Hold Alt: show top 5")
        else
            tooltip:AddLine("+" .. tostring(#sources - limit) .. " more local sources")
        end
    end
end

local function enrichUnitTooltip(tooltip, data)
    if not FDB.DB or isSecretValue(data) or type(data) ~= "table" then
        return
    end

    local guid = data.guid
    if isSecretValue(guid) or type(guid) ~= "string" or guid == "" then
        return
    end

    local dataLevel = data.level
    if isSecretValue(dataLevel) then return end

    local sourceType, sourceId = FDB:ParseSourceGuid(guid)
    if sourceType ~= "creature" or not sourceId then return end

    local sourceLevel
    if type(dataLevel) == "number" and dataLevel > 0 then
        sourceLevel = dataLevel
    elseif type(UnitGUID) == "function" and type(UnitLevel) == "function" then
        local mouseoverGuid = UnitGUID("mouseover")
        if isSecretValue(mouseoverGuid) then return end

        local unit
        if mouseoverGuid == guid then
            unit = "mouseover"
        else
            local targetGuid = UnitGUID("target")
            if isSecretValue(targetGuid) then return end
            if targetGuid == guid then unit = "target" end
        end

        if unit then
            local level = UnitLevel(unit)
            if isSecretValue(level) then return end
            if type(level) == "number" and level > 0 then
                sourceLevel = level
            end
        end
    end

    local source = FDB.DB.sources[
        FDB:SourceKey("creature", sourceId, sourceLevel or 0)
    ]
    if not source then return end

    tooltip:AddLine(" ")
    tooltip:AddLine("ForeverDB - local observations")
    addBucket(tooltip, "Loot", source.buckets and source.buckets.mob)
    addBucket(tooltip, "Skinning", source.buckets and source.buckets.skinning)
end

function FDB:InitializeTooltip()
    local modern = TooltipDataProcessor
        and TooltipDataProcessor.AddTooltipPostCall
        and Enum
        and Enum.TooltipDataType

    if modern then
        if Enum.TooltipDataType.Unit then
            TooltipDataProcessor.AddTooltipPostCall(
                Enum.TooltipDataType.Unit,
                enrichUnitTooltip
            )
        end

        if Enum.TooltipDataType.Item then
            TooltipDataProcessor.AddTooltipPostCall(
                Enum.TooltipDataType.Item,
                enrichItemTooltip
            )
        end

        return
    end

    if GameTooltip and GameTooltip.HookScript then
        GameTooltip:HookScript("OnTooltipSetUnit", function(tooltip)
            local _, unit = tooltip:GetUnit()
            if not unit then return end
            enrichUnitTooltip(tooltip, { guid = UnitGUID(unit) })
        end)

        GameTooltip:HookScript("OnTooltipSetItem", function(tooltip)
            enrichItemTooltip(tooltip, nil)
        end)
    end
end
