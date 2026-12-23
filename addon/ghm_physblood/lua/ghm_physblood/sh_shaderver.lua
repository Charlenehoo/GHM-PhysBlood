GHMPB = GHMPB or {}
GHMPB.ShaderPrefix = "ghmpbc22_"

-- GHM PhysBlood 2.1.17 shader manifest: verified byte sizes for cl_shadercheck.lua & G.NewShaders().
GHMPB.ShaderPack = {
	version = "2.1.17",
	notes = "Smooth liquid surface. Requires the matching ghmpbc22 shaders.",
	page = "https://steamcommunity.com/sharedfiles/filedetails/?id=3824094759",
	files = {
		bake_ps30 = 782, bakedent_ps30 = 431, blit_ps30 = 190, bodypin_ps30 = 1111, bodyfilm_ps30 = 23544,
		bodystatic_ps30 = 22679, clip_vs30 = 303, copy_ps30 = 246, dent_ps30 = 2404,
		drop_ps30 = 3745, drop_vs30 = 829, dustaft_ps30 = 1045, dustbody_ps30 = 5303,
		dustworld_ps30 = 5669, elem_ps30 = 2069, fbblur_ps30 = 1903, fluidnrm_ps30 = 7435,
		footstamp_ps30 = 4983, force_ps30 = 1509, hole_ps30 = 4834, model_vs30 = 484,
		modeldust_vs30 = 484, peek_ps30 = 297, pforce_ps30 = 20098, probeblur_ps30 = 1325,
		probeenv_ps30 = 491, reduce_ps30 = 835, screen_ps30 = 7333, sim_ps30 = 26109,
		simbody_ps30 = 17601, simfloor_ps30 = 27848, stamp_ps30 = 20368, surface_ps30 = 26965,
		surfbase_ps30 = 18151, surfcoat_ps30 = 17429, surfstatic_ps30 = 27098, unwrap_vs30 = 387,
		wallbank_ps30 = 2027, wallblood_ps30 = 10016, world_vs30 = 541, worlddust_vs30 = 541,
	},
}
