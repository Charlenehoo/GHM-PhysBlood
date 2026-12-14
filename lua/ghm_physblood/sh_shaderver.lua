GHMPB = GHMPB or {}
GHMPB.ShaderPrefix = "ghmpbc03_"

-- GHM PhysBlood 2.1.3 shader manifest: verified byte sizes for cl_shadercheck.lua & G.NewShaders().
GHMPB.ShaderPack = {
	version = "2.1.3",
	notes = "PhysBlood 2.1.3: dedicated dynamic fluid normal RT (fluidnrm_ps30), viscosity-scaled footprint/smudge/porous capillary soaking (dent_ps30, footstamp_ps30, bakedent_ps30), zero white leak blob (capped Fresnel + grazing SSR), per-pixel wall blood shader (wallblood_ps30), co-op late-join sync, and ARC9 PiP / CPU-GPU optimization",
	url = "https://github.com/ky1001/GHM-PhysBlood/releases/latest",
	source = "https://github.com/ky1001/GHM-PhysBlood",
	page = "https://steamcommunity.com/profiles/76561198050670994/myworkshopfiles/?appid=4000",
	files = {
		bake_ps30 = 618, bakedent_ps30 = 431, blit_ps30 = 178, bodyfilm_ps30 = 23228,
		bodystatic_ps30 = 21918, clip_vs30 = 243, copy_ps30 = 237, dent_ps30 = 2404,
		drop_ps30 = 2222, drop_vs30 = 661, dustaft_ps30 = 829, dustbody_ps30 = 3332,
		dustworld_ps30 = 3499, elem_ps30 = 1471, fbblur_ps30 = 746, fluidnrm_ps30 = 6122,
		footstamp_ps30 = 4983, force_ps30 = 1102, hole_ps30 = 2894, model_vs30 = 400,
		modeldust_vs30 = 400, peek_ps30 = 278, pforce_ps30 = 3965, probeblur_ps30 = 1019,
		probeenv_ps30 = 407, reduce_ps30 = 692, screen_ps30 = 3458, sim_ps30 = 9772,
		simbody_ps30 = 20739, simfloor_ps30 = 10113, stamp_ps30 = 9876, surface_ps30 = 28836,
		surfbase_ps30 = 18562, surfcoat_ps30 = 17329, surfstatic_ps30 = 28882, unwrap_vs30 = 323,
		wallblood_ps30 = 8553, world_vs30 = 419, worlddust_vs30 = 419,
	},
}
