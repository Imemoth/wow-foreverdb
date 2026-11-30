# Disenchant v4 stabilization

PR #211 adds a bounded lifecycle correction to the Geo A 0.7.3 addon. This
document records the source-level findings and the limits of the simulated
verification; it is not evidence of a new live client run.

## Findings

The v3 LIVE trace showed that a lock callback could arrive after loot had
consumed the active target. The prior guard rejected an `ITEM_LOCK_CHANGED`
callback only when its item type matched the last consumed/rejected item and it
arrived within 500 ms. A delayed lock for an emptied or changed bag slot could
therefore bypass that guard, create a new pending candidate, and remain there
until another event happened. An item ID identifies an item type, not a
physical copy or target operation.

The observed source ID `2584` is the WoW Forever client item `Woolen Cape`
([Forever client data reference](https://tierhall.app/wow/items/2584)).
Owner-provided LIVE evidence tied that input to the two recorded operations and
their Strange Dust output. The target callback's item ID remains authoritative;
the output material is never used to infer the destroyed input.

`GetItemInfo()` may not return item data while the client cache is cold. The
[WoW Forever 1.60.1 API reference](https://wowlua.dev/api/events/GET_ITEM_INFO_RECEIVED)
documents `GET_ITEM_INFO_RECEIVED(itemID, success)` for data that was not
cached when queried. The tracker now listens for that event and
refreshes only a still-pending, casting, or active candidate whose item ID
exactly equals the event item ID. A returned item link is also checked against
the captured ID. If data is still unavailable, the existing `Item <ID>` display
fallback remains. Cache results after loot consumption do not rewrite recorded
or historical observation names.

## v4 behavior

- Target candidates carry a process-local operation sequence, input item ID,
  item link when available, and bag slot for same-operation callback handling.
  This state is transient; it is not written to SavedVariables or exports.
- An item-lock event is eligible only with a current recognized cursor, a
  current 13262 cast, or as a same-slot/same-item duplicate of a fresh
  `container-use` candidate. Old item IDs alone cannot reopen a consumed or
  rejected operation.
- Candidate, cast, and confirmed-loot state is cleared on their existing 6-,
  8-, and 20-second limits. An `OnUpdate` cleanup checks every 250 ms, and an
  unconfirmed operation is invalidated on `LOOT_CLOSED`. These constants are
  unchanged.
- Same-type items can be disenchanted consecutively because each fresh secure
  target callback creates a distinct operation candidate.
- Successful spell 13262 remains mandatory. Ambiguous input callbacks,
  unrelated spells, failed/interrupted casts, stale state and duplicate loot
  remain fail-closed. Secure API post-hooks remain in place; no Blizzard UI
  state is modified.
- Existing global/geographic counters, zero-drop behavior, installation
  identity, SavedVariables schema 11, export schema 9, and all Geo A event and
  attribution contracts are unchanged.

## Verification scope

Lua 5.1 and 5.4 collector smoke fixtures cover late lock callbacks after
consumption and rejection, repeated same-type operations, uncorrelated item
locks, deterministic expiration, loot-close cleanup, and immediate, missing,
delayed, mismatched-ID item-cache responses. The full collector fixtures also
exercise the existing fishing event-order and geographic attribution cases.
These tests simulate client APIs; they do not establish live negative-sequence
behavior or a clean live taint log.

The owner has already reported two positive v3 live Disenchant operations
(build `geo-a-disenchant-correlation-3`), each capturing input item 2584 and
recording Strange Dust x3 exactly once. The v4 change specifically addresses
late callback reuse and name-cache readiness. A single further live
Disenchant is recommended to verify the v4 event lifecycle on the Forever
client; it consumes one input item. No historical observations are changed.

## v5 item-name resolution

The v4 owner acceptance showed correct captured input IDs but fallback labels
(`Item 2584` and `Item 6269`) on WoW Forever 1.60.1. The failure was the
tracker's dependency on the global `GetItemInfo`, which is not reliably
provided by this client. Build `geo-a-disenchant-correlation-5` resolves names
through `C_Item.GetItemInfo` and `C_Item.GetItemNameByID` first, while keeping
the global API only as a compatibility fallback. All API calls are protected
and the returned item link, when supplied, must match the captured ID.

For uncached data, the addon requests `C_Item.RequestLoadItemDataByID` once per
item ID and listens for both `GET_ITEM_INFO_RECEIVED` and
`ITEM_DATA_LOAD_RESULT`. A delayed result is accepted only for an exact ID
match while that Disenchant candidate is still active. The item name is
resolved before recording when the client provides it; otherwise the stable
`Item <ID>` fallback is retained.

`/fdb last` and material tooltips resolve historical fallback labels at read
time. This display-only lookup does not rewrite SavedVariables, source-name
metadata, counters, quantities, snapshot revisions, exports, or attribution.
Localized client names are preserved; no English labels are embedded in the
runtime. Simulated Lua 5.1/5.4 tests cover the modern API with the global
function absent, immediate and delayed cache results, unavailable data,
mismatched item links, and read-time resolution without statistics mutation.
These tests do not replace the owner's installed-client name-resolution
acceptance.

## v6 context-aware debug output

Build `geo-a-disenchant-correlation-6` separates raw event collection from debug
presentation. Target callbacks and candidate reasons are kept only in a
bounded, short-lived, in-memory buffer. They are emitted only when the addon
observes a Disenchant spell cursor (spell ID 13262), a 13262 cast start,
success, or failure/interruption event. Empty cursor changes, ordinary cursor
classes, NPC/vendor interactions, unrelated spell casts, and unqualified bag
or item-lock callbacks do not print Disenchant diagnostics.

Verified-operation output deduplicates identical reasons and is capped per
operation, and its context expires with the 8-second cast-lifecycle bound. The
buffer is limited to 16 short-lived entries (each at most 240 characters) and
is cleared on unrelated casts, loot close, debug-off, or expiry. Debug state is
process-local and has no effect on event correlation, timers, candidate
identity, item names, loot counting, geographic evidence, or SavedVariables.
Debug OFF neither logs nor buffers. Candidate collection remains
cursor-independent and the 13262 success requirement is unchanged.

Lua 5.1/5.4 regression fixtures cover repeated unrelated empty cursor events,
NPC/vendor/flight-master/quest interaction event simulations, ordinary bag and
item-lock callbacks, cursorless successful Disenchant, failed/interrupted
casts, duplicate notification suppression, repeated Disenchants, late item-lock
rejection, and the existing Geo A/fishing and v5 item-name cases. These are
simulated client events, not a substitute for the owner's LIVE normal-UI
noise check or a new Disenchant acceptance.
