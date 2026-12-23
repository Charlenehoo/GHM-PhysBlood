# Third-party material

The MIT licence in `LICENSE` covers GHM's own code in this repository: the Lua addon, the `ghmpb_*` shader
sources, the native module, the tools, the tests and the docs. These parts are not GHM's and keep their own terms:

| What | Where | Owner / terms |
|---|---|---|
| Source SDK shader headers `common_fxc.h`, `common_ps_fxc.h`, `common_vs_fxc.h`, `common_pragmas.h`, `common_hlsl_cpp_consts.h` | `shadersrc/` | Valve Corporation, from the Source SDK 2013, under the Source 1 SDK License. Included unchanged so the shaders can be compiled. |
| Garry's Mod module headers (`GarrysMod/Lua/Interface.h` and friends) | not included; the build fetches them | Facepunch Studios, [gmod-module-base](https://github.com/Facepunch/gmod-module-base) |
| Pool detail from **Cazanu Blood Pools** (Cyberpunk 2077 mod by Cazanu): his blood-surface map, and the way GHM PhysBlood for Arma 3 draws it (`shadersrc/ghmpb_caz.h`) | `ghmpb_caz.h` here; the texture (`materials/ghm_physblood/cazanu/pool_detail.vtf`) ships with the Workshop addon only | Cazanu, all rights reserved; used in GHM PhysBlood with his permission. Not covered by the MIT licence. |
| RTX Remix API header and xxHash | `native/remix/remix_c.h` and `native/remix/xxhash.h` | NVIDIA and Yann Collet, respectively. See [notices](native/remix/THIRD_PARTY.txt). |

## Workshop assets

Textures, models, the test map and the pre-baked fluid bursts (`materials/`, `models/`, `maps/`,
`data_static/ghmpb/vat/`) ship with the Steam Workshop addon only. Some of the splatter textures come from other
blood mods, so they are not covered by the MIT licence and are not redistributed here. To play, install the
Workshop addon: it has the same Lua as `addon/` plus these assets.

The Lua data tables `cl_spatterdata.lua` and `cl_crbdata.lua` hold shape measurements (droplet positions and sizes)
that `tools/make_ngb_spatter.py` and `tools/make_crb_spatter.py` measured from splatter textures; they contain no
image data.

The RTX companion includes GHM's own colour, roughness and transmission tables and material bindings in `native/remix/materials`. The 52 wall masks stay in the Workshop addon. To regenerate them, run `python native/remix/masks.py <extracted-addon-folder>` with NumPy installed.
