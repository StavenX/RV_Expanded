-- 3-slot (configurable) multiplayer inventory backed by replicated actor attachment.
-- The base game only supports one held actor, so stashed items are attached
-- overhead at tiny scale via Server_AttachActor and hidden on clients.
local Core = require("core")

local Inv = {}

local cfg = {}
local callbacks = {}

local S = {
    slots = {},              -- slots[1..max_slots] = Actor or nil
    origScales = {},         -- origScales[addr] = { X, Y, Z }
    activeSlot = 1,
    switching = false,
    lastScrollTime = 0.0,
    cachedPawnAddr = nil,

    -- Prediction window while stash/equip RPCs replicate from the server.
    pendingUntil = 0.0,
    lastStashedAddr = nil,
    expectedHeldAddr = nil,
    inputSyncedAddr = nil,

    lastAutoStashTime = 0.0,
    wasDriving = false,
    stashedForDriving = false,
    lastDroppedActor = nil,
    lastDroppedPawn = nil,
    lastDroppedSlot = 1,
    lastDroppedAt = -10.0,
    remoteHidden = {},       -- [addr] = actor
    remoteNoCol = {},        -- [addr] = actor whose collision was disabled while stashed on a remote player
    inClientAttachFix = false,
    inRemoteFix = false,
    hooksInstalled = false,
    clientAttachHookInstalled = false,
    driverSeatHookInstalled = false,
    vehHookInstalled = false,
    pcEnterHookInstalled = false,
    loggedScrollOnce = false,
}

function Inv.init(invCfg, cbs)
    cfg = invCfg or {}
    callbacks = cbs or {}
end

local function emit_changed()
    if callbacks.on_changed then pcall(callbacks.on_changed) end
end

local function emit_slot_switched()
    if callbacks.on_slot_switched then pcall(callbacks.on_slot_switched) end
end

local function emit_before_stash(slotIdx, actor)
    if callbacks.on_before_stash then pcall(callbacks.on_before_stash, slotIdx, actor) end
end

local function reset_state(reason)
    if reason then Core.vlog("Inventory reset: %s", reason) end
    S.slots = {}
    S.origScales = {}
    S.activeSlot = 1
    S.pendingUntil = 0.0
    S.lastStashedAddr = nil
    S.expectedHeldAddr = nil
    S.inputSyncedAddr = nil
    S.stashedForDriving = false
    S.lastDroppedActor = nil
    S.lastDroppedPawn = nil
    emit_changed()
end

local function get_pawn()
    local pawn = Core.local_pawn()
    if not Core.valid(pawn) or not Core.is_character(pawn) then return nil end
    local a = Core.addr(pawn)
    if a and S.cachedPawnAddr and a ~= S.cachedPawnAddr then
        reset_state("pawn changed / respawned")
    end
    S.cachedPawnAddr = a
    return pawn
end

local function get_held(pawn)
    local held = Core.get(pawn, "CurrentPickUpActor")
    return Core.valid(held) and held or nil
end

local function get_attach_parent(actor)
    return Core.call(actor, "GetAttachParentActor")
end

-- SetPickedUpPhysicsState disables collision on StaticMesh and subclass meshes
-- (such as PowerJackPole's arm/jack and TruckFlipper's flipper).
local function ensure_picked_up_physics(actor)
    if not Core.valid(actor) or Core.is_character(actor) then return end
    pcall(function()
        local out = {}
        actor:SetPickedUpPhysicsState(out)
    end)
end

local function disable_stashed_physics(actor)
    if not Core.valid(actor) or Core.is_character(actor) then return end
    ensure_picked_up_physics(actor)
    pcall(function() actor:SetActorEnableCollision(false) end)
    pcall(function() actor:SetActorHiddenInGame(true) end)
end

local function is_rep_stashed(actor)
    if not Core.valid(actor) then return false end
    local ok, z = pcall(function() return actor.AttachmentReplication.LocationOffset.Z end)
    return ok and type(z) == "number" and z > 1500.0
end

local function is_above_pawn(actor, pawn)
    local aLoc = Core.call(actor, "K2_GetActorLocation")
    local pLoc = Core.call(pawn, "K2_GetActorLocation")
    return aLoc ~= nil and pLoc ~= nil and (aLoc.Z - pLoc.Z) > 1500.0
end

-- BP_Interactable_Actor_C:ReceiveCustomClientAttach returns true early whenever
-- GetAttachParentActor() == AttachParent, which skips moving stashed items off
-- HoldTransform/Mesh on clients. Mirror the server's Z=+3000 root attachment locally.
local function attach_stashed_locally(actor, pawn)
    if not Core.valid(actor) or not Core.valid(pawn) then return end
    local z = cfg.stash_z or 3000.0
    pcall(function()
        actor:K2_AttachToActor(pawn, FName("None"), 2, 2, 1, false)
        actor:K2_SetActorRelativeLocation({ X = 0.0, Y = 0.0, Z = z }, false, {}, true)
    end)
end

-- Mirror Internal_PickUpActor on clients when ReceiveCustomClientAttach skipped
-- re-attaching a previously stashed item back into a remote player's hands.
local function ensure_remote_held_attached(pawn, actor)
    if not Core.valid(pawn) or not Core.valid(actor) or Core.is_character(actor) then return end
    ensure_picked_up_physics(actor)
    pcall(function() actor:SetActorHiddenInGame(false) end)
    if not S.inRemoteFix and is_above_pawn(actor, pawn) then
        S.inRemoteFix = true
        pcall(function()
            local out = {}
            pawn:Internal_PickUpActor(actor, out)
        end)
        S.inRemoteFix = false
        ensure_picked_up_physics(actor)
        pcall(function() actor:SetActorHiddenInGame(false) end)
    end
end

local function notify(pawn, text)
    if not cfg.show_notifications then return end
    if not Core.valid(pawn) then return end
    pcall(function() pawn:AddLocalPlayerNotification(FText(tostring(text))) end)
end

-- Items such as BurgerPack, Beer, and WinchController bind IA_PrimaryFire
-- directly on the item actor. Stashing via Server_AttachActor triggers
-- AttachByPlayer -> DisableInput, so input must be explicitly disabled while
-- stashed and re-enabled once equipped and replicated.
local function disable_item_input(actor)
    if not Core.valid(actor) then return end
    local pc = Core.local_pc()
    if Core.valid(pc) then
        pcall(function() actor:DisableInput(pc) end)
    end
end

local function enable_item_input_and_interactions(pawn, actor)
    if not Core.valid(pawn) or not Core.valid(actor) then return end
    local pc = Core.local_pc()
    if Core.valid(pc) then
        pcall(function() actor:EnableInput(pc) end)
    end
    pcall(function() pawn.IsHolding = true end)
    pcall(function() pawn:UpdatePickedUpAndAttachedToPlayerInteractions(actor) end)
    pcall(function() actor:TryUpdatePickedUpAndAttachedToPlayerInteractions() end)
end

local function record_scale(actor)
    local a = Core.addr(actor)
    if not a then return { X = 1.0, Y = 1.0, Z = 1.0 } end
    if S.origScales[a] then return S.origScales[a] end
    local s = Core.call(actor, "GetActorScale3D")
    if s and type(s.X) == "number" and s.X > 0.05 and s.Y > 0.05 and s.Z > 0.05 then
        S.origScales[a] = { X = s.X, Y = s.Y, Z = s.Z }
    else
        S.origScales[a] = { X = 1.0, Y = 1.0, Z = 1.0 }
    end
    return S.origScales[a]
end

local function get_orig_scale(actor)
    local a = Core.addr(actor)
    return (a and S.origScales[a]) or { X = 1.0, Y = 1.0, Z = 1.0 }
end

local function make_stash_transform()
    return {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = 0.0, Y = 0.0, Z = cfg.stash_z or 3000.0 },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
end

function Inv.format_bar()
    local maxS = cfg.max_slots or 3
    local parts = {}
    for i = 1, maxS do
        local name = Core.valid(S.slots[i]) and Core.item_name(S.slots[i]) or "-"
        parts[#parts + 1] = (i == S.activeSlot) and ("[" .. i .. ":" .. name .. "]") or (i .. ":" .. name)
    end
    return table.concat(parts, "  ")
end

local function find_empty_slot()
    local maxS = cfg.max_slots or 3
    for i = 1, maxS do
        if not Core.valid(S.slots[i]) then return i end
    end
    return nil
end

local function dedup_actor(actor, keepSlot)
    if not Core.valid(actor) then return end
    local maxS = cfg.max_slots or 3
    for i = 1, maxS do
        if i ~= keepSlot and Core.valid(S.slots[i]) and Core.same(S.slots[i], actor) then
            S.slots[i] = nil
        end
    end
end

function Inv.sync(pawn)
    pawn = pawn or get_pawn()
    if not Core.valid(pawn) then return end

    local maxS = cfg.max_slots or 3
    local now = os.clock()
    local inPending = (now < S.pendingUntil)
    local held = get_held(pawn)
    local heldAddr = Core.addr(held)

    for i = 1, maxS do
        local item = S.slots[i]
        if item then
            if not Core.valid(item) then
                S.slots[i] = nil
            elseif i ~= S.activeSlot then
                local itemAddr = Core.addr(item)
                if not (inPending and itemAddr == S.lastStashedAddr) then
                    local parent = get_attach_parent(item)
                    if not Core.valid(parent) or not Core.same(parent, pawn) then
                        S.slots[i] = nil
                    end
                end
            end
        end
    end

    if inPending then
        if heldAddr == S.expectedHeldAddr then
            S.pendingUntil = 0.0
            S.lastStashedAddr = nil
            S.expectedHeldAddr = nil
            if held and not Core.is_character(held) then
                ensure_picked_up_physics(held)
                enable_item_input_and_interactions(pawn, held)
                S.inputSyncedAddr = heldAddr
            else
                S.inputSyncedAddr = nil
            end
        elseif held and heldAddr ~= S.lastStashedAddr and not Core.is_character(held) then
            dedup_actor(held, S.activeSlot)
            S.slots[S.activeSlot] = held
        end
        return
    end

    if held then
        if not Core.is_character(held) then
            dedup_actor(held, S.activeSlot)
            S.slots[S.activeSlot] = held
            if heldAddr and S.inputSyncedAddr ~= heldAddr then
                ensure_picked_up_physics(held)
                enable_item_input_and_interactions(pawn, held)
                S.inputSyncedAddr = heldAddr
            end
        end
    else
        S.inputSyncedAddr = nil
        if not S.stashedForDriving then
            local cur = S.slots[S.activeSlot]
            if cur then
                local parent = get_attach_parent(cur)
                if not Core.valid(parent) or not Core.same(parent, pawn) then
                    S.slots[S.activeSlot] = nil
                elseif not is_rep_stashed(cur) and not is_above_pawn(cur, pawn) then
                    S.slots[S.activeSlot] = nil
                end
            end
        end
    end
end

function Inv.get_snapshot()
    local pawn = get_pawn()
    if pawn then Inv.sync(pawn) end
    local maxS = cfg.max_slots or 3
    local snap = { activeSlot = S.activeSlot, maxSlots = maxS, slots = {} }
    for i = 1, maxS do
        local a = S.slots[i]
        if Core.valid(a) then
            snap.slots[i] = { actor = a, addr = Core.addr(a), name = Core.item_name(a) }
        else
            snap.slots[i] = nil
        end
    end
    return snap
end

local function stash_actor(pawn, actor, slotIdx)
    if not Core.valid(pawn) or not Core.valid(actor) then return false end
    if Core.is_character(actor) then
        notify(pawn, "Can't stash a player!")
        return false
    end

    emit_before_stash(slotIdx, actor)
    record_scale(actor)
    disable_item_input(actor)

    -- Disable collision before Server_AttachActor: Internal_AttachActor calls
    -- SetAttachedPhysicsState (QueryAndPhysics) and K2_AttachToActor(SnapToTarget)
    -- before applying the Z=+3000 offset, which would otherwise launch the player
    -- when stashing walkable items like planks.
    disable_stashed_physics(actor)

    -- ScaleRule = 1 (KeepWorld) tells Internal_AttachActor to preserve the item's
    -- original scale instead of overwriting it with the character's (1,1,1) scale.
    local ok, err = pcall(function()
        pawn:Server_AttachActor(actor, pawn, make_stash_transform(), FName("None"), 1)
    end)
    if not ok then
        pcall(function() actor:SetActorHiddenInGame(false) end)
        pcall(function() actor:SetActorEnableCollision(true) end)
        Core.log("Server_AttachActor(stash) failed: %s", tostring(err))
        return false
    end

    disable_stashed_physics(actor)
    if Core.call(pawn, "HasAuthority") ~= true then
        attach_stashed_locally(actor, pawn)
    end
    pcall(function() pawn:UpdatePickedUpAndAttachedToPlayerInteractions(nil) end)
    S.inputSyncedAddr = nil
    Core.vlog("Stashed %s in slot %d", Core.item_name(actor), slotIdx)
    return true
end

local function unstash_actor(pawn, actor)
    if not Core.valid(pawn) or not Core.valid(actor) then return false end

    pcall(function() actor:SetActorHiddenInGame(false) end)

    local ok, err = pcall(function()
        if Core.has_function(pawn, "PickUpActor") then
            pawn:PickUpActor(actor)
        else
            pawn:Server_PickUpActor(actor)
        end
    end)
    if not ok then
        Core.log("PickUpActor(unstash) failed, trying Server_PickUpActor: %s", tostring(err))
        local ok2, err2 = pcall(function() pawn:Server_PickUpActor(actor) end)
        if not ok2 then
            Core.log("Server_PickUpActor(unstash) failed: %s", tostring(err2))
            return false
        end
    end

    -- Ensure SetPickedUpPhysicsState has cleared mesh collision on all sub-meshes
    -- before re-enabling actor collision (required on clients if PickUpActor fell back).
    ensure_picked_up_physics(actor)
    pcall(function() actor:SetActorEnableCollision(true) end)
    S.inputSyncedAddr = nil
    enable_item_input_and_interactions(pawn, actor)
    Core.vlog("Equipped %s from slot %d", Core.item_name(actor), S.activeSlot)
    return true
end

function Inv.switch_to(targetSlot)
    if not cfg.enabled or S.switching then return end
    local pawn = get_pawn()
    if not pawn or Core.is_incapacitated(pawn) then return end

    local maxS = cfg.max_slots or 3
    while targetSlot < 1 do targetSlot = targetSlot + maxS end
    while targetSlot > maxS do targetSlot = targetSlot - maxS end
    if targetSlot == S.activeSlot then return end

    S.switching = true
    local ok, err = pcall(function()
        Inv.sync(pawn)
        local now = os.clock()
        local currentHeld = (now < S.pendingUntil) and S.slots[S.activeSlot]
            or (get_held(pawn) or S.slots[S.activeSlot])

        if Core.valid(currentHeld) then
            if Core.is_character(currentHeld) then
                notify(pawn, "Drop player before switching slots")
                return
            end
            S.slots[S.activeSlot] = currentHeld
            if not stash_actor(pawn, currentHeld, S.activeSlot) then return end
            S.lastStashedAddr = Core.addr(currentHeld)
        else
            S.lastStashedAddr = nil
        end

        S.activeSlot = targetSlot
        S.stashedForDriving = false
        local nextItem = S.slots[targetSlot]
        if Core.valid(nextItem) then
            unstash_actor(pawn, nextItem)
            S.expectedHeldAddr = Core.addr(nextItem)
        else
            S.expectedHeldAddr = nil
        end

        S.pendingUntil = os.clock() + (cfg.client_pending_sec or 0.65)
        notify(pawn, Inv.format_bar())
        emit_changed()
        emit_slot_switched()
    end)
    S.switching = false

    if not ok then Core.log("switch_to error: %s", tostring(err)) end
end

local function can_pickup(actor)
    if not Core.valid(actor) or Core.is_character(actor) then return false end
    local res = false
    pcall(function()
        local out = {}
        actor:IsPickupable(out)
        if Core.read_out(out, "IsPickupable") == true then res = true end
    end)
    return res
end

local function wants_held_interaction(pawn, lookAt, held)
    local wants = false
    pcall(function()
        local out = {}
        local trace = Core.get(pawn, "CurrentLookAtTrace") or {}
        lookAt:AllowsHeldObjectInteraction(pawn, held, trace, out)
        if Core.read_out(out, "Result") == true then wants = true end
    end)
    if wants then return true end
    pcall(function()
        local out = {}
        lookAt:CanPickUpObjectBeAttachedToLookAtObject(held, out)
        if Core.read_out(out, "Success") == true then wants = true end
    end)
    if wants then return true end
    pcall(function()
        local out = {}
        pawn:CanPickUpObjectBeAttachedToLookAtObject(held, out)
        if Core.read_out(out, "Success") == true then wants = true end
    end)
    return wants
end

-- RE-UE4SS Blueprint RegisterHook callbacks execute post-function, so
-- BP_DriverSeatInteraction:Interact has already called StartDrop -> Internal_DropActor
-- before our hook runs. Track the dropped actor in Internal_DropActor and immediately
-- re-attach/stash it on the same frame when vehicle entry fires.
local function on_internal_drop_post(selfParam, targetParam)
    if not cfg.enabled then return end
    local pawn = Core.param(selfParam)
    local tgt = Core.param(targetParam)
    if Core.valid(tgt) and not Core.is_character(tgt) then
        local a = Core.addr(tgt)
        if a then
            S.remoteHidden[a] = nil
            S.remoteNoCol[a] = nil
        end
        pcall(function() tgt:SetActorHiddenInGame(false) end)
        pcall(function() tgt:SetActorEnableCollision(true) end)
    end

    if cfg.auto_stash_on_drive == false or S.switching then return end
    local lp = get_pawn()
    if not pawn or not lp or not Core.same(pawn, lp) then return end
    if not Core.valid(tgt) or Core.is_character(tgt) then return end

    S.lastDroppedActor = tgt
    S.lastDroppedPawn = pawn
    S.lastDroppedSlot = S.activeSlot
    S.lastDroppedAt = os.clock()
end

-- Server_AttachActor invokes CheckForMonkeyGrab right before Internal_AttachActor.
-- For client stashes, SetActorEnableCollision(false) only ran on the client, so
-- disabling collision here prevents Internal_AttachActor from snapping a colliding
-- QueryAndPhysics item inside the client's capsule on the server.
local function on_check_monkey_grab_post(selfParam, actorParam, parentParam)
    if not cfg.enabled then return end
    local pawn = Core.param(selfParam)
    local actor = Core.param(actorParam)
    local parent = Core.param(parentParam)
    if not Core.valid(pawn) or not Core.valid(actor) or not Core.valid(parent) then return end
    if Core.is_character(actor) or not Core.same(pawn, parent) then return end

    disable_stashed_physics(actor)
end

-- Undo SetAttachedPhysicsState (QueryAndPhysics) on the exact same frame a stash
-- attaches on the server, rather than waiting for the periodic remote sweep.
local function on_internal_attach_post(selfParam, actorParam, parentParam)
    if not cfg.enabled then return end
    local pawn = Core.param(selfParam)
    local actor = Core.param(actorParam)
    local parent = Core.param(parentParam)
    if not Core.valid(pawn) or not Core.valid(actor) or not Core.valid(parent) then return end
    if Core.is_character(actor) or not Core.same(pawn, parent) then return end

    disable_stashed_physics(actor)
    local lp = get_pawn()
    if not lp or not Core.same(pawn, lp) then
        local a = Core.addr(actor)
        if a then
            S.remoteHidden[a] = actor
            S.remoteNoCol[a] = actor
        end
    end
end

-- BP_Interactable_Actor_C:ReceiveCustomClientAttach returns true early when
-- GetAttachParentActor() == AttachParent, which skips both stashing and unstashing
-- transitions on clients because the actor stays parented to the same character.
local function on_client_attach_post(selfParam, parentParam)
    if not cfg.enabled or S.inClientAttachFix then return end
    local actor = Core.param(selfParam)
    local parent = Core.param(parentParam)
    if not Core.valid(actor) or not Core.valid(parent) then return end
    if Core.is_character(actor) or not Core.is_character(parent) then return end

    S.inClientAttachFix = true
    pcall(function()
        local lp = get_pawn()
        local isLocal = lp ~= nil and Core.same(parent, lp)
        local a = Core.addr(actor)

        if is_rep_stashed(actor) then
            if isLocal and os.clock() < S.pendingUntil and a and a == S.expectedHeldAddr then
                return
            end
            disable_stashed_physics(actor)
            attach_stashed_locally(actor, parent)
            if not isLocal and a then
                S.remoteHidden[a] = actor
                S.remoteNoCol[a] = actor
            end
        else
            ensure_picked_up_physics(actor)
            if not isLocal then
                ensure_remote_held_attached(parent, actor)
                if a then S.remoteHidden[a] = nil end
            end
        end
    end)
    S.inClientAttachFix = false
end

local function recover_dropped_for_driving(pawn, source)
    if not cfg.enabled or cfg.auto_stash_on_drive == false or S.switching then return end
    local actor = S.lastDroppedActor
    local dropPawn = S.lastDroppedPawn
    if not Core.valid(actor) or not Core.valid(dropPawn) then return end
    if (os.clock() - S.lastDroppedAt) > 0.75 then
        S.lastDroppedActor = nil
        S.lastDroppedPawn = nil
        return
    end
    if pawn and Core.valid(pawn) and not Core.same(pawn, dropPawn) then return end

    local slotIdx = S.lastDroppedSlot or S.activeSlot
    S.lastDroppedActor = nil
    S.lastDroppedPawn = nil

    S.switching = true
    local ok, err = pcall(function()
        S.activeSlot = slotIdx
        dedup_actor(actor, slotIdx)
        S.slots[slotIdx] = actor
        if stash_actor(dropPawn, actor, slotIdx) then
            S.lastStashedAddr = Core.addr(actor)
            S.expectedHeldAddr = nil
            S.pendingUntil = os.clock() + (cfg.client_pending_sec or 0.65)
            S.stashedForDriving = true
            Core.log("Auto-stashed %s on entering driver seat (%s).", Core.item_name(actor), tostring(source or "?"))
            emit_changed()
        end
    end)
    S.switching = false
    if not ok then Core.log("recover_dropped_for_driving error: %s", tostring(err)) end
end

local function on_driver_seat_interact_post(_seatParam, charParam)
    recover_dropped_for_driving(Core.param(charParam), "DriverSeat:Interact")
end

local function on_try_enter_vehicle_post(_vehParam, charParam)
    recover_dropped_for_driving(Core.param(charParam), "TryToEnterVehicle")
end

local function on_internal_enter_vehicle_post(pcParam, _vehParam)
    local pc = Core.param(pcParam)
    if not Core.valid(pc) or not Core.same(pc, Core.local_pc()) then return end
    recover_dropped_for_driving(Core.get(pc, "CachedDriver"), "Internal_EnterVehicle")
end

local function on_start_interact_pre(selfParam, _HoldTime)
    if not cfg.enabled or S.switching then return end
    local pawn = Core.param(selfParam)
    local lp = get_pawn()
    if not pawn or not lp or not Core.same(pawn, lp) then return end
    if Core.is_incapacitated(pawn) then return end

    local held = get_held(pawn)
    if not Core.valid(held) or Core.is_character(held) then return end

    local lookAt = Core.get(pawn, "CurrentLookAtObject")
    if not Core.valid(lookAt) or Core.same(lookAt, held) then return end

    if not cfg.auto_stash_on_pickup then return end

    local now = os.clock()
    if (now - S.lastAutoStashTime) < 0.25 then return end

    Inv.sync(pawn)
    if not can_pickup(lookAt) or wants_held_interaction(pawn, lookAt, held) then return end

    local freeSlot = find_empty_slot()
    if not freeSlot then
        notify(pawn, "Inventory full!")
        return
    end

    S.switching = true
    S.lastAutoStashTime = now
    local ok, err = pcall(function()
        S.slots[S.activeSlot] = held
        if not stash_actor(pawn, held, S.activeSlot) then return end
        S.lastStashedAddr = Core.addr(held)

        S.activeSlot = freeSlot
        dedup_actor(lookAt, freeSlot)
        S.slots[freeSlot] = lookAt
        S.expectedHeldAddr = Core.addr(lookAt)
        S.pendingUntil = os.clock() + (cfg.client_pending_sec or 0.65)
        S.inputSyncedAddr = nil

        record_scale(lookAt)
        if Core.has_function(pawn, "PickUpActor") then
            pawn:PickUpActor(lookAt)
        else
            pawn:Server_PickUpActor(lookAt)
        end
        ensure_picked_up_physics(lookAt)
        enable_item_input_and_interactions(pawn, lookAt)

        notify(pawn, Inv.format_bar())
        emit_changed()
        emit_slot_switched()
    end)
    S.switching = false
    if not ok then Core.log("auto-stash error: %s", tostring(err)) end
end

local function on_rep_pickup_post(selfParam)
    local pawn = Core.param(selfParam)
    if not Core.valid(pawn) then return end

    local lp = get_pawn()
    if not lp or not Core.same(pawn, lp) then
        local held = get_held(pawn)
        if Core.valid(held) and not Core.is_character(held) then
            ensure_remote_held_attached(pawn, held)
            local a = Core.addr(held)
            if a then S.remoteHidden[a] = nil end
        end
        return
    end

    if S.switching then return end

    local held = get_held(pawn)
    if Core.valid(held) then
        ensure_picked_up_physics(held)
        pcall(function() held:SetActorHiddenInGame(false) end)
        enable_item_input_and_interactions(pawn, held)
        S.inputSyncedAddr = Core.addr(held)
    else
        S.inputSyncedAddr = nil
        pcall(function() pawn:UpdatePickedUpAndAttachedToPlayerInteractions(nil) end)
    end
    Inv.sync(pawn)
    emit_changed()
    emit_slot_switched()
end

local function try_install_late_hooks()
    if not S.clientAttachHookInstalled then
        local caPath = "/Game/Ride/Interactables/BP_Interactable_Actor.BP_Interactable_Actor_C:ReceiveCustomClientAttach"
        if Core.valid(StaticFindObject(caPath)) then
            pcall(function() RegisterHook(caPath, on_client_attach_post) end)
            S.clientAttachHookInstalled = true
        end
    end
    if not S.driverSeatHookInstalled then
        local dsiPath = "/Game/Ride/Vehicle/Blueprints/BP_DriverSeatInteraction.BP_DriverSeatInteraction_C:Interact"
        if Core.valid(StaticFindObject(dsiPath)) then
            pcall(function() RegisterHook(dsiPath, on_driver_seat_interact_post) end)
            S.driverSeatHookInstalled = true
        end
    end
    if not S.vehHookInstalled then
        local enterPath = Core.VEH_BP_PATH .. ":TryToEnterVehicle"
        if Core.valid(StaticFindObject(enterPath)) then
            pcall(function() RegisterHook(enterPath, on_try_enter_vehicle_post) end)
            S.vehHookInstalled = true
        end
    end
    if not S.pcEnterHookInstalled then
        local pcEnterPath = "/Game/Ride/Character/Blueprints/BP_FirstPersonPlayerController.BP_FirstPersonPlayerController_C:Internal_EnterVehicle"
        if Core.valid(StaticFindObject(pcEnterPath)) then
            pcall(function() RegisterHook(pcEnterPath, on_internal_enter_vehicle_post) end)
            S.pcEnterHookInstalled = true
        end
    end
end

function Inv.check_driving_state()
    if not cfg.enabled then return end
    if S.hooksInstalled and (not S.clientAttachHookInstalled or not S.driverSeatHookInstalled or not S.vehHookInstalled or not S.pcEnterHookInstalled) then
        try_install_late_hooks()
    end

    local rawPawn = Core.local_pawn()
    if Core.is_vehicle(rawPawn) then
        if not S.wasDriving then
            recover_dropped_for_driving(nil, "VehiclePossessed")
        end
        S.wasDriving = true
        return
    end
    if S.wasDriving and Core.valid(rawPawn) and Core.is_character(rawPawn) then
        S.wasDriving = false
        if S.stashedForDriving then
            S.stashedForDriving = false
            local item = S.slots[S.activeSlot]
            if Core.valid(item) and not Core.valid(get_held(rawPawn)) then
                S.switching = true
                pcall(function()
                    unstash_actor(rawPawn, item)
                    S.expectedHeldAddr = Core.addr(item)
                    S.pendingUntil = os.clock() + (cfg.client_pending_sec or 0.65)
                    emit_changed()
                    emit_slot_switched()
                end)
                S.switching = false
            end
        end
    end
end

-- IA_MouseWheel is inactive under the default on-foot InputMappingContext, and
-- UE 5.6 FInputActionValue exposes no Lua UProperties, so wheel input is polled
-- directly from the PlayerController in ReceiveTick (with IA_MouseWheel as fallback).
local KEY_WHEEL_AXIS  = { KeyName = FName("MouseWheelAxis") }
local KEY_SCROLL_UP   = { KeyName = FName("MouseScrollUp") }
local KEY_SCROLL_DOWN = { KeyName = FName("MouseScrollDown") }

local function handle_scroll_direction(dir, source)
    if dir == 0 then return end
    if not S.loggedScrollOnce then
        S.loggedScrollOnce = true
        Core.vlog("Mouse wheel scroll active (dir=%d, source=%s)", dir, tostring(source))
    end
    local now = os.clock()
    if (now - S.lastScrollTime) < (cfg.scroll_cooldown_sec or 0.12) then return end
    S.lastScrollTime = now

    if cfg.invert_scroll then dir = -dir end
    Inv.switch_to(S.activeSlot + dir)
end

local function on_char_tick(selfParam, _DeltaSeconds)
    if not cfg.enabled or S.switching then return end
    local pawn = Core.param(selfParam)
    if not pawn then return end

    local pAddr = Core.addr(pawn)
    if not pAddr then return end
    if not S.cachedPawnAddr then
        local lp = get_pawn()
        if not lp then return end
    end
    if pAddr ~= S.cachedPawnAddr then return end

    local pc = Core.local_pc()
    if not pc then return end
    if Core.get(pc, "bShowMouseCursor") == true then return end

    local dir, src = 0, nil
    local okA, axis = pcall(function() return pc:GetInputAnalogKeyState(KEY_WHEEL_AXIS) end)
    if okA and type(axis) == "number" and math.abs(axis) > 0.01 then
        dir = (axis > 0) and -1 or 1
        src = "MouseWheelAxis"
    else
        local okU, up = pcall(function() return pc:WasInputKeyJustPressed(KEY_SCROLL_UP) end)
        if okU and up == true then
            dir, src = -1, "MouseScrollUp"
        else
            local okD, dn = pcall(function() return pc:WasInputKeyJustPressed(KEY_SCROLL_DOWN) end)
            if okD and dn == true then
                dir, src = 1, "MouseScrollDown"
            end
        end
    end

    if dir ~= 0 then handle_scroll_direction(dir, src) end
end

local enhancedInputLib = nil
local function on_mouse_wheel(selfParam, ActionValue)
    if not cfg.enabled then return end
    local pawn = Core.param(selfParam)
    local lp = get_pawn()
    if not pawn or not lp or not Core.same(pawn, lp) then return end

    local val = Core.param(ActionValue)
    local axis = 0.0
    if type(val) == "number" then
        axis = val
    else
        if not Core.valid(enhancedInputLib) then
            enhancedInputLib = StaticFindObject("/Script/EnhancedInput.Default__EnhancedInputLibrary")
        end
        if Core.valid(enhancedInputLib) then
            local ok, a = pcall(function() return enhancedInputLib:Conv_InputActionValueToAxis1D(val) end)
            if ok and type(a) == "number" then axis = a end
        end
    end
    if math.abs(axis) < 0.01 then return end
    handle_scroll_direction((axis > 0) and -1 or 1, "IA_MouseWheel")
end

function Inv.is_stashed_on(actor, pawn)
    if not Core.valid(actor) or not Core.valid(pawn) or Core.is_character(actor) then return false end
    if Core.same(get_held(pawn), actor) then return false end
    local parent = get_attach_parent(actor)
    if not Core.valid(parent) or not Core.same(parent, pawn) then return false end
    return is_rep_stashed(actor) or is_above_pawn(actor, pawn)
end

function Inv.sweep_remote_stashed()
    if not cfg.enabled then return end
    local lp = get_pawn()
    local pawns = FindAllOf("BP_FirstPersonCharacter_C") or {}
    local stillHidden = {}

    for _, pawn in ipairs(pawns) do
        if Core.valid(pawn) and (not lp or not Core.same(pawn, lp)) then
            local held = get_held(pawn)
            if Core.valid(held) and not Core.is_character(held) then
                ensure_remote_held_attached(pawn, held)
            end

            local attached = {}
            pcall(function() pawn:GetAttachedActors(attached, true, false) end)
            local list = (type(attached.OutActors) == "table") and attached.OutActors or attached
            if type(list) == "table" then
                for _, rawChild in ipairs(list) do
                    local child = Core.param(rawChild)
                    if Inv.is_stashed_on(child, pawn) then
                        local a = Core.addr(child)
                        if a then
                            stillHidden[a] = child
                            if not S.remoteHidden[a] or not is_above_pawn(child, pawn) then
                                disable_stashed_physics(child)
                                if not is_above_pawn(child, pawn) then
                                    attach_stashed_locally(child, pawn)
                                end
                                S.remoteHidden[a] = child
                                S.remoteNoCol[a] = child
                            end
                        end
                    end
                end
            end
        end
    end

    for a, actor in pairs(S.remoteHidden) do
        if not stillHidden[a] then
            if Core.valid(actor) then
                pcall(function() actor:SetActorHiddenInGame(false) end)
            end
            S.remoteHidden[a] = nil
        end
    end

    -- Re-enable collision on previously remote-stashed actors only after they are
    -- detached from any player, so held items never collide with a player's capsule.
    for a, actor in pairs(S.remoteNoCol) do
        if not stillHidden[a] then
            if not Core.valid(actor) then
                S.remoteNoCol[a] = nil
            else
                local parent = get_attach_parent(actor)
                if not Core.valid(parent) or not Core.is_character(parent) then
                    pcall(function() actor:SetActorEnableCollision(true) end)
                    S.remoteNoCol[a] = nil
                end
            end
        end
    end
end

function Inv.try_install_hooks()
    if S.hooksInstalled or not cfg.enabled then return S.hooksInstalled end
    local tickPath = Core.CHAR_BP_PATH .. ":ReceiveTick"
    if not Core.valid(StaticFindObject(tickPath)) then return false end

    pcall(function() RegisterHook(tickPath, on_char_tick) end)

    local mwPath = Core.CHAR_BP_PATH .. ":InpActEvt_IA_MouseWheel_K2Node_EnhancedInputActionEvent_32"
    if Core.valid(StaticFindObject(mwPath)) then
        pcall(function() RegisterHook(mwPath, on_mouse_wheel) end)
    end
    local interactPath = Core.CHAR_BP_PATH .. ":StartInteract"
    if Core.valid(StaticFindObject(interactPath)) then
        pcall(function() RegisterHook(interactPath, on_start_interact_pre) end)
    end
    local repPath = Core.CHAR_BP_PATH .. ":OnRep_CurrentPickUpActor"
    if Core.valid(StaticFindObject(repPath)) then
        pcall(function() RegisterHook(repPath, on_rep_pickup_post) end)
    end
    local dropPath = Core.CHAR_BP_PATH .. ":Internal_DropActor"
    if Core.valid(StaticFindObject(dropPath)) then
        pcall(function() RegisterHook(dropPath, on_internal_drop_post) end)
    end
    local monkeyPath = Core.CHAR_BP_PATH .. ":CheckForMonkeyGrab"
    if Core.valid(StaticFindObject(monkeyPath)) then
        pcall(function() RegisterHook(monkeyPath, on_check_monkey_grab_post) end)
    end
    local attachPath = Core.CHAR_BP_PATH .. ":Internal_AttachActor"
    if Core.valid(StaticFindObject(attachPath)) then
        pcall(function() RegisterHook(attachPath, on_internal_attach_post) end)
    end
    try_install_late_hooks()

    S.hooksInstalled = true
    Core.log("Inventory hooks installed (%d slots, auto-stash=%s).", cfg.max_slots or 3, tostring(cfg.auto_stash_on_pickup))
    return true
end

function Inv.dump_debug()
    local pawn = get_pawn()
    local pc = Core.local_pc()
    Core.log("--- Inventory Debug ---")
    Core.log("Authority(PC)=%s | ActiveSlot=%d | ClientAttachHook=%s | Bar=%s",
        tostring(pc and Core.call(pc, "HasAuthority")), S.activeSlot, tostring(S.clientAttachHookInstalled), Inv.format_bar())
    if pawn then
        Inv.sync(pawn)
        local pLoc = Core.call(pawn, "K2_GetActorLocation")
        Core.log("Held=%s", Core.full_name(get_held(pawn)))
        for i = 1, (cfg.max_slots or 3) do
            local it = S.slots[i]
            if Core.valid(it) then
                local sc = Core.call(it, "GetActorScale3D")
                local scStr = sc and string.format("(%.2f,%.2f,%.2f)", sc.X, sc.Y, sc.Z) or "nil"
                local aLoc = Core.call(it, "K2_GetActorLocation")
                local dz = (aLoc and pLoc) and (aLoc.Z - pLoc.Z) or 0
                local okR, repZ = pcall(function() return it.AttachmentReplication.LocationOffset.Z end)
                local colOn = Core.call(it, "GetActorEnableCollision")
                local sm = Core.get(it, "StaticMesh")
                local smCol = sm and Core.call(sm, "GetCollisionEnabled") or "?"
                Core.log("  slot[%d]: %s | scale=%s | dZ=%.0f | repZ=%s | actorCol=%s | smCol=%s",
                    i, Core.item_name(it), scStr, dz, okR and string.format("%.0f", repZ) or "?", tostring(colOn), tostring(smCol))
            end
        end
    end
end

return Inv
