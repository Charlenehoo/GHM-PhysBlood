#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <wrl/client.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <vector>
#include <memory>
#include <string>
#include <cstdint>
#include "remix_c.h"
#include "GarrysMod/Lua/Interface.h"
#include "kernel.h"
#include <cstring>

using Microsoft::WRL::ComPtr;
using namespace GarrysMod::Lua;
using ILua = GarrysMod::Lua::ILuaBase;
namespace fs=std::filesystem;
#include "relief.h"
namespace {
static float at(ILua* l,int i,int j);
struct FloorMap{
    relief::Projection cells[49];
    float scale=1;
    const relief::Projection& find(float x,float y)const{
        if(scale==0)return cells[0];
        auto index=[&](float a){return int(std::clamp(std::floor(3.5f+a*scale),0.f,6.f));};
        return cells[index(y)*7+index(x)];
    }
};
constexpr int N=64, Rays=24, MaxTiles=16;
constexpr float Pi=3.14159265359f;
struct V {
    float x,y,z;
    V operator+(V v)const{return {x+v.x,y+v.y,z+v.z};}
    V operator*(float v)const{return {x*v,y*v,z*v};}
    V unit()const{return *this*(1.f/std::sqrt(std::max(.000001f,x*x+y*y+z*z)));}
};
struct F {float x,y,z,w;};
struct Params { F c[20]; };
struct Input {
    int id,frame,bt;
    float time,vol,target,oxy,wet,dx,dy;
    V pos,u,v,n;
    float rr[Rays],slope[Rays];
    ILua* grid=nullptr; int revision=0;
    Params params;
};
struct Texture {
    ComPtr<ID3D11Texture2D> t;
    ComPtr<ID3D11ShaderResourceView> srv;
    ComPtr<ID3D11UnorderedAccessView> uav;
};
struct Tile {
    int id=0,frame=-1,side=0,steps=0;
    float first=0,last=0,refresh=0,vol=0,scale=0;
    bool pending=false,settled=false,priority=false;
    int waiting=0,gridVersion=0;
    std::unique_ptr<FloorMap> grid;
    Texture layers[2][3],force;
    ComPtr<ID3D11Texture2D> stage;
    remixapi_MeshHandle mesh=nullptr;
    unsigned revision=0;
};
constexpr float Pitch=.16f, Span=60*Pitch;
constexpr int WallCap=48;
struct Wall : Tile {
    V normal{},u{},v{},base{};
    int ix=0,iy=0,bt=0;
    float plane=0,until=0,pin=.06f,seen=0,rate=4,invDry=.001f;
    bool dirty=false;
    std::array<F,N*N> drops{};
    struct Substrate{float bed=0,rough=.5f;};
    std::array<Substrate,N*N> substrate{};
    int left=N,right=0,top=N,bottom=0;
    unsigned stamp[2]{};
};
struct Mark{
    V pos,n,u;
    float hu,hv,u0,u1,v0,v1,flip,h,oxygen,now,dry,pin,speed;
    int mask,bt;
    relief::Projection projection;
};
static float dot(V a,V b){return a.x*b.x+a.y*b.y+a.z*b.z;}
static V cross(V a,V b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
static float sat(float a){return std::clamp(a,0.f,1.f);}
struct WallStats {
    unsigned accepted=0,limited=0,ticks=0,reads=0,draws=0,builds=0,errors=0,edges=0,reused=0,dried=0;
};
struct Stats {
    int frames=0,draws=0,builds=0,dispatch=0,adds=0,reads=0,busy=0,failed=0,live=0,evicted=0;
    float peak=0,mass=0,flow=0;
};
using Vert=remixapi_HardcodedVertex;
#include "spray.h"
struct Renderer {
    unsigned char alphaMasks[52][128*128];
    Spray air;
    relief::Cache maps;
    relief::Projection projection(ILua* l,int table,int j){
        auto map=maps.get(int(at(l,table,j)));
        if(!map)return {};
        return {map,at(l,table,j+1),at(l,table,j+2),at(l,table,j+3),at(l,table,j+4),at(l,table,j+5),at(l,table,j+6)};
    }
    HMODULE host=nullptr;
    remixapi_Interface api{};
    remixapi_MaterialHandle film=nullptr,liquid=nullptr,wetWall=nullptr,wetGlaze=nullptr;
    ComPtr<ID3D11Device> dev;
    ComPtr<ID3D11DeviceContext> ctx;
    ComPtr<ID3D11ComputeShader> step,deposit;
    ComPtr<ID3D11Buffer> constants;
    ComPtr<ID3D11SamplerState> point,linear;
    std::array<std::unique_ptr<Tile>,MaxTiles> tiles;
    std::vector<Vert> vertices,glaze;
    std::vector<uint32_t> indices,coatIndices;
    std::vector<float> saturation;
    std::vector<F> cells=std::vector<F>(N*N);
    Stats stats;
    int frame=-1,updates=0,reserved=0,added=0;
    bool ready=false;
    char status[180]="not started";
    std::wstring albedo,rough,wallRough;
    void check(long result,const char* stage) {
        if(result) {
            snprintf(status,sizeof status,"%s failed 0x%08lx",stage,result);
            throw 1;
        }
    }
    std::array<std::unique_ptr<Wall>,WallCap> walls;
    ComPtr<ID3D11ComputeShader> wallStep;
    WallStats ws;
    int wallFrame=-1,cursor=0;
    unsigned serial=0;
    void clearWalls(unsigned through=0,int group=0){
        for(auto& p:walls)if(p){
            if(through){
                if(p->stamp[group]<=through)p->stamp[group]=0;
                if(p->stamp[0]||p->stamp[1])continue;
            }
            discard(*p);p.reset();
        }
        if(!through){wallFrame=-1;cursor=0;}
    }
    Wall* wallFor(int i,int j,const Mark& s,V u,V v,float d){
        int empty=-1,spare=-1; float priority=1.5f;
        for(int k=0;k<WallCap;k++){
            const auto& p=walls[k];
            if(!p){if(empty<0)empty=k;continue;}
            if(p->ix==i&&p->iy==j&&p->bt==s.bt&&std::abs(p->plane-d)<.07f&&dot(p->normal,s.n)>.999999f)return p.get();
            float age=s.now-p->first;
            if(age>1.5f && s.now-p->seen>.35f)age+=60;
            if(age>priority && age>2.5f){priority=age;spare=k;}
        }
        if(empty<0){
            if(spare<0)return nullptr;
            empty=spare;discard(*walls[empty]);ws.reused++;
        }
        auto& p=walls[empty];p=std::make_unique<Wall>();
        p->id=empty+1;p->ix=i;p->iy=j;p->bt=s.bt;p->normal=s.n;p->u=u;p->v=v;p->plane=d;
        p->base=s.n*d+u*(i*Span)+v*(j*Span);p->last=s.now;
        return p.get();
    }
    unsigned mark(const Mark& s){
        if(!wallStep||!ready||!alive())return 0;
        V u=cross({0,0,-1},s.n).unit(),v=cross(s.n,u);
        V along=s.u,across=cross(s.n,s.u);
        float ax=dot(u,along),ay=dot(v,along),bx=dot(u,across),by=dot(v,across);
        float px=dot(s.pos,u),py=dot(s.pos,v),d=dot(s.pos,s.n);
        float ex=std::abs(ax)*s.hu+std::abs(bx)*s.hv+.16f,ey=std::abs(ay)*s.hu+std::abs(by)*s.hv+.16f;
        int x0=int(std::floor((px-ex-.32f)/Span)),x1=int(std::floor((px+ex+.32f)/Span));
        int y0=int(std::floor((py-ey-.32f)/Span)),y1=int(std::floor((py+ey+.32f)/Span));
        const auto* mask=alphaMasks[s.mask];
        bool hit=false;
        ++serial;
        for(int j=y0;j<=y1;++j)for(int i=x0;i<=x1;++i){
            float ox=i*Span-px,oy=j*Span-py;
            int l=std::max(0,int(std::floor((-ex-ox)/Pitch))+2),r=std::min(N-1,int(std::ceil((ex-ox)/Pitch))+2);
            int top=std::max(0,int(std::floor((-ey-oy)/Pitch))+2),bot=std::min(N-1,int(std::ceil((ey-oy)/Pitch))+2);
            Wall* w=nullptr;
            for(int y=top;y<=bot;++y)for(int x=l;x<=r;++x){
                float xx=ox+(x-2)*Pitch,yy=oy+(y-2)*Pitch;
                float a=(ax*xx+ay*yy)/s.hu,b=(bx*xx+by*yy)/s.hv;
                if(a<s.u0||a>s.u1||b<s.v0||b>s.v1)continue;
                float m;
                if(s.mask==7){
                    float across=std::abs(b)*s.hv;
                    float half=std::max(.067f,.204f*s.hv);
                    float end=std::max(0.f,std::abs(a)*s.hu-s.hu+half*.81f);
                    m=sat(.50f+(half-std::sqrt(across*across+end*end))/.15f);
                }else{
                    int tx=std::clamp(int(64*(a+1)),0,127),ty=std::clamp(int(64*(1-b*s.flip)),0,127);
                    m=mask[ty*128+tx]/255.f;
                }
                if(m<.13f)continue;
                if(!w){
                    w=wallFor(i,j,s,u,v,d);
                    if(!w){++ws.limited;return hit?serial:0;}
                    w->first=s.now;w->dirty=true;w->settled=false;w->stamp[s.mask>=16]=serial;
                    if(w->until<s.now+s.dry){w->until=s.now+s.dry;w->invDry=1/s.dry;}
                    float roughness=s.projection.map?s.projection.map->rough.at(s.projection.x,s.projection.y):.5f;
                    w->pin=s.pin*(.56f+.88f*roughness);w->rate=s.speed*(1.26f-.52f*roughness);
                    w->left=std::min(w->left,l);w->right=std::max(w->right,r);
                    w->top=std::min(w->top,top);w->bottom=std::max(w->bottom,bot);
                }
                if(s.projection.map){
                    auto& sub=w->substrate[y*N+x];
                    s.projection.sample(a*s.hu,b*s.hv,sub.bed,sub.rough);
                }
                F& b0=w->drops[y*N+x];
                float depth=std::min(s.h*m,std::max(0.f,3.8f-b0.x));
                b0.x+=depth;b0.z=1-(1-b0.z)*(1-m);b0.w+=depth*s.oxygen;
                hit=true;
            }
        }
        if(hit){ws.accepted++;if(s.projection.map)maps.wall++;}
        return hit?serial:0;
    }
    void advanceWall(Wall& w,float now){
        if(!w.stage)allocate(w,true);
        for(const auto& ptr:walls){
            if(!ptr || ptr.get()==&w || !ptr->stage || ptr->bt!=w.bt || ptr->ix!=w.ix || std::abs(ptr->iy-w.iy)!=1)continue;
            const Wall& adj=*ptr;
            if(std::abs(adj.plane-w.plane)>.07f || dot(adj.normal,w.normal)<.999999f)continue;
            bool above=adj.iy<w.iy;
            if((above && w.top>3)||(!above && w.bottom<N-4))continue;
            UINT src=above?N-4:2;
            D3D11_BOX strip{0,src,0,UINT(N),src+2,1};
            const auto& from=adj.layers[adj.last==now?1-adj.side:adj.side][0];
            if(w.dirty && adj.last>w.last && adj.last<now)continue;
            ctx->CopySubresourceRegion(w.layers[w.side][0].t.Get(),0,0,above?0:N-2,0,from.t.Get(),0,&strip);
            ws.edges++;
        }
        Params p{};
        float elapsed=std::max(.001f,now-w.last);
        p.c[0]={std::min(elapsed,.18f),w.dirty?std::min(elapsed,.25f):elapsed,w.pin,w.rate};
        p.c[1].x=2.65f*w.invDry;
        if(now>=w.until)p.c[0].y=10.f/w.invDry;
        ctx->UpdateSubresource(constants.Get(),0,nullptr,&p,0,0);
        ctx->UpdateSubresource(w.force.t.Get(),0,nullptr,w.drops.data(),N*sizeof(F),0);
        if(w.dirty)w.drops.fill({});
        ID3D11ShaderResourceView* srvs[]={w.layers[w.side][0].srv.Get(),w.force.srv.Get()};
        ID3D11UnorderedAccessView* out=w.layers[1-w.side][0].uav.Get();
        ctx->CSSetConstantBuffers(0,1,constants.GetAddressOf());
        ctx->CSSetShader(wallStep.Get(),nullptr,0);
        ctx->CSSetShaderResources(0,2,srvs);
        ctx->CSSetUnorderedAccessViews(0,1,&out,nullptr);
        ctx->Dispatch(N/8,N/8,1);
        srvs[0]=srvs[1]=nullptr;out=nullptr;
        ctx->CSSetShaderResources(0,2,srvs);
        ctx->CSSetUnorderedAccessViews(0,1,&out,nullptr);
        w.side^=1;
        ctx->CopyResource(w.stage.Get(),w.layers[w.side][0].t.Get());
        w.pending=true;w.last=now;w.dirty=false;ws.ticks++;
        w.refresh=now+(now-w.first<1.6f?.105f:std::clamp(.004f/w.invDry,.14f,3.5f));
    }
    void wallMesh(Wall& w,float now){
        vertices.clear();indices.clear();saturation.clear();
        constexpr float threshold=.28f;
        std::array<int,N*N> refs;refs.fill(-1);
        auto cover=[&](int k){return cells[k].z;};
        auto depth=[&](int k){
            float d=std::max(0.f,cells[k].x+.29f*cells[k].y);
            return (d*2.7f/(d+2.7f))*std::sqrt(sat(cover(k)*1.14f));
        };
        auto surface=[&](int k){
            float d=depth(k);
            return .68f*d+.32f*sat(cover(k))+.28f*w.substrate[k].bed/(1+3*d);
        };
        float life=sat((w.until-now)*w.invDry*4);
        auto emit=[&](int k,int n)->int{
            if(n==k&&refs[k]>=0)return refs[k];
            float f=n==k?0:sat((cover(k)-threshold)/(cover(k)-cover(n)));
            float x=float(k%N-2)+f*float(n%N-k%N),y=float(k/N-2)+f*float(n/N-k/N);
            float wet=life*sat(cells[k].x/std::max(.0001f,cells[k].x+cells[k].y));
            float edge=n==k?sat((cover(k)-threshold)*1.68f):0.f;
            float h=(depth(k)*(1-f)+depth(n)*f)*(.23f+.77f*edge);
            float ax=(surface(k-1)-surface(k+1))*(1-f)+(surface(n-1)-surface(n+1))*f;
            float ay=(surface(k-N)-surface(k+N))*(1-f)+(surface(n-N)-surface(n+N))*f;
            float strength=(.165f+.085f*wet)/std::sqrt(1.f+ax*ax+ay*ay);
            V normal=(w.normal+(w.u*ax+w.v*ay)*strength).unit();
            float sink=1.f-.26f*(w.substrate[k].rough-.5f);
            V q=w.base+w.u*(x*Pitch)+w.v*(y*Pitch)+w.normal*(.019f+sink*(.010f*edge+.031f*h));
            int i=int(vertices.size());
            if(n==k)refs[k]=i;
            saturation.push_back(wet);
            vertices.emplace_back();
            auto& v=vertices.back();
            v.position[0]=q.x;v.position[1]=q.y;v.position[2]=q.z;
            v.normal[0]=normal.x;v.normal[1]=normal.y;v.normal[2]=normal.z;
            int level=w.bt?7+w.bt:int(.5f+7*sat(cells[k].w));
            v.texcoord[0]=(.5f+255.f*std::sqrt(.25f*std::clamp(h*1.52f+.038f,.04f,4.f)))/256.f;
            float tint=w.bt==0?std::max(wet,.42f+.18f*wet):wet;
            v.texcoord[1]=(level*64+12.5f+39*tint)/1024.f;v.color=0xffffffff;
            return i;
        };
        auto tri=[&](int a,int b,int c){
            int src[3]={a,b,c},dst[4],count=0;
            for(int j=0;j<3;++j){
                int k=src[j],n=src[(j+1)%3];
                bool in=cover(k)>threshold;
                if(in)dst[count++]=emit(k,k);
                if(in!=(cover(n)>threshold))dst[count++]=in?emit(k,n):emit(n,k);
            }
            for(int j=2;j<count;++j){indices.push_back(dst[0]);indices.push_back(dst[j-1]);indices.push_back(dst[j]);}
        };
        for(int y=std::max(2,w.top-1);y<=std::min(N-3,w.bottom);++y)
            for(int x=std::max(2,w.left-1);x<=std::min(N-3,w.right);++x){
                int k=y*N+x;
                if(std::max(std::max(cover(k),cover(k+1)),std::max(cover(k+N),cover(k+N+1)))<=threshold)continue;
                if(cover(k)+cover(k+N+1)>cover(k+1)+cover(k+N)){
                    tri(k,k+1,k+N+1);tri(k,k+N+1,k+N);
                }else{tri(k,k+1,k+N);tri(k+1,k+N+1,k+N);}
            }
        if(indices.empty()){discard(w);return;}
        upload(w,w.normal,life,0x4748574100000000ULL|(uint64_t(w.id)<<2));
        ++ws.builds;
    }
    void wallFrameDraw(int fr,float now,V eye,V view){
        if(!ready||!alive()||!wallStep||wallFrame==fr)return;
        wallFrame=fr;
        int reads=0,steps=0,first=cursor;
        for(int j=0;j<WallCap;j++){
            int i=(first+j)%WallCap;
            auto& ptr=walls[i];
            if(!ptr)continue;
            Wall& w=*ptr;
            V rel=w.base+eye*(-1);
            if(dot(rel,rel)>1600*1600||dot(rel,view)<-16||dot(rel,w.normal)>.04f)continue;
            w.seen=now;
            if(w.pending&&reads<4){
                D3D11_MAPPED_SUBRESOURCE map{};
                auto hr=ctx->Map(w.stage.Get(),0,D3D11_MAP_READ,D3D11_MAP_FLAG_DO_NOT_WAIT,&map);
                if(hr!=DXGI_ERROR_WAS_STILL_DRAWING){
                    check(hr,"wall transfer");
                    for(int y=0;y<N;y++)memcpy(&cells[y*N],static_cast<const uint8_t*>(map.pData)+map.RowPitch*y,N*sizeof(F));
                    ctx->Unmap(w.stage.Get(),0);
                    w.pending=false;reads++;ws.reads++;
                    wallMesh(w,now);
                    w.settled=now>=w.until&&!w.dirty;
                    if(w.settled)ws.dried++;
                }
            }
            if(!w.pending&&steps<4&&!w.settled&&((w.dirty&&now-w.last>=.046f)||now>=w.refresh||now>=w.until)){
                advanceWall(w,now);steps++;cursor=(i+1)%WallCap;
            }
            if(w.mesh){
                remixapi_InstanceInfo instance{};
                instance.sType=REMIXAPI_STRUCT_TYPE_INSTANCE_INFO;instance.mesh=w.mesh;
                instance.transform.matrix[0][0]=instance.transform.matrix[1][1]=instance.transform.matrix[2][2]=1;
                instance.doubleSided=1;
                check(api.DrawInstance(&instance),"Remix wall draw");ws.draws++;
            }
        }
        if(steps)ctx->Flush();
    }

    void start(){
        if(ready)return;
        host=GetModuleHandleW(L"d3d9.dll");
        auto init=host?(PFN_remixapi_InitializeLibrary)GetProcAddress(host,"remixapi_InitializeLibrary"):nullptr;
        if(!init)check(1,"Remix unavailable");
        remixapi_InitializeLibraryInfo info{};
        info.sType=REMIXAPI_STRUCT_TYPE_INITIALIZE_LIBRARY_INFO;
        info.version=REMIXAPI_VERSION_MAKE(REMIXAPI_VERSION_MAJOR,REMIXAPI_VERSION_MINOR,REMIXAPI_VERSION_PATCH);
        check(init(&info,&api),"Remix API");
        if(!api.CreateMesh||!api.DrawInstance||!api.DestroyMesh||!api.CreateMaterial||!api.DestroyMaterial)check(1,"incomplete API");
        HMODULE mod=nullptr;
        if(!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
          reinterpret_cast<LPCWSTR>(StepCode),&mod))check(1,"module location");
        wchar_t path[32768];
        DWORD size=GetModuleFileNameW(mod,path,32768);
        if(!size||size==32768)check(1,"module path");
        auto root=fs::path(path).parent_path().parent_path().parent_path().parent_path()/L"rtx-remix"/L"mods"/L"ghm_physblood";
        maps.begin(root.parent_path());
        albedo=(root/L"pool_km.dds").wstring(); rough=(root/L"pool_km_rough.dds").wstring();
        if(!fs::is_regular_file(albedo)||!fs::is_regular_file(rough))check(1,"pool material files");
        D3D_FEATURE_LEVEL level=D3D_FEATURE_LEVEL_11_0;
        check(D3D11CreateDevice(nullptr,D3D_DRIVER_TYPE_HARDWARE,nullptr,0,&level,1,D3D11_SDK_VERSION,&dev,nullptr,&ctx),"GPU device");
        check(dev->CreateComputeShader(StepCode,sizeof StepCode,nullptr,&step),"fluid shader");
        check(dev->CreateComputeShader(DepositCode,sizeof DepositCode,nullptr,&deposit),"deposit shader");
        if(FAILED(dev->CreateComputeShader(WallCode,sizeof WallCode,nullptr,&wallStep)))ws.errors++;
        D3D11_BUFFER_DESC b{}; b.ByteWidth=sizeof(Params); b.BindFlags=D3D11_BIND_CONSTANT_BUFFER;
        check(dev->CreateBuffer(&b,nullptr,&constants),"constant buffer");
        D3D11_SAMPLER_DESC samp{};
        samp.AddressU=samp.AddressV=samp.AddressW=D3D11_TEXTURE_ADDRESS_CLAMP;
        samp.MaxLOD=D3D11_FLOAT32_MAX; samp.ComparisonFunc=D3D11_COMPARISON_NEVER;
        samp.Filter=D3D11_FILTER_MIN_MAG_MIP_POINT;
        check(dev->CreateSamplerState(&samp,&point),"point sampler");
        samp.Filter=D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT;
        check(dev->CreateSamplerState(&samp,&linear),"linear sampler");
        remixapi_MaterialInfoOpaqueEXT pbr{};
        pbr.sType=REMIXAPI_STRUCT_TYPE_MATERIAL_INFO_OPAQUE_EXT;
        pbr.albedoConstant={1,1,1};pbr.opacityConstant=1;pbr.roughnessConstant=.29f;pbr.roughnessTexture=rough.c_str();
        pbr.alphaTestType=8;
        remixapi_MaterialInfo material{};
        material.sType=REMIXAPI_STRUCT_TYPE_MATERIAL_INFO;
        material.pNext=&pbr;material.hash=0x47484D5052580202ULL;
        material.albedoTexture=albedo.c_str();
        material.spriteSheetRow=material.spriteSheetCol=1;
        material.filterMode=2;material.wrapModeU=material.wrapModeV=3;
        check(api.CreateMaterial(&material,&film),"Remix material");
        if(!film)check(1,"material handle");
        wallRough=(root/L"wall_sheen.dds").wstring();
        pbr.roughnessTexture=fs::is_regular_file(wallRough)?wallRough.c_str():rough.c_str();
        pbr.roughnessConstant=.34f;
        pbr.albedoConstant={.78f,.72f,.72f};
        material.hash=0x47484D5052580204ULL;
        if(api.CreateMaterial(&material,&wetWall)!=0)wetWall=nullptr;
        remixapi_MaterialInfoTranslucentEXT wet{};
        wet.sType=REMIXAPI_STRUCT_TYPE_MATERIAL_INFO_TRANSLUCENT_EXT;
        wet.transmittanceTexture=albedo.c_str();
        wet.refractiveIndex=1.115f;wet.transmittanceColor={1,1,1};
        wet.transmittanceMeasurementDistance=.10f;
        wet.thinWallThickness_hasvalue=1;wet.thinWallThickness_value=.038f;
        material.pNext=&wet;material.hash=0x47484D5052580203ULL;
        material.albedoTexture=nullptr;
        if(api.CreateMaterial(&material,&liquid)!=0)liquid=nullptr;
        if(liquid){
            wet.refractiveIndex=1.177f;
            wet.thinWallThickness_value=.047f;
            material.hash=0x47484D5052580205ULL;
            if(api.CreateMaterial(&material,&wetGlaze)!=0)wetGlaze=nullptr;
        }
        try{air.init(api,root);}catch(...){air.errors++;}
        ready=true;
        snprintf(status,sizeof status,"Remix %d.%d.%d | D3D11 CS5 | %s",REMIXAPI_VERSION_MAJOR,REMIXAPI_VERSION_MINOR,REMIXAPI_VERSION_PATCH,liquid?"layered":"opaque");
    }
    bool alive()const{return host&&GetModuleHandleW(L"d3d9.dll")==host;}
    void discard(Tile& t){
        if(t.mesh&&alive())api.DestroyMesh(t.mesh);
        t.mesh=nullptr;
    }
    void clear(){
        if(alive()&&api.DestroyMesh)air.clear(api);
        clearWalls();
        for(auto& ptr:tiles)if(ptr){discard(*ptr);ptr.reset();}
        stats.live=0;frame=-1;
    }
    ~Renderer(){
        clear();
        if(air.mist&&alive())api.DestroyMaterial(air.mist);
        if(wetGlaze&&alive())api.DestroyMaterial(wetGlaze);
        if(liquid&&alive())api.DestroyMaterial(liquid);
        if(wetWall&&alive())api.DestroyMaterial(wetWall);
        if(film&&alive())api.DestroyMaterial(film);
        if(ctx){ctx->ClearState();ctx->Flush();}
    }
    void allocate(Tile& t,bool wall=false) {
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width=desc.Height=N;desc.MipLevels=desc.ArraySize=desc.SampleDesc.Count=1;
        desc.Format=DXGI_FORMAT_R32G32B32A32_FLOAT;
        desc.BindFlags=D3D11_BIND_SHADER_RESOURCE|D3D11_BIND_UNORDERED_ACCESS;
        for(auto& layer:t.layers)for(auto& x:layer){
            if(wall && &x!=&layer[0])continue;
            check(dev->CreateTexture2D(&desc,nullptr,&x.t),"tile");
            check(dev->CreateShaderResourceView(x.t.Get(),nullptr,&x.srv),"tile read");
            check(dev->CreateUnorderedAccessView(x.t.Get(),nullptr,&x.uav),"tile write");
            const float zero[4]={};
            ctx->ClearUnorderedAccessViewFloat(x.uav.Get(),zero);
        }
        desc.BindFlags=D3D11_BIND_SHADER_RESOURCE;
        check(dev->CreateTexture2D(&desc,nullptr,&t.force.t),"force");
        check(dev->CreateShaderResourceView(t.force.t.Get(),nullptr,&t.force.srv),"force view");
        desc.BindFlags=0;desc.Usage=D3D11_USAGE_STAGING;desc.CPUAccessFlags=D3D11_CPU_ACCESS_READ;
        check(dev->CreateTexture2D(&desc,nullptr,&t.stage),"transfer");
    }
    void pass(Tile& t,const Params& params,bool add) {
        auto& src=t.layers[t.side];auto& dst=t.layers[1-t.side];
        ID3D11ShaderResourceView* srvs[]={src[0].srv.Get(),t.force.srv.Get(),src[1].srv.Get(),src[2].srv.Get()};
        ID3D11UnorderedAccessView* uavs[]={dst[0].uav.Get(),dst[1].uav.Get(),dst[2].uav.Get()};
        ctx->UpdateSubresource(constants.Get(),0,nullptr,&params,0,0);
        ctx->CSSetConstantBuffers(0,1,constants.GetAddressOf());
        ctx->CSSetSamplers(0,1,(add?linear:point).GetAddressOf());
        ctx->CSSetShader(add?deposit.Get():step.Get(),nullptr,0);
        ctx->CSSetShaderResources(0,4,srvs);
        ctx->CSSetUnorderedAccessViews(0,3,uavs,nullptr);
        ctx->Dispatch(N/8,N/8,1);
        ID3D11ShaderResourceView* offR[4]={};ID3D11UnorderedAccessView* offW[3]={};
        ctx->CSSetShaderResources(0,4,offR);ctx->CSSetUnorderedAccessViews(0,3,offW,nullptr);
        t.side^=1;
        if(add)stats.adds++;else{stats.dispatch++;t.steps++;}
    }
    void depositField(Tile& t,const Input& s,Params& params) {
        float old=t.scale;
        float reach=std::max(2.f,s.target*1.52f);
        t.scale=std::max(t.scale,2*reach/N);
        bool changed=t.gridVersion!=s.revision;
        if(changed){
            t.grid.reset();
            if(s.grid){
                auto grid=std::make_unique<FloorMap>();
                grid->scale=std::clamp(at(s.grid,28,1),0.f,32.f);
                for(int i=0;i<(grid->scale==0?1:49);i++)grid->cells[i]=projection(s.grid,28,2+i*7);
                t.grid=std::move(grid);
            }
            t.gridVersion=s.revision;
        }
        if(t.scale!=old||changed){
            if(t.grid)maps.floor++;
            for(int y=0;y<N;y++)for(int x=0;x<N;x++){
                float a=(x+.5f-N*.5f)*t.scale,b=(y+.5f-N*.5f)*t.scale;
                float px=s.pos.x+a*s.u.x+b*s.v.x,py=s.pos.y+a*s.u.y+b*s.v.y;
                float pin=1+.22f*std::sin(.83f*px+.6f*py)*std::cos(.4f*px-.82f*py);
                bool edge=x==0||y==0||x==N-1||y==N-1;
                float bed=0;
                if(t.grid){
                    auto& proj=t.grid->find(a,b);
                    if(proj.map){
                        float h,r;proj.sample(a,b,h,r);
                        bed=.24f*h;
                        pin=.56f+.88f*r+.11f*h;
                        if(proj.map->height.w)maps.bedCells++;
                        if(proj.map->rough.w){maps.roughCells++;maps.minR=std::min(maps.minR,r);maps.maxR=std::max(maps.maxR,r);}
                    }
                }
                cells[y*N+x]={bed,0,pin,edge?-1.f:t.scale*1.905f};
            }
            ctx->UpdateSubresource(t.force.t.Get(),0,nullptr,cells.data(),sizeof(F)*N,0);
        }
        float add=std::max(0.f,s.vol-t.vol);
        if(add<=0&&old==t.scale)return;
        float dx=std::clamp(s.dx/t.scale,-22.f,22.f),dy=std::clamp(s.dy/t.scale,-22.f,22.f);
        float mm=t.scale*19.05f;
        float r=std::clamp(std::sqrt(add/(Pi*2.7f))/mm,1.8f,28.f-std::max(std::abs(dx),std::abs(dy)));
        float weight=0;
        for(int y=1;y<N-1;y++)for(int x=1;x<N-1;x++){
            float u=(x+.5f-N*.5f-dx)/r,v=(y+.5f-N*.5f-dy)/r;
            weight+=std::max(0.f,1.f-u*u-v*v);
        }
        params.c[17]={dx+N*.5f,dy+N*.5f,r,add/(std::max(weight,.1f)*mm*mm)};
        params.c[18]={old>0?t.scale/old:1.f,2.4f,s.oxy,0};
        pass(t,params,true);t.vol=s.vol;
    }
    float height(float x,float y,float scale,float dryFactor=.32f) const {
        float a=std::clamp(x/scale+N*.5f-.5f,0.f,float(N-2));
        float b=std::clamp(y/scale+N*.5f-.5f,0.f,float(N-2));
        int i=int(a)+int(b)*N;
        a-=int(a);b-=int(b);
        auto h=[&](int k){return cells[k].x+dryFactor*std::max(0.f,cells[k].y);};
        return ((1-a)*h(i)+a*h(i+1))*(1-b)+((1-a)*h(i+N)+a*h(i+N+1))*b;
    }
    void build(Tile& t,const Input& s) {
        constexpr int rays=72,rings=12;
        vertices.resize(1+rings*rays);saturation.resize(vertices.size());
        indices.clear();indices.reserve(rays*(2*rings-1)*3);
        float pitch=t.scale;
        auto put=[&](Vert& vert,float x,float y,float rad,float h,float depth,float slope,V dir){
            float a=height(x-pitch,y,pitch)-height(x+pitch,y,pitch);
            float b=height(x,y-pitch,pitch)-height(x,y+pitch,pitch);
            V grad=(s.u*a+s.v*b)*(.053f/std::max(pitch,.1f));
            float rim=std::clamp((rad-.84f)*6.25f,0.f,1.f);
            float bend=.019f*rad+.225f*rim*rim;
            float r=.5f,bed=0;
            if(t.grid){
                auto& proj=t.grid->find(x,y);
                if(proj.map)proj.sample(x,y,bed,r);
            }
            V normal=(s.n+grad+dir*bend).unit();
            V q=s.pos+s.u*x+s.v*y+s.n*(.026f+slope+.051f*std::min(h,6.f)+(.012f+.009f*bed)*(1-rim));
            vert.position[0]=q.x; vert.position[1]=q.y; vert.position[2]=q.z;
            vert.normal[0]=normal.x;vert.normal[1]=normal.y;vert.normal[2]=normal.z;
            float total=height(x,y,pitch,1.f);
            float fluid=std::max(0.f,(depth-.32f*total)/.68f);
            float wet=std::clamp(fluid/std::max(total,.002f),0.f,1.f)*s.wet;
            saturation[&vert-vertices.data()]=wet;
            float taper=(1.f-.96f*rim*rim)*(1.f-.19f*rim*(r-.5f));
            float optical=std::clamp(total*taper,.04f,4.f);
            int level=int(.5f+7*std::clamp(s.oxy,0.f,1.f));
            vert.texcoord[0]=(.5f+255.f*std::sqrt(.25f*optical))/256.f;
            vert.texcoord[1]=((s.bt?s.bt+7:level)*64+12.5f+39.f*wet)/1024.f;
            vert.color=0xffffffff;
        };
        float center=height(0,0,pitch);
        put(vertices[0],0,0,0,center,center,0,s.u);
        float phase=s.pos.x*.317f+s.pos.y*.173f+s.pos.z*.067f;
        for(int i=0;i<rays;++i){
            float ang=2*Pi*i/rays,c=std::cos(ang),sn=std::sin(ang);
            int k=i/3,l=(k+1)%Rays;
            float f=(i%3)*(1.f/3);
            float extent=s.rr[k]*(1-f)+s.rr[l]*f;
            float slope=s.slope[k]*(1-f)+s.slope[l]*f;
            float noise=.056f*std::sin(3*ang+phase)+.042f*std::sin(5*ang-phase*2)+.026f*std::cos(9*ang+phase)+.012f*std::sin(13*ang-phase);
            float front=0;
            for(int j=1;j<=28;++j){
                float at=j*pitch;
                if(height(at*c,at*sn,pitch)>.09f)front=at;
            }
            float radius=extent*std::clamp(.61f+noise*1.38f+.25f*front/std::max(.1f,extent),.50f,.999f);
            if(t.grid){
                float rx=radius*c,ry=radius*sn;
                auto& proj=t.grid->find(rx,ry);
                if(proj.map){
                    float bed,r;proj.sample(rx,ry,bed,r);
                    radius=std::min(extent,radius*std::clamp(1.f-.17f*bed+.10f*(.5f-r),.9f,1.10f));
                }
            }
            V dir=s.u*c+s.v*sn;
            for(int j=0;j<rings;++j){
                float rad=j<10?(j+1)*.09f:(j==10?.965f:1.f);
                float r=rad*radius,x=c*r,y=sn*r;
                float depth=height(x,y,pitch);
                float h=depth*(1.f-.92f*std::max(0.f,(rad-.9f)*10));
                auto index=1+i*rings+j,other=1+((i+1)%rays)*rings+j;
                put(vertices[index],x,y,rad,h,depth,slope*r,dir);
                auto tri=[&](int a,int b,int c){indices.push_back(a);indices.push_back(b);indices.push_back(c);};
                if(!j)tri(0,index,other);
                else {tri(index-1,index,other);tri(index-1,other,other-1);}
            }
        }
        upload(t,s.n,s.wet,0x4748505200000000ULL|(uint64_t(s.id)<<2));stats.builds++;
    }
    void upload(Tile& t,V normal,float wet,uint64_t key){
        remixapi_MeshInfoSurfaceTriangles surface{};
        surface.vertices_values=vertices.data();surface.vertices_count=vertices.size();
        surface.indices_values=indices.data();surface.indices_count=indices.size();
        surface.material=(wetWall&&(key>>32)==0x47485741ULL)?wetWall:film;
        remixapi_MeshInfoSurfaceTriangles surfaces[2]={surface,surface};
        bool useLayer=liquid&&wet>.035f;
        if(useLayer){
            glaze=vertices;
            coatIndices.clear();coatIndices.reserve(indices.size());
            for(size_t k=0;k<glaze.size();++k){
                auto& v=glaze[k];
                float rise=(key>>32)==0x47485741ULL?.012f+.006f*saturation[k]:.018f+.013f*saturation[k];
                v.position[0]+=normal.x*rise; v.position[1]+=normal.y*rise; v.position[2]+=normal.z*rise;
            }
            for(size_t k=0;k<indices.size();k+=3){
                auto a=indices[k],b=indices[k+1],c=indices[k+2];
                if(saturation[a]+saturation[b]+saturation[c]<.18f)continue;
                coatIndices.push_back(a);coatIndices.push_back(b);coatIndices.push_back(c);
            }
            useLayer=!coatIndices.empty();
            surfaces[1].indices_values=coatIndices.data();surfaces[1].indices_count=coatIndices.size();
            surfaces[1].material=(wetGlaze&&(key>>32)==0x47485741ULL)?wetGlaze:liquid;surfaces[1].vertices_values=glaze.data();
        }
        remixapi_MeshInfo info{};
        info.sType=REMIXAPI_STRUCT_TYPE_MESH_INFO;
        info.surfaces_values=surfaces;info.surfaces_count=useLayer?2:1;
        info.hash=key|(++t.revision%3);
        remixapi_MeshHandle fresh=nullptr;
        check(api.CreateMesh(&info,&fresh),"Remix CreateMesh");
        if(!fresh)check(1,"empty mesh");
        discard(t);t.mesh=fresh;
    }
    bool poll(Tile& t,const Input& s){
        D3D11_MAPPED_SUBRESOURCE map{};
        auto hr=ctx->Map(t.stage.Get(),0,D3D11_MAP_READ,D3D11_MAP_FLAG_DO_NOT_WAIT,&map);
        if(hr==DXGI_ERROR_WAS_STILL_DRAWING){stats.busy++;return false;}
        check(hr,"staging");
        for(int y=0;y<N;y++)memcpy(&cells[y*N],static_cast<const uint8_t*>(map.pData)+map.RowPitch*y,N*sizeof(F));
        ctx->Unmap(t.stage.Get(),0);t.pending=false;stats.reads++;
        float peak=0,mass=0,mom=0;
        for(auto& c:cells){
            if(!std::isfinite(c.x+c.y+c.z+c.w)||c.x>1e5f)check(1,"invalid film");
            peak=std::max(c.x,peak);mass+=c.x+std::max(0.f,c.y);
            mom+=std::abs(c.z)+std::abs(c.w);
        }
        stats.peak=peak;stats.mass=mass*19.05f*19.05f*t.scale*t.scale;stats.flow=mom;
        if(mass>.0001f)build(t,s);
        t.settled=t.mesh&&(s.wet<=0.f||peak<1e-5f)&&t.vol>=s.vol-.05f;
        return true;
    }
    bool submit(Input& s){
        if(!ready||!alive())return false;
        if(frame!=s.frame){
            frame=s.frame;updates=reserved=added=0;stats.frames++;
            for(auto& p:tiles)if(p&&(p->frame+90<frame||p->frame>frame)){
                discard(*p);p.reset();stats.live--;stats.evicted++;
            }
            for(auto& p:tiles)if(p)p->priority=false;
            for(int i=0;i<3;i++){
                Tile* next=nullptr;
                for(auto& p:tiles)if(p&&p->waiting&&!p->priority&&p->frame==frame-1&&
                    (!next||p->waiting<next->waiting))next=p.get();
                if(!next)break;
                next->priority=true;reserved++;
            }
        }
        Tile* tile=nullptr;
        for(auto& p:tiles)if(p&&p->id==s.id){tile=p.get();break;}
        if(!tile && (updates+reserved<3||!added)){
            for(auto& p:tiles)if(!p){
                auto tmp=std::make_unique<Tile>();allocate(*tmp);p=std::move(tmp);tile=p.get();
                added++;tile->id=s.id;tile->last=tile->first=s.time;stats.live++;break;
            }
        }
        if(!tile)return false;
        Tile& t=*tile;
        if(t.frame==frame)return t.mesh!=nullptr;
        t.frame=frame;
        if(t.pending)poll(t,s);
        if(t.priority)reserved--;
        bool due=!t.pending&&(t.gridVersion!=s.revision||(!t.settled&&s.time>=t.refresh)||!t.mesh||s.vol>t.vol+.05f);
        bool budget=t.priority||updates+reserved<3||!t.steps;
        if(!due||budget)t.waiting=0;
        else if(!t.waiting)t.waiting=frame;
        if(due&&budget){
            updates++;
            auto params=s.params;
            auto& c=params.c;
            double dt=std::clamp(double(s.time-t.last),.004,.2);
            int steps=std::clamp(int(std::ceil(dt*45)),1,8);
            c[0]={1.f/N,1.f/N,float(dt/steps),0};
            c[12].x=-1;c[12].y=s.pos.x;c[12].z=s.pos.y;
            c[13]={1,-980*s.u.z,-980*s.v.z,-980*s.n.z};
            c[14]={0,-10000,0,0};c[15]=c[16]={0,1,0,1};
            bool growing=s.vol>t.vol+.05f;
            if(growing||!t.steps||t.gridVersion!=s.revision)depositField(t,s,params);
            for(int i=0;i<steps;i++){
                c[14].x=float(t.steps&1);pass(t,params,false);
            }
            ctx->CopyResource(t.stage.Get(),t.layers[t.side][0].t.Get());
            ctx->Flush();
            t.pending=true;t.last=s.time;
            if(growing){t.first=s.time;t.settled=false;}
            t.refresh=s.time+((s.time-t.first)<3.f?.068f:.18f);
        }
        if(!t.mesh)return false;
        remixapi_InstanceInfo instance{};
        instance.sType=REMIXAPI_STRUCT_TYPE_INSTANCE_INFO;instance.mesh=t.mesh;
        instance.transform.matrix[0][0]=instance.transform.matrix[1][1]=instance.transform.matrix[2][2]=1;
        instance.doubleSided=1;
        check(api.DrawInstance(&instance),"Remix DrawInstance");stats.draws++;
        return true;
    }
};
static std::unique_ptr<Renderer> engine;
static char reason[192]="inactive";
static float num(ILua* l,int i){
    double a=l->GetNumber(i);
    if(!std::isfinite(a)||std::abs(a)>1e9)throw 2;
    return float(a);
}
static float at(ILua* l,int i,int j){
    l->PushNumber(j);l->RawGet(i);double a=l->GetNumber(-1);l->Pop();
    if(!std::isfinite(a)||std::abs(a)>1e9)throw 2;
    return float(a);
}
static void fail(){
    if(engine){snprintf(reason,sizeof reason,"%s",engine->status);engine.reset();}
}
LUA_FUNCTION(OpenGpu){
    try{
        if(!engine){
            unsigned len=0;
            const char* data=LUA->Top() && LUA->GetType(1)==Type::String ? LUA->GetString(1,&len) : nullptr;
            if(!data || len!=sizeof(Renderer::alphaMasks)){
                LUA->PushBool(false);
                LUA->PushString("Wall masks missing or incomplete. Update the PHYSblood Workshop addon.");
                return 2;
            }
            engine=std::make_unique<Renderer>();
            std::memcpy(engine->alphaMasks,data,len);
            engine->start();
        }
    }catch(...){fail();}
    LUA->PushBool(engine&&engine->ready);
    LUA->PushString(engine?engine->status:reason);return 2;
}
LUA_FUNCTION(PBRMap){
    int id=0;
    try{
        if(engine&&LUA->Top()&&LUA->GetType(1)==Type::String){
            unsigned len=0;const char* bytes=LUA->GetString(1,&len);
            id=engine->maps.lookup(bytes,len);
        }else if(engine)id=engine->maps.ready()?int(engine->maps.index.size()):-1;
    }catch(...){}
    LUA->PushNumber(id);
    return 1;
}
LUA_FUNCTION(PBRChannel){
    if(!engine||LUA->Top()!=7)return 0;
    try{
        auto map=engine->maps.get(int(num(LUA,1)));
        if(!map)return 0;
        auto& m=map->height;
        float u=num(LUA,2),v=num(LUA,3),tx=num(LUA,4),ty=num(LUA,5),dx=num(LUA,6),dy=num(LUA,7);
        float rough=map->rough.at(u,v);
        float bias=0,g=0;
        if(m.w){
            float step=std::clamp(1.55f/std::max(.01f,std::hypot(tx*m.w,ty*m.h)),.35f,1.12f);
            auto atUV=[&](float side,float dist){return m.at(u+tx*side+dx*dist,v+ty*side+dy*dist);};
            auto lane=[&](float w){return .58f*atUV(w,.32f)+.29f*atUV(w,.8f)+.13f*atUV(w,1.28f);};
            float l=lane(-step),r=lane(step),mid=lane(0.f);
            float rise=atUV(0,.82f)-atUV(0,0);
            float delta=l-r;
            float turn=std::clamp(delta*5.2f,-1.f,1.f)*sat((std::abs(delta)-.016f)*15.f);
            bias=turn*(1.f+.42f*sat(rise*6));
            g=sat((std::min(l,r)-mid-.015f)*7.f);
        }
        ++engine->maps.hits;
        LUA->PushNumber(bias);LUA->PushNumber(g);LUA->PushNumber(rough);LUA->PushBool(m.w!=0);return 4;
    }catch(...){return 0;}
}
LUA_FUNCTION(Submit){
    if(!engine||LUA->Top()<27){LUA->PushBool(false);return 1;}
    for(int i=24;i<=27;i++)if(LUA->GetType(i)!=Type::Table){LUA->PushBool(false);return 1;}
    bool drawn=false;
    try{
        Input s{};
        auto vec=[&](int i){return V{num(LUA,i),num(LUA,i+1),num(LUA,i+2)};};
        s.id=int(num(LUA,1));s.frame=int(num(LUA,2));s.time=num(LUA,3);
        s.pos=vec(4);s.u=vec(7);s.v=vec(10);s.n=vec(13);
        s.vol=num(LUA,16);s.target=num(LUA,17);s.oxy=num(LUA,18);
        s.bt=int(num(LUA,19));s.wet=num(LUA,20);s.dx=num(LUA,21);s.dy=num(LUA,22);
        if(s.id<1||s.frame<0||s.vol<.01f||s.target<.1f||s.target>100||s.bt<0||s.bt>7||s.n.z<.3f)throw 2;
        for(int i=0;i<Rays;i++){
            s.rr[i]=std::clamp(at(LUA,24,i+1),0.f,150.f);
            s.slope[i]=at(LUA,25,i+1)/std::max(.1f,at(LUA,26,i+1));
        }
        int j=1;
        for(int i:{1,2,3,11,12}){
            auto& x=s.params.c[i];
            x={at(LUA,27,j),at(LUA,27,j+1),at(LUA,27,j+2),at(LUA,27,j+3)};j+=4;
        }
        if(LUA->Top()>=29 && LUA->GetType(28)==Type::Table){
            s.grid=LUA;s.revision=int(num(LUA,29));
        }
        drawn=engine->submit(s);
    }catch(int code){
        if(code==1)fail();else engine->stats.failed++;
    }catch(...){fail();}
    LUA->PushBool(drawn);return 1;
}
LUA_FUNCTION(WallStamp){
    unsigned id=0;
    if(engine&&LUA->Top()>=24)try{
        auto vec=[&](int i){return V{num(LUA,i),num(LUA,i+1),num(LUA,i+2)};};
        Mark s{};
        s.pos=vec(1);s.n=vec(4);s.u=vec(7);
        s.hu=num(LUA,10);s.hv=num(LUA,11);s.u0=num(LUA,12);s.u1=num(LUA,13);
        s.v0=num(LUA,14);s.v1=num(LUA,15);s.flip=num(LUA,16)<0?-1.f:1.f;
        s.mask=int(num(LUA,17));s.bt=int(num(LUA,18));s.h=std::clamp(num(LUA,19),.01f,2.f);
        s.oxygen=sat(num(LUA,20));s.now=num(LUA,21);s.dry=std::clamp(num(LUA,22),.25f,90000.f);
        s.pin=std::clamp(num(LUA,23),.012f,.28f);s.speed=std::clamp(num(LUA,24),0.f,24.f);
        if(s.mask<0||s.mask>=52||s.bt<0||s.bt>7||std::abs(s.n.z)>.66f||
           std::abs(dot(s.n,s.n)-1)>.001f||std::abs(dot(s.u,s.u)-1)>.001f||std::abs(dot(s.n,s.u))>.001f||
           s.hu<.004f||s.hv<.004f||s.hu>42||s.hv>42||dot(s.pos,s.pos)>1e10f)throw 2;
        if(LUA->Top()>=25&&LUA->GetType(25)==Type::Table)s.projection=engine->projection(LUA,25,1);
        id=engine->mark(s);
    }catch(...){engine->ws.errors++;}
    LUA->PushNumber(id);return 1;
}
LUA_FUNCTION(WallDraw){
    if(engine&&LUA->Top()==8)try{
        engine->wallFrameDraw(int(num(LUA,1)),num(LUA,2),{num(LUA,3),num(LUA,4),num(LUA,5)},
         {num(LUA,6),num(LUA,7),num(LUA,8)});
    }catch(...){engine->ws.errors++;engine->clearWalls();engine->wallStep.Reset();}
    return 0;
}
LUA_FUNCTION(WallClear){
    if(engine)try{
        int id=LUA->Top()?int(num(LUA,1)):0;
        engine->clearWalls(unsigned(std::max(id,0)),LUA->Top()>1 && num(LUA,2)>0?1:0);
    }catch(...){engine->ws.errors++;}
    return 0;
}
LUA_FUNCTION(Reset){
    if(engine)engine->clear();return 0;
}
LUA_FUNCTION(EmitMist){
    bool result=false;
    if(engine&&engine->ready&&LUA->Top()==15&&LUA->GetType(15)==Type::Table)try{
        auto vec=[&](int i){return V{num(LUA,i),num(LUA,i+1),num(LUA,i+2)};};
        auto o=vec(1),d=vec(4);
        int n=std::clamp(int(num(LUA,14)),0,6);
        Spray::Plane planes[6]{};
        for(int i=0;i<n;++i){
            int k=i*4;
            planes[i]={{at(LUA,15,k+1),at(LUA,15,k+2),at(LUA,15,k+3)},at(LUA,15,k+4)};
            if(std::abs(dot(planes[i].n,planes[i].n)-1.f)>.02f)throw 2;
        }
        if(dot(o,o)>1.e10f)throw 2;
        result=engine->air.emit(o,d,num(LUA,7),std::clamp(num(LUA,8),10.f,1800.f),
            std::clamp(num(LUA,9),.09f,1.52f),std::clamp(num(LUA,10),0.f,4.5f),
            std::clamp(int(num(LUA,11)),0,7),std::clamp(num(LUA,12),.3f,2.4f),num(LUA,13)>0,planes,n);
    }catch(...){engine->air.errors++;}
    LUA->PushBool(result);return 1;
}
LUA_FUNCTION(MistDraw){
    if(engine&&engine->ready&&engine->alive()&&LUA->Top()==8)try{
        engine->air.draw(engine->api,engine->film,int(num(LUA,1)),num(LUA,2),{num(LUA,3),num(LUA,4),num(LUA,5)},{num(LUA,6),num(LUA,7),num(LUA,8)});
    }catch(...){engine->air.errors++;engine->air.clear(engine->api);}
    return 0;
}
LUA_FUNCTION(MistClear){
    if(engine&&engine->ready&&engine->alive())engine->air.clear(engine->api);
    return 0;
}
LUA_FUNCTION(Report){
    if(!engine){LUA->PushString(reason);return 1;}
    auto& x=engine->stats;char buffer[896];
    snprintf(buffer,sizeof buffer,"%s | tiles %d, frames %d, steps %d, deposits %d, reads %d, busy %d, builds %d, draws %d, invalid %d, peak %.4f, volume %.1f, flow %.4f",engine->status,x.live,x.frames,x.dispatch,x.adds,x.reads,x.busy,x.builds,x.draws,x.failed,x.peak,x.mass,x.flow);
    auto& w=engine->ws;size_t len=strlen(buffer);
    snprintf(buffer+len,sizeof(buffer)-len," | walls marks %u steps %u reads %u builds %u draws %u limit %u edges %u reused %u dry %u errors %u",w.accepted,w.ticks,w.reads,w.builds,w.draws,w.limited,w.edges,w.reused,w.dried,w.errors);
    bool wetWallOK=engine->wetWall&&engine->wetGlaze;auto& p=engine->maps;p.ready();len=strlen(buffer);
    snprintf(buffer+len,sizeof(buffer)-len," | wetWall %d | PBR indexed %zu maps %d samples %u stamps %u grids %u bed %u rough %u range %.3f-%.3f",int(wetWallOK),p.index.size(),p.count,p.hits,p.wall,p.floor,p.bedCells,p.roughCells,p.roughCells?p.minR:0,p.maxR);
    auto& a=engine->air;len=strlen(buffer);
    snprintf(buffer+len,sizeof(buffer)-len," | mist bursts %u droplets %u alive %zu max %u draws %u veil %d capped %u planes %u clipped %u mesh %d errors %u",a.accepted,a.spawned,a.grains.size(),a.high,a.draws,int(a.mist!=nullptr),a.capped,a.planes,a.clipped,int(a.mesh!=nullptr),a.errors);

    LUA->PushString(buffer);return 1;
}
}
GMOD_MODULE_OPEN(){
    LUA->PushSpecial(SPECIAL_GLOB);
    LUA->CreateTable();
    LUA->PushCFunction(OpenGpu);LUA->SetField(-2,"Start");
    LUA->PushCFunction(PBRMap);LUA->SetField(-2,"PBRMap");
    LUA->PushCFunction(PBRChannel);LUA->SetField(-2,"PBRChannel");
    LUA->PushCFunction(Submit);LUA->SetField(-2,"Submit");
    LUA->PushCFunction(Reset);LUA->SetField(-2,"Clear");
    LUA->PushCFunction(WallStamp);LUA->SetField(-2,"WallStamp");
    LUA->PushCFunction(WallDraw);LUA->SetField(-2,"WallDraw");
    LUA->PushCFunction(WallClear);LUA->SetField(-2,"WallClear");
    LUA->PushCFunction(EmitMist);LUA->SetField(-2,"EmitMist");
    LUA->PushCFunction(MistDraw);LUA->SetField(-2,"MistDraw");
    LUA->PushCFunction(MistClear);LUA->SetField(-2,"MistClear");
    LUA->PushCFunction(Report);LUA->SetField(-2,"Info");
    LUA->SetField(-2,"ghmpb_remix");
    LUA->Pop();return 0;
}
GMOD_MODULE_CLOSE(){engine.reset();return 0;}
