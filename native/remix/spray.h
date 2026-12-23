struct Spray {
    struct Plane {V n;float d;};
    struct Cloud {
        V origin;float born;
        Plane planes[6];
        int count;
        bool active;
    };
    struct Grain {
        V v,wind,offset;
        float tau,life,size;
        int emitter,level;
        bool veil;
    };
    std::array<Cloud,32> bursts{};
    std::vector<Grain> grains;
    std::vector<Vert> solid,haze;
    std::vector<uint32_t> solidIdx,hazeIdx;
    remixapi_MeshHandle mesh=nullptr;
    std::array<remixapi_MeshHandle,4> flight{};
    unsigned head=0;
    remixapi_MaterialHandle mist=nullptr;
    unsigned seed=873991,spawned=0,accepted=0,draws=0,errors=0,capped=0,clipped=0,high=0,planes=0;

    int frame=-1;
    float random(){
        seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;
        return float(seed>>8)/16777216.f;
    }
    void release(remixapi_Interface& api){
        for(auto& h:flight)if(h){api.DestroyMesh(h);h=nullptr;}
        mesh=nullptr;
    }
    void clear(remixapi_Interface& api){
        release(api);grains.clear();frame=-1;
        for(auto& b:bursts)b.active=false;
    }
    void init(remixapi_Interface& api,const fs::path& root){
        auto path=(root/L"air_transmission.dds").wstring();
        if(!fs::is_regular_file(path))return;
        remixapi_MaterialInfoTranslucentEXT veil{};
        veil.sType=REMIXAPI_STRUCT_TYPE_MATERIAL_INFO_TRANSLUCENT_EXT;
        veil.transmittanceTexture=path.c_str();veil.refractiveIndex=1.007f;
        veil.transmittanceColor={1,1,1};veil.transmittanceMeasurementDistance=.10f;
        veil.thinWallThickness_hasvalue=1;veil.thinWallThickness_value=.10f;
        remixapi_MaterialInfo material{};
        material.sType=REMIXAPI_STRUCT_TYPE_MATERIAL_INFO;
        material.pNext=&veil;material.hash=0x47484D5052580206ULL;
        material.spriteSheetRow=material.spriteSheetCol=1;
        material.filterMode=2;material.wrapModeU=material.wrapModeV=3;
        if(api.CreateMaterial(&material,&mist)!=0)mist=nullptr;
        grains.reserve(2048);solid.reserve(12288);solidIdx.reserve(49152);
        haze.reserve(8064);hazeIdx.reserve(34560);
    }
    bool emit(V o,V d,float now,float speed,float cone,float amount,int type,float scale,bool breath,const Plane* clip,int n){
        if(amount<=0||dot(d,d)<.00001f)return false;
        int idx=0;
        while(idx<int(bursts.size())&&bursts[idx].active)++idx;
        int nDrops=std::clamp(int(38+amount*142),18,370),nVeils=mist?std::clamp(int(2+amount*5),2,12):0;
        if(idx==int(bursts.size())||grains.size()+nVeils+16>2048){++capped;return true;}
        nDrops=std::min(nDrops,2048-int(grains.size())-nVeils);
        auto& b=bursts[idx];b.active=true;b.origin=o;b.born=now;b.count=n;planes+=n;
        for(int i=0;i<n;++i)b.planes[i]=clip[i];
        d=d.unit();V right=cross(d,std::abs(d.z)<.94f?V{0,0,1}:V{0,1,0}).unit(),up=cross(right,d);
        for(int i=0;i<nVeils+nDrops;++i){
            bool fog=i<nVeils;
            float a=2*Pi*random(),spread=std::sqrt(random())*cone;
            V axis=d*std::cos(spread)+(right*std::cos(a)+up*std::sin(a))*std::sin(spread);
            float coarse=random();coarse*=coarse;
            float tau=(.009f+.028f*coarse)*(breath?.75f:1.f);
            V drift={random()*5-2.5f,random()*5-2.5f,random()*3-(breath?2.5f:5.5f)-coarse*9};
            V v=axis*(speed*(.33f+.64f*random()));
            V off=axis*(.12f+.45f*random());
            float life=(fog?.58f+.62f*random():.26f+.63f*random())*(breath?1.12f:1.f);
            float size=fog?scale*(3.2f+3.1f*random()):(.065f+.091f*coarse)*std::sqrt(scale);
            grains.push_back({v,drift,off,tau,life,size,idx,type?7+type:(breath?7:5),fog});
        }
        spawned+=nDrops;accepted++;high=std::max(high,unsigned(grains.size()));
        return true;
    }
    static void vertex(std::vector<Vert>& list,V p,V n,float u,float v){
        list.emplace_back();
        auto& t=list.back();
        t.position[0]=p.x;t.position[1]=p.y;t.position[2]=p.z;
        t.normal[0]=n.x;t.normal[1]=n.y;t.normal[2]=n.z;
        t.texcoord[0]=u;t.texcoord[1]=v;t.color=0xffffffff;
    }
    void bead(V p,float size,V axis,float elong,int level){
        V a=cross(axis,std::abs(axis.z)<.95f?V{0,0,1}:V{0,1,0}).unit(),b=cross(axis,a);
        unsigned first=unsigned(solid.size());
        for(V n:{axis,axis*(-1),a,b,a*(-1),b*(-1)})
            vertex(solid,p+n*(size*(solid.size()<first+2?elong:1.f)),n,.061f+size*.62f,(level*64+49.f)/1024.f);
        for(unsigned j=0;j<4;++j){
            unsigned u=first+2+j,v=first+2+(j+1)%4;
            solidIdx.insert(solidIdx.end(),{first,u,v,first+1,v,u});
        }
    }
    void wisp(V p,float radius,V n,float alpha,int level){
        V a=cross(n,std::abs(n.z)<.95f?V{0,0,1}:V{0,1,0}).unit(),b=cross(n,a);
        unsigned base=unsigned(haze.size());
        float row=(level+.5f)/16.f;
        vertex(haze,p,n,alpha,row);
        for(unsigned k=0;k<2;k++){
            for(unsigned j=0;j<10;j++){
                float angle=j*(2*Pi/10);
                V radial=a*std::cos(angle)+b*(.81f*std::sin(angle));
                vertex(haze,p+radial*(radius*(k?1.f:.46f)),n,k?.001f:alpha*.53f,row);
                unsigned l=base+1+j,r=base+1+(j+1)%10;
                if(k)hazeIdx.insert(hazeIdx.end(),{l,l+10,r,r,l+10,r+10});
                else hazeIdx.insert(hazeIdx.end(),{base,l,r});
            }
        }
    }
    void draw(remixapi_Interface& api,remixapi_MaterialHandle film,int fr,float now,V eye,V view){
        if(frame==fr)return;
        frame=fr;
        if(grains.empty()){release(api);return;}
        solid.clear();solidIdx.clear();haze.clear();hazeIdx.clear();
        for(auto& b:bursts)b.active=false;
        size_t keep=0;
        for(auto& g:grains){
            auto& b=bursts[g.emitter];
            float t=now-b.born;
            if(t<0||t>=g.life)continue;
            float q=t/g.life,travel=g.tau*(1-std::exp(-t/g.tau));
            V p=b.origin+g.offset+g.v*travel+g.wind*(t-travel);
            float radius=g.size*(g.veil?(.27f+1.06f*std::sqrt(q)):std::sqrt(sat((1-q)*1.5f)));
            float space=radius;
            for(int j=0;j<b.count;++j)space=std::min(space,dot(p,b.planes[j].n)-b.planes[j].d);
            if(space<=.001f){clipped++;continue;}
            b.active=true;
            V toEye=eye+p*(-1);
            if(dot(toEye,view)<-.24f&&dot(toEye,toEye)<2500*2500){
                if(g.veil){
                    float opacity=.78f*(1-q)*(1-q)*sat(t*42+.22f);
                    if(opacity>.004f&&dot(toEye,toEye)>space*space)wisp(p,space,toEye.unit(),opacity,g.level);
                }else if(space>.003f)bead(p,space,g.v.unit(),1+1.7f*std::exp(-t/.036f),g.level);
            }
            if(&g!=&grains[keep])grains[keep]=g;
            ++keep;
        }
        grains.resize(keep);
        if(solid.empty()&&haze.empty()){release(api);return;}
        remixapi_MeshInfoSurfaceTriangles surfaces[2]{};unsigned count=0;
        auto fill=[&](auto& v,auto& i,remixapi_MaterialHandle mat){
            if(i.empty())return;
            auto& part=surfaces[count++];
            part.vertices_values=v.data();part.vertices_count=v.size();part.indices_values=i.data();part.indices_count=i.size();part.material=mat;
        };
        fill(solid,solidIdx,film);fill(haze,hazeIdx,mist);
        remixapi_MeshInfo info{};
        info.sType=REMIXAPI_STRUCT_TYPE_MESH_INFO;info.hash=0x47484D4149520000ULL|(head&7);
        info.surfaces_values=surfaces;info.surfaces_count=count;
        remixapi_MeshHandle fresh=nullptr;
        if(api.CreateMesh(&info,&fresh)||!fresh){errors++;release(api);return;}
        auto& pending=flight[head++%flight.size()];
        if(pending)api.DestroyMesh(pending);
        pending=fresh;mesh=fresh;
        remixapi_InstanceInfo instance{};
        instance.sType=REMIXAPI_STRUCT_TYPE_INSTANCE_INFO;instance.mesh=mesh;
        instance.transform.matrix[0][0]=instance.transform.matrix[1][1]=instance.transform.matrix[2][2]=1;
        instance.doubleSided=1;

        if(api.DrawInstance(&instance))errors++;else ++draws;

    }
};
