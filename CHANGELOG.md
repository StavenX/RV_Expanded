# Changelog

All notable changes to **RV_Expanded** are documented here.

## [1.0.0] - 2027-01-01
### Added
- **3-Slot Multiplayer Inventory**: Swap between 3 slots (configurable via `max_slots`) using the mouse scroll wheel, with auto-stash when picking up new items and auto-stash/auto-re-equip when entering and exiting the driver's seat.
- **Visual 3-Slot Hotbar HUD**: Bottom-center native-styled rounded hotbar with transparent 3D item cutouts (captured in object-local studio angles), auto-scaling item names, persistent `%TEMP%` icon caching, and automatic hide while driving.
- **RV Smooth-Shifting / Anti-Stall**: Reduces shift dead-time (`0.5s` → `0.05s`) and raises low-end forward gear torque so the RV doesn't stall or stop completely while changing gears.
- **On-Foot Third-Person Camera**: Toggleable 3rd-person camera while walking (`F5`), front/selfie view (`F6`), smooth arrow-key zoom (`Up`/`Down`), smooth left/right shoulder glide (`Left`/`Right`), and instant visibility re-sync on inventory slot swap. Driving always remains first-person.
- **Compact Party Frame HUD**: Fixed-size translucent player cards (`F7`) displaying static head-local 3D face portraits (updating only on hat/glasses change or respawn), player name with green voice highlight, status tags (`DEAD`, `DOWN`, `DRV`, `SPEC`), and color-coded HP bar.
- **Item Input Restoration**: Explicitly manages `EnableInput` / `DisableInput` and held-item interactions when stashing and unstashing so item actions (e.g., Release Burger, Chug Beer, Winch Controller) work reliably right after swapping slots.
- **GitHub Actions Release Pipeline**: Automated packaging of both mod-only and bundled-with-UE4SS release archives on version tags (`v*`).
