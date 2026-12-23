# GHM PhysBlood for Garry's Mod

[Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3824094759) · [Downloads and checksums](https://github.com/ky1001/GHM-PhysBlood/releases/latest) · [2.1.17 changes](docs/CHANGES_2.1.17.md)

PhysBlood simulates flying drops, spreading pools, wet wall streaks, drying, footprints and blood on characters.

## Which files do I need?

| Setup | What to install |
|---|---|
| Regular Garry's Mod | Subscribe on Steam. All 41 shaders and the Lua droplet solver are included. |
| GMod RTX with compatibility rendering | Use the same addon. Automatic mode detects supported Remix clients. |
| GMod RTX with GPU pools, wet wall flow and airborne mist | Install the addon and **GHM_PhysBlood_RTX_Remix_x64_2.1.17.zip**. |
| Optional faster droplet calculations on Windows x64 | **GHM_PhysBlood_Droplets_x64_2.1.17.zip** works independently of the Remix renderer. |
| Manual repair of loose shader files | **GHM_PhysBlood_Shaders_2.1.17.zip** contains the matching `ghmpbc22_` shaders. |

Steam carries all gameplay assets. The GitHub source archives alone cannot run the addon. If Workshop is disabled in your RTX client, use `gmad` to extract your subscribed GMA to `garrysmod/addons/ghm_physblood` in that client. Keep only one copy active.

## Enable RTX Remix

1. Start with a working Windows x64 GMod RTX installation. Close the game and back up any previous PHYSblood Remix files.
2. Extract the **RTX Remix** ZIP. Merge `garrysmod` and `rtx-remix` into the game root. You should have `garrysmod/lua/bin/gmcl_ghmpb_remix_win64.dll` and `rtx-remix/mods/ghm_physblood/mod.usda` with six DDS files.
3. Enable ray tracing in your RTX client. On a Sandbox map run `ghmpb_remix_info`. Look for `active true`, `D3D11 CS5` and increasing draw counts with a pool in view.

The console message about the Lua droplet solver is normal without the separate accelerator. Compatibility mode keeps growing pools and stains available if the GPU module is absent. See [settings and limits](native/remix/INSTALL.txt) for surface support, hardware requirements and removal. The companion leaves global RTX settings alone.

## Troubleshooting

- Run `ghmpb_menu` and open **Quality** to check your renderer. Changing renderers clears existing blood.
- Run `ghmpb_shader_check` for regular GMod. The matching pack has 41 files under `ghmpbc22_`.
- If player blood looks wrong, run `ghmpb_player_check` and include the output and model name in your report.
- This release has no 32-bit module. Leave any quarantined files in quarantine. The built-in Lua solver works without a native module.

You can check downloaded ZIPs against `SHA256SUMS.txt`. Verify GitHub build provenance with `gh attestation verify <download.zip> --repo ky1001/GHM-PhysBlood`.

## Build and verify

The [build workflow](.github/workflows/build.yml) uses Windows x64, MSVC 2022, the Windows SDK, Python 3 and the pinned Facepunch headers. In an x64 Developer Command Prompt at the repository root run

```bat
git clone https://github.com/Facepunch/gmod-module-base.git native/gmod-module-base
git -C native/gmod-module-base checkout e0156e5f96cd0bad8eed738f0d20e2c9a14b2a0d
native\build-x64.cmd
python tools\make_pack.py
```

The regular Shader Model 3 sources live in `shadersrc`. Run `python tools/verify_shaders.py` with the Windows SDK's FXC installed to compare recompilation against `prebuilt/shaders/fxc`. Run `python tools/make_pack.py --shaders-only` to package the shaders alone. The x64 D3D11 compute shaders are built from `native/remix`. The renderer reads its wall masks from the mounted Workshop data at startup.

The Lua addon is under `addon/ghm_physblood`. `tests/mp_mock` contains older LuaJIT tests, some of which assume earlier defaults. The original manual and historical release notes are under `docs`.

## Licence

Copyright (c) 2026 GalaxyHighMarshal (GHM). GHM code is under the [MIT licence](LICENSE). See [third-party notices and Workshop asset terms](THIRD_PARTY.md).
