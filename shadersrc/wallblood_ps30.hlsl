// =====================================================================================
// GHM PhysBlood 2.1.0: Per-Pixel Wall Blood Shader (wallblood_ps30) replacing flat Modulate CRB splats!
// Renders realistic wet-to-dry wall blood spatters & streaks with:
//   - Per-pixel liquid thickness & 4-tap Sobel meniscus normals derived from CRB texture opacity/density
//   - Underlying wall SurfBump / gdx12n normal map bleed-through (brick, concrete grain, wood grain)
//   - Per-splat bornTime (t0.z) drying clock: glossy crimson wet streaks -> dark matte porous crust
//     with warm-crimson/amber outward capillary soak rim on porous walls (concrete/brick/wood/plaster)
//     vs dark glossy satin droplets with zero outward soak on non-porous walls (metal/tile/glass)
//   - Real GGX direct specular highlights (Sun, Flashlight, 4 Map Lamps) + capped physical Fresnel reflection
//
// Samplers (screenspace_general_8tex, 6 tex):
//   s0 = SplatT   (CRB splat texture, DXT5: RGB modulate tint + A coverage)
//   s1 = FB       (_rt_FullFrameFB linear-read)
//   s2 = SurfBump (wall $bumpmap or gdx12n remastered normal map)
//   s3 = ProbeT   (reflection probe + 4 map lamps atlas)
//   s4 = FBBlur   (quarter-res linear scene blur)
//   s5 = MatT     (material table / Cazanu atlas)
// Vertex shader: world_vs30
//   t0 = (splatU, splatV, bornTime, bumpU)
//   t1 = (Ua.xyz, bumpV)
//   t2 = (Va.xyz, matId * 4 + bumpKind)
//   t3 = (normal.xyz, isTyped)
// Constants:
//   SC0  = (1/ScrW, 1/ScrH, 1/splatRes, curTime)
//   SC1  = (dryTime, coagTime, normalDepth, isAtlas)
//   SC2..SC3, SC11..SC18 = standard G.Light.Apply / ApplySH4 lighting parameters
// =====================================================================================
#include "ghmpb_common.h"

sampler SplatT   : register(s0);
sampler FB       : register(s1);
sampler SurfBump : register(s2);
sampler ProbeT   : register(s3);
sampler FBBlur   : register(s4);
sampler MatT     : register(s5);

float4 SC0  : register(c0);
float4 SC1  : register(c1);
float4 SC2  : register(c2);
float4 SC3  : register(c3);
float4 SC11 : register(c11);
float4 SC12 : register(c12);
float4 SC13 : register(c13);
float4 SC14 : register(c14);
float4 SC15 : register(c15);
float4 SC16 : register(c16);
float4 SC17 : register(c17);
float4 SC18 : register(c18);

struct PS_INPUT
{
	float4 t0   : TEXCOORD0;
	float4 t1   : TEXCOORD1;
	float4 t2   : TEXCOORD2;
	float4 t3   : TEXCOORD3;
	float4 wpos : TEXCOORD4;
	float4 eye  : TEXCOORD5;
	float4 vp0  : TEXCOORD6;
	float4 vp1  : TEXCOORD7;
	float4 vp2  : TEXCOORD8;
	float4 vp3  : TEXCOORD9;
	float2 vpos : VPOS;
};

float4 wb_pt(float x, float y) { return tex2Dlod(ProbeT, float4((x + 0.5) / GHMPB_PA, (y + 0.5) / GHMPB_PA, 0, 0)); }
float wb_u16(float hi, float lo) { return floor(hi * 255.0 + 0.5) * 256.0 + floor(lo * 255.0 + 0.5); }
float3 wb_ptPos(float4 a, float2 b) { return float3(wb_u16(a.x, a.y), wb_u16(a.z, a.w), wb_u16(b.x, b.y)) * (32768.0 / 65535.0) - 16384.0; }

float4 wb_mat(float matId, float row)
{
	float2 uv = float2((matId * 2.0 + 1.0) / 64.0,   (row * 2.0 + 1.0) / 16.0);
	return tex2Dlod(MatT, float4(uv, 0, 0));
}

float wb_density(float4 sp)
{
	// CRB textures are DecalModulate DXT5: background is grey (0.49) with alpha=0, blood is dark tinted with alpha=0.8..1
	float dark = saturate(1.0 - min(min(sp.r, sp.g), sp.b) * 2.0);
	return saturate(sp.a * max(dark, 0.22));
}

float3 wb_flashlight(float3 P, out float3 L)
{
	float flashOn = frac(floor(SC3.w + 0.5) * 0.5) * 2.0;
	float range = floor(SC14.w);
	float cosO = saturate((SC14.w - range) / 0.999);
	float3 d = SC13.xyz - P;
	float dist = length(d);
	L = d / max(dist, 1e-3);
	float cosA = dot(-L, normalize(SC14.xyz));
	float cone = saturate((cosA - cosO) / max(1.0 - cosO, 1e-3));
	cone = cone * cone * (3.0 - 2.0 * cone);
	float atten = saturate(1.0 - dist / max(range, 1.0));
	return float3(1.0, 0.97, 0.92) * cone * atten * atten * flashOn * 3.0;
}

float3 wb_probeEnv(float3 P, float3 R, float rough)
{
	float4 h0 = wb_pt(384.0, 0.0), h1 = wb_pt(385.0, 0.0);
	float rad = floor(h1.z * 255.0 + 0.5) * 8.0;
	float3 d = R;
	[branch] if (h1.w > 0.5 && rad > 1.0)
	{
		float3 o = P - wb_ptPos(h0, h1.xy);
		float b = dot(o, R);
		float t = -b + sqrt(max(b * b - (dot(o, o) - rad * rad), 0.0));
		d = o + R * max(t, 0.0);
	}
	float3 fs = ghmpb_cubeFace(d);
	float3 c = tex2Dlod(ProbeT, float4(ghmpb_faceUV(fs, 128.0, float2(0, 0), 3.0), 0, 0)).rgb;
	float3 cb = tex2Dlod(ProbeT, float4(ghmpb_faceUV(fs, 32.0, float2(0, 256), 6.0), 0, 0)).rgb;
	return ghmpb_reflBoost(ghmpb_toLinear(lerp(c, cb, smoothstep(0.04, 0.26, rough))));
}

float4 main(PS_INPUT i) : COLOR
{
	float2 uv = i.t0.xy;
	float tx = max(abs(SC0.z), 1.0 / 1024.0);
	// Evaluate all screen-space gradient ops (ddx/ddy/tex2Dgrad) BEFORE any [branch] or clip!
	float2 uvx = ddx(uv), uvy = ddy(uv);
	float4 spC = tex2Dgrad(SplatT, uv, uvx, uvy);
	float dens = wb_density(spC);
	float e = max(tx * 1.6, max(length(uvx), length(uvy)) * 0.75);

	float3 P = i.wpos.xyz;
	float3 Ng = normalize(i.t3.xyz);
	float3 Tu = normalize(i.t1.xyz + 1e-6);
	float3 Bv = normalize(i.t2.xyz + 1e-6);

	// Decode per-splat wall surface matId and bumpKind from t2.w
	float matId = floor(i.t2.w / 4.0 + 0.01);
	float bumpKind = i.t2.w - matId * 4.0;

	// Sample wall SurfBump / gdx12n normal map using explicit tex2Dgrad so fxc /O3 never sinks implicit gradients into [branch]
	float3 Ns = Ng;
	{
		float2 buv = float2(i.t0.w, i.t1.w);
		float2 bx = ddx(buv), by = ddy(buv);
		float3 bT, bB;
		float3x3 btbn = ghmpb_tangentFrame(Ng, P, buv, bT, bB);
		float3 nm = tex2Dgrad(SurfBump, buv, bx, by).xyz;
		float3 nt = bumpKind > 1.5
			? nm.x * float3(0.81650, 0.0, 0.57735) + nm.y * float3(-0.40825, 0.70711, 0.57735) + nm.z * float3(-0.40825, -0.70711, 0.57735)
			: nm * 2.0 - 1.0;
		Ns = bumpKind > 0.5 ? normalize(mul(normalize(nt), btbn)) : Ng;
	}

	float4 m4 = wb_mat(matId, 4.0); // (porosity, wickSpeed, dryRough, -)
	float porosity = saturate(m4.x);
	float wickSpeed = max(m4.y, 0.0);
	float dryRough = clamp(m4.z > 0.01 ? m4.z : 0.24, 0.16, 0.94);

	// Per-splat drying progress from vertex bornTime (t0.z)
	float age = max(SC0.w - i.t0.z, 0.0);
	float dryTime = max(SC1.x, 10.0);
	float coagTime = max(SC1.y, 5.0);
	float coagP = smoothstep(0.0, coagTime, age);
	float effDryT = dryTime * (0.28 + 0.72 * dens) / (1.0 + 0.65 * porosity);
	float dryP = saturate(1.0 - exp(-age / max(effDryT, 4.0)));

	// 4-tap Sobel meniscus stencil (also feeds porous outward capillary soak detection)
	float dL = wb_density(tex2Dlod(SplatT, float4(uv - float2(e, 0), 0, 0)));
	float dR = wb_density(tex2Dlod(SplatT, float4(uv + float2(e, 0), 0, 0)));
	float dU = wb_density(tex2Dlod(SplatT, float4(uv - float2(0, e), 0, 0)));
	float dD = wb_density(tex2Dlod(SplatT, float4(uv + float2(0, e), 0, 0)));

	// Porous wall outward capillary soak rim (grows outward subtly as wall blood ages/dries)
	float soakAmt = 0.0;
	[branch] if (porosity > 0.1 && dens < 0.45)
	{
		float ew = tx * lerp(4.5, 11.0, porosity * saturate(0.25 + 0.75 * max(coagP, dryP)));
		float wL = wb_density(tex2Dlod(SplatT, float4(uv - float2(ew, 0), 0, 0)));
		float wR = wb_density(tex2Dlod(SplatT, float4(uv + float2(ew, 0), 0, 0)));
		float wU = wb_density(tex2Dlod(SplatT, float4(uv - float2(0, ew), 0, 0)));
		float wD = wb_density(tex2Dlod(SplatT, float4(uv + float2(0, ew), 0, 0)));
		float nearD = max(max(max(dL, dR), max(dU, dD)), max(max(wL, wR), max(wU, wD)) * 0.78);
		float poreN = 0.72 + 0.36 * ghmpb_vnoise(uv * 160.0 + 3.7);
		float grow = smoothstep(0.03, 0.55, max(coagP * 0.8, dryP)) * saturate(wickSpeed + 0.25);
		soakAmt = saturate(nearD * 1.4) * porosity * poreN * grow * (1.0 - smoothstep(0.06, 0.32, dens));
	}

	float cov = smoothstep(0.015, 0.12, dens);
	clip(max(cov, soakAmt) - 0.012);

	// Screen-space background and low-pass irradiance
	float2 suv = (i.vpos + 0.5) * SC0.xy;
	float3 fb = ghmpb_toLinear(tex2Dlod(FB, float4(suv, 0, 0)).rgb);
	float3 fbS = ghmpb_toLinear(tex2Dlod(FBBlur, float4(suv, 0, 0)).rgb);
	float3 albedo = max(SC18.rgb, 0.08);
	float3 E = ghmpb_irradiance(fbS, albedo);

	float3 V = normalize(i.eye.xyz - P);

	// Liquid thickness (mm) + 4-tap Sobel meniscus normal + substrate normal bleed-through
	float hWet = dens * dens * 0.59 * (1.0 - dryP);
	float sDry = dens * dens * 0.42 * dryP;
	float2 dGrad = float2(dR - dL, dD - dU) * (1.25 * clamp(SC1.z / 1.6, 0.25, 2.0));
	// Stretch the noise in the direction of gravity projected into the patch.
    float2 down = float2(Tu.z,Bv.z);
    down *= rsqrt(max(.001,dot(down,down)));
    float2 runUV = (uv-down*dot(uv,down)*.62)*62.0;
    float2 roll = ghmpb_vnoise_grad(runUV+7.13);
    float2 detail = ghmpb_vnoise_grad(runUV*2.08+.085*roll);
    float film = smoothstep(.02,.31,hWet)*(1.0-.37*porosity);
    film *= 1.0-smoothstep(.22,.84,max(length(ddx(runUV)),length(ddy(runUV))));
    dGrad += (.26*roll+.115*detail)*film*clamp(SC1.z/1.6,0,1.8);
    float gl = length(dGrad);
	if (gl > 0.85) dGrad *= 0.85 / gl;

	// Thick fresh beads level wall grain slightly; thin edges and dried wall blood follow brick/concrete grain closely
	float fill = smoothstep(0.05, 0.36, hWet) * (1.0 - 0.55 * porosity);
	float3 Nb = normalize(lerp(Ns, Ng, fill));
	// Meniscus flattens slightly as droplet dries into a thin crust
	float menScale = lerp(1.0, 0.35, dryP);
	float3 N = normalize(Nb - (Tu * dGrad.x + Bv * dGrad.y) * menScale);

	// Optics: crimson-to-oxblood when fresh -> dark coagulated brown-maroon as it dries
	float isTyped = i.t3.w;
	float3 modLin = ghmpb_toLinear(saturate(spC.rgb * 2.0));
	E *= clamp(1.0+.85*film*dot(N-Ng,normalize(SC11.xyz+V+.0001)),.64,1.21);
    float3 col = fb;
	[branch] if (cov > 0.005)
	{
		if (isTyped < 0.5)
		{
			float hTot = max(hWet + sDry * 0.85, 0.01);
			float NoV = saturate(dot(N, V));
			float nvT = sqrt(1.0 - (1.0 - NoV * NoV) / 1.82);
			float hw = hTot * ((1.0 / max(nvT, 0.25) + 1.137) / 2.137);
			float lE = ghmpb_luma(fbS) / 0.36;
			float3 EA = E * (lE / (1.0 + 0.35 * lE) / max(ghmpb_luma(E), 1e-4));

			// Fresh wet crimson -> aged oxidized brown-maroon crust
			float oxy = saturate(0.82 * (1.0 - 0.78 * max(coagP, dryP)));
			float3 kapWet = lerp(float3(3.6, 48.0, 74.0), float3(2.2, 42.0, 68.0), oxy);
			float3 kapDry = float3(6.2, 26.0, 44.0);
			float3 kap = lerp(kapWet, kapDry, dryP);

			float3 rWetInf = lerp(float3(0.082, 0.0026, 0.0028), float3(0.185, 0.0048, 0.0050), oxy);
			float3 rDryInf = lerp(float3(0.042, 0.011, 0.009), float3(0.068, 0.016, 0.012), porosity);
			float3 Rinf = lerp(rWetInf, rDryInf, dryP) * (0.28 + 0.72 * exp(-0.48 * hw)) * (1.0 - exp(-kap * hw * 2.2));
			// Preserve fine CRB spatter density detail from modLin
			float detailVar = saturate(0.65 + 0.55 * modLin.r);
			float3 Tr = exp(-kap * (hTot * (1.0 + 1.0 / max(nvT, 0.25))));
			float opq = smoothstep(0.03, 0.24, hw);
			float3 bloodDiff = EA * (Rinf * detailVar + Tr * (0.22 * opq)) + Tr * ((1.0 - opq) * fb);

			// Physical dielectric top coat (glossy wet -> matte porous OR satin-glossy non-porous!)
			float wetF = (1.0 - dryP) * smoothstep(0.02, 0.14, dens);
			float roughWet = lerp(0.27, 0.155, dens);
			roughWet = lerp(roughWet, lerp(0.18, 0.38, porosity), coagP * 0.7);
			float roughDry = porosity > 0.1 ? max(dryRough, 0.82) : clamp(dryRough, 0.20, 0.30);
			float rough = saturate(lerp(roughWet, roughDry, dryP));

			float Esh = ghmpb_luma(ghmpb_shIrradiance(Nb, SC15, SC16, SC17));
			float k = clamp(ghmpb_luma(E) / max(Esh, 1e-3), 0.0, 5.0);
			float F0s = lerp(GHMPB_F0_DRY, 0.034, wetF);
			float specW = lerp(porosity > 0.1 ? 0.12 : 0.72, 1.0, wetF);

			float3 Lf;
			float3 flash = wb_flashlight(P, Lf);
			float3 spec = 0;
			spec += min(ghmpb_specGGX(N, V, normalize(SC11.xyz), SC12.rgb * (SC11.w * k), F0s.xxx, rough), 4.0);
			spec += min(ghmpb_specGGX(N, V, Lf, flash, F0s.xxx, saturate(rough + 0.06)), 1.6);

			[loop] for (int lt = 0; lt < 4; lt++)
			{
				float ly0 = 1.0 + lt;
				float4 lb = wb_pt(385.0, ly0);
				float ltype = floor(lb.w * 255.0 + 0.5);
				[branch] if (ltype > 0.5)
				{
					float4 la = wb_pt(384.0, ly0), lc = wb_pt(386.0, ly0), ld = wb_pt(387.0, ly0);
					float3 Ldv = wb_ptPos(la, lb.xy) - P;
					float ldist = length(Ldv);
					float3 Ll = Ldv / max(ldist, 1e-3);
					float lwin = saturate(1.0 - ldist / max(floor(lb.z * 255.0 + 0.5) * 64.0, 1.0));
					float cosO = ld.w;
					float lspot = ltype > 1.5 ? smoothstep(cosO, cosO + (1.0 - cosO) * 0.3 + 1e-3, dot(-Ll, normalize(ld.xyz * 2.0 - 1.0))) : 1.0;
					float3 lrad = lc.rgb * (exp2(lc.w * 24.0 - 4.0) / max(ldist * ldist, 16.0) * lwin * lwin * lspot * (ltype > 2.5 ? 1.0 : k));
					spec += min(ghmpb_specGGX(N, V, Ll, lrad, F0s.xxx, rough), 3.0);
				}
			}

			// Capped physical Fresnel environment reflection (ZERO white blob!)
			float3 R = reflect(-V, N);
			float3 envC = wb_probeEnv(P, R, rough);
			float envOcc = saturate(ghmpb_luma(fbS) * 6.0 + 0.05);
			envC *= wb_pt(385.0, 0.0).w > 0.5 ? 1.0 : envOcc;
			envC = max(envC, ghmpb_shIrradiance(R, SC15, SC16, SC17) * k * GHMPB_INV_PI);
			float ho = saturate(1.0 + 1.1 * dot(R, Ng));
			float reflS = clamp((floor(SC12.w) - 256.0 * floor(floor(SC12.w) / 256.0)) / 64.0 * 1.8, 0.0, 1.0);
			float3 Fr = ghmpb_envBRDFApprox(F0s.xxx, rough, NoV) * specW * ho * ho * reflS;

			float crest = smoothstep(.065,.35,dot(N-Ng,V));
            float rim=smoothstep(.008,.22,1.-saturate(dot(N,Ng)));
            float g=film*reflS*(1.-smoothstep(.2,.8,abs(Ng.z)));
            spec+=min(E,.75)*(.20*film*crest*reflS);
            spec+=min(envC,1.35)*g*(.024+.14*rim+.12*crest);
            spec*=1.+.8*g;
            float3 shaded = bloodDiff * (1.0 - Fr) + (spec / (1.0 + 3.8 * spec)) * specW + envC * Fr;
			shaded = lerp(shaded, dot(shaded, float3(.2126,.7152,.0722)), (SC0.z < 0.0 ? 0.11 : 0.0));
		col = lerp(fb, shaded, cov);
		}
		else
		{
			// Alien / typed CRB splats keep their exact recoloured tint + wet-to-dry dielectric sheen
			float3 typedDiff = fb * lerp(1.0, modLin, cov);
			float wetF = (1.0 - dryP) * cov;
			float rough = saturate(lerp(lerp(0.27, 0.165, dens), porosity > 0.1 ? max(dryRough, 0.82) : 0.26, dryP));
			float3 Lf;
			float3 flash = wb_flashlight(P, Lf);
			float Esh = ghmpb_luma(ghmpb_shIrradiance(Nb, SC15, SC16, SC17));
			float k = clamp(ghmpb_luma(E) / max(Esh, 1e-3), 0.0, 5.0);
			float3 spec = min(ghmpb_specGGX(N, V, normalize(SC11.xyz), SC12.rgb * (SC11.w * k), float3(0.032, 0.032, 0.032), rough), 3.0);
			spec += min(ghmpb_specGGX(N, V, Lf, flash, float3(0.032, 0.032, 0.032), saturate(rough + 0.06)), 1.4);
			col = typedDiff + (spec / (1.0 + 3.8 * spec)) * lerp(porosity > 0.1 ? 0.10 : 0.60, 1.0, wetF);
		}
	}

	// Porous wall subtle warm-crimson / oxidized-amber outward capillary soak rim (matte!)
	if (soakAmt > 0.005 && isTyped < 0.5)
	{
		float3 soakTint = lerp(float3(0.55, 0.12, 0.07), float3(0.46, 0.17, 0.08), dryP);
		float3 soaked = fb * lerp(1.0, soakTint * 1.25, saturate(soakAmt * 0.72));
		col = lerp(col, soaked, saturate(soakAmt * (1.0 - cov)));
	}

	return float4(ghmpb_toSRGB(col), 1.0);
}
