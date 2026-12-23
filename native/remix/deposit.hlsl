cbuffer Inputs : register(b0) { float4 params[20]; }
Texture2D<float4> State:register(t0);
Texture2D<float4> Acc:register(t2);
Texture2D<float4> Aux:register(t3);
SamplerState linearClamp:register(s0);
RWTexture2D<float4> nextState:register(u0);
RWTexture2D<float4> nextAcc:register(u1);
RWTexture2D<float4> nextAux:register(u2);
[numthreads(8,8,1)]
void Deposit(uint3 t:SV_DispatchThreadID) {
    float2 uv=(t.xy+.5)*params[0].xy;
    float2 old=(uv-.5)*params[18].x+.5;
    float4 a=0, b=0, c=0;
    if(all(old>0)&&all(old<1)) {
       a=State.SampleLevel(linearClamp,old,0);
       b=Acc.SampleLevel(linearClamp,old,0);
       c=Aux.SampleLevel(linearClamp,old,0);
       a.zw/=params[18].x;
    }
    float2 v=(t.xy+.5-params[17].xy)/params[17].z;
    float h=params[17].w*max(0,1-dot(v,v));
    a.x+=h;
    a.zw+=v*h*params[18].y;
    b.w+=h*params[18].z;
    c.z+=h;
    c.w+=h*params[18].w;
    nextState[t.xy]=a;
    nextAcc[t.xy]=b;
    nextAux[t.xy]=c;
}
