local Core   = require("core")
local Cap    = require("capture")
local Inv    = require("inventory")
local RV     = require("rv_driving")
local TP     = require("third_person")
local Hotbar = require("hud_hotbar")
local Party  = require("hud_party")

local VERSION = "1.0.0"
local DIR = Core.mod_dir("ue4ss/Mods/RV_Expanded")

local DEFAULTS = {
    inventory = {
        enabled = true,
        max_slots = 3,
        auto_stash_on_pickup = true,
        auto_stash_on_drive = true,
        invert_scroll = false,
        scroll_cooldown_sec = 0.12,
        client_pending_sec = 0.65,
        stash_z = 3000.0,
        stash_scale = 0.01,
        show_notifications = false,
        remote_hide_sweep_ms = 400,
    },
    hotbar = {
        enabled = true,
        start_visible = true,
        toggle_key = "F8",
        thumbnails = true,
        slot_size = 80,
        slot_gap = 8,
        bottom_margin = 28,
        hide_when_driving = true,
    },
    rv_driving = {
        enabled = true,
        gear_switch_time = 0.05,
        zero_throttle_while_shifting = false,
        min_torque_floor = 140.0,
        start_speed_mult = 0.6,
    },
    third_person = {
        enabled = true,
        start_enabled = false,
        toggle_key = "F5",
        front_view_key = "F6",
        camera_mode = "freecam",
        distance = 260,
        min_distance = 120,
        max_distance = 650,
        zoom_speed = 280,
        smooth_speed = 12,
        shoulder_offset = 45,
        height = 55,
        camera_lag = 15,
        front_distance = 220,
        front_pitch = -8,
        allow_when_seated = false,
    },
    party_frame = {
        enabled = true,
        start_visible = true,
        toggle_key = "F7",
        portraits = true,
        show_self = true,
        self_first = true,
        position_x = 24,
        position_y = 290,
        card_width = 210,
        portrait_size = 44,
        portrait_distance = 160,
        portrait_raise = 10,
        update_ms = 250,
    },
    debug_key = "F10",
    verbose = false,
}

local cfg = Core.load_config(DIR, DEFAULTS)
Core.verbose = cfg.verbose == true

local wantCapture = (cfg.hotbar.enabled and cfg.hotbar.thumbnails)
    or (cfg.party_frame.enabled and cfg.party_frame.portraits)
Cap.init(DIR, wantCapture)

RV.init(cfg.rv_driving)
TP.init(cfg.third_person)
Hotbar.init(cfg.hotbar)
Party.init(cfg.party_frame)

local function refresh_hotbar_now()
    if not cfg.hotbar.enabled then return end
    local pc = Core.local_pc()
    if pc then
        Hotbar.render(pc, Inv.get_snapshot())
    end
end

Inv.init(cfg.inventory, {
    on_before_stash = function(slotIdx, actor)
        Hotbar.capture_slot_now(slotIdx, actor)
    end,
    on_changed = function()
        refresh_hotbar_now()
    end,
    on_slot_switched = function()
        TP.resync_body()
    end,
})

local hooksReady = false
local function ensure_hooks()
    local invOk = (not cfg.inventory.enabled) or Inv.try_install_hooks()
    local rvOk  = (not cfg.rv_driving.enabled) or RV.try_install_hooks()
    if invOk and rvOk then
        hooksReady = true
    end
end

-- 60 Hz game-thread loop for camera damping and chunked render-target reads.
Core.loop_game_thread(16, function()
    TP.smooth_tick()
    Cap.tick_jobs()
end)

Core.loop_game_thread(100, function()
    if not hooksReady then ensure_hooks() end
    Inv.check_driving_state()
    TP.tick()
    if cfg.hotbar.enabled and cfg.inventory.enabled then
        refresh_hotbar_now()
    end
end)

Core.loop_game_thread(cfg.party_frame.update_ms or 250, function()
    if cfg.party_frame.enabled then
        local pc = Core.local_pc()
        if pc then Party.tick(pc) end
    end
end)

Core.loop_game_thread(cfg.inventory.remote_hide_sweep_ms or 400, function()
    if hooksReady then
        Inv.sweep_remote_stashed()
        RV.sweep()
    end
end)

if cfg.third_person.enabled then
    Core.bind_key(cfg.third_person.toggle_key, nil, TP.toggle)
    Core.bind_key(cfg.third_person.front_view_key, nil, TP.toggle_front)
end
if cfg.party_frame.enabled then
    Core.bind_key(cfg.party_frame.toggle_key, nil, Party.toggle)
end
if cfg.hotbar.enabled then
    Core.bind_key(cfg.hotbar.toggle_key, nil, Hotbar.toggle)
end

Core.bind_key(cfg.debug_key, nil, function()
    Core.log("=== RV_Expanded v%s Debug Dump ===", VERSION)
    Inv.dump_debug()
    RV.dump_debug()
    Core.log("=== Debug Dump Complete ===")
end)

Core.log("v%s loaded from %s | Scroll: %d-slot inv | %s: 3P (on-foot) | %s: Front | Arrows: Zoom/Shoulder | %s: Party | %s: Hotbar | %s: Debug",
    VERSION, DIR,
    cfg.inventory.max_slots or 3,
    tostring(cfg.third_person.toggle_key),
    tostring(cfg.third_person.front_view_key),
    tostring(cfg.party_frame.toggle_key),
    tostring(cfg.hotbar.toggle_key),
    tostring(cfg.debug_key))
