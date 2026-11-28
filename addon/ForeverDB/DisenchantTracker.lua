local _, FDB = ...

local disenchantFrame

local DISENCHANT_SPELL_ID = 13262
local TARGET_WINDOW_SECONDS = 10
local CURSOR_CLEAR_GRACE_SECONDS = 0.25

local function trace(reason)
    FDB:Debug("disenchant:", reason)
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
    if type(bag) ~= "number"
        or type(slot) ~= "number" then
        trace("target-rejected-invalid-container-location")
        return
    end

    local now = GetTime and GetTime() or 0
    local activeAt = self.DisenchantCursorActiveAt
    local cursorMode = self.DisenchantCursorMode

    local age = activeAt and now - activeAt
    local clearAge = self.DisenchantCursorEndedAt
        and now - self.DisenchantCursorEndedAt
    if not activeAt
        or age > TARGET_WINDOW_SECONDS
        or (clearAge and clearAge > CURSOR_CLEAR_GRACE_SECONDS) then
        trace("target-rejected-no-recent-disenchant-cursor")
        return
    end

    local link = getContainerItemLink(bag, slot)
    local containerItemId = getContainerItemId(bag, slot)
    local itemId = tonumber(containerItemId) or itemIdFromLink(link)

    if not itemId then
        trace("target-rejected-container-item-id-unavailable")
        return
    end

    self:RememberDisenchantItem(itemId, link, origin, cursorMode, now)
end

function FDB:RememberDisenchantItem(item, link, origin, cursorMode, now)
    now = now or (GetTime and GetTime() or 0)
    local activeAt = self.DisenchantCursorActiveAt
    cursorMode = cursorMode or self.DisenchantCursorMode
    local age = activeAt and now - activeAt
    local clearAge = self.DisenchantCursorEndedAt
        and now - self.DisenchantCursorEndedAt

    if not activeAt
        or age > TARGET_WINDOW_SECONDS
        or (clearAge and clearAge > CURSOR_CLEAR_GRACE_SECONDS) then
        trace("target-rejected-no-recent-disenchant-cursor")
        return
    end

    local itemId = tonumber(item) or itemIdFromLink(link)
    if not itemId then
        trace("target-rejected-item-id-unavailable")
        return
    end

    if self.DisenchantTargetAmbiguousAt == activeAt then
        trace("target-rejected-multiple-input-items")
        return
    end

    local previous = self.PendingDisenchant
    if previous then
        if previous.itemId == itemId then
            trace("duplicate-target-signal-same-input-item")
            return
        end
        self.PendingDisenchant = nil
        self.DisenchantTargetAmbiguousAt = activeAt
        trace("target-rejected-multiple-input-items")
        return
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
    }
    trace(origin == "spell-target-item"
        and "target-captured-spell-target-item"
        or origin == "item-lock"
        and "target-captured-item-lock"
        or "target-captured-container-use")
end

function FDB:ArmDisenchant()
    if self.DisenchantTargetAmbiguousAt
        and self.DisenchantTargetAmbiguousAt == self.DisenchantCursorActiveAt then
        trace("spell-succeeded-multiple-targets")
        self.PendingDisenchant = nil
        self.DisenchantTargetAmbiguousAt = nil
        self.DisenchantCursorActiveAt = nil
        self.DisenchantCursorEndedAt = nil
        self.DisenchantCursorMode = nil
        return
    end

    local pending = self.PendingDisenchant
    if not pending then
        trace(self.DisenchantCursorActiveAt
            and "spell-succeeded-target-missing-target-hook-not-observed"
            or "spell-succeeded-target-missing-cursor-not-detected")
        return
    end

    local now = GetTime and GetTime() or 0
    if now - (pending.at or 0) > 12 then
        trace("target-expired-before-spell-success")
        self.PendingDisenchant = nil
        return
    end

    pending.at = now
    self.ActiveDisenchant = pending
    self.PendingDisenchant = nil
    self.DisenchantCursorActiveAt = nil
    self.DisenchantCursorEndedAt = nil
    self.DisenchantCursorMode = nil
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

                if active then
                    -- A newly selected cursor begins a distinct targeting
                    -- operation. Never carry a previous candidate forward.
                    FDB.PendingDisenchant = nil
                    FDB.DisenchantCursorActiveAt =
                        GetTime and GetTime() or 0
                    FDB.DisenchantCursorEndedAt = nil
                    FDB.DisenchantTargetAmbiguousAt = nil
                    FDB.DisenchantCursorMode = mode
                    trace(mode == "spell-id"
                        and "disenchant-cursor-confirmed-by-spell-id"
                        or "disenchant-cursor-candidate-item-targetable")
                elseif mode == "empty" then
                    local pending = FDB.PendingDisenchant
                    if FDB.DisenchantCursorActiveAt
                        and not FDB.DisenchantCursorEndedAt then
                        -- The secure item-use API can synchronously clear the
                        -- cursor before its hooksecurefunc post-hook runs.
                        FDB.DisenchantCursorEndedAt =
                            GetTime and GetTime() or 0
                        trace(FDB.PendingDisenchant
                            and "cursor-ended-after-target-awaiting-cast-confirmation"
                            or "cursor-ended-awaiting-target-hook")
                    end
                elseif FDB.DisenchantCursorActiveAt then
                    -- A non-empty cursor that is not this targeting spell
                    -- means the player replaced/cancelled it.
                    if FDB.PendingDisenchant then
                        FDB.PendingDisenchant = nil
                        trace("target-cleared-by-unrelated-cursor")
                    end
                    FDB.DisenchantCursorActiveAt = nil
                    FDB.DisenchantCursorEndedAt = nil
                    FDB.DisenchantCursorMode = nil
                    FDB.DisenchantTargetAmbiguousAt = nil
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
                local pending = FDB.PendingDisenchant
                if pending then
                    trace("target-cleared-by-unrelated-spellcast")
                    FDB.PendingDisenchant = nil
                    FDB.DisenchantCursorActiveAt = nil
                    FDB.DisenchantCursorEndedAt = nil
                    FDB.DisenchantCursorMode = nil
                    FDB.DisenchantTargetAmbiguousAt = nil
                end
                return
            end

            if event == "UNIT_SPELLCAST_SUCCEEDED" then
                FDB:ArmDisenchant()
            else
                trace(event == "UNIT_SPELLCAST_FAILED"
                    and "disenchant-cast-failed"
                    or "disenchant-cast-interrupted")
                FDB.PendingDisenchant = nil
                FDB.ActiveDisenchant = nil
                FDB.DisenchantCursorActiveAt = nil
                FDB.DisenchantCursorEndedAt = nil
                FDB.DisenchantCursorMode = nil
                FDB.DisenchantTargetAmbiguousAt = nil
            end
        end
    )

    if not GetCursorInfo then
        trace("cursor-api-unavailable")
    end
    hookContainerUse()
end
