-- Patches RV gearbox properties to reduce shift lag and prevent stalling on upshifts.
local Core = require("core")

local RV = {}
local cfg = {}
local patched = {}
local hookInstalled = false

function RV.init(rvCfg)
    cfg = rvCfg or {}
end

local function patch_vehicle(veh)
    if not cfg.enabled or not Core.valid(veh) then return end
    local a = Core.addr(veh)
    if not a or patched[a] then return end

    -- Must stay > 0: setting GearSwitchTime to 0 cancels Unreal's SetTimer inside
    -- AVS_Vehicle_C:ChangeGear and leaves the vehicle stuck unable to finish shifting.
    local switchTime = math.max(0.02, tonumber(cfg.gear_switch_time) or 0.05)

    local ok, err = pcall(function()
        veh.ZeroThrottleWhileShifting = cfg.zero_throttle_while_shifting == true
        veh.GearSwitchTime = switchTime

        local gears = veh.Gears
        if gears and gears.ForEach then
            local floorT = cfg.min_torque_floor or 140.0
            local spdMult = cfg.start_speed_mult or 0.6
            gears:ForEach(function(idx, elem)
                if idx >= 2 then -- Index 1 is Reverse; patch forward gears only.
                    local g = elem:get()
                    if g then
                        local maxT = tonumber(g.MaxTorque) or 250.0
                        local minT = tonumber(g.MinTorque) or 20.0
                        local target = math.min(floorT, maxT)
                        if minT < target then g.MinTorque = target end
                        local startSpd = tonumber(g.StartSpeed) or 0.0
                        if startSpd > 0.0 and spdMult < 1.0 then
                            g.StartSpeed = startSpd * spdMult
                        end
                    end
                end
            end)
        end
    end)

    if ok then
        patched[a] = true
        Core.log("Patched RV smooth-shifting on %s (SwitchTime=%.2f, MinTorqueFloor=%.0f)",
            Core.class_name(veh), switchTime, cfg.min_torque_floor or 140.0)
    else
        Core.log_once("rv_patch:" .. tostring(a), "Failed to patch RV: %s", tostring(err))
    end
end

local function on_gearbox_shift_post(vehParam, _GearNum)
    if not cfg.enabled then return end
    local veh = Core.param(vehParam)
    if not Core.valid(veh) then return end
    patch_vehicle(veh)
end

function RV.try_install_hooks()
    if hookInstalled or not cfg.enabled then return hookInstalled end
    local path = Core.VEH_BP_PATH .. ":HandleGearBoxShift"
    if not Core.valid(StaticFindObject(path)) then return false end
    pcall(function() RegisterHook(path, function() end, on_gearbox_shift_post) end)
    hookInstalled = true
    RV.sweep()
    return true
end

function RV.sweep()
    if not cfg.enabled then return end
    for _, veh in ipairs(FindAllOf("BP_VehicleBase_C") or {}) do
        if Core.valid(veh) then patch_vehicle(veh) end
    end
end

function RV.dump_debug()
    Core.log("--- RV Smooth-Shifting Debug ---")
    for _, veh in ipairs(FindAllOf("BP_VehicleBase_C") or {}) do
        if Core.valid(veh) then
            Core.log("RV %s | Gear=%s | SwitchTime=%.2f | ZeroThrottle=%s | isShifting=%s | RPM=%.0f | Torque=%.1f",
                Core.class_name(veh),
                tostring(Core.get(veh, "CurrentGear")),
                tonumber(Core.get(veh, "GearSwitchTime")) or -1,
                tostring(Core.get(veh, "ZeroThrottleWhileShifting")),
                tostring(Core.get(veh, "isShifting")),
                tonumber(Core.get(veh, "RPM")) or 0,
                tonumber(Core.get(veh, "Torque")) or 0)
        end
    end
end

return RV
