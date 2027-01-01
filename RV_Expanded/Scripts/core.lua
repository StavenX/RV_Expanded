local Core = {}

Core.TAG = "[RV_Expanded] "
Core.verbose = false

Core.CHAR_BP_PATH = "/Game/Ride/Character/Blueprints/BP_FirstPersonCharacter.BP_FirstPersonCharacter_C"
Core.CHAR_NATIVE  = "/Script/Ride.RGFirstPersonCharacter"
Core.VEH_BP_PATH  = "/Game/Ride/Vehicle/Blueprints/BP_VehicleBase.BP_VehicleBase_C"

Core.VEHICLE_PATHS = {
    "/Script/Ride.RGVehicleSystemPawn",
    "/Script/Ride.RGWheeledVehiclePawn",
    "/Script/Ride.RGWaterVehicle",
    "/Script/VehicleSystemPlugin.VehicleSystemBase",
}

function Core.log(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    print(Core.TAG .. (ok and msg or tostring(fmt)) .. "\n")
end

function Core.vlog(fmt, ...)
    if Core.verbose then Core.log(fmt, ...) end
end

local seenLogs = {}
function Core.log_once(key, fmt, ...)
    if seenLogs[key] then return end
    seenLogs[key] = true
    Core.log(fmt, ...)
end

function Core.valid(obj)
    if obj == nil then return false end
    local t = type(obj)
    if t ~= "userdata" and t ~= "table" then return false end
    local ok, res = pcall(function() return obj:IsValid() end)
    return ok and res == true
end

function Core.addr(obj)
    if not Core.valid(obj) then return nil end
    local ok, a = pcall(function() return obj:GetAddress() end)
    return ok and a or nil
end

function Core.same(a, b)
    local aa, bb = Core.addr(a), Core.addr(b)
    return aa ~= nil and aa == bb
end

function Core.get(obj, prop)
    if not Core.valid(obj) then return nil end
    local ok, res = pcall(function() return obj[prop] end)
    return ok and res or nil
end

function Core.set(obj, prop, val)
    if not Core.valid(obj) then return false end
    local ok, err = pcall(function() obj[prop] = val end)
    if not ok then Core.log_once("set:" .. prop, "could not set %s: %s", prop, tostring(err)) end
    return ok
end

function Core.call(obj, fn, ...)
    if not Core.valid(obj) then return nil end
    local args = table.pack(...)
    local ok, res = pcall(function() return obj[fn](obj, table.unpack(args, 1, args.n)) end)
    if ok then return res end
    Core.log_once("call:" .. fn, "call %s failed: %s", fn, tostring(res))
    return nil
end

function Core.has_function(obj, fn)
    if not Core.valid(obj) then return false end
    local ok, kind = pcall(function()
        local f = obj[fn]
        if type(f) == "function" then return "UFunction" end
        return f:type()
    end)
    return ok and kind == "UFunction"
end

function Core.full_name(obj)
    if not Core.valid(obj) then return "invalid" end
    local ok, s = pcall(function() return obj:GetFullName() end)
    return ok and s or "unknown"
end

function Core.class_name(obj)
    if not Core.valid(obj) then return "?" end
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

function Core.to_string(v)
    if v == nil then return nil end
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v:ToString() end)
    return ok and s or tostring(v)
end

-- UE4SS out-param tables may populate either the named field or positional [1].
function Core.read_out(tbl, field)
    if type(tbl) ~= "table" then return nil end
    if tbl[field] ~= nil then return tbl[field] end
    if tbl[1] ~= nil then return tbl[1] end
    return nil
end

-- RegisterHook passes RemoteUnrealParam wrappers that expose :get() instead of :IsValid().
function Core.param(p)
    if p == nil then return nil end
    local ok, v = pcall(function() return p:get() end)
    if ok then return v end
    return p
end

function Core.clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi end
    return v
end

local classCache = {}
function Core.find_class(path)
    local c = classCache[path]
    if c and Core.valid(c) then return c end
    local ok, found = pcall(StaticFindObject, path)
    if ok and Core.valid(found) then
        classCache[path] = found
        return found
    end
    return nil
end

function Core.is_a(obj, path)
    if not Core.valid(obj) then return false end
    local cls = Core.find_class(path)
    if not cls then return false end
    local ok, res = pcall(function() return obj:IsA(cls) end)
    return ok and res == true
end

function Core.is_character(actor)
    if not Core.valid(actor) then return false end
    if Core.is_a(actor, Core.CHAR_NATIVE) then return true end
    return Core.full_name(actor):find("BP_FirstPersonCharacter", 1, true) ~= nil
end

function Core.is_vehicle(actor)
    if not Core.valid(actor) then return false end
    for _, p in ipairs(Core.VEHICLE_PATHS) do
        if Core.is_a(actor, p) then return true end
    end
    local n = Core.class_name(actor)
    return n:find("Vehicle") ~= nil or n:find("Winnebago") ~= nil
        or n:find("Truck") ~= nil or n:find("Boat") ~= nil or n:find("Helicopter") ~= nil
end

function Core.is_seated(char)
    if not Core.valid(char) then return false end
    for _, obj in ipairs({ char, Core.get(char, "CharacterMovement") }) do
        if Core.valid(obj) and Core.has_function(obj, "IsPlayerPassenger") then
            if Core.call(obj, "IsPlayerPassenger") == true then return true end
        end
    end
    local parent = Core.call(char, "GetAttachParentActor")
    local depth = 0
    while Core.valid(parent) and depth < 4 do
        if Core.is_vehicle(parent) then return true end
        parent = Core.call(parent, "GetAttachParentActor")
        depth = depth + 1
    end
    return false
end

function Core.is_incapacitated(pawn)
    if not Core.valid(pawn) then return true end
    if Core.call(pawn, "IsDead") == true then return true end
    if Core.get(pawn, "IsRagdoll") == true then return true end
    return false
end

-- On listen servers or after map travel, multiple local PlayerControllers can exist;
-- score by active Player/Pawn/PlayerState to pick the live controller.
local cachedPC, nextPCCheck = nil, 0
function Core.local_pc()
    if Core.valid(cachedPC) and os.time() < nextPCCheck then
        return cachedPC
    end
    nextPCCheck = os.time() + 2
    local best, bestScore = nil, -1
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if Core.valid(pc) and Core.call(pc, "IsLocalController") == true then
            local score = 0
            if Core.valid(Core.get(pc, "Player")) then score = score + 4 end
            if Core.valid(Core.call(pc, "K2_GetPawn")) then score = score + 2 end
            if Core.valid(Core.get(pc, "PlayerState")) then score = score + 1 end
            if score > bestScore then best, bestScore = pc, score end
        end
    end
    cachedPC = best
    return best
end

function Core.local_pawn()
    local pc = Core.local_pc()
    if not pc then return nil end
    local pawn = Core.call(pc, "K2_GetPawn")
    if Core.valid(pawn) then return pawn end
    pawn = Core.get(pc, "Pawn")
    if Core.valid(pawn) then return pawn end
    return nil
end

function Core.is_in_frontend(pc)
    if not Core.valid(pc) then return true end
    local world = Core.call(pc, "GetWorld")
    if not Core.valid(world) then return true end
    return Core.full_name(world):find("Frontend", 1, true) ~= nil
end

function Core.item_name(actor)
    if not Core.valid(actor) then return "Empty" end
    local displayText = nil
    pcall(function()
        local outSuccess, outName = {}, {}
        actor:GetDisplayName(outSuccess, outName)
        if Core.read_out(outSuccess, "Success") then
            local nv = Core.read_out(outName, "DisplayName")
            if nv then
                local s = Core.to_string(nv)
                if type(s) == "string" and #s > 0 then displayText = s end
            end
        end
    end)
    if displayText then return displayText end

    local name = Core.full_name(actor)
    local bp = name:match("BP_Interactable_Actor_([^%s%.]+)")
        or name:match("BP_Interactable_([^%s%.]+)")
        or name:match("BP_([^%s%.]+)")
        or name:match("([^%.]+)$")
        or name
    bp = bp:gsub("_C_%d+$", ""):gsub("_C$", ""):gsub("_%d+$", ""):gsub("_", " ")
    bp = bp:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
    bp = bp:gsub("%s+%d+$", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return bp
end

function Core.mod_dir(fallback)
    local info = debug and debug.getinfo and debug.getinfo(2, "S")
    local src = (info and info.source) or ""
    src = src:gsub("^@", ""):gsub("\\", "/")
    local dir = src:match("^(.*)/[Ss]cripts/[^/]+$")
    if dir and dir ~= "" then return dir end
    return fallback or "ue4ss/Mods/RV_Expanded"
end

function Core.file_exists(path)
    local f = io.open(path, "r")
    if f then f:close(); return true end
    return false
end

function Core.write_file(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

function Core.remove_file(path)
    pcall(os.remove, path)
end

local function deep_merge(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" and type(dst[k]) == "table" then
            deep_merge(dst[k], v)
        else
            dst[k] = v
        end
    end
end

function Core.load_config(dir, defaults)
    local cfg = {}
    deep_merge(cfg, defaults)
    local chunk, err = loadfile(dir .. "/config.lua")
    if not chunk then
        Core.log("config.lua not loaded (%s); using defaults", tostring(err))
        return cfg
    end
    local ok, user = pcall(chunk)
    if ok and type(user) == "table" then
        deep_merge(cfg, user)
    else
        Core.log("config.lua error (%s); using defaults", tostring(user))
    end
    return cfg
end

function Core.loop_game_thread(delayMs, fn)
    local safeFn = function()
        local ok, err = pcall(fn)
        if not ok then Core.log_once("loop:" .. tostring(err), "tick error: %s", tostring(err)) end
    end
    if LoopInGameThreadWithDelay then
        LoopInGameThreadWithDelay(delayMs, safeFn)
    else
        LoopAsync(delayMs, function()
            ExecuteInGameThread(safeFn)
            return false
        end)
    end
end

function Core.bind_key(keyName, modifiers, fn)
    if not keyName or keyName == "" then return end
    local ok, key = pcall(function() return Key[keyName] end)
    if not ok or key == nil then
        Core.log("Unknown key name '%s' in config.lua", tostring(keyName))
        return
    end
    local cb = function()
        ExecuteInGameThread(function()
            local okFn, err = pcall(fn)
            if not okFn then Core.log("Keybind '%s' error: %s", keyName, tostring(err)) end
        end)
    end
    if modifiers then
        RegisterKeyBind(key, modifiers, cb)
    else
        RegisterKeyBind(key, cb)
    end
end

-- Unreal Slate enum values (ESlateVisibility, ESlateBrushDrawType, ESlateBrushRoundingType).
Core.VIS_COLLAPSED      = 1
Core.VIS_HIT_INVISIBLE  = 3
Core.DRAW_NONE          = 0
Core.DRAW_IMAGE         = 3
Core.DRAW_ROUNDED_BOX   = 4
Core.ROUND_FIXED_RADIUS = 0
Core.ROUND_HALF_HEIGHT  = 1

function Core.lc(r, g, b, a) return { R = r, G = g, B = b, A = a or 1.0 } end
function Core.slate(c) return { SpecifiedColor = c, ColorUseRule = 0 } end
function Core.pad(l, t, r, b) return { Left = l, Top = t, Right = r, Bottom = b } end

local umgClasses = nil
function Core.umg()
    if umgClasses then return umgClasses end
    local paths = {
        UserWidget    = "/Script/UMG.UserWidget",
        WidgetTree    = "/Script/UMG.WidgetTree",
        CanvasPanel   = "/Script/UMG.CanvasPanel",
        Border        = "/Script/UMG.Border",
        VerticalBox   = "/Script/UMG.VerticalBox",
        HorizontalBox = "/Script/UMG.HorizontalBox",
        TextBlock     = "/Script/UMG.TextBlock",
        ProgressBar   = "/Script/UMG.ProgressBar",
        SizeBox       = "/Script/UMG.SizeBox",
        ScaleBox      = "/Script/UMG.ScaleBox",
        Overlay       = "/Script/UMG.Overlay",
        Image         = "/Script/UMG.Image",
    }
    local out = {}
    for k, p in pairs(paths) do
        local cls = Core.find_class(p)
        if not cls then return nil end
        out[k] = cls
    end
    umgClasses = out
    return umgClasses
end

function Core.new_widget(cls, outer)
    local obj = StaticConstructObject(cls, outer)
    if not Core.valid(obj) then
        error("StaticConstructObject failed for " .. tostring(cls))
    end
    return obj
end

-- Borrow an existing /Game/ font asset from loaded UI widgets to match native text styling.
local cachedGameFont = nil
function Core.game_font()
    if cachedGameFont == false then return nil end
    if Core.valid(cachedGameFont) then return cachedGameFont end
    local all = FindAllOf("TextBlock") or {}
    for _, tb in ipairs(all) do
        local ok, fo = pcall(function() return tb.Font.FontObject end)
        if ok and Core.valid(fo) then
            local path = Core.full_name(fo)
            if path:find("/Game/", 1, true) then
                cachedGameFont = fo
                Core.vlog("Borrowed game font: %s", path)
                return fo
            end
        end
    end
    return nil
end

function Core.make_text(tree, size, bold, color)
    local C = Core.umg()
    local t = Core.new_widget(C.TextBlock, tree)
    local gf = Core.game_font()
    pcall(function()
        local f = t.Font
        if gf then f.FontObject = gf end
        f.Size = size
        f.TypefaceFontName = FName(bold and "Bold" or "Regular")
        f.OutlineSettings.OutlineSize = 1
    end)
    t:SetColorAndOpacity(Core.slate(color))
    t:SetShadowOffset({ X = 1.0, Y = 1.0 })
    t:SetShadowColorAndOpacity(Core.lc(0, 0, 0, 0.55))
    return t
end

function Core.style_rounded_border(border, bgColor, outlineColor, outlineWidth, cornerRadius)
    pcall(function()
        local b = border.Background
        b.DrawAs = Core.DRAW_ROUNDED_BOX
        b.ResourceName = FName("None")
        local tc = b.TintColor.SpecifiedColor
        tc.R, tc.G, tc.B, tc.A = bgColor.R, bgColor.G, bgColor.B, bgColor.A or 1.0
        b.TintColor.ColorUseRule = 0
        local ol = b.OutlineSettings
        ol.RoundingType = Core.ROUND_FIXED_RADIUS
        ol.CornerRadii.X = cornerRadius
        ol.CornerRadii.Y = cornerRadius
        ol.CornerRadii.Z = cornerRadius
        ol.CornerRadii.W = cornerRadius
        ol.Width = outlineWidth or 0
        if outlineColor then
            local oc = ol.Color.SpecifiedColor
            oc.R, oc.G, oc.B, oc.A = outlineColor.R, outlineColor.G, outlineColor.B, outlineColor.A or 1.0
            ol.Color.ColorUseRule = 0
        end
    end)
end

-- Hot-reloading Lua leaves previously created viewport widgets alive unless pruned by prefix.
function Core.remove_orphan_widgets(prefix)
    pcall(function()
        for _, w in ipairs(FindAllOf("UserWidget") or {}) do
            if Core.valid(w) then
                local n = w:GetFName():ToString()
                if n:sub(1, #prefix) == prefix then
                    w:RemoveFromParent()
                end
            end
        end
    end)
end

return Core
