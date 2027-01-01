-- RV_Expanded configuration. Press Ctrl+R in-game to reload changes.
-- Avoid binding 1-5, V, F, X, Q, E, or Ctrl (used by the base game).
return {
    inventory = {
        enabled = true,
        max_slots = 5,
        auto_stash_on_pickup = true,     -- Move held item to a free slot when picking up another
        auto_stash_on_drive = true,      -- Stash held item before entering seats so the game doesn't drop it
        invert_scroll = false,
        scroll_cooldown_sec = 0.12,
        client_pending_sec = 0.65,       -- Grace window for slot RPC replication on higher ping
        stash_z = 3000.0,                -- Local Z offset (cm) where stashed items are attached
        stash_scale = 0.01,
        show_notifications = false,      -- Native text toast on slot switch
        remote_hide_sweep_ms = 400,      -- Interval to hide stashed items on teammates running the mod
    },

    hotbar = {
        enabled = true,
        start_visible = true,
        toggle_key = "F8",
        thumbnails = true,
        slot_size = 80,                  -- UI pixels at 1080p reference scale
        slot_gap = 8,
        bottom_margin = 28,
        hide_when_driving = true,
    },

    -- Install on host and clients for consistent multiplayer vehicle physics.
    rv_driving = {
        enabled = true,
        gear_switch_time = 0.05,         -- Vanilla 0.5s; must be > 0 so Unreal's shift timer still fires
        zero_throttle_while_shifting = false,
        min_torque_floor = 140.0,        -- Vanilla 20.0; prevents bogging down after upshifts
        start_speed_mult = 0.6,          -- Scales forward gears' StartSpeed down for earlier torque pickup
    },

    -- On-foot only; driving always stays in first-person.
    -- Up/Down arrows zoom, Left/Right arrows switch shoulder.
    third_person = {
        enabled = true,
        start_enabled = false,
        toggle_key = "F5",
        front_view_key = "F6",
        camera_mode = "freecam",         -- "freecam" (orbit) or "rig" (spring arm with lag)
        distance = 260,
        min_distance = 120,
        max_distance = 650,
        zoom_speed = 280,                -- cm/sec while holding Up/Down arrows
        smooth_speed = 12,               -- Damping rate for zoom and shoulder interpolation
        shoulder_offset = 45,            -- Positive = right shoulder, negative = left
        height = 55,
        camera_lag = 15,                 -- Used only in "rig" mode
        front_distance = 220,
        front_pitch = -8,
        allow_when_seated = false,       -- Passenger seats only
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

    debug_key = "F10",                   -- Dump inventory and RV state to UE4SS.log
    verbose = false,
}
