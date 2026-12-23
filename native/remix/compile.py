from pathlib import Path
import re
s=Path("ghmpb_sim_main.h").read_text(encoding="utf-8-sig")
s=s.replace("PS_OUTPUT main(","PS_OUTPUT integrate(")
s=re.sub(r"^sampler (\w+) +: register\(s(\d)\);",r"Texture2D<float4> \1 : register(t\2);",s,flags=re.M)
s=re.sub(r"^float4 C(\d+) : register\(c\d+\);.*$",r"#define C\1 params[\1]",s,flags=re.M)
s=s.replace("PS_OUTPUT o;","PS_OUTPUT o = (PS_OUTPUT)0;")
s=re.sub(r" : (TEXCOORD0|COLOR[0123])\b","",s)
s=re.sub(r"\btex2Dlod\((\w+),",r"\1.SampleLevel(pointClamp,",s)
s=re.sub(r"(\w+.SampleLevel\(pointClamp, float4\(.+?, 0, 0\))\)",r"\1.xy,0)",s)
Path("sim.generated.hlsl").write_text('''#define GHMPB_SIMBODY 0
#define GHMPB_FLOOR 1
SamplerState pointClamp : register(s0);
cbuffer Inputs : register(b0) { float4 params[20]; }
''' + s + '''
RWTexture2D<float4> nextState:register(u0);
RWTexture2D<float4> nextAcc:register(u1);
RWTexture2D<float4> nextAux:register(u2);
[numthreads(8,8,1)]
void Step(uint3 t:SV_DispatchThreadID) {
    PS_INPUT i;
    i.t0=float4((float2(t.xy)+.5)*C0.xy,0,0);
    PS_OUTPUT o=integrate(i);
    nextState[t.xy]=o.state;
    nextAcc[t.xy]=o.acc;
    nextAux[t.xy]=o.aux;
}
''',encoding="utf8")
