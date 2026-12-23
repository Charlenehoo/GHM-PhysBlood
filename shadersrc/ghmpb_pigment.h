float3 ghmpb_poolPigment(float depth, float stain, float oxy, float clot)
{
    float oxygen = saturate(oxy * (1.0 - .68 * clot));
    float settled = saturate(stain * 2.6 / (1. + 10. * depth) + clot * .83);
    float3 thin = lerp(float3(.16,.0036,.007),float3(.34,.012,.008),oxygen);
    float3 deep = lerp(float3(.019,.00095,.0024),float3(.078,.0024,.0042),oxygen*oxygen);
    float optical = depth * (1. + .48 * clot);
    float3 pigment = lerp(deep,thin,1. / (1. + 3.5 * optical + .46 * optical * optical));
    return pigment * lerp(float3(1,1,1),float3(.74,1.43,.78),settled);
}

float3 ghmpb_layeredPool(float3 previous,float3 backdrop,float3 body,float3 gloss,float depth,float stain,float clot)
{
    float dry = saturate(stain * 8.);
    float optical = depth * (1. + .45 * clot + .42 * dry);
    float3 trans = exp2(-float3(14.,42.,49.) * optical);
    float3 under = lerp(backdrop,max(previous - gloss,0.),dry);
    float oldRed = smoothstep(.018,.11,backdrop.r - max(backdrop.g,backdrop.b));
    float buried = oldRed * (1. - smoothstep(.035,.36,depth));
    float3 result = lerp(body,under,max(trans,buried * .36)) + gloss;
    float coat = smoothstep(.003,.060,depth);
    return lerp(previous,result,coat * (1. - .48 * dry * (1. - smoothstep(.035,.22,depth))));
}
