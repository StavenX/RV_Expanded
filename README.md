# RV_Expanded

A modular quality-of-life Lua mod for **RV There Yet?** (*Ride*, Unreal Engine 5.6) powered by [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS).

No `.pak` files or game asset edits required—everything (including the native-styled HUDs and transparent 3D item/portrait icons) is built dynamically at runtime in Lua, and every feature can be toggled or tuned in `config.lua`.

---

## Features

- **5-Slot Multiplayer Inventory**
  - Scroll through 5 item slots with your **Mouse Wheel** (vanilla `1`–`5` cigarette/emote keys stay untouched).
  - **Auto-Stash on Pickup**: Picking up a new item while holding one automatically stashes your current item into an open slot—without interfering with held-item interactions (attaching planks, repairing, etc.).
  - **Safe Driver-Seat Stash**: Entering the driver's seat automatically stashes your held item instead of dropping it on the ground/into the RV, and puts it right back in your hands when you hop out.
  - **Full Item Input Sync**: Properly restores item input bindings (`EnableInput`) and interactions after swapping slots so item actions (chugging beer, releasing burgers, winch controller, walkie-talkie, etc.) work seamlessly.
- **Visual 5-Slot Hotbar HUD**
  - Clean bottom-center rounded hotbar with gold active-slot highlight, auto-fitting item names, and transparent 3D item cutouts rendered from consistent object-local studio angles.
  - Processes brand-new icons asynchronously across frames (zero pickup lag) and caches them in `%TEMP%`.
  - Automatically hides while driving so your windshield stays clear.
- **RV Smooth-Shifting / Anti-Stall**
  - Cuts gear-shift dead time from `0.5s` down to `0.05s` and raises low-end forward gear torque so changing gears doesn't bring the RV to a dead stop.
- **On-Foot Third-Person Camera**
  - Toggleable 3rd-person camera (`F5`) and front/selfie view (`F6`) while walking, with smooth arrow-key zoom (`Up`/`Down`) and smooth left/right shoulder glide (`Left`/`Right`).
  - **Driving stays strictly First-Person** to preserve the chaotic *RV There Yet?* driving experience.
  - Automatically re-syncs character/item visibility the instant you switch inventory slots.
- **Compact Party Frame HUD**
  - Sleek, fixed-size player cards (`F7`) showing each player's static 3D face portrait (hat & glasses included, re-captured only when cosmetics change or on respawn), player name (green when talking), status tag (`DRV`, `DOWN`, `DEAD`, `SPEC`), and color-coded HP bar.

---

## Requirements

- **RV There Yet?** (Steam, `Ride-Win64-Shipping.exe`, UE 5.6)
- **[RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS/releases)** (experimental / v3.0.1+ / v4.0.0 build — *required for the game to load Lua mods*)

---

## Installation

### Option A: All-in-One Bundle (Easiest — Includes RE-UE4SS)
1. Download **`RV_Expanded-vX.Y.Z-with-UE4SS.zip`** from the [Releases](../../releases) page.
2. Extract the zip directly into your game's `Win64` folder (right next to `Ride-Win64-Shipping.exe`):
   ```text
   C:\Program Files (x86)\Steam\steamapps\common\Ride\Ride\Binaries\Win64\
   ```
3. Launch the game! (`enabled.txt` is included so no manual `mods.txt` edit is needed.)

### Option B: Mod Only (If You Already Have RE-UE4SS Installed)
1. Make sure [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS/releases) (`dwmapi.dll` + `ue4ss/` folder) is already installed in `Ride\Ride\Binaries\Win64\`.
2. Download **`RV_Expanded-vX.Y.Z.zip`** from the [Releases](../../releases) page.
3. Extract it into `Ride\Ride\Binaries\Win64\` so the files land in:
   ```text
   Ride\Ride\Binaries\Win64\ue4ss\Mods\RV_Expanded\
   ├── enabled.txt
   ├── config.lua
   └── Scripts\
       └── main.lua (+ modules)
   ```
4. Launch the game!

---

## Multiplayer Compatibility

| Feature | Only You Have Mod | Host + Everyone Has Mod |
|---|---|---|
| **5-Slot Inventory & Auto-Stash** | Works (host or client) via vanilla reliable server RPCs | Works + stashed items on teammates are hidden completely |
| **Visual 5-Slot Hotbar** | Works (client-side UI) | Works |
| **On-Foot Third-Person Camera** | Works (client-side only) | Works |
| **Compact Party Frame HUD** | Works (client-side, read-only) | Works |
| **RV Smooth-Shifting / Anti-Stall** | Works when **you are the host** | **Recommended** — install on host + all players for synced vehicle physics |

---

## Controls

All hotkeys and feature toggles can be customized in `ue4ss\Mods\RV_Expanded\config.lua` (press `Ctrl+R` in-game to hot-reload after editing).

| Input | Action |
|---|---|
| `Mouse Wheel` | Cycle inventory slots 1–5 |
| `F5` | Toggle Third-Person camera (on-foot only) |
| `F6` | Toggle Front / Selfie camera (on-foot only) |
| `Up` / `Down Arrow` | Smoothly zoom Third-Person camera In / Out |
| `Left` / `Right Arrow` | Smoothly glide camera to Left / Right shoulder |
| `F7` | Show / Hide Compact Party Frame |
| `F8` | Show / Hide 5-Slot Visual Hotbar |
| `F10` | Dump debug info to `ue4ss\UE4SS.log` |
| `Ctrl+R` | Hot-reload Lua mods (UE4SS) |

*(Default game bindings `1`–`5`, `V`, `F`, `X`, `Q`, `E`, and `Ctrl` are never overridden.)*

---

## Configuration

Open `ue4ss\Mods\RV_Expanded\config.lua` in any text editor to enable/disable individual modules or tweak values:
- `inventory` — slot count, auto-stash on pickup/driving, scroll direction & cooldown
- `hotbar` — slot size, bottom margin, thumbnails toggle, hide while driving
- `rv_driving` — gear switch time, minimum torque floor, start speed multiplier
- `third_person` — orbit vs. spring-arm rig mode, distances, zoom/smoothing speed, seated toggle
- `party_frame` — card position/width, portrait size/distance, show self

---

## Troubleshooting

- **Check logs**: Look in `Ride\Ride\Binaries\Win64\ue4ss\UE4SS.log` for lines starting with `[RV_Expanded]`.
- **Debug snapshot**: Press `F10` in-game to log current inventory slots, authority state, and RV gear parameters to `UE4SS.log`.
- **Refresh cached icons**: Cached item/portrait PNGs live in `%TEMP%\rv_expanded_*.png`—delete them anytime to force fresh captures.

## Uninstall

Delete `Ride\Ride\Binaries\Win64\ue4ss\Mods\RV_Expanded\`. To remove RE-UE4SS completely, also delete `dwmapi.dll` and the `ue4ss\` folder.

## License

MIT — see [LICENSE](LICENSE).
