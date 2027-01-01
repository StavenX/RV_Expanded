-- Fixed-size party HUD cards displaying static 3D portraits, names, status tags, and HP bars.
local Core = require("core")
local Cap  = require("capture")

local Party = {}

local ROOT_PREFIX = "RVExpPartyRoot"
local MAX_ROWS = 8
local RT_SIZE = 96
local buildCount = 0
local orphansCleared = false

local cfg = {}
local visible = true
local W = nil
local lastWorldAddr = nil

local COL = {
    card_bg      = Core.lc(0.04, 0.05, 0.07, 0.72),
    card_border  = Core.lc(1.00, 1.00, 1.00, 0.20),
    card_self_bd = Core.lc(0.45, 0.78, 1.00, 0.55),
    port_bg      = Core.lc(0.02, 0.03, 0.05, 0.55),
    port_border  = Core.lc(1.00, 1.00, 1.00, 0.22),

    name_white   = Core.lc(1.00, 1.00, 1.00, 1.00),
    name_self    = Core.lc(0.62, 0.87, 1.00, 1.00),
    name_talking = Core.lc(0.45, 1.00, 0.52, 1.00),

    hp_good      = Core.lc(0.18, 0.78, 0.34, 1.00),
    hp_mid       = Core.lc(0.95, 0.68, 0.12, 1.00),
    hp_low       = Core.lc(0.92, 0.20, 0.20, 1.00),
    hp_dead      = Core.lc(0.14, 0.14, 0.16, 1.00),
    hp_trough    = Core.lc(0.00, 0.00, 0.00, 0.45),

    tag_driving  = Core.lc(0.45, 0.85, 1.00, 1.00),
    tag_down     = Core.lc(1.00, 0.58, 0.18, 1.00),
    tag_dead     = Core.lc(1.00, 0.28, 0.28, 1.00),
    tag_muted    = Core.lc(0.68, 0.70, 0.74, 0.90),
}

function Party.init(pfCfg)
    cfg = pfCfg or {}
    visible = cfg.start_visible ~= false
end

function Party.set_visible(v)
    visible = v == true
    if W and Core.valid(W.root) then
        W.root:SetVisibility(visible and Core.VIS_HIT_INVISIBLE or Core.VIS_COLLAPSED)
    end
end

function Party.toggle()
    Party.set_visible(not visible)
    Core.log("Party Frame HUD: %s", visible and "shown" or "hidden")
end

function Party.hide()
    if W and Core.valid(W.root) then
        W.root:SetVisibility(Core.VIS_COLLAPSED)
    end
end

local charCache = { at = 0, list = {} }
local function all_characters()
    if os.time() >= charCache.at then
        charCache.at = os.time() + 3
        charCache.list = FindAllOf("BP_FirstPersonCharacter_C") or {}
    end
    return charCache.list
end

local function is_attached_to(actor, target)
    local p = Core.call(actor, "GetAttachParentActor")
    local depth = 0
    while Core.valid(p) and depth < 5 do
        if Core.same(p, target) then return true end
        p = Core.call(p, "GetAttachParentActor")
        depth = depth + 1
    end
    return false
end

local function talking_set(gs)
    local set = {}
    local arr = Core.get(gs, "TalkingPlayers")
    if arr and arr.ForEach then
        pcall(function()
            arr:ForEach(function(_, elem)
                local v = elem:get()
                if Core.valid(v) then set[Core.addr(v)] = true end
            end)
        end)
    end
    return set
end

local function read_char_stats(entry, char)
    entry.char = char
    entry.dead = Core.call(char, "IsDead") == true
    entry.down = Core.call(char, "IsRagdolling") == true

    local dmg = Core.call(char, "GetCurrentDamageTaken")
    local maxDmg = Core.get(char, "DeathDamageThreshold")
    if type(maxDmg) ~= "number" or maxDmg <= 0 then maxDmg = 100 end
    if type(dmg) == "number" then
        entry.hp = Core.clamp(1.0 - (dmg / maxDmg), 0.0, 1.0)
    else
        entry.hp = 1.0
    end
    if entry.dead then entry.hp = 0.0 end
end

local function collect_players(pc)
    local world = Core.call(pc, "GetWorld")
    if not Core.valid(world) then return nil end
    local gs = Core.get(world, "GameState")
    if not Core.valid(gs) then return nil end

    local localPS = Core.get(pc, "PlayerState")
    local localPSAddr = Core.addr(localPS)
    local talking = talking_set(gs)

    local psList = {}
    pcall(function()
        gs.PlayerArray:ForEach(function(_, elem)
            local ps = elem:get()
            if Core.valid(ps) then psList[#psList + 1] = ps end
        end)
    end)

    local entries, ownedChars, drivers = {}, {}, {}

    for i, ps in ipairs(psList) do
        local id = Core.addr(ps)
        local name = Core.to_string(Core.call(ps, "GetPlayerName"))
        if not name or name == "" then name = Core.to_string(Core.get(ps, "PlayerNamePrivate")) end
        if not name or name == "" then name = "Player " .. tostring(i) end

        local isSelf = (id ~= nil and id == localPSAddr)
        local entry = {
            id = id,
            name = name,
            isSelf = isSelf,
            talking = (id ~= nil and talking[id] == true),
            hp = 1.0,
            dead = false,
            down = false,
            driving = false,
            noPawn = false,
            char = nil,
        }

        local pawn = Core.get(ps, "PawnPrivate")
        if not Core.valid(pawn) then pawn = Core.call(ps, "GetPawn") end

        if Core.valid(pawn) then
            local pAddr = Core.addr(pawn)
            if Core.is_character(pawn) then
                if pAddr then ownedChars[pAddr] = true end
                read_char_stats(entry, pawn)
            elseif Core.is_vehicle(pawn) then
                entry.driving = true
                drivers[#drivers + 1] = { entry = entry, vehicle = pawn }
            end
        else
            entry.noPawn = true
        end

        if not (isSelf and not cfg.show_self) then
            entries[#entries + 1] = entry
        end
    end

    -- While driving, PlayerState.PawnPrivate points to the vehicle rather than the
    -- character; match unowned characters attached to that vehicle to read HP/portrait.
    if #drivers > 0 then
        local loose = {}
        for _, c in ipairs(all_characters()) do
            local ca = Core.addr(c)
            if ca and not ownedChars[ca] then loose[#loose + 1] = c end
        end
        local used = {}
        for _, d in ipairs(drivers) do
            for _, c in ipairs(loose) do
                local ca = Core.addr(c)
                if ca and not used[ca] and is_attached_to(c, d.vehicle) then
                    used[ca] = true
                    read_char_stats(d.entry, c)
                    break
                end
            end
        end
    end

    if cfg.self_first then
        table.sort(entries, function(a, b)
            if a.isSelf ~= b.isSelf then return a.isSelf end
            return a.name < b.name
        end)
    end
    return entries
end

local function destroy_ui()
    if W and Core.valid(W.root) then
        pcall(function() W.root:RemoveFromParent() end)
    end
    W = nil
end

local function style_hp_bar(bar)
    pcall(function()
        local st = bar.WidgetStyle
        st.BackgroundImage.DrawAs = Core.DRAW_ROUNDED_BOX
        st.BackgroundImage.ResourceName = FName("None")
        st.BackgroundImage.ImageSize.Y = 11
        local bgc = st.BackgroundImage.TintColor.SpecifiedColor
        bgc.R, bgc.G, bgc.B, bgc.A = COL.hp_trough.R, COL.hp_trough.G, COL.hp_trough.B, COL.hp_trough.A
        st.BackgroundImage.TintColor.ColorUseRule = 0
        st.BackgroundImage.OutlineSettings.RoundingType = Core.ROUND_HALF_HEIGHT
        st.BackgroundImage.OutlineSettings.Width = 0

        st.FillImage.DrawAs = Core.DRAW_ROUNDED_BOX
        st.FillImage.ResourceName = FName("None")
        st.FillImage.ImageSize.Y = 11
        local fc = st.FillImage.TintColor.SpecifiedColor
        fc.R, fc.G, fc.B, fc.A = 1, 1, 1, 1
        st.FillImage.TintColor.ColorUseRule = 0
        st.FillImage.OutlineSettings.RoundingType = Core.ROUND_HALF_HEIGHT
        st.FillImage.OutlineSettings.Width = 0

        st.MarqueeImage.DrawAs = Core.DRAW_NONE
    end)
end

local function set_img_tex(img, tex, size)
    if not Core.valid(img) or not Core.valid(tex) then return end
    pcall(function() img:SetBrushFromTexture(tex, false) end)
    pcall(function() img:SetDesiredSizeOverride({ X = size, Y = size }) end)
end

local function build_ui(pc)
    local C = Core.umg()
    if not C then return false end

    if not orphansCleared then
        orphansCleared = true
        Core.remove_orphan_widgets(ROOT_PREFIX)
        Core.remove_orphan_widgets("RVInvPartyRoot")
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

    local listBox = Core.new_widget(C.VerticalBox, tree)
    local cSlot = canvas:AddChildToCanvas(listBox)
    pcall(function()
        cSlot:SetPosition({ X = cfg.position_x or 24, Y = cfg.position_y or 290 })
        cSlot:SetAutoSize(true)
    end)

    local cardW = cfg.card_width or 210
    local pSize = cfg.portrait_size or 44
    local cardH = pSize + 14
    local rows = {}

    for i = 1, MAX_ROWS do
        local cardSize = Core.new_widget(C.SizeBox, tree)
        pcall(function()
            cardSize:SetWidthOverride(cardW)
            cardSize:SetHeightOverride(cardH)
        end)

        local card = Core.new_widget(C.Border, tree)
        Core.style_rounded_border(card, COL.card_bg, COL.card_border, 1.5, 10.0)
        pcall(function() card:SetPadding(Core.pad(6, 5, 8, 5)) end)
        cardSize:AddChild(card)

        local rowH = Core.new_widget(C.HorizontalBox, tree)
        card:AddChild(rowH)

        local portBox = Core.new_widget(C.SizeBox, tree)
        pcall(function()
            portBox:SetWidthOverride(pSize)
            portBox:SetHeightOverride(pSize)
        end)
        local portBorder = Core.new_widget(C.Border, tree)
        Core.style_rounded_border(portBorder, COL.port_bg, COL.port_border, 1.0, 8.0)
        pcall(function() portBorder:SetPadding(Core.pad(1, 1, 1, 1)) end)
        portBox:AddChild(portBorder)

        local portImg = Core.new_widget(C.Image, tree)
        portImg:SetVisibility(Core.VIS_COLLAPSED)
        portBorder:AddChild(portImg)

        local pSlot = rowH:AddChildToHorizontalBox(portBox)
        pcall(function()
            pSlot:SetVerticalAlignment(2)
            pSlot:SetPadding(Core.pad(0, 0, 8, 0))
        end)

        local infoCol = Core.new_widget(C.VerticalBox, tree)
        local iSlot = rowH:AddChildToHorizontalBox(infoCol)
        pcall(function()
            iSlot:SetSize({ SizeRule = 1, Value = 1.0 })
            iSlot:SetVerticalAlignment(2)
        end)

        local topRow = Core.new_widget(C.HorizontalBox, tree)
        infoCol:AddChildToVerticalBox(topRow)

        local nameTxt = Core.make_text(tree, 12, true, COL.name_white)
        local nSlot = topRow:AddChildToHorizontalBox(nameTxt)
        pcall(function() nSlot:SetSize({ SizeRule = 1, Value = 1.0 }) end)

        local tagTxt = Core.make_text(tree, 10, true, COL.tag_muted)
        local tSlot = topRow:AddChildToHorizontalBox(tagTxt)
        pcall(function()
            tSlot:SetHorizontalAlignment(3)
            tSlot:SetVerticalAlignment(2)
        end)

        local barBox = Core.new_widget(C.SizeBox, tree)
        pcall(function() barBox:SetHeightOverride(11) end)
        local hpBar = Core.new_widget(C.ProgressBar, tree)
        style_hp_bar(hpBar)
        barBox:AddChild(hpBar)
        local bSlot = infoCol:AddChildToVerticalBox(barBox)
        pcall(function() bSlot:SetPadding(Core.pad(0, 5, 0, 0)) end)

        local listSlot = listBox:AddChildToVerticalBox(cardSize)
        pcall(function() listSlot:SetPadding(Core.pad(0, 0, 0, 6)) end)
        cardSize:SetVisibility(Core.VIS_COLLAPSED)

        rows[i] = {
            wrap = cardSize,
            card = card,
            portBox = portBox,
            portImg = portImg,
            nameTxt = nameTxt,
            tagTxt = tagTxt,
            hpBar = hpBar,
            tex = nil,
            lastSig = nil,
            wantSig = nil,
            lastSelf = nil,
            pSize = pSize,
        }
    end

    root:SetVisibility(visible and Core.VIS_HIT_INVISIBLE or Core.VIS_COLLAPSED)
    root:AddToViewport(10)

    W = { root = root, rows = rows }
    lastWorldAddr = Core.addr(world)
    Core.vlog("Compact Party Frame built.")
    return true
end

local function hp_color(hp, dead)
    if dead then return COL.hp_dead end
    if hp > 0.6 then return COL.hp_good
    elseif hp > 0.3 then return COL.hp_mid
    else return COL.hp_low end
end

function Party.tick(pc)
    if not cfg.enabled then return end
    if not Core.valid(pc) or Core.is_in_frontend(pc) then
        Party.hide()
        return
    end

    local world = Core.call(pc, "GetWorld")
    local wAddr = Core.addr(world)
    if not W or not Core.valid(W.root) or wAddr ~= lastWorldAddr then
        if not build_ui(pc) then return end
    end

    if not visible then
        Party.hide()
        return
    end

    local entries = collect_players(pc)
    if not entries or #entries == 0 then
        Party.hide()
        return
    end

    W.root:SetVisibility(Core.VIS_HIT_INVISIBLE)

    for i = 1, MAX_ROWS do
        local row = W.rows[i]
        local e = entries[i]
        if not e then
            row.wrap:SetVisibility(Core.VIS_COLLAPSED)
        else
            row.wrap:SetVisibility(Core.VIS_HIT_INVISIBLE)

            if row.lastSelf ~= e.isSelf then
                row.lastSelf = e.isSelf
                Core.style_rounded_border(row.card, COL.card_bg, e.isSelf and COL.card_self_bd or COL.card_border, 1.5, 10.0)
            end

            local nStr = (#e.name > 14) and (e.name:sub(1, 13) .. ".") or e.name
            row.nameTxt:SetText(FText(nStr))
            local nCol = e.talking and COL.name_talking or (e.isSelf and COL.name_self or COL.name_white)
            row.nameTxt:SetColorAndOpacity(Core.slate(nCol))

            local tag, tagCol = "", COL.tag_muted
            if e.dead then tag, tagCol = "DEAD", COL.tag_dead
            elseif e.down then tag, tagCol = "DOWN", COL.tag_down
            elseif e.driving then tag, tagCol = "DRV", COL.tag_driving
            elseif e.noPawn then tag, tagCol = "SPEC", COL.tag_muted
            end
            row.tagTxt:SetText(FText(tag))
            row.tagTxt:SetColorAndOpacity(Core.slate(tagCol))

            row.hpBar:SetPercent(e.dead and 1.0 or e.hp)
            row.hpBar:SetFillColorAndOpacity(hp_color(e.hp, e.dead))

            if cfg.portraits and Cap.enabled and Core.valid(e.char) then
                row.portBox:SetVisibility(Core.VIS_HIT_INVISIBLE)
                local sig = tostring(e.id) .. "_" .. Cap.portrait_signature(e.char)
                if row.lastSig ~= sig or not Core.valid(row.tex) then
                    -- Guard against stale async callbacks if party order changed mid-capture.
                    row.wantSig = sig
                    Cap.request_portrait(world, e.char, sig, cfg.portrait_distance, cfg.portrait_raise, RT_SIZE, function(tex)
                        if Core.valid(tex) and row.wantSig == sig then
                            row.lastSig = sig
                            row.tex = tex
                            set_img_tex(row.portImg, tex, row.pSize)
                            row.portImg:SetVisibility(Core.VIS_HIT_INVISIBLE)
                        end
                    end)
                end
            else
                row.portBox:SetVisibility(Core.VIS_COLLAPSED)
            end
        end
    end
end

return Party
