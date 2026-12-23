GHM PhysBlood | Optional droplet accelerator for Windows x64

The Workshop addon already has a Lua solver. This separate accelerator handles
droplet motion, culling and contact queries. It works independently of RTX Remix.

With Garry's Mod closed, merge the garrysmod folder into the game folder.
The result should be garrysmod/lua/bin/gmcl_ghmpb_native_v6_win64.dll.
Launch the 64-bit client and look for C++ accelerator loaded in the console.
To return to Lua, close the game and move that DLL out of lua/bin.
Use the built-in Lua solver on 32-bit clients.

Source and checksums
https://github.com/ky1001/GHM-PhysBlood/releases/tag/v2.1.17
