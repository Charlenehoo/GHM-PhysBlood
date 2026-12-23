// =====================================================================================
// GHM PhysBlood 2.1.0: Dedicated Per-Pixel Dynamic Fluid Normal Shader (fluidnrm_ps30).
// Runs on active/visible live patches (floor pools AND live wall runs) right before rendering!
// Outputs s.nrm (RGBA16F, 256x256):
//   R, G (nx, ny): tangent-space liquid normal from:
//                  - 3x3 Sobel gradient on smooth hydrostatic height Z(u,v) = bedRel + visH(h,s) + dent.r * dentScale
//                    (smooth 0..0.4 mm outer meniscus + gentle +0.12*log(1+h) dome; zero axial 4-tap creases)
//                  - Smooth concentric ripple height from shallow-water velocity divergence -div(v)
//                    (ZERO chaotic rgFine / rgSwell high-frequency noise!)
//                  - Directional smudge micro-grooves perpendicular to (dent.g, dent.b)
//                  - Underlying Bed.zw displacement tilt & SurfBump / gdx12n micro-normal bleed-through
//   B (meniscus):  TRUE outer-silhouette meniscus (neighbor in 2-texel ring dry < 0.012 mm while h > 0.02 mm)
//                  + raised displaced footprint rim mask ONLY (NEVER fires inside deep leaking pools!)
//   A (rough):     physically calibrated per-pixel roughness (0.035..0.94), or 0.0 on void/blocked (Bed.y <= 0.5)
//
// Samplers (screenspace_general_8tex, 7 tex):
//   s0 = State    (h, s, mx, my)
//   s1 = Aux      (clotVol, -, froth, altVol)
//   s2 = Bed      (bedH_u, mask, nu, nv)
//   s3 = SurfBump (vanilla $bumpmap or gdx12n remastered normal map)
//   s4 = Dent     (dentH, smudgeX, smudgeY, soakWick)
//   s5 = Force    (bedH_cm, curv, pinNoise, texelCm)
//   s6 = MatT     (material table / Cazanu atlas)
// Constants:
//   C0 = (1/res, texelCm, normalDepth, time)
//   C1 = (bu0, bv0, bumpKind, matId)
//   C2 = (dBu_du, dBu_dv, dBv_du, dBv_dv)
//   C3 = (roughSub, fabric, porosity, dryRough)
//   C4 = (isAtlas, poolLook, patchOffU, patchOffV)
// =====================================================================================
#include "ghmpb_common.h"

sampler State    : register(s0);
sampler Aux      : register(s1);
sampler Bed      : register(s2);
sampler SurfBump : register(s3);
sampler Dent     : register(s4);
sampler Force    : register(s5);
sampler MatT     : register(s6);

float4 C0 : register(c0);
float4 C1 : register(c1);
float4 C2 : register(c2);
float4 C3 : register(c3);
float4 C4 : register(c11);
// xy = patch-relative hit UV (can lie on a neighbour), z = crest travel
// in millimetres, w = decayed slope amplitude, zero for inactive slots.
float4 WaveA : register(c12);
float4 WaveB : register(c13);
float4 WaveC : register(c14);

float2 rippleGrad(float2 uv,float4 src,float width,float2 flow,float jitter)
{
    [branch] if (src.w<=0.0) return 0;
    float2 d = (uv-src.xy)*width-flow;
    float r = sqrt(dot(d,d)+5.0);
    float x = r-src.z+jitter;
    // A broad travelling crest and a smaller trailing trough. The field is
    // continuous across tiles. Do not bend normals through an obvious dry gap.
    float band = exp2(-x*x*.0025);
    float tail = x+25.0;
    float ring = sin(x*.148)*band-.25*exp2(-tail*tail*.004);
    float2 mid = lerp(uv,src.xy,.5);
    float2 inner = lerp(uv,src.xy,.78);
    float midH = tex2Dlod(State,float4(saturate(mid),0,0)).x;
    float inH = tex2Dlod(State,float4(saturate(inner),0,0)).x;
    float link = smoothstep(.003,.060,min(midH,inH));
    return (d/r)*(src.w*ring*link);
}

struct PS_INPUT
{
	float4 t0 : TEXCOORD0;
};

float2 velOf(float4 st, float invClot)
{
	float h = max(st.x, 0.0);
	float w = smoothstep(0.02, 0.14, h) * invClot;
	return (h > 0.015 ? st.zw / max(h, 0.08) : float2(0, 0)) * w;
}

float heightAt(float2 uv, float bedC, out float hOut, out float sOut, out float2 momOut)
{
	float4 st = tex2Dlod(State, float4(uv, 0, 0));
	float dnR = tex2Dlod(Dent, float4(uv, 0, 0)).r;
	// Use the very height field that transported this film. Its units are
    // centimetres and .w is zero or negative beyond the patch surface.
    float4 forceN = tex2Dlod(Force, float4(uv, 0, 0));
    float bdX = forceN.w>0.0 ? forceN.x : bedC;
	float h = max(st.x, 0.0);
	float s = max(st.y, 0.0);
	hOut = h;
	sOut = s;
	momOut = st.zw;
	// Local micro-bed height (mm) levels out as pool deepens
	float bedRel = clamp((bdX-bedC)*10.,-.68,.68)*.31*(1.-smoothstep(.06,.68,h));
	// Smooth hydrostatic height: 0..0.44 mm outer meniscus + very subtle level pool dome (never a pointy drip cone!)
	float visH = 0.78 * (1.0 - exp(-h / 0.21)) + 0.27 * log(1.0 + min(h, 6.0)) + 0.14 * (1.0 - exp(-s / 0.16));
	float dentScale = 0.44 * smoothstep(0.03, 0.24, h + s * 0.5);
	return bedRel + visH + dnR * dentScale;
}

float4 main(PS_INPUT i) : COLOR
{
	float2 uv = i.t0.xy;
	float tx = C0.x;
	float texMm = max(C0.y * 10.0, 0.5);
	float ndepth = C0.z;
	float roughSub = saturate(C3.x);
	float fabric = saturate(C3.y);
	float porosity = saturate(C3.z);
	float dryRough = clamp(C3.w, 0.14, 0.96);
	float poolLook = max(C4.y, 0.1);

	float4 bedC = tex2Dlod(Bed, float4(uv, 0, 0));
	if (bedC.y <= 0.35)
	{
		// Void or wall-blocked cell: A = 0.0 signals mask=0 cleanly to surfbase/surfcoat
		return float4(0, 0, 0, 0);
	}

	bedC.x = tex2Dlod(Force,float4(uv,0,0)).x;
    float4 axC = tex2Dlod(Aux, float4(uv, 0, 0));
	float4 dnC = tex2Dlod(Dent, float4(uv, 0, 0));

	float2 lo = 0.5 * tx;
	float2 hi = 1.0 - 0.5 * tx;

	// 3x3 stencil for silky Sobel normal gradient + shallow-water divergence ripples
	float hTL, sTL, hTM, sTM, hTR, sTR;
	float hML, sML, hC,  sC,  hMR, sMR;
	float hBL, sBL, hBM, sBM, hBR, sBR;
	float2 mTL, mTM, mTR, mML, mC, mMR, mBL, mBM, mBR;

	float zTL = heightAt(clamp(uv + float2(-tx, -tx), lo, hi), bedC.x, hTL, sTL, mTL);
	float zTM = heightAt(clamp(uv + float2(  0, -tx), lo, hi), bedC.x, hTM, sTM, mTM);
	float zTR = heightAt(clamp(uv + float2( tx, -tx), lo, hi), bedC.x, hTR, sTR, mTR);
	float zML = heightAt(clamp(uv + float2(-tx,   0), lo, hi), bedC.x, hML, sML, mML);
	float zC  = heightAt(uv,                                   bedC.x, hC,  sC,  mC);
	float zMR = heightAt(clamp(uv + float2( tx,   0), lo, hi), bedC.x, hMR, sMR, mMR);
	float zBL = heightAt(clamp(uv + float2(-tx,  tx), lo, hi), bedC.x, hBL, sBL, mBL);
	float zBM = heightAt(clamp(uv + float2(  0,  tx), lo, hi), bedC.x, hBM, sBM, mBM);
	float zBR = heightAt(clamp(uv + float2( tx,  tx), lo, hi), bedC.x, hBR, sBR, mBR);

	float cf = hC > 1e-4 ? saturate(axC.x / hC) : (sC > 1e-3 ? 1.0 : 0.0);
	float invClot = 1.0 - cf;

	// 4 outer cardinal taps at +-2 texels for:
	//  (a) true 2-texel outer-silhouette meniscus test
	//  (b) smooth concentric velocity-divergence ripple gradient (-div(v))
	float4 stL2 = tex2Dlod(State, float4(clamp(uv + float2(-2.0 * tx, 0), lo, hi), 0, 0));
	float4 stR2 = tex2Dlod(State, float4(clamp(uv + float2( 2.0 * tx, 0), lo, hi), 0, 0));
	float4 stU2 = tex2Dlod(State, float4(clamp(uv + float2(0, -2.0 * tx), lo, hi), 0, 0));
	float4 stD2 = tex2Dlod(State, float4(clamp(uv + float2(0,  2.0 * tx), lo, hi), 0, 0));

	// 1. 3x3 Sobel slope on Z(u,v)
	float gx = (zTR + 2.0 * zMR + zBR) - (zTL + 2.0 * zML + zBL);
	float gy = (zBL + 2.0 * zBM + zBR) - (zTL + 2.0 * zTM + zTR);
	float2 slopeUV = float2(gx, gy) / (8.0 * texMm);

	// 2. Smooth concentric ripple height from velocity divergence -div(v) (ZERO high-freq noise!)
	float2 vC  = velOf(float4(hC,  sC,  mC),  invClot);
	float2 vL  = velOf(float4(hML, sML, mML), invClot);
	float2 vR  = velOf(float4(hMR, sMR, mMR), invClot);
	float2 vU  = velOf(float4(hTM, sTM, mTM), invClot);
	float2 vD  = velOf(float4(hBM, sBM, mBM), invClot);
	float2 vTL = velOf(float4(hTL, sTL, mTL), invClot);
	float2 vTR = velOf(float4(hTR, sTR, mTR), invClot);
	float2 vBL = velOf(float4(hBL, sBL, mBL), invClot);
	float2 vBR = velOf(float4(hBR, sBR, mBR), invClot);
	float2 vL2 = velOf(stL2, invClot);
	float2 vR2 = velOf(stR2, invClot);
	float2 vU2 = velOf(stU2, invClot);
	float2 vD2 = velOf(stD2, invClot);

	float divL = ((vC.x  - vL2.x) + (vBL.y - vTL.y)) * 0.5;
	float divR = ((vR2.x - vC.x)  + (vBR.y - vTR.y)) * 0.5;
	float divU = ((vTR.x - vTL.x) + (vC.y  - vU2.y)) * 0.5;
	float divD = ((vBR.x - vBL.x) + (vD2.y - vC.y))  * 0.5;

	float ripScale = 0.016 * smoothstep(0.03, 0.20, hC) * invClot;
	float rL = clamp(-divL * ripScale, -0.22, 0.22);
	float rR = clamp(-divR * ripScale, -0.22, 0.22);
	float rU = clamp(-divU * ripScale, -0.22, 0.22);
	float rD = clamp(-divD * ripScale, -0.22, 0.22);
	slopeUV += float2(rR - rL, rD - rU) / (2.0 * texMm);

	// 3. True outer-silhouette meniscus + raised footprint-rim mask ONLY (never interior leaking mounds!)
	float minRing1 = min(min(min(hTL, hTM), min(hTR, hML)), min(min(hMR, hBL), min(hBM, hBR)));
	float minRing2 = min(min(max(stL2.x, 0.0), max(stR2.x, 0.0)), min(max(stU2.x, 0.0), max(stD2.x, 0.0)));
	float minRingH = min(minRing1, minRing2);
	float outerMeniscus = smoothstep(0.018, 0.065, hC) * (1.0 - smoothstep(0.004, 0.014, minRingH));
	float footRim = saturate(dnC.r * 2.5) * smoothstep(0.04, 0.20, hC);
	float meniscus = saturate(max(outerMeniscus, footRim));

	// Scale slope gently by normalDepth (stronger at true meniscus & footprint dents, calm in flat pool interior)
	float dentActive = saturate(abs(dnC.r) * 2.2);
	// A still pool levels out. Its shallow fringe follows the substrate.
    float full = smoothstep(.055,.48,hC);
    float edge = saturate(max(meniscus,1.0-full));
    float interiorCalm = lerp(.14,.81,max(edge,dentActive));
    float relief = clamp(ndepth/1.6,0.0,2.0);
    slopeUV *= relief*interiorCalm;
    float2 flow = vC*texMm;
    float surge = smoothstep(5,88,length(flow))*invClot;
    [branch] if (hC>.012 && WaveA.w+WaveB.w+WaveC.w>0.0)
    {
        float2 offset = clamp(flow*.019,-3.0,3.0)*invClot;
        float jitter = 0.0;
        float2 wave = rippleGrad(uv,WaveA,texMm/tx,offset,jitter)
                    + rippleGrad(uv,WaveB,texMm/tx,offset,jitter)
                    + rippleGrad(uv,WaveC,texMm/tx,offset,jitter);
        // Soft saturation preserves differences at high relief and ripple settings.
        float2 tilt = wave * relief;
        tilt *= rsqrt(1.0+13.0*dot(tilt,tilt));
        slopeUV += tilt * invClot*invClot*smoothstep(.012,.22,hC)*0.98;
    }
    float slLen = length(slopeUV);
	float maxSl = lerp(0.84, 0.60, roughSub * roughSub);
	if (slLen > maxSl) slopeUV *= maxSl / slLen;

	// Tangent-space normal from liquid slope: (-dZ/du, -dZ/dv) / sqrt(1 + |slope|^2)
	float2 nXY = -slopeUV * rsqrt(1.0 + dot(slopeUV, slopeUV));

	// 4. Directional smudge micro-grooves when feet slide/pivot or ragdolls drag across blood
	float2 sm = dnC.gb;
	float smLen = length(sm);
	[branch] if (smLen > 0.05 && (hC + sC) > 0.015)
	{
		float2 smDir = sm / smLen;
		float2 smPerp = float2(-smDir.y, smDir.x);
		float2 gp = (uv + C4.zw) / tx;
		float across = dot(gp, smPerp);
		float along = dot(gp, smDir);
		float phase = across * 2.0 + ghmpb_vnoise(float2(across * 0.42, along * 0.06)) * 4.2;
		float groove = cos(phase) * 0.16 * saturate(smLen) * smoothstep(0.02, 0.22, hC + sC);
		nXY += smPerp * groove;
	}

	// 5. Underlying Bed.zw displacement tilt & SurfBump / gdx12n substrate micro-normal bleed-through
	float2 subN = bedC.zw;
	float bk = C1.z;
	[branch] if (bk > 0.5)
	{
		float2 buv = C1.xy + float2(dot(C2.xy, uv), dot(C2.zw, uv));
		float3 nm = tex2Dlod(SurfBump, float4(buv, 0, 0)).xyz;
		float3 nt = normalize(bk > 1.5
			? nm.x * float3(0.81650, 0.0, 0.57735) + nm.y * float3(-0.40825, 0.70711, 0.57735) + nm.z * float3(-0.40825, -0.70711, 0.57735)
			: nm * 2.0 - 1.0);
		float sdet = (C2.x * C2.w - C2.y * C2.z) < 0.0 ? -1.0 : 1.0;
		float2 c1v = float2(C2.w, -C2.z) * sdet;
		float2 c2v = float2(-C2.y, C2.x) * sdet;
		float2 bTilt = nt.x * c1v / max(length(c1v), 1e-6) + nt.y * c2v / max(length(c2v), 1e-6);
		subN += bTilt * 0.85;
	}

	// Substrate relief depth (mm) from MatT row 3 .y
	float matId = C1.w;
	float2 matUV = float2((matId * 2.0 + 1.0) / 64.0,   (3.0 * 2.0 + 1.0) / 16.0);
	float rd = max(tex2Dlod(MatT, float4(matUV, 0, 0)).y, 0.02);

	// Thin films, compressed footprint hollows, and soaking rims inherit substrate micro-normals;
	// thick fresh pools level out smooth!
	float hEff = max(hC + min(dnC.r, 0.0) * 0.65, 0.0);
	float levelFill = smoothstep(0.12 * rd, rd, hEff + 0.25 * sC) * (1.0 - fabric * 0.55 * (1.0 - smoothstep(0.1, 0.5, hEff)));
	nXY += subN * (1.0 - max(levelFill,full));

	float nLen = length(nXY);
	if (nLen > 0.92) nXY *= 0.92 / nLen;

	// 6. Physically calibrated per-pixel roughness (0.035..0.94)
	float wet = smoothstep(0.003, 0.03, hC * poolLook);
	float rLiquid = lerp(0.32, .080+.081*cf+.066*edge+.038*surge, saturate(poolLook));
	float rWet = lerp(max(roughSub, 0.12), rLiquid, smoothstep(0.02, 0.22, hC * poolLook));
	// Slightly disturbed roughness inside fresh footprints & directional smudges
	rWet += (saturate(-dnC.r) * 0.08 + saturate(smLen) * 0.085) * (1.0 - 0.5 * cf);
	// Coagulating gel transitions smoothly (0.18..0.45)
	rWet = lerp(rWet, lerp(0.18, 0.44, porosity), smoothstep(0.35, 0.95, cf) * saturate(hC / 0.05));
	// Drying crust roughness: porous surfaces go matte (0.80..0.94), non-porous go satin-glossy (0.18..0.30)!
	float dryC = 1.0 - exp(-sC * 6.0);
	float rDryTarget = porosity > 0.1 ? max(dryRough, 0.80) : clamp(dryRough, 0.18, 0.30);
	float rDry = lerp(roughSub, lerp(porosity > 0.1 ? 0.78 : 0.48, rDryTarget, smoothstep(0.08, 0.60, sC)), dryC);
	float roughOut = lerp(rDry, rWet, wet);
	roughOut = lerp(roughOut, 0.78, fabric * saturate(1.0 - hC / 0.4));
	// Porous outward soaking halo outside liquid core is matte
	if (porosity > 0.1 && dnC.a > 0.01 && wet < 0.15)
	{
		roughOut = max(roughOut, lerp(0.84, 0.94, porosity));
	}
	roughOut = clamp(roughOut, 0.035, 0.94);

	return float4(nXY.x, nXY.y, meniscus, roughOut);
}
