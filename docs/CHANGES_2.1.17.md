# GHM PhysBlood 2.1.17 | RTX Remix and player blood colours

- Added automatic GMod RTX detection and a compatibility renderer for stains, growing pools and character marks.
- Added a Windows x64 Remix companion for thickness-based pool colour, wet reflections, flowing wall streaks and airborne droplets. Supported replacement height and roughness maps guide the flow.
- Fixed some player models inheriting blue NPC blood from their model name. Player ragdolls now inherit the resolved blood type. NPCs retain their own blood types.
- Added `ghmpb_player_check` for colour reports and `ghmpb_remix_info` for RTX diagnostics. The Quality tab links to the companion download.
- Synced GitHub with all 41 `ghmpbc22_` shaders included on Steam. The shader backup, x64 droplet accelerator and Remix companion are separate downloads. This release omits the 32-bit DLL.

## Installation

**Regular GMod** only needs the [Workshop addon](https://steamcommunity.com/sharedfiles/filedetails/?id=3824094759). The optional **Droplets** ZIP accelerates droplet calculations on Windows x64. You can leave it out and use Lua.

**GMod RTX** users who want GPU simulation should also download **GHM_PhysBlood_RTX_Remix_x64_2.1.17.zip**. Close the game, then merge `garrysmod` and `rtx-remix` from that ZIP into your RTX game root. Enable ray tracing and run `ghmpb_remix_info` on a map. Look for `active true` and `D3D11 CS5`. The pack requires an existing RTX client. [Full instructions and limits](https://github.com/ky1001/GHM-PhysBlood/blob/v2.1.17/native/remix/INSTALL.txt).

Tested on regular GMod and GMod RTX with Remix API 0.5.2. The GPU path supports 16 visible floor pools and 48 wall tiles. Extra or unsupported surfaces use compatibility rendering. Keep any quarantined files in quarantine.
