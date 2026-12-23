#pragma once
#include <fstream>
#include <future>
#include <chrono>
#include <unordered_map>
#include <unordered_set>
#include <charconv>
#include <string_view>
#define XXH_INLINE_ALL
#include "xxhash.h"

namespace relief {
using Key=uint64_t;
struct Assets {
    fs::path h,r;
    bool conflict=false;
};
using Index=std::unordered_map<Key,Assets>;
static fs::path inside(const fs::path& dir, std::string_view ref,const char* ext){
    if(ref.empty()||ref.size()>768||ref.find_first_of("\\:")!=ref.npos||ref.find('\0')!=ref.npos)return {};
    auto rel=fs::u8path(ref.begin(),ref.end());
    if(rel.has_root_path()||rel.extension()!=ext)return {};
    auto path=dir;
    for(const auto& part:rel){
        if(part==L".")continue;
        if(part==L".."||part.empty()||part.native().back()==L' '||part.native().back()==L'.')return {};
        path/=part;
        DWORD attr=GetFileAttributesW(path.c_str());
        if(attr==INVALID_FILE_ATTRIBUTES||(attr&FILE_ATTRIBUTE_REPARSE_POINT))return {};
    }
    return fs::is_regular_file(path)?path:fs::path{};
}
struct Reader {
    Index index;
    std::unordered_set<std::wstring> seen;
    size_t budget=48u<<20;
    static std::string_view asset(std::string_view text,std::string_view name){
        auto pos=text.find(name);
        if(pos==text.npos)return {};
        pos=text.find_first_not_of(" \t=",pos+name.size());
        if(pos==text.npos||text[pos]!='@')return {};
        auto end=text.find('@',pos+1);
        if(end==text.npos)return {};
        return text.substr(pos+1,end-pos-1);
    }
    void read(const fs::path& file,int depth=0){
        if(file.empty()||depth>8||seen.size()>=512||!seen.insert(file.native()).second)return;
        size_t size=fs::file_size(file);
        if(!size||size>budget||size>(8u<<20))return;
        budget-=size;
        std::string bytes(size,'\0');
        if(!std::ifstream(file,std::ios::binary).read(bytes.data(),size))return;
        std::string_view t(bytes);
        auto dir=file.parent_path();
        auto sub=t.find("subLayers");
        if(sub!=t.npos){
            auto e=t.find(']',sub);
            if(e!=t.npos&&e-sub<65536){
                auto p=t.find('@',sub);
                while(p<e){
                    auto end=t.find('@',p+1);
                    if(end>=e)break;
                    read(inside(dir,t.substr(p+1,end-p-1),".usda"),depth+1);
                    p=t.find('@',end+1);
                }
            }
        }
        constexpr std::string_view token="\"mat_";
        for(auto p=t.find(token);p!=t.npos && index.size()<16384;){
            auto a=p+token.size(),b=t.find('"',a);
            if(b==t.npos)break;
            p=t.find(token,b+1);
            if(b==a||b-a>16)continue;
            Key k=0;
            auto res=std::from_chars(t.data()+a,t.data()+b,k,16);
            if(res.ec!=std::errc{}||res.ptr!=t.data()+b||!k)continue;
            auto block=t.substr(b,p==t.npos?t.npos:p-b);
            auto end=block.find("\n        }");
            if(end!=block.npos) block=block.substr(0,end);
            auto ht=asset(block,"inputs:height_texture"),rt=asset(block,"inputs:reflectionroughness_texture");
            if(ht.empty()&&rt.empty())continue;
            Assets src{inside(dir,ht,".dds"),inside(dir,rt,".dds")};
            if(src.h.empty()&&src.r.empty())continue;
            auto added=index.emplace(k,src);
            Assets& prior=added.first->second;
            if(!added.second&&(prior.h!=src.h||prior.r!=src.r))prior.conflict=true;
        }
    }
};
static Index scan(fs::path mods){
    Reader r;
    try{
        for(auto& d:fs::directory_iterator(mods)){
            DWORD attr=GetFileAttributesW(d.path().c_str());
            if(!(attr&FILE_ATTRIBUTE_DIRECTORY)||(attr&FILE_ATTRIBUTE_REPARSE_POINT)||d.path().filename()==L"ghm_physblood")continue;
            try{r.read(inside(d.path(),"mod.usda",".usda"));}catch(...){}
        }
    }catch(...){}
    return std::move(r.index);
}

struct Plane {
    int w=0,h=0;
    std::vector<uint8_t> pixels;
    float mean=.5f;
    bool load(const fs::path& f){
        if(f.empty())return false;
        std::ifstream in(f,std::ios::binary);
        uint32_t v[37]{};
        if(!in.read((char*)v,128)||v[0]!=0x20534444||v[1]!=124||v[19]!=32||v[3]>16384||v[4]>16384||!v[3]||!v[4]||(v[28]&0xfe00))return false;
        bool bc4=v[21]==0x31495441 || v[21]==0x55344342;
        int offset=128;
        if(v[21]==0x30315844){
            if(!in.read((char*)(v+32),20)||v[33]!=3||v[35]!=1||(v[34]&4))return false;
            offset=148;
            bc4=v[32]==80;
            if(!bc4&&v[32]!=61)return false;
        }else if(!bc4)return false;
        int x=v[4],y=v[3],levels=std::clamp(int(v[7]),1,15);
        while((x>256||y>256)&&levels-->1){
            offset+=bc4?((x+3)/4)*((y+3)/4)*8:x*y;
            x=std::max(1,x/2);y=std::max(1,y/2);
        }
        if(x>512||y>512||x<4||y<4)return false;
        in.seekg(offset);
        std::vector<uint8_t> data(x*y);
        if(bc4){
            std::vector<uint8_t> raw(((x+3)/4)*((y+3)/4)*8);
            if(!in.read((char*)raw.data(),raw.size()))return false;
            size_t k=0;
            for(int j=0;j<y;j+=4)for(int i=0;i<x;i+=4,k+=8){
                int a=raw[k],b=raw[k+1],n=(a>b?7:5);
                int lut[8]={a,b,0,0,0,0,0,255};
                for(int l=1;l<n;l++)lut[l+1]=((n-l)*a+l*b+n/2)/n;
                uint64_t bits=0;std::memcpy(&bits,&raw[k+2],6);
                for(int q=0;q<16;q++,bits>>=3){
                    int xx=i+q%4,yy=j+q/4;
                    if(xx<x&&yy<y)data[yy*x+xx]=uint8_t(lut[bits&7]);
                }
            }
        }else if(!in.read((char*)data.data(),data.size()))return false;
        unsigned total=0;for(auto val:data)total+=val;
        mean=float(total)/(255*data.size());
        pixels=std::move(data);w=x;h=y;return true;
    }
    float at(float u,float v)const{
        if(!w||!std::isfinite(u)||!std::isfinite(v))return mean;
        float x=(u-std::floor(u))*w-.5f,y=(v-std::floor(v))*h-.5f;
        int a=int(std::floor(x)),b=int(std::floor(y));
        float dx=x-a,dy=y-b;
        int i=(a+w)%w,j=((b+h)%h)*w,ii=(i+1)%w,jj=(j+w)%(w*h);
        return (((1-dx)*pixels[j+i]+dx*pixels[j+ii])*(1-dy)+((1-dx)*pixels[jj+i]+dx*pixels[jj+ii])*dy)/255;
    }
};
struct Profile {
    Plane height,rough;
    float bed(float u,float v)const{return height.at(u,v)-height.mean;}
};
struct Projection {
    const Profile* map=nullptr;
    float x=0,y=0,du=0,dv=0,eu=0,ev=0;
    void sample(float a,float b,float& h,float& r)const{
        float u=x+du*a+eu*b,v=y+dv*a+ev*b;
        h=map->bed(u,v);r=map->rough.at(u,v);
    }
};
struct Cache {
    std::future<Index> work;
    Index index;
    std::array<Profile,64> planes;
    std::unordered_map<Key,int> ids;
    int count=0;
    unsigned hits=0,wall=0,floor=0,bedCells=0,roughCells=0;
    float minR=1,maxR=0;
    void begin(fs::path mods){try{work=std::async(std::launch::async,scan,mods);}catch(...){}}
    bool ready(){
        if(!work.valid())return true;
        if(work.wait_for(std::chrono::milliseconds(0))!=std::future_status::ready)return false;
        try{index=work.get();}catch(...){}
        return true;
    }
    const Profile* get(int id)const{return id>0&&id<=count?&planes[id-1]:nullptr;}
    int lookup(const char* data,unsigned len){
        if(!ready())return -1;
        if(!data||len<8||len>2097152||index.empty())return 0;
        for(Key k:{Key(XXH64(data,len,0)),Key(XXH3_64bits(data,len))}){
            auto it=index.find(k);
            if(it==index.end()||it->second.conflict)continue;
            auto& src=it->second;
            auto old=ids.find(k);
            if(old!=ids.end())return old->second;
            if(count==int(planes.size()))return 0;
            Profile p;
            p.height.load(src.h);p.rough.load(src.r);
            if(!p.height.w&&!p.rough.w){ids[k]=0;continue;}
            planes[count]=std::move(p);
            ids[k]=++count;return count;
        }
        return 0;
    }
};
}
