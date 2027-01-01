-- Bottom-center inventory hotbar with cached 3D item cutouts.
local Core = require("core")
local Cap  = require("capture")

local Hotbar = {}

local ROOT_PREFIX = "RVExpHotbarRoot"
local RT_SIZE = 128
local buildCount = 0
local orphansCleared = false

local cfg = {}
local visible = true
local W = nil
local lastWorldAddr = nil

local texCache = {}

local COL = {
    slot_bg_idle   = Core.lc(0.03, 0.04, 0.06, 0.65),
    slot_bg_active = Core.lc(0.11, 0.16, 0.23, 0.85),
    border_idle    = Core.lc(1.00, 1.00, 1.00, 0.28),
    border_active  = Core.lc(1.00, 0.85, 0.35, 1.00),
    name_idle      = Core.lc(0.86, 0.88, 0.92, 0.90),
    name_active    = Core.lc(1.00, 1.00, 1.00, 1.00),
    name_empty     = Core.lc(0.55, 0.58, 0.62, 0.35),
}

function Hotbar.init(hbCfg)
    cfg = hbCfg or {}
    visible = cfg.start_visible ~= false
end

function Hotbar.is_visible() return visible end

function Hotbar.set_visible(v)
    visible = v == true
    if W and Core.valid(W.root) then
        W.root:SetVisibility(visible and Core.VIS_HIT_INVISIBLE or Core.VIS_COLLAPSED)
    end
end

function Hotbar.toggle()
    Hotbar.set_visible(not visible)
    Core.log("Hotbar HUD: %s", visible and "shown" or "hidden")
end

function Hotbar.hide()
    if W and Core.valid(W.root) then
        W.root:SetVisibility(Core.VIS_COLLAPSED)
    end
end

local function destroy_ui()
    if W and Core.valid(W.root) then
        pcall(function() W.root:RemoveFromParent() end)
    end
    W = nil
    texCache = {}
end

local function set_image_tex(img, tex, size)
    if not Core.valid(img) or not Core.valid(tex) then return end
    pcall(function() img:SetBrushFromTexture(tex, false) end)
    pcall(function() img:SetDesiredSizeOverride({ X = size, Y = size }) end)
end

local function build_ui(pc, maxSlots)
    local C = Core.umg()
    if not C then return false end

    if not orphansCleared then
        orphansCleared = true
        Core.remove_orphan_widgets(ROOT_PREFIX)
        Core.remove_orphan_widgets("RVInvHotbarRoot")
    end

    destroy_ui()
    local world = Core.call(pc, "GetWorld")
    if not Core.valid(world) then return false end

    buildCount = buildCount + 1
    local root = StaticConstructObject(C.UserWidget, pc, FName(ROOT_PREFIX .. "_" .. tostring(buildCount)))
    if not Core.valid(root) then return false end
    local tree = Core.new_widget(C.WidgetTree, root)
    root.WidgetTree = tree

    local canvas = Core.new_widget(C.CanvasPanel, tree)
    tree.RootWidget = canvas

    local hbox = Core.new_widget(C.HorizontalBox, tree)
    local cSlot = canvas:AddChildToCanvas(hbox)
    pcall(function()
        cSlot:SetAnchors({ Minimum = { X = 0.5, Y = 1.0 }, Maximum = { X = 0.5, Y = 1.0 } })
        cSlot:SetAlignment({ X = 0.5, Y = 1.0 })
        cSlot:SetPosition({ X = 0.0, Y = -(cfg.bottom_margin or 28) })
        cSlot:SetAutoSize(true)
    end)

    local slotSize = cfg.slot_size or 80
    local gap = cfg.slot_gap or 8
    local thumbSize = math.max(48, slotSize - 14)

    local slotsUI = {}
    for i = 1, maxSlots do
        local sbox = Core.new_widget(C.SizeBox, tree)
        pcall(function()
            sbox:SetWidthOverride(slotSize)
            sbox:SetHeightOverride(slotSize + 14)
        end)

        local border = Core.new_widget(C.Border, tree)
        Core.style_rounded_border(border, COL.slot_bg_idle, COL.border_idle, 1.5, 10.0)
        pcall(function() border:SetPadding(Core.pad(4, 4, 4, 3)) end)
        sbox:AddChild(border)

        local vbox = Core.new_widget(C.VerticalBox, tree)
        border:AddChild(vbox)

        local imgBox = Core.new_widget(C.SizeBox, tree)
        pcall(function()
            imgBox:SetWidthOverride(thumbSize)
            imgBox:SetHeightOverride(thumbSize)
        end)
        local img = Core.new_widget(C.Image, tree)
        img:SetVisibility(Core.VIS_COLLAPSED)
        imgBox:AddChild(img)
        local imgSlot = vbox:AddChildToVerticalBox(imgBox)
        pcall(function()
            imgSlot:SetHorizontalAlignment(2)
            imgSlot:SetVerticalAlignment(2)
            imgSlot:SetSize({ SizeRule = 1, Value = 1.0 })
        end)

        local nameBox = Core.new_widget(C.SizeBox, tree)
        pcall(function()
            nameBox:SetWidthOverride(slotSize - 8)
            nameBox:SetHeightOverride(14)
        end)
        local scaleBox = Core.new_widget(C.ScaleBox, tree)
        pcall(function()
            scaleBox:SetStretch(2)          -- ScaleToFit
            scaleBox:SetStretchDirection(1) -- DownOnly: shrink long names without enlarging short ones
        end)
        local nameTxt = Core.make_text(tree, 10, false, COL.name_empty)
        nameTxt:SetText(FText(""))
        scaleBox:AddChild(nameTxt)
        nameBox:AddChild(scaleBox)
        local nameSlot = vbox:AddChildToVerticalBox(nameBox)
        pcall(function()
            nameSlot:SetHorizontalAlignment(2)
            nameSlot:SetPadding(Core.pad(0, 1, 0, 0))
        end)

        local hSlot = hbox:AddChildToHorizontalBox(sbox)
        pcall(function()
            hSlot:SetPadding(Core.pad(gap * 0.5, 0, gap * 0.5, 0))
        end)

        slotsUI[i] = {
            border = border,
            img = img,
            nameTxt = nameTxt,
            thumbKey = nil,
            wantKey = nil,
            lastActive = nil,
            lastName = nil,
            thumbSize = thumbSize,
        }
    end

    root:SetVisibility(visible and Core.VIS_HIT_INVISIBLE or Core.VIS_COLLAPSED)
    root:AddToViewport(15)

    W = { root = root, slots = slotsUI, maxSlots = maxSlots }
    lastWorldAddr = Core.addr(world)
    Core.vlog("Visual 5-slot hotbar built (%d slots).", maxSlots)
    return true
end

-- Key by class + display name so items sharing a base Blueprint class (e.g. full vs empty) don't collide.
local function item_cache_key(actor, displayName)
    local cls = Core.class_name(actor) or ""
    local nm = displayName or Core.item_name(actor) or ""
    if cls == "?" or cls == "" then
        return nm ~= "" and nm or tostring(Core.addr(actor) or "")
    end
    return cls .. "_" .. nm
end

function Hotbar.capture_slot_now(slotIdx, actor)
    if not cfg.enabled or not cfg.thumbnails or not Cap.enabled then return end
    if not W or not W.slots or not W.slots[slotIdx] then return end
    if not Core.valid(actor) then return end

    local pc = Core.local_pc()
    local world = pc and Core.call(pc, "GetWorld")
    if not Core.valid(world) then return end

    local ui = W.slots[slotIdx]
    local key = item_cache_key(actor)
    if key == "" then return end
    ui.wantKey = key

    if Core.valid(texCache[key]) then
        if ui.thumbKey ~= key then
            ui.thumbKey = key
            set_image_tex(ui.img, texCache[key], ui.thumbSize)
            ui.img:SetVisibility(Core.VIS_HIT_INVISIBLE)
        end
        return
    end

    Cap.request_item(world, actor, key, RT_SIZE, function(tex)
        if not Core.valid(tex) then return end
        texCache[key] = tex
        if W and W.slots then
            for _, sUI in ipairs(W.slots) do
                if sUI.wantKey == key then
                    sUI.thumbKey = key
                    set_image_tex(sUI.img, tex, sUI.thumbSize)
                    sUI.img:SetVisibility(Core.VIS_HIT_INVISIBLE)
                end
            end
        end
    end)
end

function Hotbar.render(pc, snap)
    if not cfg.enabled then return end
    if not Core.valid(pc) or Core.is_in_frontend(pc) then
        Hotbar.hide()
        return
    end

    if cfg.hide_when_driving then
        local pawn = Core.call(pc, "K2_GetPawn")
        if Core.is_vehicle(pawn) then
            Hotbar.hide()
            return
        end
    end

    local world = Core.call(pc, "GetWorld")
    local wAddr = Core.addr(world)
    if not W or not Core.valid(W.root) or wAddr ~= lastWorldAddr or W.maxSlots ~= snap.maxSlots then
        if not build_ui(pc, snap.maxSlots) then return end
    end

    if not visible then
        Hotbar.hide()
        return
    end
    W.root:SetVisibility(Core.VIS_HIT_INVISIBLE)

    for i = 1, snap.maxSlots do
        local ui = W.slots[i]
        local item = snap.slots[i]
        local isActive = (i == snap.activeSlot)

        if ui.lastActive ~= isActive then
            ui.lastActive = isActive
            Core.style_rounded_border(
                ui.border,
                isActive and COL.slot_bg_active or COL.slot_bg_idle,
                isActive and COL.border_active  or COL.border_idle,
                isActive and 2.5 or 1.5,
                10.0
            )
            if ui.lastName and ui.lastName ~= "" then
                ui.nameTxt:SetColorAndOpacity(Core.slate(isActive and COL.name_active or COL.name_idle))
            end
        end

        if item and Core.valid(item.actor) then
            local label = item.name or ""
            if ui.lastName ~= label then
                ui.lastName = label
                ui.nameTxt:SetText(FText(label))
                ui.nameTxt:SetColorAndOpacity(Core.slate(isActive and COL.name_active or COL.name_idle))
            end

            local key = item_cache_key(item.actor, label)
            ui.wantKey = key

            if cfg.thumbnails and Cap.enabled then
                if ui.thumbKey ~= key then
                    if Core.valid(texCache[key]) then
                        ui.thumbKey = key
                        set_image_tex(ui.img, texCache[key], ui.thumbSize)
                        ui.img:SetVisibility(Core.VIS_HIT_INVISIBLE)
                    elseif isActive then
                        -- Only capture the active (un-stashed, full-scale) item.
                        Hotbar.capture_slot_now(i, item.actor)
                    end
                end
            end

            if ui.thumbKey == key and Core.valid(texCache[key]) then
                ui.img:SetVisibility(Core.VIS_HIT_INVISIBLE)
            else
                ui.img:SetVisibility(Core.VIS_COLLAPSED)
            end
        else
            if ui.lastName ~= "" then
                ui.lastName = ""
                ui.nameTxt:SetText(FText(""))
                ui.nameTxt:SetColorAndOpacity(Core.slate(COL.name_empty))
            end
            ui.wantKey = nil
            ui.thumbKey = nil
            ui.img:SetVisibility(Core.VIS_COLLAPSED)
        end
    end
end

return Hotbar
