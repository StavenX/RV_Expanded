-- On-foot third-person camera (freecam orbit or spring-arm rig) with front view.
local Core = require("core")

local TP = {}
local cfg = {}

local PRIMITIVE    = "/Script/Engine.PrimitiveComponent"
local SPRING_ARM   = "/Script/Engine.SpringArmComponent"
local CAMERA_ACTOR = "/Script/Engine.CameraActor"
local FP_NONE, FP_WORLD_SPACE = 0, 2
local SNAP_TO_TARGET = 2
local SHARED = "RVExp_TP_v1_"

local KEY_UP    = { KeyName = FName("Up") }
local KEY_DOWN  = { KeyName = FName("Down") }
local KEY_LEFT  = { KeyName = FName("Left") }
local KEY_RIGHT = { KeyName = FName("Right") }

local S = {
    enabled = false,
    front = false,
    distance = 260,
    targetDistance = 260,
    frontDistance = 220,
    targetFrontDistance = 220,
    shoulder = 45,
    targetShoulder = 45,
    rig = nil,
    changed = {},
    reassertAt = 0,
    lastSmoothAt = 0,
    cleanedUp = false,
}

function TP.init(tpCfg)
    cfg = tpCfg or {}
    S.enabled = cfg.start_enabled == true
    S.distance = cfg.distance or 260
    S.targetDistance = S.distance
    S.frontDistance = cfg.front_distance or 220
    S.targetFrontDistance = S.frontDistance
    S.shoulder = cfg.shoulder_offset or 45
    S.targetShoulder = S.shoulder
    S.lastSmoothAt = os.clock()
end

-- Persist active rig handles and original visibility flags in ModRef shared
-- variables so Lua hot-reloads (Ctrl+R) can tear down orphaned actors/meshes.
local function share_state()
    pcall(function()
        local r = S.rig
        ModRef:SetSharedVariable(SHARED .. "char", r and r.body or nil)
        ModRef:SetSharedVariable(SHARED .. "arm", r and r.arm or nil)
        ModRef:SetSharedVariable(SHARED .. "cam", r and r.cam or nil)
        ModRef:SetSharedVariable(SHARED .. "pcm", r and r.pcm or nil)
        local saved = r and r.saved
        ModRef:SetSharedVariable(SHARED .. "fov", saved and saved.fov or nil)
        ModRef:SetSharedVariable(SHARED .. "dist", saved and saved.dist or nil)
        local parts = {}
        for name, e in pairs(S.changed) do
            parts[#parts + 1] = string.format("%s=%s,%s,%s", name, tostring(e.own), tostring(e.fp), tostring(e.vis))
        end
        ModRef:SetSharedVariable(SHARED .. "changed", table.concat(parts, ";"))
    end)
end

local propsByClass = {}
local function component_names(char)
    local key = Core.class_name(char)
    if propsByClass[key] then return propsByClass[key] end
    local names = { "Mesh" }
    local ok, cls = pcall(function() return char:GetClass() end)
    local depth = 0
    while ok and Core.valid(cls) and depth < 16 do
        if Core.full_name(cls):find("/Script/Engine%.", 1, false) then break end
        pcall(function()
            cls:ForEachProperty(function(prop)
                if prop:GetClass():GetFName():ToString() == "ObjectProperty" then
                    names[#names + 1] = prop:GetFName():ToString()
                end
            end)
        end)
        ok, cls = pcall(function() return cls:GetSuperStruct() end)
        depth = depth + 1
    end
    propsByClass[key] = names
    return names
end

local function is_overlay(comp)
    local n = Core.class_name(comp)
    return n:find("Widget") ~= nil or n:find("TextRender") ~= nil or n:find("Billboard") ~= nil
end

local function set_fp_type(comp, val)
    if Core.has_function(comp, "SetFirstPersonPrimitiveType") then
        Core.call(comp, "SetFirstPersonPrimitiveType", val)
    else
        Core.set(comp, "FirstPersonPrimitiveType", val)
    end
end

local function apply_entry(e)
    if e.own ~= nil then
        local want = not e.own
        if Core.get(e.comp, "bOwnerNoSee") ~= want then Core.call(e.comp, "SetOwnerNoSee", want) end
    end
    if e.fp ~= nil and Core.get(e.comp, "FirstPersonPrimitiveType") ~= FP_NONE then
        set_fp_type(e.comp, FP_NONE)
    end
    if e.vis ~= nil and Core.get(e.comp, "bVisible") ~= false then
        Core.call(e.comp, "SetVisibility", false, false)
    end
end

local function undo_entry(comp, own, fp, vis)
    if own ~= nil then Core.call(comp, "SetOwnerNoSee", own) end
    if fp ~= nil then set_fp_type(comp, fp) end
    if vis ~= nil then Core.call(comp, "SetVisibility", vis, false) end
end

-- Flip owner-visibility flags and clear WorldSpace first-person rendering so the
-- local body renders in third-person while hiding 1P-only arms and world overlays.
local function prepare_body(char, mode)
    for _, name in ipairs(component_names(char)) do
        local comp = Core.get(char, name)
        if Core.valid(comp) and Core.is_a(comp, PRIMITIVE) then
            local e = S.changed[name]
            if e then
                apply_entry(e)
            else
                local onlyOwner = Core.get(comp, "bOnlyOwnerSee") == true
                local ownerNo = Core.get(comp, "bOwnerNoSee") == true
                e = { comp = comp }
                if is_overlay(comp) then
                    if mode == "rig" and ownerNo and Core.get(comp, "bVisible") == true then e.vis = true end
                elseif mode == "freecam" then
                    if onlyOwner and not ownerNo then e.own = false
                    elseif ownerNo and not onlyOwner then e.own = true end
                end
                if not is_overlay(comp) and not onlyOwner and Core.get(comp, "FirstPersonPrimitiveType") == FP_WORLD_SPACE then
                    e.fp = FP_WORLD_SPACE
                end
                if e.own ~= nil or e.fp ~= nil or e.vis ~= nil then
                    S.changed[name] = e
                    apply_entry(e)
                end
            end
        end
    end
end

local function restore_body()
    for _, e in pairs(S.changed) do
        if Core.valid(e.comp) then undo_entry(e.comp, e.own, e.fp, e.vis) end
    end
    S.changed = {}
end

function TP.resync_body()
    local r = S.rig
    if r and Core.valid(r.body) then
        prepare_body(r.body, r.bodyMode)
    end
end

local function set_vector(obj, prop, x, y, z)
    local ok = pcall(function()
        local v = obj[prop]
        v.X, v.Y, v.Z = x, y, z
    end)
    if not ok then Core.set(obj, prop, { X = x, Y = y, Z = z }) end
end

local function apply_freecam(pc, pcm)
    Core.set(pcm, "FreeCamDistance", S.distance)
    set_vector(pcm, "FreeCamOffset", 0, S.shoulder, cfg.height or 55)
    Core.call(pc, "ClientSetCameraMode", FName("FreeCam"))
end

local function start_freecam(pc, char)
    local pcm = Core.get(pc, "PlayerCameraManager")
    if not Core.valid(pcm) then error("no PlayerCameraManager") end
    local saved = { fov = Core.get(pcm, "DefaultFOV"), dist = Core.get(pcm, "FreeCamDistance") }
    local fov = Core.call(pcm, "GetFOVAngle")
    if type(fov) == "number" and fov > 10 then Core.set(pcm, "DefaultFOV", fov) end
    S.rig = { mode = "freecam", target = char, pc = pc, pcm = pcm, saved = saved }
    apply_freecam(pc, pcm)
end

local function stop_freecam(r)
    if Core.valid(r.pc) then Core.call(r.pc, "ClientSetCameraMode", FName("Default")) end
    if Core.valid(r.pcm) and r.saved then
        if type(r.saved.fov) == "number" then Core.set(r.pcm, "DefaultFOV", r.saved.fov) end
        if type(r.saved.dist) == "number" then Core.set(r.pcm, "FreeCamDistance", r.saved.dist) end
    end
end

local function apply_arm(arm, front)
    Core.set(arm, "TargetArmLength", front and S.frontDistance or S.distance)
    pcall(function()
        local o = arm.SocketOffset
        o.X, o.Y, o.Z = 0, front and 0 or S.shoulder, 0
    end)
end

local function start_rig(pc, char, front)
    local world = char:GetWorld()
    local armCls, camCls = Core.find_class(SPRING_ARM), Core.find_class(CAMERA_ACTOR)
    if not (armCls and camCls) then error("SpringArm/CameraActor class not found") end
    local arm = char:AddComponentByClass(armCls, false, {
        Translation = { X = 0, Y = 0, Z = cfg.height or 55 },
        Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }, false)
    if not Core.valid(arm) then error("could not add SpringArmComponent") end
    if front then
        Core.set(arm, "bUsePawnControlRotation", false)
        Core.set(arm, "bInheritPitch", false)
        Core.set(arm, "bInheritRoll", false)
        Core.call(arm, "K2_SetRelativeRotation", { Pitch = cfg.front_pitch or -8, Yaw = 180, Roll = 0 }, false, {}, false)
    else
        Core.set(arm, "bUsePawnControlRotation", true)
    end
    Core.set(arm, "bDoCollisionTest", true)
    Core.set(arm, "ProbeSize", 12)
    if (cfg.camera_lag or 0) > 0 then
        Core.set(arm, "bEnableCameraLag", true)
        Core.set(arm, "CameraLagSpeed", cfg.camera_lag)
    end
    apply_arm(arm, front)

    local loc = Core.call(char, "K2_GetActorLocation") or { X = 0, Y = 0, Z = 0 }
    local cam = world:SpawnActor(camCls, { X = loc.X, Y = loc.Y, Z = loc.Z }, { Pitch = 0, Yaw = 0, Roll = 0 })
    if not Core.valid(cam) then
        Core.call(arm, "K2_DestroyComponent", arm)
        error("could not spawn CameraActor")
    end
    local camComp = Core.has_function(cam, "GetCameraComponent") and Core.call(cam, "GetCameraComponent") or Core.get(cam, "CameraComponent")
    if Core.valid(camComp) then
        local pcm = Core.get(pc, "PlayerCameraManager")
        local fov = Core.valid(pcm) and Core.call(pcm, "GetFOVAngle") or nil
        if type(fov) == "number" and fov > 10 then Core.set(camComp, "FieldOfView", fov) end
        Core.set(camComp, "bConstrainAspectRatio", false)
    end
    Core.call(cam, "K2_AttachToComponent", arm, FName("SpringEndpoint"), SNAP_TO_TARGET, SNAP_TO_TARGET, SNAP_TO_TARGET, false)
    Core.call(pc, "SetViewTargetWithBlend", cam, 0.12, 0, 0.0, false)
    S.rig = { mode = "rig", target = char, pc = pc, arm = arm, cam = cam }
end

local function stop_rig(r)
    if Core.valid(r.pc) and Core.valid(r.target) then
        Core.call(r.pc, "SetViewTargetWithBlend", r.target, 0.1, 0, 0.0, false)
    end
    if Core.valid(r.cam) then Core.call(r.cam, "K2_DestroyActor") end
    if Core.valid(r.arm) then Core.call(r.arm, "K2_DestroyComponent", r.arm) end
end

local function tear_down(reason)
    local r = S.rig
    S.rig = nil
    if r then
        if r.mode == "rig" then stop_rig(r) else stop_freecam(r) end
    end
    restore_body()
    share_state()
    if reason then Core.vlog("3P off (%s)", reason) end
end

-- Also checks the legacy RVInv_TP_v2_ prefix in case of an in-place upgrade reload.
local function cleanup_previous_reload(pc)
    for _, pref in ipairs({ SHARED, "RVInv_TP_v2_" }) do
        pcall(function()
            local char = ModRef:GetSharedVariable(pref .. "char")
            local arm  = ModRef:GetSharedVariable(pref .. "arm")
            local cam  = ModRef:GetSharedVariable(pref .. "cam")
            local pcm  = ModRef:GetSharedVariable(pref .. "pcm")
            local fov  = ModRef:GetSharedVariable(pref .. "fov")
            local dist = ModRef:GetSharedVariable(pref .. "dist")
            local changed = ModRef:GetSharedVariable(pref .. "changed")
            if Core.valid(cam) then
                if Core.valid(char) then Core.call(pc, "SetViewTargetWithBlend", char, 0.0, 0, 0.0, false) end
                Core.call(cam, "K2_DestroyActor")
            end
            if Core.valid(arm) then Core.call(arm, "K2_DestroyComponent", arm) end
            if Core.valid(pcm) then
                if type(fov) == "number" then Core.set(pcm, "DefaultFOV", fov) end
                if type(dist) == "number" then Core.set(pcm, "FreeCamDistance", dist) end
            end
            if Core.valid(char) and type(changed) == "string" and changed ~= "" then
                local function parse(v)
                    if v == "nil" then return nil end
                    if v == "true" then return true end
                    if v == "false" then return false end
                    return tonumber(v)
                end
                for entry in changed:gmatch("[^;]+") do
                    local name, own, fp, vis = entry:match("^(.-)=([^,]*),([^,]*),([^,]*)$")
                    local comp = name and Core.get(char, name)
                    if Core.valid(comp) then undo_entry(comp, parse(own), parse(fp), parse(vis)) end
                end
            end
        end)
    end
    if Core.has_function(pc, "ClientSetCameraMode") then
        Core.call(pc, "ClientSetCameraMode", FName("Default"))
    end
    share_state()
end

-- Rejects vehicle pawns so driving always stays in first-person.
local function get_onfoot_target(pc)
    local pawn = Core.call(pc, "K2_GetPawn")
    if not Core.valid(pawn) then return nil end
    if not Core.is_character(pawn) then return nil end
    if Core.call(pawn, "IsDead") == true then return nil end
    if not cfg.allow_when_seated and Core.is_seated(pawn) then return nil end
    return pawn
end

function TP.tick()
    if not cfg.enabled then return end
    local pc = Core.local_pc()
    if not pc then return end
    if not S.cleanedUp then
        S.cleanedUp = true
        cleanup_previous_reload(pc)
    end

    local char = S.enabled and get_onfoot_target(pc) or nil
    local r = S.rig
    if r and (not char or not Core.same(r.target, char) or not Core.same(r.pc, pc)
        or r.front ~= S.front
        or (r.mode == "rig" and (not Core.valid(r.arm) or not Core.valid(r.cam)))) then
        tear_down(char and "view changed" or "returned to first-person")
        r = nil
    end

    if char and not r then
        local mode = (S.front or cfg.camera_mode == "rig") and "rig" or "freecam"
        local ok, err = pcall(function()
            if mode == "rig" then start_rig(pc, char, S.front) else start_freecam(pc, char) end
            S.rig.front = S.front
            S.rig.body = char
            S.rig.bodyMode = mode
            prepare_body(char, mode)
            share_state()
        end)
        if not ok then
            Core.log("3P start failed: %s", tostring(err))
            tear_down()
            S.enabled = false
        end
        return
    end
    if not r then return end

    if r.mode == "freecam" and Core.valid(r.pcm) then
        apply_freecam(pc, r.pcm)
    end
    if os.time() >= S.reassertAt then
        S.reassertAt = os.time() + 1
        if r.mode == "rig" and Core.has_function(pc, "GetViewTarget") then
            local vt = Core.call(pc, "GetViewTarget")
            if vt and not Core.same(vt, r.cam) then
                Core.call(pc, "SetViewTargetWithBlend", r.cam, 0.0, 0, 0.0, false)
            end
        end
        if Core.valid(r.body) then prepare_body(r.body, r.bodyMode) end
    end
end

local function apply_placement()
    local r = S.rig
    if not r then return end
    if r.mode == "rig" and Core.valid(r.arm) then apply_arm(r.arm, r.front) end
    if r.mode == "freecam" and Core.valid(r.pcm) then apply_freecam(r.pc, r.pcm) end
end

function TP.smooth_tick()
    if not cfg.enabled or not S.rig then
        S.lastSmoothAt = os.clock()
        return
    end
    local r = S.rig
    local pc = r.pc
    if not Core.valid(pc) then return end

    local now = os.clock()
    local dt = Core.clamp(now - S.lastSmoothAt, 0.001, 0.05)
    S.lastSmoothAt = now

    if Core.get(pc, "bShowMouseCursor") ~= true then
        local zoomSpeed = cfg.zoom_speed or 280.0
        local minD = cfg.min_distance or 120
        local maxD = cfg.max_distance or 650

        local okU, up = pcall(function() return pc:IsInputKeyDown(KEY_UP) end)
        local okD, dn = pcall(function() return pc:IsInputKeyDown(KEY_DOWN) end)
        if okU and up == true then
            if r.front then
                S.targetFrontDistance = Core.clamp(S.targetFrontDistance - zoomSpeed * dt, 80, maxD)
            else
                S.targetDistance = Core.clamp(S.targetDistance - zoomSpeed * dt, minD, maxD)
            end
        elseif okD and dn == true then
            if r.front then
                S.targetFrontDistance = Core.clamp(S.targetFrontDistance + zoomSpeed * dt, 80, maxD)
            else
                S.targetDistance = Core.clamp(S.targetDistance + zoomSpeed * dt, minD, maxD)
            end
        end

        if not r.front then
            local mag = math.abs(cfg.shoulder_offset or 45)
            local okL, left = pcall(function() return pc:IsInputKeyDown(KEY_LEFT) end)
            local okR, right = pcall(function() return pc:IsInputKeyDown(KEY_RIGHT) end)
            if okL and left == true then
                S.targetShoulder = -mag
            elseif okR and right == true then
                S.targetShoulder = mag
            end
        end
    end

    local alpha = 1.0 - math.exp(-(cfg.smooth_speed or 12.0) * dt)
    local moved = false

    if math.abs(S.targetDistance - S.distance) > 0.05 then
        S.distance = S.distance + (S.targetDistance - S.distance) * alpha
        moved = true
    end
    if math.abs(S.targetFrontDistance - S.frontDistance) > 0.05 then
        S.frontDistance = S.frontDistance + (S.targetFrontDistance - S.frontDistance) * alpha
        moved = true
    end
    if math.abs(S.targetShoulder - S.shoulder) > 0.05 then
        S.shoulder = S.shoulder + (S.targetShoulder - S.shoulder) * alpha
        moved = true
    end

    if moved then apply_placement() end
end

function TP.toggle()
    if not cfg.enabled then return end
    S.enabled = not S.enabled
    Core.log("Third-person (on-foot): %s", S.enabled and "ON" or "OFF")
    TP.tick()
end

function TP.toggle_front()
    if not cfg.enabled then return end
    if not S.enabled then
        S.enabled, S.front = true, true
    else
        S.front = not S.front
    end
    Core.log("Front view: %s", S.front and "ON" or "OFF")
    TP.tick()
end

return TP
