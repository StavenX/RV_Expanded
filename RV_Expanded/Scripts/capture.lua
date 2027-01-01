-- Shared SceneCapture2D rig for item icons and player head portraits.
-- Renders unlit cutouts into a scratch RT, processes pixels in chunks on the
-- game thread to avoid frame hitches, and caches RGBA PNGs in %TEMP%.
local Core = require("core")

local Cap = {}
Cap.enabled = true

local SCS_FINAL_COLOR_LDR = 2
local RTF_RGBA8           = 2
local PRM_SHOW_ONLY_LIST  = 2

-- Strip lighting and post-processing so the ShowOnly background stays pure black
-- for reliable border flood-fill keying.
local FLAT_SHOW_FLAGS = {
    { ShowFlagName = "Lighting",       Enabled = false },
    { ShowFlagName = "EyeAdaptation",  Enabled = false },
    { ShowFlagName = "Fog",            Enabled = false },
    { ShowFlagName = "Atmosphere",     Enabled = false },
    { ShowFlagName = "Bloom",          Enabled = false },
}

local MESH_COMP = "/Script/Engine.MeshComponent"

local rig, comp, rigWorldAddr = nil, nil, nil
local renderLib, systemLib, mathLib = nil, nil, nil
local modDir = nil
local scratchRTs = {}

local activeJobs = {}
local inFlightKeys = {}

function Cap.init(dir, wantEnabled)
    modDir = dir
    Cap.enabled = wantEnabled == true
    activeJobs = {}
    inFlightKeys = {}
    scratchRTs = {}
end

function Cap.confirm_ok() end

-- Minimal uncompressed RGBA PNG encoder (zlib stored blocks).
-- UE4SS Lua lacks a zlib binding, and writing a PNG lets ImportFileAsTexture2D
-- load true alpha transparency directly into UMG brushes.
local CRC_TABLE = nil
local function build_crc_table()
    if CRC_TABLE then return end
    CRC_TABLE = {}
    for n = 0, 255 do
        local c = n
        for _ = 1, 8 do
            if (c % 2) == 1 then
                c = math.floor(c / 2) ~ 0xEDB88320
            else
                c = math.floor(c / 2)
            end
        end
        CRC_TABLE[n] = c
    end
end

local function u32be(n)
    n = n % 4294967296
    local b4 = n % 256; n = math.floor(n / 256)
    local b3 = n % 256; n = math.floor(n / 256)
    local b2 = n % 256; n = math.floor(n / 256)
    local b1 = n % 256
    return string.char(b1, b2, b3, b4)
end

local function crc32(str)
    build_crc_table()
    local c = 0xFFFFFFFF
    for i = 1, #str do
        local idx = (c ~ string.byte(str, i)) & 0xFF
        c = (c >> 8) ~ CRC_TABLE[idx]
    end
    return (c ~ 0xFFFFFFFF) & 0xFFFFFFFF
end

local function png_chunk(ctype, data)
    local body = ctype .. data
    return u32be(#data) .. body .. u32be(crc32(body))
end

local function encode_rgba_png(w, h, rArr, gArr, bArr, aArr)
    local rows = {}
    local adlerA, adlerB = 1, 0
    local schar = string.char
    for y = 0, h - 1 do
        local line = { "\0" }
        adlerB = (adlerB + adlerA) % 65521
        local base = y * w
        for x = 1, w do
            local idx = base + x
            local r = rArr[idx] or 0
            local g = gArr[idx] or 0
            local b = bArr[idx] or 0
            local a = aArr[idx] or 0
            line[x + 1] = schar(r, g, b, a)
            adlerA = (adlerA + r) % 65521; adlerB = (adlerB + adlerA) % 65521
            adlerA = (adlerA + g) % 65521; adlerB = (adlerB + adlerA) % 65521
            adlerA = (adlerA + b) % 65521; adlerB = (adlerB + adlerA) % 65521
            adlerA = (adlerA + a) % 65521; adlerB = (adlerB + adlerA) % 65521
        end
        rows[y + 1] = table.concat(line)
    end
    local raw = table.concat(rows)

    local zparts = { "\120\001" }
    local pos, total = 1, #raw
    while pos <= total do
        local len = math.min(65535, total - pos + 1)
        local isFinal = (pos + len - 1 >= total) and 1 or 0
        local nlen = (~len) & 0xFFFF
        zparts[#zparts + 1] = schar(
            isFinal,
            len & 0xFF, (len >> 8) & 0xFF,
            nlen & 0xFF, (nlen >> 8) & 0xFF
        )
        zparts[#zparts + 1] = raw:sub(pos, pos + len - 1)
        pos = pos + len
    end
    zparts[#zparts + 1] = u32be((adlerB << 16) | adlerA)
    local idat = table.concat(zparts)

    local ihdr = u32be(w) .. u32be(h) .. "\008\006\000\000\000"
    return "\137PNG\r\n\26\n"
        .. png_chunk("IHDR", ihdr)
        .. png_chunk("IDAT", idat)
        .. png_chunk("IEND", "")
end

local function sanitize_key(k)
    return tostring(k or "item"):gsub("[^%w_%-]", "_"):sub(1, 72)
end

local function cache_file_path(safeKey)
    local tmp = os.getenv("TEMP") or os.getenv("TMP")
    if tmp and #tmp > 0 then
        return tmp:gsub("\\", "/") .. "/rv_expanded_" .. safeKey .. ".png"
    end
    return (modDir or ".") .. "/cache_" .. safeKey .. ".png"
end

local function get_render_lib()
    if not Core.valid(renderLib) then
        renderLib = StaticFindObject("/Script/Engine.Default__KismetRenderingLibrary")
    end
    return Core.valid(renderLib) and renderLib or nil
end

local function load_cached_png(world, path)
    if not Core.file_exists(path) then return nil end
    local rlib = get_render_lib()
    if not rlib or not Core.valid(world) then return nil end
    local ok, tex = pcall(function() return rlib:ImportFileAsTexture2D(world, path) end)
    if ok and Core.valid(tex) then return tex end
    return nil
end

-- Key out the black capture background via border flood-fill so genuinely dark
-- pixels inside an item's silhouette stay opaque.
local function finish_cutout_job(job)
    local size = job.size
    local total = size * size
    local rArr, gArr, bArr = job.rArr, job.gArr, job.bArr

    local aArr = {}
    local visited = {}
    for i = 1, total do aArr[i] = 255 end

    local q = {}
    local qHead, qTail = 1, 0

    local function try_seed(x, y)
        local idx = y * size + x + 1
        if not visited[idx] and rArr[idx] <= 8 and gArr[idx] <= 8 and bArr[idx] <= 8 then
            visited[idx] = true
            aArr[idx] = 0
            qTail = qTail + 1
            q[qTail] = idx
        end
    end

    for x = 0, size - 1 do
        try_seed(x, 0)
        try_seed(x, size - 1)
    end
    for y = 1, size - 2 do
        try_seed(0, y)
        try_seed(size - 1, y)
    end

    while qHead <= qTail do
        local idx = q[qHead]
        qHead = qHead + 1
        local zero = idx - 1
        local x = zero % size
        local y = math.floor(zero / size)
        if x > 0 then try_seed(x - 1, y) end
        if x < size - 1 then try_seed(x + 1, y) end
        if y > 0 then try_seed(x, y - 1) end
        if y < size - 1 then try_seed(x, y + 1) end
    end

    -- Soften 1px dark anti-aliased fringe along the transparent boundary.
    for y = 1, size - 2 do
        local base = y * size
        for x = 1, size - 2 do
            local idx = base + x + 1
            if aArr[idx] == 255 then
                if (aArr[idx - 1] == 0) or (aArr[idx + 1] == 0)
                    or (aArr[idx - size] == 0) or (aArr[idx + size] == 0) then
                    local mx = rArr[idx]
                    if gArr[idx] > mx then mx = gArr[idx] end
                    if bArr[idx] > mx then mx = bArr[idx] end
                    if mx <= 28 then
                        aArr[idx] = math.floor((mx / 28.0) * 255)
                    end
                end
            end
        end
    end

    -- Crop tightly to a square bounding box around opaque pixels so small items fill the slot.
    local outW, outH = size, size
    local oR, oG, oB, oA = rArr, gArr, bArr, aArr

    if job.autoCrop then
        local minX, maxX, minY, maxY = size, -1, size, -1
        for y = 0, size - 1 do
            local base = y * size
            for x = 0, size - 1 do
                if aArr[base + x + 1] > 0 then
                    if x < minX then minX = x end
                    if x > maxX then maxX = x end
                    if y < minY then minY = y end
                    if y > maxY then maxY = y end
                end
            end
        end
        if maxX >= minX and maxY >= minY then
            local bw = maxX - minX + 1
            local bh = maxY - minY + 1
            local padPx = math.max(2, math.floor(math.max(bw, bh) * 0.06))
            local side = math.min(size, math.max(bw, bh) + padPx * 2)
            local cx = math.floor((minX + maxX) * 0.5)
            local cy = math.floor((minY + maxY) * 0.5)
            local x0 = Core.clamp(cx - math.floor(side * 0.5), 0, size - side)
            local y0 = Core.clamp(cy - math.floor(side * 0.5), 0, size - side)

            if side >= 8 and side < size then
                outW, outH = side, side
                oR, oG, oB, oA = {}, {}, {}, {}
                local dst = 0
                for yy = y0, y0 + side - 1 do
                    local sBase = yy * size
                    for xx = x0, x0 + side - 1 do
                        dst = dst + 1
                        local sIdx = sBase + xx + 1
                        oR[dst] = rArr[sIdx]
                        oG[dst] = gArr[sIdx]
                        oB[dst] = bArr[sIdx]
                        oA[dst] = aArr[sIdx]
                    end
                end
            end
        end
    end

    local png = encode_rgba_png(outW, outH, oR, oG, oB, oA)
    local path = job.path
    local f = io.open(path, "wb")
    if not f and modDir then
        path = modDir .. "/cache_" .. job.safeKey .. ".png"
        f = io.open(path, "wb")
    end
    if not f then return nil end
    f:write(png)
    f:close()

    if not Core.valid(job.world) then return nil end
    local rlib = get_render_lib()
    if not rlib then return nil end
    local okImp, tex = pcall(function() return rlib:ImportFileAsTexture2D(job.world, path) end)
    if okImp and Core.valid(tex) then
        Core.vlog("Icon cached [%s] (%dx%d)", job.safeKey, outW, outH)
        return tex
    end
    Core.log_once("imp_tex_err", "ImportFileAsTexture2D failed: %s", tostring(tex))
    return nil
end

-- Copy up to 2,048 FColor samples per tick so ReadRenderTarget post-processing
-- doesn't stall the game thread on newly seen items.
function Cap.tick_jobs()
    if #activeJobs == 0 then return end
    local job = activeJobs[1]

    if job.stage == "read" then
        local list = job.list
        local rArr, gArr, bArr = job.rArr, job.gArr, job.bArr
        local stopAt = math.min(job.total, job.cursor + 2047)
        local ok = pcall(function()
            for i = job.cursor, stopAt do
                local e = list[i]
                local c = (type(e) == "userdata" and e.get) and e:get() or e
                rArr[i] = c.R
                gArr[i] = c.G
                bArr[i] = c.B
            end
        end)
        if not ok then
            table.remove(activeJobs, 1)
            inFlightKeys[job.safeKey] = nil
            return
        end
        job.cursor = stopAt + 1
        if job.cursor > job.total then
            job.stage = "encode"
        end
    elseif job.stage == "encode" then
        table.remove(activeJobs, 1)
        inFlightKeys[job.safeKey] = nil
        local tex = finish_cutout_job(job)
        if Core.valid(tex) and job.onDone then
            pcall(job.onDone, tex)
        end
    end
end

local function enqueue_rt_cutout(world, rt, size, safeKey, path, autoCrop, onDone)
    local rlib = get_render_lib()
    if not rlib then return false end

    local outSamples = {}
    local ok, ret = pcall(function()
        return rlib:ReadRenderTarget(world, rt, outSamples, false)
    end)
    if not ok then
        Core.log_once("read_rt_err", "ReadRenderTarget failed: %s", tostring(ret))
        return false
    end

    local list = (outSamples.OutSamples ~= nil) and outSamples.OutSamples or outSamples
    local total = size * size

    -- UE4SS versions differ in whether TArray out-params return as a Lua table or userdata.
    if type(list) == "table" and #list >= total then
        inFlightKeys[safeKey] = true
        activeJobs[#activeJobs + 1] = {
            stage = "read",
            world = world,
            size = size,
            total = total,
            list = list,
            cursor = 1,
            rArr = {},
            gArr = {},
            bArr = {},
            safeKey = safeKey,
            path = path,
            autoCrop = autoCrop,
            onDone = onDone,
        }
        return true
    end

    if type(list) == "userdata" and list.ForEach then
        local rArr, gArr, bArr = {}, {}, {}
        local n = 0
        pcall(function()
            list:ForEach(function(_, elem)
                n = n + 1
                if n <= total then
                    local c = elem:get()
                    rArr[n] = c.R
                    gArr[n] = c.G
                    bArr[n] = c.B
                end
            end)
        end)
        if n >= total then
            inFlightKeys[safeKey] = true
            activeJobs[#activeJobs + 1] = {
                stage = "encode",
                world = world,
                size = size,
                total = total,
                rArr = rArr,
                gArr = gArr,
                bArr = bArr,
                safeKey = safeKey,
                path = path,
                autoCrop = autoCrop,
                onDone = onDone,
            }
            return true
        end
    end

    return false
end

local function vec(v)
    if v == nil then return nil end
    local ok, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ok and type(x) == "number" then return { x = x, y = y, z = z } end
    return nil
end

local function add(a, b, s)
    s = s or 1
    return { x = a.x + b.x * s, y = a.y + b.y * s, z = a.z + b.z * s }
end

local function sub(a, b)
    return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }
end

local function dot(a, b)
    return a.x * b.x + a.y * b.y + a.z * b.z
end

local function vlen(v)
    return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
end

local function norm(v)
    local l = vlen(v)
    if l < 1e-6 then return { x = 1, y = 0, z = 0 } end
    return { x = v.x / l, y = v.y / l, z = v.z / l }
end

local function neg(v)
    return { x = -v.x, y = -v.y, z = -v.z }
end

local function get_math_lib()
    if not Core.valid(mathLib) then
        mathLib = StaticFindObject("/Script/Engine.Default__KismetMathLibrary")
    end
    return Core.valid(mathLib) and mathLib or nil
end

local function look_rot(from, to, upVec)
    local dir = norm(sub(to, from))
    if upVec then
        local kml = get_math_lib()
        if kml then
            local ok, rot = pcall(function()
                return kml:MakeRotFromXZ(
                    { X = dir.x, Y = dir.y, Z = dir.z },
                    { X = upVec.x, Y = upVec.y, Z = upVec.z }
                )
            end)
            if ok and rot then return rot end
        end
    end
    local yaw = math.deg(math.atan(dir.y, dir.x))
    local pitch = math.deg(math.atan(dir.z, math.sqrt(dir.x * dir.x + dir.y * dir.y)))
    return { Pitch = pitch, Yaw = yaw, Roll = 0 }
end

local function fv(v) return { X = v.x, Y = v.y, Z = v.z } end

local function ensure_rig(world)
    local wAddr = Core.addr(world)
    if Core.valid(rig) and Core.valid(comp) and rigWorldAddr == wAddr then
        return true
    end
    local cls = Core.find_class("/Script/Engine.SceneCapture2D")
    if not cls then return false end
    rig = world:SpawnActor(cls, { X = 0, Y = 0, Z = -50000 }, { Pitch = 0, Yaw = 0, Roll = 0 })
    if not Core.valid(rig) then return false end
    comp = Core.get(rig, "CaptureComponent2D")
    if not Core.valid(comp) then return false end
    comp.bCaptureEveryFrame = false
    comp.bCaptureOnMovement = false
    comp.PrimitiveRenderMode = PRM_SHOW_ONLY_LIST
    comp.CaptureSource = SCS_FINAL_COLOR_LDR
    comp.FOVAngle = 30
    pcall(function() comp:SetShowFlagSettings(FLAT_SHOW_FLAGS) end)
    rigWorldAddr = wAddr
    scratchRTs = {}
    return true
end

local function get_scratch_rt(world, size)
    local rt = scratchRTs[size]
    if Core.valid(rt) then return rt end
    local rlib = get_render_lib()
    if not rlib then return nil end
    local ok, newRT = pcall(function()
        return rlib:CreateRenderTarget2D(world, size, size, RTF_RGBA8, { R = 0, G = 0, B = 0, A = 0 }, false, false)
    end)
    if ok and Core.valid(newRT) then
        scratchRTs[size] = newRT
        return newRT
    end
    return nil
end

local function clear_show_only()
    local ok = pcall(function() comp:ClearShowOnlyComponents() end)
    if not ok then
        pcall(function() comp.ShowOnlyComponents:Empty() end)
        pcall(function() comp.ShowOnlyActors:Empty() end)
    end
end

local function shoot(rt, camLoc, lookAt, fov, upVec)
    comp.TextureTarget = rt
    comp.FOVAngle = fov or 30
    rig:K2_SetActorLocationAndRotation(fv(camLoc), look_rot(camLoc, lookAt, upVec), false, {}, true)
    comp:CaptureScene()
    pcall(function() comp.TextureTarget = nil end)
end

local meshPropsByClass = {}
local function visible_meshes(actor)
    local key = Core.class_name(actor)
    local names = meshPropsByClass[key]
    if not names then
        names = { "Mesh" }
        local ok, cls = pcall(function() return actor:GetClass() end)
        local depth = 0
        while ok and Core.valid(cls) and depth < 16 do
            local path = Core.full_name(cls)
            if path:find("/Script/Engine%.", 1, false) then break end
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
        meshPropsByClass[key] = names
    end

    local out, seen = {}, {}
    local function try_add(c)
        if not Core.valid(c) then return end
        local a = Core.addr(c)
        if not a or seen[a] then return end
        if not Core.is_a(c, MESH_COMP) then return end
        seen[a] = true
        local cname = c:GetFName():ToString()
        local skip = cname:find("FPP") or cname:find("FirstPerson") or cname:find("Arms")
            or Core.get(c, "bOnlyOwnerSee") == true
            or Core.get(c, "bHiddenInGame") == true
            or Core.get(c, "bVisible") == false
        if not skip then out[#out + 1] = c end
    end

    try_add(Core.get(actor, "RootComponent"))
    for _, name in ipairs(names) do
        try_add(Core.get(actor, name))
    end
    return out
end

local PORTRAIT_COMPS = { "Mesh", "UpperBodyClothes", "SM_Hat01", "SM_Glasses" }

local function portrait_meshes(char)
    local out, seen = {}, {}
    for _, name in ipairs(PORTRAIT_COMPS) do
        local c = Core.get(char, name)
        if Core.valid(c) and Core.is_a(c, MESH_COMP) then
            local a = Core.addr(c)
            if a and not seen[a] then
                if Core.get(c, "bHiddenInGame") ~= true and Core.get(c, "bVisible") ~= false then
                    seen[a] = true
                    out[#out + 1] = c
                end
            end
        end
    end
    if #out == 0 then return visible_meshes(char) end
    return out
end

function Cap.portrait_signature(char)
    if not Core.valid(char) then return "" end
    local hat = Core.get(char, "CurrentHatMesh")
    local glasses = Core.get(char, "CurrentGlassesMesh")
    local smHat = Core.get(char, "SM_Hat01")
    local smGlasses = Core.get(char, "SM_Glasses")
    local hatMesh = Core.valid(hat) and Core.addr(hat) or (Core.valid(smHat) and Core.addr(Core.get(smHat, "StaticMesh")) or 0)
    local glsMesh = Core.valid(glasses) and Core.addr(glasses) or (Core.valid(smGlasses) and Core.addr(Core.get(smGlasses, "StaticMesh")) or 0)
    return string.format("%s_%s_%s", tostring(Core.addr(char) or 0), tostring(hatMesh), tostring(glsMesh))
end

-- Build a head-local (forward, up) basis so portraits always face straight on
-- regardless of character pitch or yaw. Prefer hat/glasses socket geometry over
-- skeletal bone axes, falling back to BaseAimRotation when unavailable.
local function compute_head_frame(char, mesh, headPos)
    local smHat = Core.get(char, "SM_Hat01")
    local smGls = Core.get(char, "SM_Glasses")

    if headPos and Core.valid(smHat) and Core.valid(smGls) then
        local hatPos = vec(Core.call(smHat, "K2_GetComponentLocation"))
        local glsPos = vec(Core.call(smGls, "K2_GetComponentLocation"))
        if hatPos and glsPos then
            local vHat = sub(hatPos, headPos)
            local vGls = sub(glsPos, headPos)
            if vlen(vHat) > 3.0 and vlen(vGls) > 3.0 then
                local hUp = norm(vHat)
                local proj = dot(vGls, hUp)
                local perp = { x = vGls.x - hUp.x * proj, y = vGls.y - hUp.y * proj, z = vGls.z - hUp.z * proj }
                if vlen(perp) > 2.0 then return norm(perp), hUp end
            end
        end
    end

    local kml = get_math_lib()
    local expFwd, expUp = nil, { x = 0, y = 0, z = 1 }
    local aimRot = Core.call(char, "GetBaseAimRotation")
    if aimRot and kml then
        local okF, f = pcall(function() return kml:GetForwardVector(aimRot) end)
        local okU, u = pcall(function() return kml:GetUpVector(aimRot) end)
        if okF then expFwd = vec(f) end
        if okU and vec(u) then expUp = norm(vec(u)) end
    end
    if not expFwd then
        local af = vec(Core.call(char, "GetActorForwardVector"))
        expFwd = af and norm(af) or { x = 1, y = 0, z = 0 }
    else
        expFwd = norm(expFwd)
    end

    local refComp = Core.valid(smGls) and smGls or (Core.valid(smHat) and smHat or nil)
    if refComp then
        local axF = vec(Core.call(refComp, "GetForwardVector"))
        local axR = vec(Core.call(refComp, "GetRightVector"))
        local axU = vec(Core.call(refComp, "GetUpVector"))
        if axF and axR and axU then
            local axes = { norm(axF), neg(norm(axF)), norm(axR), neg(norm(axR)), norm(axU), neg(norm(axU)) }
            local bestF, bestFScore, bestFGroup = nil, -2, -1
            for i, a in ipairs(axes) do
                local d = dot(a, expFwd)
                if d > bestFScore then bestFScore, bestF, bestFGroup = d, a, math.ceil(i / 2) end
            end
            local bestU, bestUScore = nil, -2
            for i, a in ipairs(axes) do
                if math.ceil(i / 2) ~= bestFGroup then
                    local d = dot(a, expUp)
                    if d > bestUScore then bestUScore, bestU = d, a end
                end
            end
            if bestF and bestU then return bestF, bestU end
        end
    end

    return expFwd, expUp
end

function Cap.request_portrait(world, char, sigKey, dist, raise, rtSize, onDone)
    if not Cap.enabled or not Core.valid(world) or not Core.valid(char) then return false end
    local safeKey = "port_" .. sanitize_key(sigKey)
    if inFlightKeys[safeKey] then return true end
    if not ensure_rig(world) then return false end

    local size = rtSize or 96
    local rt = get_scratch_rt(world, size)
    if not Core.valid(rt) then return false end

    local comps = portrait_meshes(char)
    if #comps == 0 then return false end

    local mesh = Core.get(char, "Mesh")
    local actorLoc = vec(Core.call(char, "K2_GetActorLocation"))
    local headPos = nil
    if Core.valid(mesh) then
        local h = vec(Core.call(mesh, "GetSocketLocation", FName("head")))
        if h and actorLoc and (h.z - actorLoc.z) > 10 then headPos = h end
    end
    if not headPos then
        local smGls = Core.get(char, "SM_Glasses")
        local gLoc = Core.valid(smGls) and vec(Core.call(smGls, "K2_GetComponentLocation")) or nil
        headPos = gLoc or (actorLoc and { x = actorLoc.x, y = actorLoc.y, z = actorLoc.z + 56 })
    end
    if not headPos then return false end

    local faceFwd, headUp = compute_head_frame(char, mesh, headPos)
    local aim = add(headPos, headUp, raise or 10)
    local camLoc = add(aim, faceFwd, dist or 160)

    clear_show_only()
    for _, c in ipairs(comps) do comp:ShowOnlyComponent(c) end
    shoot(rt, camLoc, aim, 32, headUp)

    local path = cache_file_path(safeKey)
    return enqueue_rt_cutout(world, rt, size, safeKey, path, false, onDone)
end

local function primary_mesh_and_local_bounds(comps)
    local bestComp, bestMin, bestMax, bestScale, bestDiag = nil, nil, nil, nil, -1
    for _, c in ipairs(comps) do
        local mn, mx = {}, {}
        local ok = pcall(function() c:GetLocalBounds(mn, mx) end)
        local a, b = vec(mn), vec(mx)
        if ok and a and b then
            local s = vec(Core.call(c, "K2_GetComponentScale")) or { x = 1, y = 1, z = 1 }
            local sx, sy, sz = math.abs(s.x), math.abs(s.y), math.abs(s.z)
            if sx < 0.05 then sx = 1 end
            if sy < 0.05 then sy = 1 end
            if sz < 0.05 then sz = 1 end
            local dx = (b.x - a.x) * sx
            local dy = (b.y - a.y) * sy
            local dz = (b.z - a.z) * sz
            local diag = math.sqrt(dx * dx + dy * dy + dz * dz)
            if diag > bestDiag and diag > 0.5 then
                bestDiag = diag
                bestComp = c
                bestMin, bestMax = a, b
                bestScale = { x = sx, y = sy, z = sz }
            end
        end
    end
    return bestComp, bestMin, bestMax, bestScale
end

local function comp_world_bounds(c)
    if not Core.valid(systemLib) then
        systemLib = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    end
    if not Core.valid(systemLib) then return nil end
    -- Try both number and table placeholders for the float out-param (UE4SS marshalling quirk).
    for _, rArg in ipairs({ 0, {} }) do
        local origin, extent = {}, {}
        local ok = pcall(function() systemLib:GetComponentBounds(c, origin, extent, rArg) end)
        if ok then
            local o, e = vec(origin), vec(extent)
            if o and e then return o, e end
        end
    end
    return nil
end

function Cap.request_item(world, actor, key, rtSize, onDone)
    if not Cap.enabled or not Core.valid(world) or not Core.valid(actor) then return false end
    local safeKey = "item_" .. sanitize_key(key)
    local path = cache_file_path(safeKey)

    local cached = load_cached_png(world, path)
    if cached then
        if onDone then pcall(onDone, cached) end
        return true
    end

    if inFlightKeys[safeKey] then return true end
    if not ensure_rig(world) then return false end

    local size = rtSize or 128
    local rt = get_scratch_rt(world, size)
    if not Core.valid(rt) then return false end

    local comps = visible_meshes(actor)
    if #comps == 0 then return false end

    -- Frame in the primary mesh's local basis so identical items render from a
    -- consistent 3/4 angle regardless of world or hand orientation.
    local mainComp, lMin, lMax, lScale = primary_mesh_and_local_bounds(comps)
    if Core.valid(mainComp) then
        local xAxis = vec(Core.call(mainComp, "GetForwardVector"))
        local yAxis = vec(Core.call(mainComp, "GetRightVector"))
        local zAxis = vec(Core.call(mainComp, "GetUpVector"))
        local compLoc = vec(Core.call(mainComp, "K2_GetComponentLocation"))
        if not (xAxis and yAxis and zAxis and compLoc) then return false end
        xAxis, yAxis, zAxis = norm(xAxis), norm(yAxis), norm(zAxis)

        local lcx = (lMin.x + lMax.x) * 0.5 * lScale.x
        local lcy = (lMin.y + lMax.y) * 0.5 * lScale.y
        local lcz = (lMin.z + lMax.z) * 0.5 * lScale.z
        local center = {
            x = compLoc.x + xAxis.x * lcx + yAxis.x * lcy + zAxis.x * lcz,
            y = compLoc.y + xAxis.y * lcx + yAxis.y * lcy + zAxis.y * lcz,
            z = compLoc.z + xAxis.z * lcx + yAxis.z * lcy + zAxis.z * lcz,
        }
        local ex = (lMax.x - lMin.x) * 0.5 * lScale.x
        local ey = (lMax.y - lMin.y) * 0.5 * lScale.y
        local ez = (lMax.z - lMin.z) * 0.5 * lScale.z
        local radius = math.sqrt(ex * ex + ey * ey + ez * ez)
        if radius < 1.0 then radius = 15.0 end

        local viewDir = norm({
            x = xAxis.x * -0.55 + yAxis.x * 0.68 + zAxis.x * 0.46,
            y = xAxis.y * -0.55 + yAxis.y * 0.68 + zAxis.y * 0.46,
            z = xAxis.z * -0.55 + yAxis.z * 0.68 + zAxis.z * 0.46,
        })
        local fov = 32
        local dist = (radius / math.sin(math.rad(fov * 0.5))) * 0.96
        local camLoc = add(center, viewDir, dist)

        clear_show_only()
        for _, c in ipairs(comps) do comp:ShowOnlyComponent(c) end
        shoot(rt, camLoc, center, fov, zAxis)
    else
        local ref = comps[1]
        local o, e = comp_world_bounds(ref)
        if not (o and e) then return false end
        local xAxis = norm(vec(Core.call(ref, "GetForwardVector")) or { x = 1, y = 0, z = 0 })
        local yAxis = norm(vec(Core.call(ref, "GetRightVector"))   or { x = 0, y = 1, z = 0 })
        local zAxis = norm(vec(Core.call(ref, "GetUpVector"))      or { x = 0, y = 0, z = 1 })
        local radius = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z)
        if radius < 1.0 then radius = 15.0 end

        local viewDir = norm({
            x = xAxis.x * -0.55 + yAxis.x * 0.68 + zAxis.x * 0.46,
            y = xAxis.y * -0.55 + yAxis.y * 0.68 + zAxis.y * 0.46,
            z = xAxis.z * -0.55 + yAxis.z * 0.68 + zAxis.z * 0.46,
        })
        local fov = 32
        local dist = (radius / math.sin(math.rad(fov * 0.5))) * 0.96
        local camLoc = add(o, viewDir, dist)

        clear_show_only()
        for _, c in ipairs(comps) do comp:ShowOnlyComponent(c) end
        shoot(rt, camLoc, o, fov, zAxis)
    end

    return enqueue_rt_cutout(world, rt, size, safeKey, path, true, onDone)
end

return Cap
