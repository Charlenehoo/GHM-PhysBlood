cbuffer Inputs : register(b0) { float4 params[20]; }
Texture2D<float4> State:register(t0);
Texture2D<float4> Drops:register(t1);
RWTexture2D<float4> Next:register(u0);

float flux(float4 donor,float4 receiver,float dt) {
    float path=smoothstep(.04,.44,receiver.z);
    float film=max(donor.x-params[0].z,0);
    float speed=params[0].w * saturate(film*.95) * path;
    return min(.68,dt*speed)*film;
}
[numthreads(8,8,1)]
void Wall(uint3 index:SV_DispatchThreadID) {
    int2 p=index.xy;
    float4 add=Drops[p];
    float4 a=State[p];
    float4 up=State[p-int2(0,1)],down=State[p+int2(0,1)];
    float dt=params[0].x;
    float gain=flux(up,a,dt), loss=flux(a,down,dt);
    float h=max(0,a.x+gain-loss+add.x);
    float wet=exp(-params[0].y*params[1].x/(.22+.78*saturate(h*1.1)));
    float oxygen=(a.w*max(0,a.x+a.y-loss)+up.w*gain+add.w)/max(h+a.y,.00001);
    float mask=1-(1-saturate(a.z))*(1-saturate(add.z));
    Next[p]=float4(h*wet,a.y+h*(1-wet),mask,saturate(oxygen));
}
