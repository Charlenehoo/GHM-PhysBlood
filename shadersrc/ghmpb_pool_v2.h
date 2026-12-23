// =====================================================================================
// GHM PhysBlood (1.26.12): pool look v2 - shared by the enhanced live surface (surfbase_ps30 / surfcoat_ps30, through
// ghmpb_surf_split.h) and the aftermath layer (surfstatic_ps30, through ghmpb_surface_main.h); compiled in when the
// wrapper defines GHMPB_POOL_V2 1 (surface_ps30, the single-pass fallback, is full and keeps the 1.26.11 look).
// Included after the including shader has defined State, bedAt() and the GHMPB_STATIC encoding.
//
//   MICRO-HEIGHT EDGE CUT-OUT: a pool's thin rim does not end on a smooth contour. Where the film is thin it cannot cover
//   the surface's own micro relief: the tops of grains and pores, the edges of tiles and bricks poke through as tiny dry
//   islands and the outline becomes serrated. The coverage test uses the effective thickness
//       h_eff = (h + 0.4 s) - cut,   cut = 0.5 mm * min(h_around, 1.2 mm) * B
//   with B in 0..1 from a world-anchored two-scale noise (sub-texel pores; 1.26.12b: the bed relief term is out, it drew
//   lines along the bed map's texels), and h_around the thickest film 1.5 texels around (so the cut scales
//   with the pool the pixel belongs to: a pool's rim is cut deeply, a fine spatter drop only roughened). Both passes of the
//   enhanced shader evaluate it identically, so their silhouettes stay locked.
//
//   REFRACTED OPTICAL PATH: light that leaves the film towards the eye was refracted into it (n = 1.35) and crossed it at
//   mu_v = sqrt(1 - (1 - NoV^2) / 1.35^2); it came in from the sky / room at a mean refracted cosine of about 0.88. The
//   two-way path relative to straight down, (1 / mu_v + 1.137) / 2.137, lengthens the optical depth at grazing angles (up
//   to ~1.22x): pools read deeper and darker seen from low down, thin rims stay brighter seen from above.
// =====================================================================================

#define GHMPB_CUT 0.5

// wet + 0.4 x stain thickness (mm) at uv, point sampled (live state, or the aftermath's sqrt(h / 4) encoding)
float pv2_amountAt(float2 uv)
{
	float4 st = tex2Dlod(State, float4(uv, 0, 0));
#if GHMPB_STATIC
	return st.r * st.r * 4.0 + st.g * st.g * 1.6;
#else
	return max(st.x, 0.0) + max(st.y, 0.0) * 0.4;
#endif
}

// how much film the surface's micro relief takes away at this pixel (mm)
float ghmpb_poolCut(float2 uv, float tx, float2 guv)
{
	float o = 1.5 * tx;
	float hN = max(max(pv2_amountAt(uv + float2(o, 0)), pv2_amountAt(uv - float2(o, 0))),
	               max(pv2_amountAt(uv + float2(0, o)), pv2_amountAt(uv - float2(0, o))));
	// (1.26.12b) the bed's relief term is gone: the bed map is coarser than the film (128 texels a patch) and its difference
	// against the neighbours 2 film texels away jumped at every bed texel edge - straight lines through the blood. The cut
	// now follows the world-anchored pore noise only (at the neutral relief level the old mix had)
	// sub-texel pores and grains, anchored to the world (continuous across patch borders)
	float2 gp = guv / tx;
	float ne = 0.6 * ghmpb_vnoise(float2(.47*gp.x+.25*gp.y,.47*gp.y-.25*gp.x) + 3.7) + 0.4 * ghmpb_vnoise(gp * 1.13 + 11.3);
	// isolated high spots, not a uniform thinning
	float B = smoothstep(0.3, 0.85, 0.245 + 0.41 * ne);
	return GHMPB_CUT * min(hN, 1.2) * B;
}

// (ghmpb_pathF, the refracted path, lives in ghmpb_shade.h: the film shading there uses it)
