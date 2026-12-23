#include "ghmpb_common.h"
struct PS_INPUT { float4 t0 : TEXCOORD0; };
float4 main(PS_INPUT i) : COLOR
{
	float2 p = i.t0.xy * 512.0;
	float n = 0.50 * ghmpb_vnoise(p * 0.16) + 0.32 * ghmpb_vnoise(p * 0.48 + 17.0) + 0.18 * ghmpb_vnoise(p * 1.25 + 41.0);
	return lerp(0.42, 1.88, n * n * (3.0 - 2.0 * n));
}
