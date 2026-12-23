// GHM PhysBlood: static field of a world surface patch for the height-field solver (sim_ps30, c13.x = 1).
// The patch is a square on the hit plane; the bed map (s0) holds the real surface under it at 0.31 u:
// x = height along the patch normal (u), y = surface present (1) / blocked by a wall standing on the plane
// (0.35) / open void (0), zw = its normal along the patch U, V axes.
// Real floors and walls are never flat: a gentle, world-continuous micro relief (a few mm over tens of cm,
// ghmpb_floor_unevenness) is added to the bed, so pools drift into shallow dips and grow irregular lobes.
//   t0 = patch uv, t1 = world position on the plane, t2 = plane normal
//   c0 = (channel flags, map dimensions and roughness, gravity z, micro relief scale)   c1 = (1 / bed resolution, texel size cm, surface texture
//   coordinate at the patch's corner u, v)   c2 = (global texel offset of the patch x, y, patch resolution, the surface's
//   normal map: kind (0 none, 1 normal map, 2 ssbump) + 0.99 * strength)   c3 = d (surface texture coordinate) / d (patch
//   uv): (du/du, du/dv, dv/du, dv/dv)   s1 = the surface's normal map (1.21.0)
//   s2 = base texture on compatible mapped floors
// out = (bed height cm, curvature: + concave (joint bottoms, inside corners) / - convex (edges, ridges),
//        surface pin noise (the contact-line pinning multiplier of the texel, see pinNoise in ghmpb_sim_main.h - baked
//        here once instead of being evaluated for 9 texels every step), texel size cm)
//       open void: 0     blocked (a wall's foot): (0, 0, 0, -1)
#ifndef GHMPB_ARMA_BED
#define GHMPB_ARMA_BED 1
#endif
#include "ghmpb_common.h"
sampler Bed : register(s0);
sampler SurfBump : register(s1);
sampler BaseMap : register(s2);
float4 C0 : register(c0);
float4 C1 : register(c1);
float4 C2 : register(c2);
float4 C3 : register(c3);
#if GHMPB_ARMA_BED
// Dimensions are the base-2 exponents, x + 16 y. A negative flag marks a remaster normal.
// Packed in C0 because the four sampler material exposes only C0..3.
// (Arma pools v15) gradient noise with no axis to it (gpb_pool.cpp gnoise): value noise on a lattice gives pools square lobes
float ghmpb_gn(float2 x, float sd)
{
	float2 i = floor(x), f = frac(x);
	float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float4 a = 6.2831853 * float4(ghmpb_hash12(i + sd), ghmpb_hash12(i + float2(1.0 + sd, sd)),
	                              ghmpb_hash12(i + float2(sd, 1.0 + sd)), ghmpb_hash12(i + (1.0 + sd)));
	float4 sn, cs;
	sincos(a, sn, cs);
	float va = cs.x * f.x + sn.x * f.y, vb = cs.y * (f.x - 1.0) + sn.y * f.y;
	float vc = cs.z * f.x + sn.z * (f.y - 1.0), vd = cs.w * (f.x - 1.0) + sn.w * (f.y - 1.0);
	return lerp(lerp(va, vb, u.x), lerp(vc, vd, u.x), u.y);
}
// two octaves, the second turned 72 degrees and 2.13 x finer (gpb_pool.cpp fbmIso): about -0.6..0.6, spread 0.16, x in metres
float ghmpb_fbmIso(float2 x, float lam, float sd, float gain)
{
	float2 r2 = float2(0.30902 * x.x - 0.95106 * x.y, 0.95106 * x.x + 0.30902 * x.y) * (2.13 / lam);
	return (ghmpb_gn(x / lam, sd) + gain * ghmpb_gn(r2, sd + 7.31)) / (1.0 + gain);
}
#endif
// value noise of (x) rotated by a, at scale sc, offset o (the constants fold at compile time)
float ghmpb_vr(float2 x, float sc, float a, float o)
{
	float c = cos(a), s = sin(a);
	return ghmpb_vnoise(float2(c * x.x - s * x.y, s * x.x + c * x.y) / sc + float2(o, o * 1.7));
}
struct PS_INPUT { float4 t0 : TEXCOORD0; float4 t1 : TEXCOORD1; float4 t2 : TEXCOORD2; };
// Signed slope difference across a seam, in texture axes. The texture basis
// already follows rotated / mirrored faces. Flat maps and uniform tilt cancel.
// The DX remaster normal uses the opposite green axis to increasing texture v.
float2 bedNormal(float2 uv, float kind) {
    float3 c = tex2Dlod(SurfBump, float4(uv, 0, 0)).rgb;
    float3 n = (kind > 1.5) ? float3(.81650*c.x-.40825*(c.y+c.z),
        .70711*(c.y-c.z), .57735*(c.x+c.y+c.z)) : c*2-1;
    return n.xy / max(n.z, .45);
}
float2 bedDelta(float2 uv, float2 r, float k) {
    float2 u = float2(r.x,0), v = float2(0,r.y);
    return float2(bedNormal(uv+u,k).x-bedNormal(uv-u,k).x,
                  bedNormal(uv-v,k).y-bedNormal(uv+v,k).y);
}

// Compare both banks with the centre line over a short span. A colour
// edge or an isolated dark grain has no second bank. Sample in BSP texture
// coordinates so the actual bound floor and a rotated patch stay aligned.
float baseY(float2 uv, float lod) {
    return dot(tex2Dlod(BaseMap, float4(uv,0,lod)).rgb, float3(.28,.58,.14));
}
float channelAxis(float2 p, float2 x, float2 y, float c, float lod) {
    float a=baseY(p-y,lod), b=baseY(p+y,lod);
    // Integrate a longer line so mottled high points do not split one joint.
    float p1=baseY(p-y*1.65,lod),p2=baseY(p+y*1.65,lod);
    float m=(a+b+2*c+.5*(p1+p2))*.2;
    float l=(baseY(p-x-y,lod)+2*baseY(p-x,lod)+baseY(p-x+y,lod))*.25;
    float r=(baseY(p+x-y,lod)+2*baseY(p+x,lod)+baseY(p+x+y,lod))*.25;
    float bank=min(l,r);
    float contrast=(bank-m)/max(.125,bank);
    float along=(bank-max(a,b))/max(.125,bank);
    return smoothstep(.057,.215,contrast)*smoothstep(-.18,.052,along);
}
// Compare samples along the center of a seam with both banks in four
// orientations. A single painted edge lacks a second bank. Pale mortar
// has opposite polarity, enabled only for stone, brick and tile.
float band(float2 p, float2 x, float2 y, float c, float masonry) {
    float a=baseY(p-y,1), b=baseY(p+y,1);
    float m=(a+b+2*c)*.25;
    float l=baseY(p-x,1), r=baseY(p+x,1);
    float dark=(min(l,r)-m)/max(.14,min(l,r));
    float light=(m-max(l,r))/max(.17,m);
    float flat=abs(a-b)+.62*abs(a+b-2.*c);
    float cont=1.-smoothstep(.093,.31,flat);
    return max(smoothstep(.15,.43,dark),masonry*smoothstep(.098,.325,light))*cont;
}
// Fine cracks have to be resolved before mip filtering erases the
// center sample. Compare opposed banks, then require a dark continuation
// along the tangent. This rejects isolated aggregate and one-sided steps.
float hairline(float c, float2 banks, float2 taps) {
    float rim=min(banks.x,banks.y);
    float mid=.5*c+.25*(taps.x+taps.y);
    float along=.45*max(taps.x,taps.y)+.55*min(taps.x,taps.y);
    float inv=1./max(.105,rim);
    return smoothstep(.081,.283,(rim-mid)*inv)*smoothstep(.028,.192,(rim-along)*inv);
}
// At a bend, the crack can leave the sampling ring one sector either
// side of its incoming bearing. Require support on BOTH sides of the
// center and contrast across both banks. No additional texture taps.
float bendCut(float c, float2 banks, float2 along, float2 flank0, float2 flank1) {
    float2 tips = min(along, min(flank0,flank1));
    float edge = min(banks.x,banks.y);
    float farTip = max(tips.x,tips.y);
    float nearTip = min(tips.x,tips.y);
    float scale = 1.0/max(.09, edge);
    float support = smoothstep(.026,.139,(edge - farTip)*scale);
    float dark = smoothstep(.083,.24, (edge - (.58*c+.28*farTip+.14*nearTip))*scale);
    return support * dark;
}
float4 main(PS_INPUT i) : COLOR
{
	float3 N0 = normalize(i.t2.xyz);
	float2 uv = i.t0.xy;
	// the mask is read at the bed texel's centre (the bilinear blend of surface and void would fake a thin wall
	// along every ledge); inside the surface the height stays smoothly interpolated
	float2 tc = (floor(uv / C1.x) + 0.5) * C1.x;
	float4 bp = tex2Dlod(Bed, float4(tc, 0, 0));
	float4 bb = tex2Dlod(Bed, float4(uv, 0, 0));
	float4 bed = (bb.y > 0.999) ? bb : bp;
	// in-plane coordinates from the patch axes (shared by all patches of a plane -> continuous across borders)
	float3 Tn = normalize(ddx(i.t1.xyz) + 1e-7), Bn = normalize(ddy(i.t1.xyz) + 1e-7);
	float2 q = float2(dot(i.t1.xyz, Tn), dot(i.t1.xyz, Bn));
	float micro = 0.22 * C0.w * (0.6 * ghmpb_vnoise(q / 34.0) + 0.3 * ghmpb_vnoise(q / 13.0 + 7.3) + 0.1 * ghmpb_vnoise(q / 5.0 + 3.1));
	// (1.26.1-pools) floors: a pool on a real floor (worn concrete, old boards, a tiled floor that has settled) does not
	// spread as a round disc - it is a small lake on the floor's topography: it fills the shallow dips first and pushes
	// out lobes and bays along them, runs a short tongue down a worn groove and leaves dry islands where the floor is a
	// hair higher (the pools of TLOU2's floors). Domain-warped dips at three scales (~25, 10, 5 cm), a few constant-width
	// worn grooves (a gated contour of a second noise: |n - 0.5| / |grad n| is the distance to the contour) and shallow
	// pits, a few mm in all, scaled by ghmpb_floor_unevenness. Walls and slopes keep the gentle relief above.
	float2 qw = q + 8.0 * float2(ghmpb_vr(q, 9.0, 0.3, 3.7), ghmpb_vr(q, 9.0, 1.1, 8.1)) - 4.0;
	float rl = 0.55 * ghmpb_vr(qw, 14.0, 0.5, 13.1) + 0.35 * ghmpb_vr(qw, 5.5, 1.3, 26.2) + 0.10 * ghmpb_vr(qw, 2.4, 2.1, 39.3);
	float n1 = ghmpb_vr(qw, 6.0, 0.8, 11.0);
	float2 gn = float2(ddx(n1) / max(length(ddx(i.t1.xyz)), 1e-4), ddy(n1) / max(length(ddy(i.t1.xyz)), 1e-4));
	float groove = (1.0 - smoothstep(0.36, 0.9, abs(n1 - 0.5) / max(length(gn), 0.02))) * smoothstep(0.42, 0.48, ghmpb_vr(q, 14.0, 2.4, 9.0));
#if GHMPB_ARMA_BED
	// (Arma pools) no worn grooves and pits: the grooves are contours of a noise, so they close into rings and loops a few cm
	// across - blood gathered in them and, clotted, they showed as dark rings round a dry spot (GHM PhysBlood for Arma 3 takes
	// its floors as they are: no made-up grooves). The broad dips stay, so pools still push out lobes along them
	float relief = C0.w * 0.3 * (rl - 0.5);
#else
	float relief = C0.w * (0.3 * (rl - 0.5) - 0.12 * groove - 0.05 * smoothstep(0.66, 0.84, ghmpb_vr(q, 2.8, 0.7, 51.0)));
#endif
	// (1.26.9c) floors are never quite level, and not the same everywhere: a world-continuous large-scale fall, as long,
	// shallow troughs (~2 m long, ~0.5 m across, up to ~5 mm deep) stretched along a direction that turns slowly over the
	// map, and only in some areas (elsewhere the floor is level). A pool that has enough blood creeps along its trough and
	// stretches into a long tongue that runs one way, splits round the high spots of the micro relief above and joins again
	// below them; a small pool or one on a level stretch stays a round lake on the micro relief - it does not depend on the
	// flow at all (the flow only wins where the volume, the fall and the surface's pinning let it)
	float ang = 3.14159 * ghmpb_vnoise(q / 260.0 + 5.7);
	float2 ad = float2(cos(ang), sin(ang));
	float2 qa = float2(dot(q, ad) / 105.0, dot(q, float2(-ad.y, ad.x)) / 28.0);
	float trough = 0.7 * ghmpb_vnoise(qa + 2.1) + 0.3 * ghmpb_vnoise(qa * 2.3 + 9.4);
	float fallAmt = smoothstep(0.32, 0.78, ghmpb_vnoise(q / 170.0 + 21.3));
	relief += C0.w * 0.55 * fallAmt * (trough - 0.5);
	// (1.26.9c) a stream that runs along a trough does not stay one sheet: small raised spots stretched along the fall (a
	// worn floor's high grain, a slightly proud tile edge, ~10 cm long, ~3 cm across, ~2-3 mm high) stand in its way, so
	// the stream splits round them and joins again behind them (braiding), and a thin tongue picks one side
	float isl = smoothstep(0.66, 0.80, ghmpb_vnoise(qa * float2(5.0, 3.2) + 4.2)) * (1.0 - smoothstep(0.45, 0.65, trough));
	relief += C0.w * 0.16 * fallAmt * isl;
	// curvature of the real surface one bed texel around (u): joints, grooves and inside corners are concave
	float e = C1.x;
	float bl = tex2Dlod(Bed, float4(uv - float2(e, 0), 0, 0)).x;
	float br = tex2Dlod(Bed, float4(uv + float2(e, 0), 0, 0)).x;
	float bu = tex2Dlod(Bed, float4(uv - float2(0, e), 0, 0)).x;
	float bd = tex2Dlod(Bed, float4(uv + float2(0, e), 0, 0)).x;
	float lap = (bl + br + bu + bd) * 0.25 - bed.x;
	float curv = clamp(lap / 0.2, -1.0, 1.0);
	// the foot of a wall is an inside corner too: the meniscus wicks blood along it
	float4 mk = float4(tex2Dlod(Bed, float4(tc - float2(e, 0), 0, 0)).y, tex2Dlod(Bed, float4(tc + float2(e, 0), 0, 0)).y,
	                   tex2Dlod(Bed, float4(tc - float2(0, e), 0, 0)).y, tex2Dlod(Bed, float4(tc + float2(0, e), 0, 0)).y);
	float4 wallN = step(0.2, mk) * step(mk, 0.5);
	if (dot(wallN, 1.0) > 0.5) curv = max(curv, 0.5);
	// (1.21.0) the surface's normal map: its grooves (grout, cracks, the joints between planks and bricks) are concave -
	// thin blood creeps along them and they hold it - and rough, strongly modelled relief pins the edge of the blood. The
	// height field's curvature is the divergence of its slope, -(n.xy / n.z), taken in the patch's texel axes: the normal
	// map's +u / +v axes are carried into patch uv through the inverse of d (texture coordinate) / d (patch uv)
	float bk = floor(C2.w + 1e-3);
	float bStr = (C2.w - bk) / 0.99;
	float2 buv = C1.zw + float2(dot(C3.xy, uv), dot(C3.zw, uv));
	float3 nm = tex2D(SurfBump, buv).xyz;
	float3 nt = normalize(bk > 1.5
		? nm.x * float3(0.81650, 0.0, 0.57735) + nm.y * float3(-0.40825, 0.70711, 0.57735) + nm.z * float3(-0.40825, -0.70711, 0.57735)
		: nm * 2.0 - 1.0);
	float sdet = (C3.x * C3.w - C3.y * C3.z) < 0.0 ? -1.0 : 1.0;
	float2 c1v = float2(C3.w, -C3.z) * sdet, c2v = float2(-C3.y, C3.x) * sdet;
	float2 tilt = nt.x * c1v / max(length(c1v), 1e-6) + nt.y * c2v / max(length(c2v), 1e-6);
    float trench=0, crest=0, channel=0;
    float flags=C0.x<0 ? -C0.x-1 : C0.x;
    float family=floor(flags/8.);
    flags-=family*8.;
    float wood=1.-step(.5,abs(family-1.));
    float masonry=1.-step(.5,abs(family-2.));
    float loose=1.-step(.5,abs(family-3.));
    float hard=step(3.5,family);
    float haveBase=step(3.5,flags);
    float wick=max(0,flags-4*haveBase);
    float2 cellUV=float2(length(C3.xy),length(C3.zw))/max(C2.z,1);
    float2 span=cellUV*clamp(1.52/max(.001,C1.y),1.35,12.0);
    [branch] if(haveBase>.5 && wick>0 && loose<.5) {
        float2 ex=float2(span.x,0), ey=float2(0,span.y);
        float lod=1;
        float m=baseY(buv,lod);
        float x=channelAxis(buv,ex,ey*.76,m,lod);
        float y=channelAxis(buv,ey,ex*.76,m,lod);
        // A four-way intersection has darker neighbours on both axes.
        float diag=.25*(baseY(buv+ex+ey,lod)+baseY(buv-ex-ey,lod)
                       +baseY(buv+ex-ey,lod)+baseY(buv-ex+ey,lod));
        float core=smoothstep(.165,.348,(diag-m)/max(.14,diag));
        float plus=.25*(baseY(buv+ex,lod)+baseY(buv-ex,lod)
                       +baseY(buv+ey,lod)+baseY(buv-ey,lod));
        float crossing=smoothstep(.04,.21,(diag-plus)/max(.14,diag));
        channel=max(max(x,y),core*(.18+.82*crossing));
        // Broad joints and diagonal stones are missed by a single
        // narrow UV cross. Evaluate them only once when baking a patch.
        float2 X=ex*(2.18-.59*wood+.31*masonry);
        float2 Y=ey*(2.18-.59*wood+.31*masonry);
        float2 A=.707107*(X+Y), B=.707107*(X-Y);
        float wide=max(band(buv,X,Y*.50,m,masonry),band(buv,Y,X*.50,m,masonry));
        float oblique=max(band(buv,A,B*.50,m,masonry),band(buv,B,A*.50,m,masonry));
        channel=max(channel,(1.-hard)*max(wide*.82,oblique*(.29+.52*masonry)));
        [branch] if(family<.5 || hard>.5) {
            float hi=baseY(buv,0);
            float2 u=ex*.85,v=ey*.85;
            float2 d1=.707107*(u+v),d2=.707107*(u-v);
            float2 a=float2(baseY(buv+u,0),baseY(buv-u,0));
            float2 b=float2(baseY(buv+v,0),baseY(buv-v,0));
            float2 d=float2(baseY(buv+d1,0),baseY(buv-d1,0));
            float2 e=float2(baseY(buv+d2,0),baseY(buv-d2,0));
            float along=max(hairline(hi,a,b),hairline(hi,b,a));
            float diagV=max(hairline(hi,d,e),hairline(hi,e,d));
            float cut=max(along,diagV)*smoothstep(.023,.16,(dot(a+b+d+e,float2(.125,.125))-hi)/max(.135,hi));
            channel=max(channel,cut*.78);
            [branch] if(family<.5) {
                // a,b are the horizontal and vertical pairs. d points
                // down-right, e up-right. Reverse order when facing up.
                float ax=max(bendCut(hi,b,a,d,e),bendCut(hi,a,b,d,e.yx));
                float dg=max(bendCut(hi,e,d,a,b),bendCut(hi,d,e,a,b.yx));
                float ring=dot(a+b+d+e,float2(.125,.125));
                // Weight the low frequency signal so that individual
                // grains in rough diffuse maps don't form connected pores.
                float ridge=smoothstep(.042,.195,(ring-hi)/max(.13,ring));
                float course=smoothstep(.025,.150,(diag-m)/max(.13,diag));
                float evidence=max(ax,dg)*ridge*(.28+.72*course);
                channel=max(channel,evidence*(bk<.5 ? .96 : .69));
            }
        }
        // Mortar between large, irregular pavers can be wider than a
        // narrow cut. Look for sustained contrast with both adjacent
        // stones, including joints curving around the corner of a block.
        [branch] if(masonry>.5 && bk<.5) {
            float2 u=X*1.53,v=Y*1.53;
            float2 diag1=.707107*(u+v),diag2=.707107*(u-v);
            float pu=baseY(buv+u,1),mu=baseY(buv-u,1);
            float pv=baseY(buv+v,1),mv=baseY(buv-v,1);
            float pd=baseY(buv+diag1,1),md=baseY(buv-diag1,1);
            float pe=baseY(buv+diag2,1),me=baseY(buv-diag2,1);
            float bank=min(min(max(pu,mu),max(pv,mv)),min(max(pd,md),max(pe,me)));
            float mean=(pu+mu+pv+mv+pd+md+pe+me)*.125;
            float ridge=(m-bank)/max(.18,m);
            float pale=smoothstep(.103,.299,ridge)*smoothstep(.047,.154,(m-mean)/max(.16,m));
            channel=max(channel,pale);
        }
    }
    [branch] if (bk > .5) {
        // This runs once when a patch is baked, never inside the flux loop.
        // Span at least one map texel and one simulation cell. Wider pair
        // rejects isolated grains. Use the normal texture's own dimensions.
        float2 uvCell = float2(length(C3.xy), length(C3.zw)) / max(C2.z, 1.0);
        float dims=floor(C0.y);
        float2 dr=max(exp2(-float2(dims-16*floor(dims/16),floor(dims/16))),uvCell);
        float2 a = bedDelta(buv, dr * 1.05, bk);
        float2 b = bedDelta(buv, dr * 2.25, bk);
        // Cross-filter the two shoulders along each seam to bridge tiny
        // breaks in the normal signal. These four taps serve both axes.
        float2 r = dr * 1.65;
        float2 x = float2(r.x,-r.y);
        float2 pp = bedNormal(buv+r,bk), mm = bedNormal(buv-r,bk);
        float2 pm = bedNormal(buv+x,bk), mp = bedNormal(buv-x,bk);
        float2 along = .5 * float2(pp.x+pm.x-mm.x-mp.x, mm.y+pm.y-pp.y-mp.y);
        float2 slope = .32*a + .28*b + .40*along;
        float gain = C0.x < 0 ? 11.0 : 3.2;
        float2 response = clamp(slope * gain, -1.0, 1.0);
        float coherence = saturate(1.0 - length(a - b) * (.36 * gain));
        float depth = (.74 + .26 * coherence) * sqrt(saturate(bStr));
        trench = smoothstep(.09,.65,max(response.x,response.y)) * depth;
        crest = smoothstep(.20,.90,max(-response.x,-response.y)) * (depth-trench);
        // A remastered normal can describe a different pattern from the
        // live diffuse. Suppress unsupported speckle without losing real relief.
        // Evenly painted boards can have strong physical seams.
        float support=.165+.33*wood+.14*masonry;
        float supported=lerp(1,lerp(support,1.,channel),haveBase);
        trench *= supported;
        crest *= supported;
        channel=max(channel,trench);
        curv = clamp(curv + .94 * trench - .43 * crest, -1, 1);
    }
	// static per-texel surface heterogeneity (dust, micro roughness, porosity) in global texel coordinates (continuous
	// across patch borders): broad lobes (~10 texels) with a little fine grain -> irregular but rounded outlines
	float2 p = floor(uv * C2.z) + 0.5 + C2.xy;
	float n = 0.65 * ghmpb_vnoise(p * 0.09) + 0.25 * ghmpb_vnoise(p * 0.27 + 17.0) + 0.1 * ghmpb_vnoise(p * 0.8 + 41.0);
	float pin = lerp(0.6, 1.75, n * n * (3.0 - 2.0 * n));
	// (1.26.1-pools) floors: broad lobes only, no fine grain - the outline follows the relief above in clean, rounded
	// curves (world-space, ~5 and ~2 cm: the same at every quality)
	float nf = 0.75 * ghmpb_vnoise(q * 0.384) + 0.25 * ghmpb_vnoise(q * 0.96 + 17.0);
	float3 gw = float3(0,0,C0.z);
	float2 gt = float2(dot(gw, Tn), dot(gw, Bn));
	float sl = length(gt) / max(length(gw), 1e-3);
	float flo = 1.0 - smoothstep(0.12, 0.35, sl);
	pin = lerp(pin, 0.75 + 0.6 * nf * nf * (3.0 - 2.0 * nf), flo);
#if GHMPB_ARMA_BED
	// (PhysBlood 2.0 Arma-NextGen) Organic Arma 3 ground micro-relief & lognormal pinning lobes without artificial ridged tendril valleys:
	//   bed: isotropic micro relief (lambda 0.20 m) + broad floor swell (lambda 1.10 m) + normal-map micro-cavities so pools settle into lush natural lobes & surface seams
	//   pin: lognormal lobes (5 - 20 cm), anisotropic slope lanes (> 2 deg for natural downhill fingering), and soft micro-pins
	// Steep walls keep the GMod relief and pinning (runs take over there)
	float rough = saturate(frac(C0.y)/.99);
	float2 m = q * 0.01905;
	float nRel = ghmpb_fbmIso(m, 0.20, 1.0, 0.5), nSw = ghmpb_fbmIso(m, 1.10, 2.0, 0.5);
	// Millimetre-scale cap. Deep water can freely overtop the shoulders.

	float bedA = (nRel * 2.0 * (0.0014 + 0.0032 * rough) + nSw * 2.0 * (0.0024 + 0.0036 * rough)) / 0.01905;
	float an = saturate((sl - 0.02) / 0.08);
	float zp = ghmpb_fbmIso(m, 0.20, 4.0, 0.55) / 0.19;
	[branch] if (an > 0.0)
	{
		float2 dd = gt / max(length(gt), 1e-4);
		float2 la = float2(dot(m, float2(-dd.y, dd.x)), dot(m, dd) * (1.0 - 0.85 * an));
		zp = lerp(zp, ghmpb_fbmIso(la, 0.14, 5.0, 0.5) / 0.19 * 1.25, an);
	}
	float pinF = exp((0.38 + 0.48 * an) * zp - 0.05);
	float2 gq = floor(m / 0.07);
	float best = 0.0, chance = 0.10 + 0.22 * rough;
	[unroll] for (int k = 0; k < 9; k++)
	{
		float2 c = gq + float2(fmod(k, 3) - 1.0, floor(k / 3.0) - 1.0);
		float2 dc = m - (c + float2(ghmpb_hash12(c + 83.1), ghmpb_hash12(c + 12.9))) * 0.07;
		float rr = 0.012 + 0.016 * ghmpb_hash12(c + 57.3);
		float g = exp(-dot(dc, dc) / (rr * rr));
		best = max(best, ghmpb_hash12(c + 41.7) < chance ? g : 0.0);
	}
	// Correlate shallow channels and contact-line resistance. Leave walls alone.
    // These terms enter the existing conservative flux step, never the film mass.
    float2 warp = float2(ghmpb_gn(m * 8.0,13.7),ghmpb_gn(m * 8.0,29.3));
    float lobe = ghmpb_fbmIso(m + .029 * warp, .076, 18.5, .31);
    float tongue = clamp(lobe * 3.8, -1.0, 1.0);
    float floorBlend = flo * (.62 + .38 * rough);
    bedA += floorBlend * tongue * (.00065 / .01905);
    // Keep procedural slab noise below the depth of real masonry seams.
    bedA *= 1.-saturate(wick)*haveBase*(.48*masonry+.28*wood+.23*hard+.21*(1.-step(.5,family)));
    pinF *= (1.0 + 0.48 * best) * (1.0 + .35 * tongue * floorBlend);
	pinF = clamp(pinF, 0.35, 2.55);
	float wA = 1.0 - smoothstep(0.6, 0.85, sl);
	pin = lerp(pin, pinF * pinF, wA);
	// Do not amplify measured grooves with the procedural unevenness slider.
    float seamBed = .035 * crest - .115 * trench;
    micro = lerp(micro, bedA * C0.w * (1.0 - .42*trench) + seamBed, wA);
	if (bk > 0.5) {
        pin *= (1.0 + .62 * bStr * saturate(length(tilt)*2.2)) *
               lerp(1, 1.0 - .70*trench + .27*crest, wA);
    }
    // Keep fine noise on the slab. Cap its height in a narrow joint,
    // where it otherwise forms a series of barriers to a thin advancing film.
    // Textile pile, snow and loose soil do not contain continuous
    // grout. Leave absorption and the original height variation active.
    // Vertical patches have their own residual films. Leave the floor code
    // and its packed curvature range untouched.
    float mortar=(1.-wA)*saturate(channel*wick)*(1.-loose);
    pin=lerp(pin,.16,mortar);
    micro-=.075*mortar;
    curv=max(curv,lerp(curv,.84,mortar));
    channel = saturate(channel*wick*(1.+.22*wood)*(1.-loose)*(1.-.34*hard))*wA;
    // Reduce breaks in low-contrast cuts on color-only concrete.
    float fissure=(family<.5 && haveBase>.5 && bk<.5) ? 1. : 0.;
    float wickLane=smoothstep(.13-.052*fissure,.41-.137*fissure,channel);
    float seamDepth=.244-.072*wood-.073*hard+.014*masonry;
    float floorNoise=bedA * min(C0.w,1.15);
    micro=lerp(micro, clamp(.028*floorNoise,-.012,.012)-seamDepth-.006*channel, wickLane);
    pin=lerp(pin, .028, wickLane);
    // Values >1 encode connected small channels for the floor path.
    if (channel>.09) curv=1+saturate(channel*(1.+.44*fissure));
#else
	// (1.26.9c) floors do not hold blood the same everywhere (contact-angle hysteresis: a pool only creeps once its weight
	// along the fall beats the surface's grip on its edge, so a small pool never moves and a big one may): world-continuous
	// areas (~1-2 m) of dusty, porous or rough floor grip the edge up to 1.7 x harder - pools there stay round where they
	// landed, whatever the fall - and smooth, worn areas grip it a little less. Along a trough's bottom the floor is worn
	// smoother (the edge runs on along it) and on its shoulders a little rougher (the stream stays narrow)
	float grip = ghmpb_vnoise(q / 120.0 + 33.3);
	float gripMul = lerp(0.85, 1.7, smoothstep(0.45, 0.85, grip));
	float chan = fallAmt * (0.5 - trough);
	pin = lerp(pin, pin * gripMul * clamp(1.0 - 0.9 * chan, 0.7, 1.35), flo);
	micro = lerp(micro, relief, flo);
	if (bk > 0.5) pin *= 1.0 + 0.5 * bStr * saturate(length(tilt) * 2.0);
	// (1.19.0) slopes: lanes down the slope - a few texels wide, wandering slowly as they run down it - where the surface holds
	// the blood a little less or a little more, so a pool running down a slope pushes out uneven tongues and fingers that
	// squiggle down instead of a straight-edged sheet. Fades in from ~2 deg, out again on steep walls (runs take over there)
	float laneW = smoothstep(0.03, 0.12, sl) * (1.0 - smoothstep(0.6, 0.85, sl));
	[branch] if (laneW > 0.0)
	{
		float2 dd = gt / max(length(gt), 1e-4);
		float across = dot(p, float2(-dd.y, dd.x)), along = dot(p, dd);
		float ln = 0.75 * ghmpb_vnoise(float2(across * 0.22, along * 0.035)) + 0.25 * ghmpb_vnoise(float2(across * 0.5 + 5.1, along * 0.07 + 1.7));
		pin *= lerp(1.0, lerp(0.55, 1.7, ln * ln * (3.0 - 2.0 * ln)), laneW);
	}
#endif
	if (bed.y > 0.5) return float4((bed.x + micro) * GHMPB_UNITS_TO_CM, curv, pin, C1.y);
	return (bed.y > 0.2) ? float4(0, 0, 0, -1) : float4(0, 0, 0, 0);
}
