// Bake structural relief once per moving cluster. Map the real BSP's UVs to
// gravity-aligned decal coordinates. Read signed inward slopes where available.
sampler Albedo : register(s0);
sampler Normals : register(s1);
float4 A : register(c0); // dUV/dx, dUV/dy
float4 B : register(c1); // origin, inverse world extents
float4 D : register(c2); // bump transform
float4 E : register(c3); // bump origin, kind, diffuse
struct Input {float4 t:TEXCOORD0;};
float lightAt(float2 p) {
    return dot(tex2Dlod(Albedo,float4(frac(p),0,.8)).rgb,float3(.26,.61,.13));
}
float seam(float2 p,float2 x,float2 y,float m){
    float a=lightAt(p-x),b=lightAt(p+x);
    float mid=.44*m+.28*(lightAt(p-y)+lightAt(p+y));
    float l=.25*(lightAt(p-x-y)+lightAt(p-x+y)+lightAt(p+x-y)+lightAt(p+x+y));
    float r=.25*(a+b)+.5*l;
    float contrast=(r-mid)/max(.18,r);
    // Light grout is a weaker cue. Suppress edges where only one bank agrees.
    float banks=1.-saturate(abs(a-b)*2.8);
    return (.46+.54*banks)*max(smoothstep(.058,.25,contrast),.77*smoothstep(.105,.32,-contrast));
}
float2 slope(float2 p){
    float3 c=tex2Dlod(Normals,float4(frac(p),0,.65)).rgb;
    return E.z>1.5 ? float2(dot(c,float3(.8165,-.40825,-.40825)),(c.y-c.z)*.7071) : 2*c.xy-1;
}
float4 main(Input i) : COLOR0 {
    float2 uv=i.t.xy;
    float2 p=B.xy+uv.x*A.xy+uv.y*A.zw;
    float2 x=A.xy*B.z*.79, y=A.zw*B.w*.79;
    float m=lightAt(p);
    float2 lane=E.w*float2(seam(p,x,y,m),seam(p,y,x,m));
    float2 q=E.xy+uv.x*D.xy+uv.y*D.zw;
    float2 u=D.xy*B.z, v=D.zw*B.w;
    float2 ux=u/max(length(u),.000001),vy=v/max(length(v),.000001);
    float dx=dot(slope(q-u*.42)-slope(q+u*.42),ux);
    float dy=dot(slope(q-v*.42)-slope(q+v*.42),vy);
    float2 trench=smoothstep(.075,.52,float2(dx,dy))*step(.5,E.z);
    lane=max(lane*lerp(1.,.68,step(.5,E.z)),trench);
    float sx=dot(slope(q),ux)*step(.5,E.z);
    float side=(lightAt(p-x)-lightAt(p+x))/max(m,.18);
    return float4(lane,.5+.5*clamp(2.2*sx+.95*side*E.w,-1,1),1);
}
