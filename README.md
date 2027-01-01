![RV_Expanded](assets/banner.jpg)

# RV_Expanded

A Lua mod for **RV There Yet?** (`Ride`, Unreal Engine 5.6) made with [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS).

Holding one item at a time gets old fast, stalling the RV on every gear change gets old faster, and dropping your winch controller into the floorboards every time you sit in the driver seat is just cruel. This mod fixes those things and throws in a couple of HUD upgrades and an on-foot third-person camera.

Everything is written in Lua with no `.pak` edits, and you can turn any feature off or tweak it in `config.lua`.

## What's in it

### 3-slot inventory and hotbar
You get 3 inventory slots by default (you can bump `max_slots` up or down in `config.lua`) and swap between them with your mouse wheel. Keys `1` through `5` are left alone so you can still smoke cigarettes in peace.

- Picking up a new item while your hands are full automatically tucks your current item into an open slot, without breaking normal held-item interactions like placing planks or repairing.
- Hopping into the driver seat stashes whatever you're holding instead of dumping it onto the RV floor, and hands it right back when you get up.
- A bottom-center hotbar shows your slots with 3D item icons (cached in `%TEMP%` after the first capture so they don't stutter). It hides itself while you're driving so it stays out of your windshield.

### Less painful RV shifting
Shifting gears in vanilla cuts your momentum for half a second and leaves the RV bogged down. This drops the shift delay from `0.5s` to `0.05s` and raises low-end forward gear torque so changing gears actually keeps you moving.

### On-foot third-person camera
Press `F5` to toggle third-person while walking around, or `F6` for a front/selfie angle. Use `Up`/`Down` arrows to zoom smoothly and `Left`/`Right` arrows to switch shoulders.

Driving stays locked to first-person. Third-person RV driving would make it way too easy and ruin half the fun.

### Party frame
A small player list on the left (`F7` to toggle) with each player's face portrait (including their hat and glasses), name (turns green when talking), HP bar, and status tags (`DRV`, `DOWN`, `DEAD`, `SPEC`). Portraits only re-capture when someone swaps hats/glasses or respawns.

## Install

You need **RV There Yet?** on Steam (`Ride-Win64-Shipping.exe`) and **RE-UE4SS** (experimental / v4.0.0 build for UE 5.6).

### Option 1: All-in-one zip (easiest)
1. Grab `RV_Expanded-vX.Y.Z-with-UE4SS.zip` from the [Releases](../../releases) page.
2. Extract it straight into your game's `Win64` folder (next to `Ride-Win64-Shipping.exe`):
   ```text
   C:\Program Files (x86)\Steam\steamapps\common\Ride\Ride\Binaries\Win64\
   ```
3. Start the game. `enabled.txt` is already included, so you don't need to edit `mods.txt`.

### Option 2: Mod only (if you already have RE-UE4SS)
1. Make sure RE-UE4SS (`dwmapi.dll` and the `ue4ss/` folder) is already in `Ride\Ride\Binaries\Win64\`.
2. Download `RV_Expanded-vX.Y.Z.zip` from [Releases](../../releases).
3. Extract it into `Ride\Ride\Binaries\Win64\` so you end up with:
   ```text
   Ride\Ride\Binaries\Win64\ue4ss\Mods\RV_Expanded\
   ├── enabled.txt
   ├── config.lua
   └── Scripts\
       └── main.lua (+ modules)
   ```
4. Start the game.

## Multiplayer

| Feature | Only you have the mod | Host + friends all have it |
|---|---|---|
| 3-slot inventory & auto-stash | Works as host or client | Same, plus stashed items on teammates are hidden properly |
| Hotbar HUD | Works (client-side) | Works |
| On-foot third-person | Works (client-side) | Works |
| Party frame | Works (client-side) | Works |
| Smooth RV shifting | Works if you are the host | Recommended for everyone so vehicle physics stay in sync |

## Controls

You can rebind these or disable modules in `ue4ss\Mods\RV_Expanded\config.lua`, then press `Ctrl+R` in-game to reload without restarting.

| Key | What it does |
|---|---|
| `Mouse Wheel` | Swap inventory slots (1 to 3) |
| `F5` | Toggle third-person camera (on foot only) |
| `F6` | Toggle front / selfie view (on foot only) |
| `Up` / `Down` arrows | Zoom third-person camera in / out |
| `Left` / `Right` arrows | Switch left / right shoulder |
| `F7` | Show / hide party frame |
| `F8` | Show / hide inventory hotbar |
| `F10` | Dump inventory and RV debug info to `ue4ss\UE4SS.log` |
| `Ctrl+R` | Reload Lua mods (UE4SS shortcut) |

Vanilla keys (`1` to `5`, `V`, `F`, `X`, `Q`, `E`, `Ctrl`) are never touched.

## Config

Edit `ue4ss\Mods\RV_Expanded\config.lua` in any text editor:
- `inventory`: `max_slots`, auto-stash on pickup/driving, invert scroll, cooldowns
- `hotbar`: slot size, bottom margin, 3D thumbnails, hide while driving
- `rv_driving`: `gear_switch_time`, `min_torque_floor`, `start_speed_mult`
- `third_person`: `freecam` vs `rig` mode, zoom range, shoulder offset, seated option
- `party_frame`: screen position, card width, portrait size, show self

## Troubleshooting

- **Something looks broken?** Check `Ride\Ride\Binaries\Win64\ue4ss\UE4SS.log` for `[RV_Expanded]` lines, or press `F10` in-game to dump your current slots and RV stats to the log.
- **Weird icon or portrait?** Cached PNGs sit in `%TEMP%\rv_expanded_*.png`. Delete them to force fresh captures.
- **Uninstall:** Delete `Ride\Ride\Binaries\Win64\ue4ss\Mods\RV_Expanded\`. To remove RE-UE4SS too, delete `dwmapi.dll` and the `ue4ss\` folder.

## License

Licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE) (`PolyForm-Noncommercial-1.0.0`). You are free to use, modify, and share this mod for noncommercial purposes, but you may not sell it or use it commercially.

`Required Notice: Copyright StavenX (https://github.com/StavenX/RV_Expanded)`
