local _, FDB = ...

local disenchantFrame

local DISENCHANT_SPELL_ID = 13262
local TARGET_WINDOW_SECONDS = 10
local CURSOR_CLEAR_GRACE_SECONDS = 0.25
local CANDIDATE_CAST_WINDOW_SECONDS = 2

local function trace(reason)
    FDB:Debug("disenchant:", reason)
end

local function ageMilliseconds(startedAt, endedAt)
    if not startedAt or not endedAt then return "unknown" end
    return tostring(math.floor(math.max(0, endedAt - startedAt) * 1000 + 0.5))
end

local function cursorClassification()
    local mode = FDB.DisenchantCursorMode
        or FDB.DisenchantLastCursorClassification
    local seenAt = FDB.DisenchantCursorClassificationAt
    local now = GetTime and GetTime() or 0
    if mode and seenAt and now - seenAt <= TARGET_WINDOW_SECONDS then
        return mode
    end
    return "not-observed"
end

local function clearCursorOperation()
    FDB.DisenchantCursorActiveAt = nil
    FDB.DisenchantCursorEndedAt = nil
    FDB.DisenchantCursorMode = nil
end

local function clearPendingDisenchant(reason)
    if FDB.PendingDisenchant and reason then
        trace(reason)
    end
    FDB.PendingDisenchant = nil
    FDB.DisenchantTargetAmbiguousAt = nil
end

local function itemIdFromLink(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

local function getContainerItemLink(bag, slot)
    if C_Container and C_Container.GetContainerItemLink then
        return C_Container.GetContainerItemLink(bag, slot)
    end

    if GetContainerItemLink then
        return GetContainerItemLink(bag, slot)
    end
end

local function getContainerItemId(bag, slot)
    if C_Container and C_Container.GetContainerItemID then
        return C_Container.GetContainerItemID(bag, slot)
    end
    if GetContainerItemID then
        return GetContainerItemID(bag, slot)
    end
end

local function itemIdFromTarget(item)
    local itemId = tonumber(item) or itemIdFromLink(item)
    if itemId then return itemId end

    local getItemInfoInstant =
        (C_Item and C_Item.GetItemInfoInstant)
        or GetItemInfoInstant
    if getItemInfoInstant and item ~= nil then
        local ok, resolved = pcall(getItemInfoInstant, item)
        if ok then return tonumber(resolved) end
    end
end

local function getDisenchantCursor()
    if not GetCursorInfo then return false, "unavailable" end

    local cursorType, _, _, spellId =
        GetCursorInfo()

    if cursorType ~= "spell" then
        return false, cursorType and "other-cursor" or "empty"
    end

    if tonumber(spellId) == DISENCHANT_SPELL_ID then
        return true, "spell-id"
    end

    -- Forever's Combined Backpack path may expose an item-targeting spell
    -- cursor without returning the spell ID in GetCursorInfo(). Treat that
    -- only as a candidate; the source is not committed as disenchant until
    -- UNIT_SPELLCAST_SUCCEEDED confirms spell 13262.
    local canTargetItem =
        SpellCanTargetItem
        and SpellCanTargetItem()
    local canTargetItemId =
        SpellCanTargetItemID
        and SpellCanTargetItemID()

    if canTargetItem or canTargetItemId then
        return true, "item-target"
    end

    return false, "other-spell"
end

function FDB:RememberDisenchantTarget(bag, slot, origin)
    local now = GetTime and GetTime() or 0
    origin = origin or "container-use"
    trace("target-callback=" .. origin .. "; cursor=" .. cursorClassification())

    if type(bag) ~= "number"
        or type(slot) ~= "number" then
        trace("target-callback-rejected=invalid-container-location")
        return
    end

    local activeAt = self.DisenchantCursorActiveAt
    local age = activeAt and now - activeAt or nil
    local clearAge = self.DisenchantCursorEndedAt
        and now - self.DisenchantCursorEndedAt or nil
    if activeAt and age > TARGET_WINDOW_SECONDS then
        trace("target-callback-rejected=expired-target-window; cursor-age-ms="
            .. ageMilliseconds(activeAt, now))
        return
    end
    if clearAge and clearAge > CURSOR_CLEAR_GRACE_SECONDS then
        trace("target-callback-rejected=expired-clear-grace; clear-age-ms="
            .. ageMilliseconds(self.DisenchantCursorEndedAt, now))
        return
    end

    local link = getContainerItemLink(bag, slot)
    local containerItemId = getContainerItemId(bag, slot)
    local itemId = tonumber(containerItemId) or itemIdFromLink(link)

    if not itemId then
        trace("target-callback-rejected=item-id-unavailable")
        return
    end

    self:RememberDisenchantItem(
        itemId, link, origin, cursorClassification(), now, true
    )
end

function FDB:RememberDisenchantItem(item, link, origin, cursorMode, now, callbackReported)
    now = now or (GetTime and GetTime() or 0)
    origin = origin or "spell-target-item"
    local activeAt = self.DisenchantCursorActiveAt
    cursorMode = cursorMode or cursorClassification()
    if not callbackReported then
        trace("target-callback=" .. origin .. "; cursor=" .. cursorMode)
    end

    local age = activeAt and now - activeAt or nil
    local clearAge = self.DisenchantCursorEndedAt
        and now - self.DisenchantCursorEndedAt or nil
    if activeAt and age > TARGET_WINDOW_SECONDS then
        trace("target-callback-rejected=expired-target-window; cursor-age-ms="
            .. ageMilliseconds(activeAt, now))
        return
    end
    if clearAge and clearAge > CURSOR_CLEAR_GRACE_SECONDS then
        trace("target-callback-rejected=expired-clear-grace; clear-age-ms="
            .. ageMilliseconds(self.DisenchantCursorEndedAt, now))
        return
    end

    -- A callback can arrive even when this client build never exposed a usable
    -- CURSOR_CHANGED classification. Keep that candidate briefly and require
    -- a successful 13262 cast before it can identify the loot source.
    local itemId = tonumber(item) or itemIdFromLink(link)
    if not itemId then
        trace("target-callback-rejected=item-id-unavailable")
        return
    end

    local previous = self.PendingDisenchant
    if previous then
        local previousAge = now - (previous.at or now)
        if previousAge < 0 or previousAge > CANDIDATE_CAST_WINDOW_SECONDS then
            clearPendingDisenchant("target-candidate-expired-before-replacement; age-ms="
                .. ageMilliseconds(previous.at, now))
        elseif previous.itemId == itemId then
            trace("target-callback=duplicate-same-input-item; original="
                .. tostring(previous.origin or "unknown") .. "; cursor=" .. cursorMode)
            return
        else
            self.PendingDisenchant = nil
            self.DisenchantTargetAmbiguousAt = previous.at
            trace("target-callback-rejected=multiple-input-items; first="
                .. tostring(previous.origin or "unknown") .. "; second=" .. origin)
            return
        end
    end

    if self.DisenchantTargetAmbiguousAt then
        local ambiguousAge = now - self.DisenchantTargetAmbiguousAt
        if ambiguousAge >= 0 and ambiguousAge <= CANDIDATE_CAST_WINDOW_SECONDS then
            trace("target-callback-rejected=ambiguous-input-window; cursor=" .. cursorMode)
            return
        end
        self.DisenchantTargetAmbiguousAt = nil
    end

    local name
    if GetItemInfo then
        name = GetItemInfo(link or itemId)
    end

    self.PendingDisenchant = {
        itemId = itemId,
        name = name,
        link = link,
        at = now,
        cursorMode = cursorMode,
        origin = origin,
        cursorActiveAt = activeAt,
    }
    trace("target-candidate-captured; callback=" .. origin .. "; cursor=" .. cursorMode)
end

function FDB:ArmDisenchant()
    local now = GetTime and GetTime() or 0
    if self.DisenchantTargetAmbiguousAt then
        local ambiguousAge = now - self.DisenchantTargetAmbiguousAt
        if ambiguousAge >= 0 and ambiguousAge <= CANDIDATE_CAST_WINDOW_SECONDS then
            trace("spell-13262-confirmed-after-ambiguous-target-callbacks; age-ms="
                .. ageMilliseconds(self.DisenchantTargetAmbiguousAt, now))
            clearPendingDisenchant()
            clearCursorOperation()
            return
        end
        self.DisenchantTargetAmbiguousAt = nil
    end

    local pending = self.PendingDisenchant
    if not pending then
        trace("spell-13262-confirmed-without-target-candidate; cursor="
            .. cursorClassification())
        clearCursorOperation()
        return
    end

    local candidateAge = now - (pending.at or now)
    if candidateAge < 0 or candidateAge > CANDIDATE_CAST_WINDOW_SECONDS then
        trace("spell-13262-confirmed-but-candidate-rejected=expired-target-window; callback="
            .. tostring(pending.origin or "unknown") .. "; age-ms="
            .. ageMilliseconds(pending.at, now))
        self.PendingDisenchant = nil
        clearCursorOperation()
        return
    end

    trace("spell-13262-confirmed; callback=" .. tostring(pending.origin or "unknown")
        .. "; callback-to-cast-ms=" .. ageMilliseconds(pending.at, now)
        .. "; cursor-at-callback=" .. tostring(pending.cursorMode or "not-observed"))
    pending.at = now
    self.ActiveDisenchant = pending
    self.PendingDisenchant = nil
    clearCursorOperation()
    trace("target-armed-for-loot")
end

function FDB:GetActiveDisenchant()
    local pending = self.ActiveDisenchant
    if not pending then return nil end

    local now = GetTime and GetTime() or pending.at
    if now - (pending.at or 0) > 20 then
        trace("target-expired-before-loot")
        self.ActiveDisenchant = nil
        return nil
    end

    return pending
end

function FDB:ConsumeActiveDisenchant()
    trace("target-consumed-by-loot-window")
    self.ActiveDisenchant = nil
end

local function hookContainerUse()
    if not hooksecurefunc then
        trace("hook-unavailable-hooksecurefunc")
        return
    end

    if C_Container and C_Container.UseContainerItem then
        hooksecurefunc(
            C_Container,
            "UseContainerItem",
            function(bag, slot)
                FDB:RememberDisenchantTarget(
                    bag,
                    slot,
                    "container-use"
                )
            end
        )
        trace("container-hook-installed")
    elseif UseContainerItem then
        hooksecurefunc(
            "UseContainerItem",
            function(bag, slot)
                FDB:RememberDisenchantTarget(
                    bag,
                    slot,
                    "container-use"
                )
            end
        )
        trace("container-hook-installed")
    else
        trace("container-hook-unavailable")
    end

    if SpellTargetItem then
        hooksecurefunc("SpellTargetItem", function(item)
            local itemId = itemIdFromTarget(item)
            FDB:RememberDisenchantItem(
                itemId,
                type(item) == "string" and item or nil,
                "spell-target-item"
            )
        end)
        trace("spell-target-item-hook-installed")
    else
        trace("spell-target-item-hook-unavailable")
    end
end

function FDB:InitializeDisenchantTracker()
    if disenchantFrame then return end

    disenchantFrame = CreateFrame("Frame")
    disenchantFrame:RegisterEvent("CURSOR_CHANGED")
    disenchantFrame:RegisterEvent("ITEM_LOCK_CHANGED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_FAILED")

    disenchantFrame:SetScript(
        "OnEvent",
        function(_, event, unitTarget, arg2, spellId)
            if event == "CURSOR_CHANGED" then
                local active, mode =
                    getDisenchantCursor()
                FDB.DisenchantCursorMode = mode
                FDB.DisenchantLastCursorClassification = mode
                FDB.DisenchantCursorClassificationAt =
                    GetTime and GetTime() or 0
                trace("cursor-classification=" .. tostring(mode or "unknown"))

                if active then
                    -- If the item callback ran before this client reported
                    -- its cursor state, attach the recent candidate to the
                    -- newly observed operation. Older candidates are stale.
                    local candidate = FDB.PendingDisenchant
                    if candidate and not candidate.cursorActiveAt
                        and GetTime and GetTime() - candidate.at
                            <= CANDIDATE_CAST_WINDOW_SECONDS then
                        candidate.cursorActiveAt = GetTime()
                        candidate.cursorMode = mode
                        trace("cursor-classification-followed-target-callback; callback="
                            .. tostring(candidate.origin or "unknown") .. "; age-ms="
                            .. ageMilliseconds(candidate.at, candidate.cursorActiveAt))
                    else
                        clearPendingDisenchant("target-candidate-cleared-by-new-cursor-operation")
                    end
                    FDB.DisenchantCursorActiveAt =
                        GetTime and GetTime() or 0
                    FDB.DisenchantCursorEndedAt = nil
                    if mode == "spell-id" then
                        trace("disenchant-cursor-confirmed-by-spell-id")
                    elseif mode == "item-target" then
                        trace("disenchant-cursor-candidate-item-targetable")
                    end
                elseif mode == "empty" then
                    if FDB.DisenchantCursorActiveAt
                        and not FDB.DisenchantCursorEndedAt then
                        -- The secure item-use API can synchronously clear the
                        -- cursor before its hooksecurefunc post-hook runs.
                        FDB.DisenchantCursorEndedAt =
                            GetTime and GetTime() or 0
                        trace("cursor-ended; candidate="
                            .. (FDB.PendingDisenchant and "present" or "missing"))
                    end
                elseif FDB.DisenchantCursorActiveAt or FDB.PendingDisenchant then
                    -- A non-empty cursor that is not this targeting spell
                    -- means the player replaced/cancelled it.
                    clearPendingDisenchant("target-candidate-cleared-by-unrelated-cursor")
                    clearCursorOperation()
                end
                return
            end

            if event == "ITEM_LOCK_CHANGED" then
                FDB:RememberDisenchantTarget(
                    unitTarget,
                    arg2,
                    "item-lock"
                )
                return
            end

            if unitTarget ~= "player" then
                return
            end

            local completedSpellId = tonumber(spellId)
            if completedSpellId ~= DISENCHANT_SPELL_ID then
                if FDB.PendingDisenchant or FDB.DisenchantCursorActiveAt then
                    if FDB.PendingDisenchant then
                        trace("unrelated-player-spellcast-cleared-target-candidate; cursor="
                            .. cursorClassification())
                    end
                    clearPendingDisenchant()
                    clearCursorOperation()
                end
                return
            end

            if event == "UNIT_SPELLCAST_SUCCEEDED" then
                FDB:ArmDisenchant()
            else
                trace(event == "UNIT_SPELLCAST_FAILED"
                    and "disenchant-cast-failed"
                    or "disenchant-cast-interrupted")
                clearPendingDisenchant()
                FDB.ActiveDisenchant = nil
                clearCursorOperation()
            end
        end
    )

    if not GetCursorInfo then
        trace("cursor-api-unavailable")
    end
    hookContainerUse()
end
