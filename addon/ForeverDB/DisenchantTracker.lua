local _, FDB = ...

local disenchantFrame

local DISENCHANT_SPELL_ID = 13262
local TARGET_WINDOW_SECONDS = 10
local CURSOR_CLEAR_GRACE_SECONDS = 0.25
local CANDIDATE_FRESHNESS_SECONDS = 6
local MAX_CAST_LIFETIME_SECONDS = 8
local CONFIRMED_LOOT_WINDOW_SECONDS = 20
local CLEANUP_INTERVAL_SECONDS = 0.25
local DEBUG_BUFFER_LIMIT = 16
local DEBUG_BUFFER_MAX_AGE_SECONDS = 10
local DEBUG_OPERATION_WINDOW_SECONDS = MAX_CAST_LIFETIME_SECONDS
local DEBUG_OPERATION_OUTPUT_LIMIT = 32
local DEBUG_REASON_MAX_LENGTH = 240

local function debugNow()
    return GetTime and GetTime() or 0
end

local function clearDebugBuffer()
    FDB.DisenchantDebugBuffer = nil
end

local function emitTrace(reason)
    local operation = FDB.DisenchantDebugOperation
    if not operation or operation.emitted[reason]
        or operation.count >= DEBUG_OPERATION_OUTPUT_LIMIT then
        return
    end
    operation.emitted[reason] = true
    operation.count = operation.count + 1
    FDB:Debug("disenchant:", reason)
end

-- Raw callback diagnostics stay in bounded process-local memory until a
-- verified Disenchant cursor or spell event establishes an operation. This
-- function never reads or mutates collector/SavedVariables state.
local function trace(reason, bufferBeforeConfirmation)
    if FDB.DEBUG ~= true then
        FDB.DisenchantDebugOperation = nil
        clearDebugBuffer()
        return
    end
    reason = tostring(reason or "unknown")
    if #reason > DEBUG_REASON_MAX_LENGTH then
        reason = reason:sub(1, DEBUG_REASON_MAX_LENGTH)
    end

    local now = debugNow()
    local operation = FDB.DisenchantDebugOperation
    if operation then
        if now <= operation.expiresAt then
            emitTrace(reason)
            return
        end
        FDB.DisenchantDebugOperation = nil
    end

    if bufferBeforeConfirmation == false then return end
    local buffer = FDB.DisenchantDebugBuffer or {}
    FDB.DisenchantDebugBuffer = buffer
    for index = #buffer, 1, -1 do
        local entry = buffer[index]
        local age = now - entry.at
        if age < 0 or age > DEBUG_BUFFER_MAX_AGE_SECONDS then
            table.remove(buffer, index)
        elseif entry.reason == reason then
            return
        end
    end
    if #buffer >= DEBUG_BUFFER_LIMIT then table.remove(buffer, 1) end
    buffer[#buffer + 1] = { at = now, reason = reason }
end

local function ageMilliseconds(startedAt, endedAt)
    if not startedAt or not endedAt then return "unknown" end
    return tostring(math.floor((endedAt - startedAt) * 1000 + 0.5))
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
        FDB.LastRejectedDisenchant = {
            itemId = FDB.PendingDisenchant.itemId,
            at = GetTime and GetTime() or FDB.PendingDisenchant.at,
            bag = FDB.PendingDisenchant.bag,
            slot = FDB.PendingDisenchant.slot,
            operationId = FDB.PendingDisenchant.operationId,
        }
    end
    FDB.PendingDisenchant = nil
    FDB.DisenchantTargetAmbiguousAt = nil
    if not FDB.CastingDisenchant and not FDB.DisenchantDebugOperation then
        clearDebugBuffer()
    end
end

local function clearDisenchantCast(reason)
    if FDB.CastingDisenchant and reason then
        trace(reason)
        if FDB.CastingDisenchant.candidate then
            FDB.LastRejectedDisenchant = {
                itemId = FDB.CastingDisenchant.candidate.itemId,
                at = GetTime and GetTime() or FDB.CastingDisenchant.startedAt,
                bag = FDB.CastingDisenchant.candidate.bag,
                slot = FDB.CastingDisenchant.candidate.slot,
                operationId = FDB.CastingDisenchant.candidate.operationId,
            }
        end
    end
    FDB.CastingDisenchant = nil
    if not FDB.DisenchantDebugOperation then clearDebugBuffer() end
end

local function isFreshCandidate(candidate, now)
    if not candidate or not candidate.at then return false end
    local age = now - candidate.at
    return age >= 0 and age <= CANDIDATE_FRESHNESS_SECONDS
end

local function beginDebugOperation(candidate)
    if FDB.DEBUG ~= true then
        FDB.DisenchantDebugOperation = nil
        clearDebugBuffer()
        return
    end

    local now = debugNow()
    local current = FDB.DisenchantDebugOperation
    if current and now <= current.expiresAt then return end

    FDB.DisenchantDebugOperation = {
        expiresAt = now + DEBUG_OPERATION_WINDOW_SECONDS,
        emitted = {},
        count = 0,
    }

    local buffer = FDB.DisenchantDebugBuffer or {}
    if isFreshCandidate(candidate, now) then
        for _, entry in ipairs(buffer) do
            local age = now - entry.at
            if age >= 0 and age <= DEBUG_BUFFER_MAX_AGE_SECONDS
                and entry.reason ~= "cursor-classification=empty" then
                emitTrace(entry.reason)
            end
        end
    end
    clearDebugBuffer()
end

local function endDebugOperation()
    FDB.DisenchantDebugOperation = nil
    clearDebugBuffer()
end

local function expireDebugDiagnostics(now)
    if FDB.DEBUG ~= true then
        FDB.DisenchantDebugOperation = nil
        clearDebugBuffer()
        return
    end
    local operation = FDB.DisenchantDebugOperation
    if operation and now > operation.expiresAt then
        FDB.DisenchantDebugOperation = nil
    end

    local buffer = FDB.DisenchantDebugBuffer
    if not buffer then return end
    for index = #buffer, 1, -1 do
        local age = now - buffer[index].at
        if age < 0 or age > DEBUG_BUFFER_MAX_AGE_SECONDS then
            table.remove(buffer, index)
        end
    end
    if #buffer == 0 then clearDebugBuffer() end
end

local function castEventIdentity(arg2, arg3)
    -- The target Forever client exposes (unit, castGUID, spellID, ...),
    -- matching its generated 1.60.1 event docs. Accept a numeric spell ID
    -- in arg2 as a defensive legacy variant, without guessing from names.
    local castGuid = type(arg2) == "string" and arg2 or nil
    local spellId = tonumber(arg3) or tonumber(arg2)
    return castGuid, spellId
end

local function sameCast(first, castGuid)
    if not first or not castGuid or not first.castGuid then return true end
    return first.castGuid == castGuid
end

local function itemIdFromLink(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

local function refreshCandidateName(candidate, itemId)
    if not candidate or candidate.itemId ~= itemId then return false end
    local name = FDB:ResolveItemName(candidate.itemId, candidate.link, false)
    if not name then return false end
    candidate.name = name
    return true
end

local function refreshActiveItemNames(itemId)
    local updated = false
    if refreshCandidateName(FDB.PendingDisenchant, itemId) then updated = true end
    if FDB.CastingDisenchant
        and refreshCandidateName(FDB.CastingDisenchant.candidate, itemId) then
        updated = true
    end
    if refreshCandidateName(FDB.ActiveDisenchant, itemId) then updated = true end
    if updated then trace("input-item-name-resolved-for-active-operation", false) end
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
    -- the 13262 cast lifecycle is confirmed by its success event.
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

    local linkId = itemIdFromLink(link)
    if linkId and linkId ~= itemId then
        trace("target-callback-rejected=item-link-id-mismatch")
        return
    end

    self:RememberDisenchantItem(
        itemId, link, origin, cursorClassification(), now, true, bag, slot
    )
end

function FDB:RememberDisenchantItem(item, link, origin, cursorMode, now, callbackReported, targetBag, targetSlot)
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
    -- CURSOR_CHANGED classification. Candidate identity alone is never enough:
    -- a bounded 13262 cast lifecycle must confirm the operation.
    local itemId = tonumber(item) or itemIdFromLink(link)
    if not itemId then
        trace("target-callback-rejected=item-id-unavailable")
        return
    end

    if self.ActiveDisenchant then
        return
    end

    if origin == "item-lock" then
        -- Item locks also fire for ordinary bag updates, including after a
        -- Disenchant result has already been consumed. They can identify a
        -- target only while a relevant cursor or confirmed 13262 cast exists.
        -- A duplicate of the secure container-use hook is harmless and is
        -- accepted as a duplicate only for that same candidate and slot.
        local pending = self.PendingDisenchant
        local sameContainerOperation = isFreshCandidate(pending, now)
            and pending.origin == "container-use"
            and pending.itemId == itemId
            and pending.bag == targetBag
            and pending.slot == targetSlot
        local cast = self.CastingDisenchant
        local castIsCurrent = cast and now >= cast.startedAt
            and now - cast.startedAt <= MAX_CAST_LIFETIME_SECONDS
        local cursorIsCurrent = activeAt ~= nil
            and now >= activeAt
            and now - activeAt <= TARGET_WINDOW_SECONDS
        local cursorClearIsCurrent = clearAge ~= nil
            and clearAge >= 0
            and clearAge <= CURSOR_CLEAR_GRACE_SECONDS
        if not sameContainerOperation and not castIsCurrent
            and not cursorIsCurrent and not cursorClearIsCurrent then
            return
        end
    end

    local candidate = self.CastingDisenchant
    if candidate then
        if candidate.stoppedAt then
            clearDisenchantCast("target-callback-rejected=cast-already-stopped")
            clearPendingDisenchant()
            return
        end
        local castAge = now - candidate.startedAt
        if castAge < 0 or castAge > MAX_CAST_LIFETIME_SECONDS then
            clearDisenchantCast("cast-expired-before-target-callback; cast-age-ms="
                .. ageMilliseconds(candidate.startedAt, now))
            candidate = nil
        end
    end

    local function makeCandidate()
        return {
            itemId = itemId,
            name = self:ResolveItemName(itemId, link, true),
            link = link,
            at = now,
            cursorMode = cursorMode,
            origin = origin,
            cursorActiveAt = activeAt,
            bag = targetBag,
            slot = targetSlot,
            operationId = self:NextDisenchantOperationId(),
        }
    end

    if candidate then
        if candidate.ambiguous then
            trace("target-callback-rejected=ambiguous-input-window; cursor=" .. cursorMode)
            return
        end
        if candidate.candidate then
            if candidate.candidate.itemId == itemId then
                trace("target-callback=duplicate-same-input-item; original="
                    .. tostring(candidate.candidate.origin or "unknown")
                    .. "; cursor=" .. cursorMode)
                return
            end
            local rejectedCandidate = candidate.candidate
            candidate.candidate = nil
            candidate.ambiguous = true
            self.LastRejectedDisenchant = {
                itemId = rejectedCandidate.itemId,
                at = now,
                bag = rejectedCandidate.bag,
                slot = rejectedCandidate.slot,
                operationId = rejectedCandidate.operationId,
            }
            trace("target-callback-rejected=multiple-input-items-during-cast; second=" .. origin)
            return
        end

        candidate.candidate = makeCandidate()
        trace("target-candidate-attached-to-cast; callback=" .. origin
            .. "; cursor=" .. cursorMode
            .. "; cast-age-ms=" .. ageMilliseconds(candidate.startedAt, now))
        return
    end

    local previous = self.PendingDisenchant
    if previous then
        local previousAge = now - (previous.at or now)
        if previousAge < 0 or previousAge > CANDIDATE_FRESHNESS_SECONDS then
            clearPendingDisenchant("target-candidate-expired-before-replacement; age-ms="
                .. ageMilliseconds(previous.at, now))
        elseif previous.itemId == itemId then
            trace("target-callback=duplicate-same-input-item; original="
                .. tostring(previous.origin or "unknown") .. "; cursor=" .. cursorMode)
            return
        else
            self.PendingDisenchant = nil
            self.DisenchantTargetAmbiguousAt = previous.at
            self.LastRejectedDisenchant = {
                itemId = previous.itemId,
                at = now,
                bag = previous.bag,
                slot = previous.slot,
                operationId = previous.operationId,
            }
            trace("target-callback-rejected=multiple-input-items; first="
                .. tostring(previous.origin or "unknown") .. "; second=" .. origin)
            return
        end
    end

    if self.DisenchantTargetAmbiguousAt then
        local ambiguousAge = now - self.DisenchantTargetAmbiguousAt
        if ambiguousAge >= 0 and ambiguousAge <= CANDIDATE_FRESHNESS_SECONDS then
            trace("target-callback-rejected=ambiguous-input-window; cursor=" .. cursorMode)
            return
        end
        self.DisenchantTargetAmbiguousAt = nil
    end

    self.PendingDisenchant = makeCandidate()
    trace("target-candidate-captured; callback=" .. origin .. "; cursor=" .. cursorMode)
end

function FDB:BeginDisenchantCast(castGuid)
    local now = GetTime and GetTime() or 0

    if self.ActiveDisenchant then
        return
    end

    local diagnosticCandidate = self.PendingDisenchant
    if not diagnosticCandidate and self.DisenchantTargetAmbiguousAt then
        diagnosticCandidate = { at = self.DisenchantTargetAmbiguousAt }
    end
    beginDebugOperation(diagnosticCandidate)

    local priorCast = self.CastingDisenchant
    if priorCast then
        local priorAge = now - priorCast.startedAt
        if priorAge >= 0 and priorAge <= MAX_CAST_LIFETIME_SECONDS then
            clearDisenchantCast("cast-start-rejected=overlapping-disenchant-casts")
            clearPendingDisenchant("target-candidate-cleared-by-overlapping-cast")
            self.DisenchantTargetAmbiguousAt = now
            return
        end
        clearDisenchantCast("cast-expired-before-new-cast")
    end

    local ambiguous = false
    if self.DisenchantTargetAmbiguousAt then
        local ambiguousAge = now - self.DisenchantTargetAmbiguousAt
        if ambiguousAge >= 0 and ambiguousAge <= CANDIDATE_FRESHNESS_SECONDS then
            trace("spell-13262-cast-started-after-ambiguous-target-callbacks; age-ms="
                .. ageMilliseconds(self.DisenchantTargetAmbiguousAt, now))
            ambiguous = true
        end
        self.DisenchantTargetAmbiguousAt = nil
    end

    local pending = self.PendingDisenchant
    if pending then
        local candidateAge = now - (pending.at or now)
        if candidateAge < 0 or candidateAge > CANDIDATE_FRESHNESS_SECONDS then
            clearPendingDisenchant("candidate-rejected=expired-target-window-before-cast; age-ms="
                .. ageMilliseconds(pending.at, now))
            pending = nil
        end
    end

    self.CastingDisenchant = {
        startedAt = now,
        castGuid = castGuid,
        candidate = pending,
        ambiguous = ambiguous,
    }
    self.PendingDisenchant = nil
    self.DisenchantTargetAmbiguousAt = nil
    trace("spell-13262-cast-started; candidate=" .. (pending and "present" or "missing")
        .. "; callback=" .. tostring(pending and pending.origin or "unknown")
        .. "; candidate-age-ms=" .. (pending and ageMilliseconds(pending.at, now) or "unavailable")
        .. "; cast-guid=" .. (castGuid and "available" or "unavailable")
        .. "; cursor=" .. cursorClassification())
    clearCursorOperation()
end

function FDB:NextDisenchantOperationId()
    self.DisenchantOperationSequence = (self.DisenchantOperationSequence or 0) + 1
    return self.DisenchantOperationSequence
end

function FDB:ArmDisenchant(castGuid)
    local now = GetTime and GetTime() or 0
    if self.ActiveDisenchant then
        return
    end

    local casting = self.CastingDisenchant
    local diagnosticCandidate = casting and casting.candidate
        or self.PendingDisenchant
    if not diagnosticCandidate and self.DisenchantTargetAmbiguousAt then
        diagnosticCandidate = { at = self.DisenchantTargetAmbiguousAt }
    end
    beginDebugOperation(diagnosticCandidate)
    local candidate
    local correlation
    if casting then
        local castAge = now - casting.startedAt
        if castAge < 0 or castAge > MAX_CAST_LIFETIME_SECONDS then
            clearDisenchantCast("cast-rejected=expired-cast-lifetime; cast-age-ms="
                .. ageMilliseconds(casting.startedAt, now))
            self.PendingDisenchant = nil
            clearCursorOperation()
            return
        end
        if not sameCast(casting, castGuid) then
            clearDisenchantCast("cast-rejected=cast-identity-mismatch")
            self.PendingDisenchant = nil
            clearCursorOperation()
            return
        end
        if casting.ambiguous then
            clearDisenchantCast("cast-rejected=ambiguous-input")
            clearCursorOperation()
            return
        end
        candidate = casting.candidate
        correlation = "cast-start"
    else
        if self.DisenchantTargetAmbiguousAt then
            local ambiguousAge = now - self.DisenchantTargetAmbiguousAt
            if ambiguousAge >= 0 and ambiguousAge <= CANDIDATE_FRESHNESS_SECONDS then
                trace("spell-13262-confirmed-after-ambiguous-target-callbacks; age-ms="
                    .. ageMilliseconds(self.DisenchantTargetAmbiguousAt, now))
                clearPendingDisenchant()
                clearCursorOperation()
                return
            end
            self.DisenchantTargetAmbiguousAt = nil
        end
        candidate = self.PendingDisenchant
        correlation = "bounded-fallback"
        if candidate and not isFreshCandidate(candidate, now) then
            trace("spell-13262-confirmed-but-candidate-rejected=expired-target-window; callback="
                .. tostring(candidate.origin or "unknown") .. "; age-ms="
                .. ageMilliseconds(candidate.at, now))
            self.LastRejectedDisenchant = {
                itemId = candidate.itemId,
                at = now,
                bag = candidate.bag,
                slot = candidate.slot,
                operationId = candidate.operationId,
            }
            self.PendingDisenchant = nil
            clearCursorOperation()
            return
        end
    end

    if not candidate then
        trace("spell-13262-confirmed-without-target-candidate; correlation=" .. correlation
            .. "; cursor=" .. cursorClassification())
        self.CastingDisenchant = nil
        clearCursorOperation()
        return
    end

    trace("spell-13262-confirmed; correlation=" .. correlation
        .. "; callback=" .. tostring(candidate.origin or "unknown")
        .. "; candidate-age-ms=" .. ageMilliseconds(candidate.at, now)
        .. "; cast-age-ms=" .. (casting and ageMilliseconds(casting.startedAt, now) or "unavailable")
        .. "; cursor-at-callback=" .. tostring(candidate.cursorMode or "not-observed"))
    candidate.confirmedAt = now
    self.ActiveDisenchant = candidate
    self.PendingDisenchant = nil
    self.CastingDisenchant = nil
    self.DisenchantTargetAmbiguousAt = nil
    clearCursorOperation()
    trace("target-armed-for-loot")
end

function FDB:GetActiveDisenchant()
    local pending = self.ActiveDisenchant
    if not pending then return nil end

    local now = GetTime and GetTime() or pending.at
    if now - (pending.confirmedAt or pending.at or 0) > CONFIRMED_LOOT_WINDOW_SECONDS then
        trace("target-expired-before-loot", false)
        self.LastRejectedDisenchant = {
            itemId = pending.itemId,
            at = now,
        }
        self.ActiveDisenchant = nil
        return nil
    end

    if not pending.name then
        pending.name = self:ResolveItemName(pending.itemId, pending.link, true)
    end

    return pending
end

function FDB:ConsumeActiveDisenchant()
    trace("target-consumed-by-loot-window", false)
    if self.ActiveDisenchant then
        self.LastConsumedDisenchant = {
            itemId = self.ActiveDisenchant.itemId,
            at = GetTime and GetTime() or self.ActiveDisenchant.confirmedAt,
            bag = self.ActiveDisenchant.bag,
            slot = self.ActiveDisenchant.slot,
            operationId = self.ActiveDisenchant.operationId,
        }
    end
    self.ActiveDisenchant = nil
end

local function cleanupExpiredDisenchantState(now)
    local pending = FDB.PendingDisenchant
    if pending and (now < pending.at
        or now - pending.at > CANDIDATE_FRESHNESS_SECONDS) then
        clearPendingDisenchant("target-candidate-expired-without-follow-up-event")
    end

    local casting = FDB.CastingDisenchant
    if casting and (now < casting.startedAt
        or now - casting.startedAt > MAX_CAST_LIFETIME_SECONDS) then
        clearDisenchantCast("cast-expired-without-follow-up-event")
    end

    local active = FDB.ActiveDisenchant
    if active and (now < (active.confirmedAt or active.at or now)
        or now - (active.confirmedAt or active.at or now)
            > CONFIRMED_LOOT_WINDOW_SECONDS) then
        trace("target-expired-before-loot", false)
        FDB.LastRejectedDisenchant = {
            itemId = active.itemId,
            at = now,
            bag = active.bag,
            slot = active.slot,
            operationId = active.operationId,
        }
        FDB.ActiveDisenchant = nil
    end

    local cursorAt = FDB.DisenchantCursorActiveAt
    if cursorAt and (now < cursorAt
        or now - cursorAt > TARGET_WINDOW_SECONDS) then
        clearCursorOperation()
    end

    local ambiguousAt = FDB.DisenchantTargetAmbiguousAt
    if ambiguousAt and (now < ambiguousAt
        or now - ambiguousAt > CANDIDATE_FRESHNESS_SECONDS) then
        FDB.DisenchantTargetAmbiguousAt = nil
    end
end

local function hookContainerUse()
    if not hooksecurefunc then
        trace("hook-unavailable-hooksecurefunc", false)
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
        trace("container-hook-installed", false)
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
        trace("container-hook-installed", false)
    else
        trace("container-hook-unavailable", false)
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
        trace("spell-target-item-hook-installed", false)
    else
        trace("spell-target-item-hook-unavailable", false)
    end
end

function FDB:InitializeDisenchantTracker()
    if disenchantFrame then return end

    disenchantFrame = CreateFrame("Frame")
    disenchantFrame:RegisterEvent("CURSOR_CHANGED")
    disenchantFrame:RegisterEvent("ITEM_LOCK_CHANGED")
    disenchantFrame:RegisterEvent("LOOT_CLOSED")
    disenchantFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    disenchantFrame:RegisterEvent("ITEM_DATA_LOAD_RESULT")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_START")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_STOP")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_FAILED")
    disenchantFrame:RegisterEvent("UNIT_SPELLCAST_FAILED_QUIET")

    disenchantFrame:SetScript(
        "OnEvent",
        function(_, event, unitTarget, arg2, arg3)
            if event == "GET_ITEM_INFO_RECEIVED"
                or event == "ITEM_DATA_LOAD_RESULT" then
                local itemId = tonumber(unitTarget)
                if itemId and arg2 ~= false then
                    refreshActiveItemNames(itemId)
                end
                return
            end

            if event == "LOOT_CLOSED" then
                if not FDB.ActiveDisenchant then
                    clearPendingDisenchant("target-candidate-cleared-by-loot-close")
                    clearDisenchantCast("cast-cleared-by-loot-close")
                end
                clearCursorOperation()
                endDebugOperation()
                return
            end

            if event == "CURSOR_CHANGED" then
                local active, mode =
                    getDisenchantCursor()
                local newVerifiedCursor = mode == "spell-id"
                    and (FDB.DisenchantCursorActiveAt == nil
                        or FDB.DisenchantCursorEndedAt ~= nil)
                FDB.DisenchantCursorMode = mode
                FDB.DisenchantLastCursorClassification = mode
                FDB.DisenchantCursorClassificationAt =
                    GetTime and GetTime() or 0

                if newVerifiedCursor then
                    beginDebugOperation(FDB.PendingDisenchant)
                    trace("cursor-classification=spell-id")
                elseif (mode == "item-target" or mode == "other-spell")
                    and (FDB.PendingDisenchant or FDB.CastingDisenchant
                        or FDB.DisenchantCursorActiveAt) then
                    trace("cursor-classification=" .. mode)
                end

                if active then
                    -- If the item callback ran before this client reported
                    -- its cursor state, attach the recent candidate to the
                    -- newly observed operation. Older candidates are stale.
                    local candidate = FDB.PendingDisenchant
                    if FDB.CastingDisenchant then
                        clearDisenchantCast("cast-cleared-by-new-cursor-operation")
                    end
                    if candidate and not candidate.cursorActiveAt
                        and GetTime and GetTime() - candidate.at
                            <= CANDIDATE_FRESHNESS_SECONDS then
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
                    if mode == "spell-id" and newVerifiedCursor then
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
                    if not FDB.PendingDisenchant and not FDB.CastingDisenchant
                        and not FDB.DisenchantCursorActiveAt then
                        clearDebugBuffer()
                    end
                elseif FDB.DisenchantCursorActiveAt or FDB.PendingDisenchant
                    or FDB.CastingDisenchant then
                    -- A non-empty cursor that is not this targeting spell
                    -- means the player replaced/cancelled it.
                    clearPendingDisenchant("target-candidate-cleared-by-unrelated-cursor")
                    clearDisenchantCast("cast-cleared-by-unrelated-cursor")
                    clearCursorOperation()
                end
                if newVerifiedCursor then endDebugOperation() end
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

            local castGuid, completedSpellId = castEventIdentity(arg2, arg3)

            if event == "UNIT_SPELLCAST_START" then
                if completedSpellId == DISENCHANT_SPELL_ID then
                    FDB:BeginDisenchantCast(castGuid)
                elseif FDB.PendingDisenchant or FDB.CastingDisenchant then
                    clearPendingDisenchant("target-candidate-cleared-by-unrelated-spellcast-start")
                    clearDisenchantCast("target-candidate-cleared-by-unrelated-spellcast-start")
                    clearCursorOperation()
                    endDebugOperation()
                end
                return
            end

            if event == "UNIT_SPELLCAST_STOP" then
                local casting = FDB.CastingDisenchant
                if casting
                    and (completedSpellId == DISENCHANT_SPELL_ID or completedSpellId == nil)
                    and sameCast(casting, castGuid) then
                    -- STOP can describe either completion or cancellation and
                    -- may arrive before SUCCEEDED. It never confirms loot; keep
                    -- only this bounded cast state until success/failure or an
                    -- explicit conflict resolves it.
                    casting.stoppedAt = GetTime and GetTime() or 0
                    trace("cast-stop-observed; awaiting-success=true; cast-age-ms="
                        .. ageMilliseconds(casting.startedAt, casting.stoppedAt))
                end
                return
            end

            if event == "UNIT_SPELLCAST_FAILED"
                or event == "UNIT_SPELLCAST_FAILED_QUIET"
                or event == "UNIT_SPELLCAST_INTERRUPTED" then
                local casting = FDB.CastingDisenchant
                local matchesCasting = casting
                    and (completedSpellId == DISENCHANT_SPELL_ID
                        or (completedSpellId == nil and sameCast(casting, castGuid)))
                    and sameCast(casting, castGuid)
                if FDB.ActiveDisenchant then
                    -- Some client builds may deliver a terminal event after
                    -- the success event. A confirmed loot candidate is already
                    -- authoritative and must not be revoked by that ordering.
                    return
                end
                if matchesCasting or completedSpellId == DISENCHANT_SPELL_ID then
                    beginDebugOperation(
                        casting and casting.candidate or FDB.PendingDisenchant
                    )
                    trace(event == "UNIT_SPELLCAST_INTERRUPTED"
                        and "disenchant-cast-interrupted"
                        or "disenchant-cast-failed")
                    clearDisenchantCast("target-candidate-cleared-by-failed-cast")
                    clearPendingDisenchant("target-candidate-cleared-by-failed-cast")
                    clearCursorOperation()
                    endDebugOperation()
                elseif FDB.PendingDisenchant then
                    clearPendingDisenchant()
                    clearCursorOperation()
                    endDebugOperation()
                end
                return
            end

            if event == "UNIT_SPELLCAST_SUCCEEDED" then
                if completedSpellId == DISENCHANT_SPELL_ID then
                    FDB:ArmDisenchant(castGuid)
                    endDebugOperation()
                elseif FDB.PendingDisenchant or FDB.CastingDisenchant then
                    clearPendingDisenchant("target-candidate-cleared-by-unrelated-spellcast-success")
                    clearDisenchantCast("target-candidate-cleared-by-unrelated-spellcast-success")
                    clearCursorOperation()
                    endDebugOperation()
                end
            end
        end
    )

    local cleanupElapsed = 0
    disenchantFrame:SetScript("OnUpdate", function(_, elapsed)
        cleanupElapsed = cleanupElapsed + (tonumber(elapsed) or 0)
        if cleanupElapsed < CLEANUP_INTERVAL_SECONDS then return end
        cleanupElapsed = cleanupElapsed - CLEANUP_INTERVAL_SECONDS
        local now = GetTime and GetTime() or 0
        expireDebugDiagnostics(now)
        cleanupExpiredDisenchantState(now)
    end)

    if not GetCursorInfo then
        trace("cursor-api-unavailable", false)
    end
    hookContainerUse()
end
