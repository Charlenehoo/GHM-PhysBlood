local G=GHMPB
local R={}
G.Remix=R
R.Version=G.Version
R.stats={projected=0,fallback=0,draws=0,poses=0}
function R.Detected()
    return (type(RemixConfig)=="table" and type(RemixConfig.GetConfigVariable)=="function" and
           (type(RemixLight)=="table" or type(RemixMaterial)=="table"))
        or (file.Exists("rtx.conf","BASE_PATH") and file.Exists("dxvk.conf","BASE_PATH")
           and file.Exists("remixlua/cl/remixapi/cl_remix_map_configs.lua","LUA"))
end
function R.Wanted()
    local mode=G.cv.rendermode:GetInt()
    return mode==3 or (mode==0 and R.Detected())
end

local materials={}
function R.Get(name,tex)
    local m=materials[name]
    if m then return m end
    m=CreateMaterial("ghmpb_rx1_"..name,"UnlitGeneric",{
        ["$basetexture"]=tex or ("ghm_physblood/remix/"..name),
        ["$nocull"]="1", ["$vertexcolor"]="0", ["$vertexalpha"]="0",
        ["$translucent"]="1"
    })
    materials[name]=m
    return m
end
function R.Type(bt)
    return (bt and bt>=0 and bt<=7) and math.floor(bt) or 0
end
function R.Decal(shape,bt,scale)
    local key='decal_'..shape..R.Type(bt)
    local m=materials[key]
    if not m then
        m=CreateMaterial("ghmpb_rxbody_"..key,"VertexLitGeneric",{
            ["$basetexture"]="ghm_physblood/remix/"..shape..R.Type(bt), ["$decal"]="1",
            ["$translucent"]="1", ["$decalscale"]=scale
        })
        materials[key]=m
    end
    return m
end
concommand.Add("ghmpb_remix_info",function()
    local L=G.Lite
    local s,p,b=L.Counts()
    MsgN(string.format("[GHMPB] RTX Remix detected %s | active %s | renderer %d | %d stains, %d pools, %d bodies",
        tostring(R.Detected()),tostring(L.remix),G.cv.rendermode:GetInt(),s,p,b))
    MsgN("[GHMPB] ",R.GPUInfo())
end)

local U=G.U
local function getIndex(m)
    if m.ghmpbIndex then return m.ghmpbIndex end
    local ix={}
    local tri=m.triangles or {}
    for i=1,#tri-2,3 do
        for j=i,i+2 do
            local w=tri[j].weights
            if w and w[1] then
                local b=w[1].bone
                local list=ix[b]
                if not list then list={} ix[b]=list end
                if list[#list]~=i then list[#list+1]=i end
            end
        end
    end
    m.ghmpbIndex=ix
    return ix
end
local function project(ent,shape,bt,pos,n,size,bone)
    local body=G.Lite.bodies[ent]
    if not body or not n or n:LengthSqr()<.01 then return false end
    bone=bone or U.NearestBone(ent,pos)
    if not bone then return false end
    local model=ent:GetModel()
    local meshes,binds=U.GetCachedModelMeshes(model)
    if not meshes or not binds or not binds[bone] or not binds[bone].matrix then return false end
    local lp,ln=U.BoneToLocal(ent,bone,pos,n)
    if not lp or not ln then return false end
    local toBind=binds[bone].matrix:GetInverse()
    local anchor=toBind*lp
    local normal=(toBind*(lp+ln)-anchor):GetNormalized()
    local right=normal:Angle():Right()/size
    local up=right:Cross(normal)
    local verts={}
    local function vertex(v)
        local d=v.pos-anchor
        local u=.5+d:Dot(right)
        local t=.5+d:Dot(up)
        return u,t,d:Dot(normal)
    end
    local function add(v,u,t)
        local data={u=u,t=t,p=Vector()}
        for _,w in ipairs(v.weights) do
            local bind=binds[w.bone]
            if bind and bind.matrix and w.weight>0 then
                local p=bind.matrix*(v.pos+normal*.078)
                data[#data+1]={w.bone,p.x,p.y,p.z,w.weight}
            end
        end
        if #data==0 then error('missing skin weights') end
        verts[#verts+1]=data
    end
    local depth=math.min(2,.65+.24*size)
    for _,m in ipairs(meshes) do
        local mat=string.lower(m.material or "")
        if not mat:find("eyeball",1,true) and not mat:find("mouth",1,true) then
            local tri=m.triangles
            local index=getIndex(m)[bone]
            if index then
                for _,j in ipairs(index) do
                    local a,b,c=tri[j],tri[j+1],tri[j+2]
                    local u,v,d=vertex(a)
                    local s,t,h=vertex(b)
                    local x,y,z=vertex(c)
                    if math.min(u,s,x)<=1 and math.max(u,s,x)>=0 and math.min(v,t,y)<=1 and math.max(v,t,y)>=0
                       and math.max(d,h,z)>-depth and math.min(d,h,z)<depth
                       and a.weights and b.weights and c.weights and (not a.normal or a.normal:Dot(normal)>.05) then
                        add(a,u,v) add(b,s,t) add(c,x,y)
                        if #verts>=768 then break end
                    end
                end
            end
        end
        if #verts>=768 then break end
    end
    if #verts==0 then return false end
    local list=body.rxMarks or {}
    if #list>=42 then
        local idx
        for i,item in ipairs(list) do if not item.keep then idx=i break end end
        if not idx and shape~="bwound" then return true end
        table.remove(list,idx or 1)
    end
    list[#list+1]={model=model,mat=R.Get(shape..R.Type(bt)),verts=verts,keep=shape=="bwound"}
    list.cache=nil
    body.rxMarks=list
    R.stats.projected=R.stats.projected+1
    return true
end
function R.Project(...)
    local ok,result=pcall(project,...)
    if ok and result then return true end
    R.stats.fallback=R.stats.fallback+1
    if not ok and R.stats.fallback==1 then MsgN("[GHMPB] RTX projection fallback ",result) end
    return false
end

local function batchMarks(list,model)
    local batches={model=model,bones={},groups={},valid=false}
    for _,item in ipairs(list) do
        if item.model==model then
            local group=batches.groups[item.mat]
            if not group then group={} batches.groups[item.mat]=group end
            for _,v in ipairs(item.verts) do
                for _,w in ipairs(v) do
                    local b=w[1]
                    local frame=batches.bones[b]
                    if not frame then frame={} batches.bones[b]=frame end
                    w.frame=frame
                end
                group[#group+1]=v
            end
        end
    end
    list.cache=batches
    return batches
end
local function skin(group)
    for i=1,#group,3 do
        for j=i,i+2 do
            local v=group[j]
            local px,py,pz=0,0,0
            for _,w in ipairs(v) do
                local m=w.frame
                local x,y,z,k=w[2],w[3],w[4],w[5]
                px=px+(m[1]*x+m[2]*y+m[3]*z+m[4])*k
                py=py+(m[5]*x+m[6]*y+m[7]*z+m[8])*k
                pz=pz+(m[9]*x+m[10]*y+m[11]*z+m[12])*k
            end
            v.p:SetUnpacked(px,py,pz)
        end
        local a,b,c=group[i],group[i+1],group[i+2]
        local n=a.n or Vector()
        local x,y,z=a.p:Unpack()
        local bx,by,bz=b.p:Unpack()
        local cx,cy,cz=c.p:Unpack()
        bx,by,bz=bx-x,by-y,bz-z
        cx,cy,cz=cx-x,cy-y,cz-z
        n:SetUnpacked(by*cz-bz*cy,bz*cx-bx*cz,bx*cy-by*cx)
        n:Normalize()
        a.n,b.n,c.n=n,n,n
    end
end
local function drawMarks(ent,list)
    local mdl=ent:GetModel()
    local batch=list.cache
    if not batch or batch.model~=mdl then batch=batchMarks(list,mdl) end
    local dirty=not batch.valid
    batch.valid=false
    for bone,frame in pairs(batch.bones) do
        local m=ent:GetBoneMatrix(bone)
        if not m then return end
        for row=1,3 do
            local base=4*(row-1)
            for col=1,4 do
                local idx=base+col
                local f=m:GetField(row,col)
                if f~=frame[idx] then frame[idx]=f dirty=true end
            end
        end
    end
    for mat,group in pairs(batch.groups) do
        if dirty then skin(group) end
        render.SetMaterial(mat)
        mesh.Begin(MATERIAL_TRIANGLES,#group/3)
        for _,v in ipairs(group) do
            mesh.Position(v.p)
            mesh.Normal(v.n)
            mesh.TexCoord(0,v.u,v.t)
            mesh.Color(255,255,255,255)
            mesh.AdvanceVertex()
        end
        mesh.End()
        R.stats.draws=R.stats.draws+1
    end
    if dirty then R.stats.poses=R.stats.poses+1 end
    batch.valid=true
end
function R.DrawBodies(eye)
    for ent,b in pairs(G.Lite.bodies) do
        if b.rxMarks and IsValid(ent) and not ent:GetNoDraw() and not ent:IsDormant()
           and (ent~=LocalPlayer() or ent:ShouldDrawLocalPlayer())
           and ent:GetPos():DistToSqr(eye)<9000000 and U.InViewPos(ent:WorldSpaceCenter(),ent:BoundingRadius()) then
            drawMarks(ent,b.rxMarks)
        end
    end
end

local rim={0,.44,.76,.93,.983,1}
local tilt={0,.004,.014,.032,.105,.27}
local rise={.146,.146,.143,.138,.119,.068}
local function edge(p,steps)
    local wave={}
    local phase=(p.pos.x*.317+p.pos.y*.173+p.pos.z*.067)%6.2831853
    for j=1,steps do
        local a=(j-1)*6.2831853/steps
        local r=.864+.056*math.sin(3*a+phase)+.042*math.sin(5*a-phase*2)+.026*math.cos(9*a+phase)+.012*math.sin(13*a-phase)
        wave[j]={dir=p.U*math.cos(a)+p.V*math.sin(a),scale=r}
    end
    return wave
end
function R.PoolMesh(p,mat,cols)
    local n=#p.rr
    local steps=n*3
    local wave=p.rxEdge
    if not wave then wave=edge(p,steps) p.rxEdge=wave end
    local center=p.pos+p.n*rise[1]
    local m=Mesh(mat)
    mesh.Begin(m,MATERIAL_TRIANGLES,steps*(2*#rim-3))
    local ok,err=pcall(function()
        local push,normal,uv,color,nextV=mesh.Position,mesh.Normal,mesh.TexCoord,mesh.Color,mesh.AdvanceVertex
        local function emit(pos,nrm,u,v)
            push(pos) normal(nrm) uv(0,u,v) color(255,255,255,255) nextV()
        end
        local c=cols[1]
        local prev,cur={},{}
        for j=0,steps do
            local w=wave[j%steps+1]
            local a=math.floor(j/3)%n+1
            local b=a%n+1
            local f=(j%3)/3
            local radius=(p.rr[a]*(1-f)+p.rr[b]*f)*w.scale
            local slope=((p.hz[a] or 0)*(1-f)+(p.hz[b] or 0)*f)/math.max(p.ok[a]*(1-f)+p.ok[b]*f,.1)
            local d=w.dir
            local dv=.006*math.cos(j*6.2831853/steps)
            for k=2,#rim do
                local t=cur[k] or {}
                local r=radius*rim[k]
                t.pos=p.pos+d*r+p.n*(rise[k]+slope*r)
                t.nrm=(p.n+d*tilt[k]):GetNormalized()
                t.u=cols[k].u
                t.v=cols[k].v+dv*rim[k]
                cur[k]=t
            end
            if j>0 then
                emit(center,p.n,c.u,c.v)
                local a,b=prev[2],cur[2]
                emit(a.pos,a.nrm,a.u,a.v) emit(b.pos,b.nrm,b.u,b.v)
                for k=3,#rim do
                    local x,y=prev[k],cur[k]
                    emit(a.pos,a.nrm,a.u,a.v) emit(x.pos,x.nrm,x.u,x.v) emit(y.pos,y.nrm,y.u,y.v)
                    emit(a.pos,a.nrm,a.u,a.v) emit(y.pos,y.nrm,y.u,y.v) emit(b.pos,b.nrm,b.u,b.v)
                    a,b=x,y
                end
            end
            cur,prev=prev,cur
        end
    end)
    mesh.End()
    if not ok then m:Destroy() error(err,0) end
    return m
end


local native
local attempted=false
local nextId=0
local cv=CreateClientConVar("ghmpb_remix_gpu","1",true,false,"Use the optional PHYSblood GPU floor and wall solvers and native Remix mesh submission (0 off, 1 auto, 2 force when using the live RTX toggle)",0,2)
local state="not loaded"
local checked=-1
local rt=true
local function enabled()
    if not G.Lite or not G.Lite.remix or not cv:GetBool() or not system.IsWindows() or not jit or jit.arch~="x64" then return false end
    if not RemixConfig or not RemixConfig.GetConfigVariable then return false end
    if cv:GetInt()==2 then return true end
    local now=RealTime()
    if checked<now then
        local ok,value=pcall(RemixConfig.GetConfigVariable,"rtx.enableRaytracing")
        local v=string.lower(tostring(value))
        rt=ok and (v=="true" or v=="1")
        checked=now+2
    end
    return rt
end
local function start()
    if attempted then return native end
    attempted=true
    if not file.Exists("lua/bin/gmcl_ghmpb_remix_win64.dll","GAME") then
        state="Compatibility mode. Get the x64 Remix pack under Quality for GPU effects."
        return
    end
    local ok,err=pcall(require,"ghmpb_remix")
    if not ok or not ghmpb_remix or not ghmpb_remix.Start then state=tostring(err or "missing interface") return end
    local masks=file.Read("data_static/ghmpb/remix/walls.dat","GAME")
    local ready,detail=ghmpb_remix.Start(masks)
    state=tostring(detail)
    if ready then native=ghmpb_remix end
    MsgN("[GHMPB] RTX GPU ",state)
    return native
end
hook.Add("InitPostEntity","ghmpb_remix_prepare",function()
    timer.Simple(1,function() if enabled() then start() end end)
end)
function R.GPUInfo()
    if cv:GetInt()==0 then return "GPU pools off" end
    if not enabled() then return "GPU pools waiting for ray tracing" end
    return native and native.Info() or state
end
function R.ClearGPU()
    if native then native.Clear() end
end
cvars.AddChangeCallback("ghmpb_remix_gpu",function()
    R.ClearGPU()
    attempted=false
    native=nil
    state="disabled or waiting for ray tracing"
end,"ghmpb_remix_solver")
hook.Add("ShutDown","ghmpb_remix_cleanup",R.ClearGPU)
local floorBank,wallBank
local relief=CreateClientConVar("ghmpb_remix_relief","1",true,false,"Use local Remix replacement height and roughness maps to guide blood flow. Changes affect new impacts.",0,1)
local coeff={}
function R.NativePool(p,now)
    if p.n.z<.7 or not enabled() or not start() then return false end
    if not p.rxId then nextId=nextId+1 p.rxId=nextId end
    local sf=G.Surface[p.rxSurface or "sealed"] or G.Surface.sealed
    local cv=G.cv
    local thick=cv.thickness:GetFloat()
    if G.ThickPools() then thick=math.min(thick*G.THICK_POOLS_PIN,4.5) end
    local visc=cv.viscosity:GetFloat()
    local dry=math.max(.001,G.DryTime())
    coeff[1],coeff[2],coeff[3],coeff[4]=sf.mu*visc*.58,(.5+2.2*sf.pin)*thick/1.6,math.max(sf.hret,.02)*1.6,sf.hdry
    coeff[5],coeff[6],coeff[7],coeff[8]=sf.lift*math.sqrt(thick),sf.liftk,G.DryMult(sf)/dry*(sf.dryk or 1),sf.kabs*G.SoakMult()
    coeff[9],coeff[10],coeff[11],coeff[12]=sf.cap,sf.pressPin*.55,math.Clamp(visc*1.42,.3,5),.5
    coeff[13],coeff[14],coeff[15],coeff[16]=cv.coag:GetBool() and (4.8/G.CoagTime()) or 0,G.CLOT_VISC or 30,G.CLOT_PIN or 4,math.Clamp(cv.crust:GetFloat(),0,.95)
    coeff[17],coeff[18],coeff[19],coeff[20]=-1,0,0,thick-1
    floorBank(p)
    local a,b,c,d=p.pos,p.U,p.V,p.n
    local wet=math.Clamp((p.wetUntil-now-dry*.12)/(dry*.4),0,1)
    return native.Submit(p.rxId,FrameNumber(),now,a.x,a.y,a.z,b.x,b.y,b.z,c.x,c.y,c.z,d.x,d.y,d.z,
      p.vol,p.rT,p.oxy or .75,R.Type(p.btype),wet,p.rxX or 0,p.rxY or 0,0,p.rr,p.hz,p.ok,coeff,p.rxGrid,p.rxGridId or 0)
end


local walls=CreateClientConVar("ghmpb_remix_walls","1",true,false,"Layered wall impacts and vertical films with the native PHYSblood Remix module",0,1)
local function wallReady()
    return walls:GetBool() and enabled() and start() and native.WallStamp
end
function R.ForgetWalls(through,group)
    if native and native.WallClear then native.WallClear(through or 0,group or 0) end
end
cvars.AddChangeCallback("ghmpb_remix_walls",function() R.ForgetWalls() end,"ghmpb_wall_reset")
local aerosol=CreateClientConVar("ghmpb_remix_aerosol","1",true,false,"Render airborne blood mist in the native RTX pass",0,1)
local planes={}
local airTrace={mask=MASK_SOLID_BRUSHONLY,output={}}
local airUntil=0
local function clipPlane(pos,ray,n)
    airTrace.start,airTrace.endpos=pos,pos+ray
    local tr=util.TraceLine(airTrace) or airTrace.output
    if not tr.HitWorld or tr.StartSolid or tr.HitSky then return n end
    local normal=tr.HitNormal
    local d=normal:Dot(tr.HitPos)
    if normal:Dot(pos)<d then return n end
    for i=1,n*4,4 do
        if planes[i]*normal.x+planes[i+1]*normal.y+planes[i+2]*normal.z>.999 and math.abs(planes[i+3]-d)<.05 then return n end
    end
    local i=n*4+1
    planes[i],planes[i+1],planes[i+2],planes[i+3]=normal.x,normal.y,normal.z,d
    return n+1
end
function R.ClearAir()
    airUntil=0
    if native and native.MistClear then native.MistClear() end
end
cvars.AddChangeCallback("ghmpb_remix_aerosol",R.ClearAir,"ghmpb_air_mode")
cvars.AddChangeCallback("ghmpb_mist",R.ClearAir,"ghmpb_air_mist")
function R.Aerosol(pos,dir,speed,cone,amount,bt,breath,scale)
    if not aerosol:GetBool() or not G.cv.mist:GetBool() or not G.cv.enable:GetBool()
        or not enabled() or not start() or not native.EmitMist then return false end
    if amount<=0 or pos:DistToSqr(EyePos())>2500*2500 then return true end
    local d=dir and dir:LengthSqr()>.0001 and dir:GetNormalized() or Vector(0,0,1)
    local ax=d:Angle()
    local radius=math.min(1.45,math.max(.12,cone))
    local reach=math.Clamp(speed*.042+6,10,86)
    local forward=d*(reach*math.cos(radius))
    local right,up=ax:Right()*(reach*math.sin(radius)),ax:Up()*(reach*math.sin(radius))
    local n=clipPlane(pos,d*reach,0)
    n=clipPlane(pos,forward+right,n)
    n=clipPlane(pos,forward-right,n)
    n=clipPlane(pos,forward+up,n)
    n=clipPlane(pos,forward-up,n)
    n=clipPlane(pos,Vector(0,0,-24),n)
    local now=CurTime()
    local ok=native.EmitMist(pos.x,pos.y,pos.z,d.x,d.y,d.z,now,speed,cone,amount,R.Type(bt),scale or 1,breath and 1 or 0,n,planes)
    if ok then airUntil=now+1.6 end
    return ok
end
function R.DrawAir(now,eye)
    if airUntil==0 then return end
    if now>airUntil or not enabled() or not native or not native.MistDraw then R.ClearAir() return end
    local f=EyeAngles():Forward()
    native.MistDraw(FrameNumber(),now,eye.x,eye.y,eye.z,f.x,f.y,f.z)
end
function R.DrawWalls(now,eye)
    if not wallReady() then return end
    local forward=EyeAngles():Forward()
    native.WallDraw(FrameNumber(),now,eye.x,eye.y,eye.z,forward.x,forward.y,forward.z)
end
local function mobility()
    return math.Clamp(G.cv.runspeed:GetFloat()*G.cv.runs:GetFloat()/math.max(.3,G.cv.viscosity:GetFloat()),0,4)*5.5
end
function R.WallStain(s,h,wetMul,pos,n,u,tr)
    if not wallReady() or (s.cell~=7 and math.min(s.hu,s.hv)<.09) or math.max(s.hu,s.hv)>42 then return end
    local depth=math.Clamp((h or .23)*(s.cell==7 and 2.25 or 1.2),s.cell==7 and .22 or .13,s.cell==7 and 1.06 or 1.8)
    local bank=wallBank(pos,n,u,tr)
    if bank then
        return native.WallStamp(s.x,s.y,s.z,s.nx,s.ny,s.nz,s.ux,s.uy,s.uz,s.hu,s.hv,s.u0,s.u1,s.v0,s.v1,s.flip,
            s.cell,R.Type(s.btype),depth,s.oxy,s.t,s.wetUntil-s.t,(wetMul or 1)<1 and .18 or .054,mobility(),bank)
    end
    return native.WallStamp(s.x,s.y,s.z,s.nx,s.ny,s.nz,s.ux,s.uy,s.uz,s.hu,s.hv,s.u0,s.u1,s.v0,s.v1,s.flip,
        s.cell,R.Type(s.btype),depth,s.oxy,s.t,s.wetUntil-s.t,(wetMul or 1)<1 and .18 or .054,mobility())
end
function R.WallSplat(q,n,u,w,h,tex,mirror,sf)
    if not wallReady() or w>42 or h>42 then return end
    local id=tonumber(string.match(tex,"bp(%d+)$"))
    if not id or id<1 or id>36 then return end
    local bt=tonumber(string.match(tex,"/t(%d+)_bp")) or 0
    if mirror then u=-u end
    local bank=wallBank(q,n,u,nil,true)
    if bank then
        return native.WallStamp(q.x,q.y,q.z,n.x,n.y,n.z,u.x,u.y,u.z,w,h,-1,1,-1,1,mirror and -1 or 1,
            15+id,R.Type(bt),.64,.77,CurTime(),G.DryTime()*.85,(sf and sf.hret) or .045,mobility(),bank)
    end
    return native.WallStamp(q.x,q.y,q.z,n.x,n.y,n.z,u.x,u.y,u.z,w,h,-1,1,-1,1,mirror and -1 or 1,
        15+id,R.Type(bt),.64,.77,CurTime(),G.DryTime()*.85,(sf and sf.hret) or .045,mobility())
end
local maps,order={},{}
local byte,band,shr,floor=string.byte,bit.band,bit.rshift,math.floor
local function word(s,i) local a,b=byte(s,i+1,i+2) return a+256*b end
local function long(s,i) return word(s,i)+65536*word(s,i+2) end
local function readMap(f,match)
    local header=f:Read(80)
    if not header or #header~=80 or header:sub(1,4)~="VTF\0" or long(header,4)~=7 then return end
    local minor=long(header,8)
    local w,h=word(header,16),word(header,18)
    local levels=byte(header,57)
    local fmt=long(header,52)
    if w<1 or h<1 or w>16384 or h>16384 or levels<1 or levels>16 or word(header,24)~=1
        or band(long(header,20),0x4000)~=0 or (minor>=2 and word(header,63)>1) then return end
    local block=fmt==13 and 8 or ((fmt==14 or fmt==15) and 16)
    local bpp=(fmt==0 or fmt==12 or fmt==16) and 4 or ((fmt==2 or fmt==3) and 3)
    if not block and not bpp then return end
    local offset=long(header,12)
    if minor>=3 then
        local count=long(header,68)
        if count>64 or count<1 then return end
        local dir=f:Read(count*8)
        offset=nil
        for i=0,(count-1)*8,8 do
            if long(dir,i)==48 then offset=long(dir,i+4) break end
        end
    else
        local a,b=byte(header,62,63)
        if a*b>0 and long(header,57)~=13 then return end
        offset=offset+math.ceil(a/4)*math.ceil(b/4)*8
    end
    if not offset or offset<64 then return end
    local choice
    local candidates={}
    for level=levels-1,0,-1 do
        local x,y=math.max(1,shr(w,level)),math.max(1,shr(h,level))
        local len=block and math.ceil(x/4)*math.ceil(y/4)*block or x*y*bpp
        if len>2097152 then break end
        local mip={w=x,h=y,block=block,bpp=bpp,swap=fmt==3 or fmt==12 or fmt==16,len=len,offset=offset}
        if len<=262144 and math.max(x,y)<=512 then choice=mip end
        if match and level<5 then candidates[#candidates+1]=mip end
        offset=offset+len
    end
    if not choice or offset>f:Size() then return end
    f:Seek(choice.offset)
    choice.data=f:Read(choice.len)
    if not choice.data or #choice.data~=choice.len then return end
    for i=#candidates,1,-1 do
        local m=candidates[i]
        if m.offset+m.len<=f:Size() then
            local data=choice.data
            if m~=choice then f:Seek(m.offset) data=f:Read(m.len) end
            if data and #data==m.len then
                local id=native.PBRMap(data)
                if id>0 then choice.relief=id break end
            end
        end
    end
    choice.checked=match
    return choice
end
local function mapData(tex)
    local name=string.lower(tex:GetName() or ""):gsub("\\","/"):gsub("^materials/",""):gsub("%.vtf$","")
    if name=="" or name:find("..",1,true) or name:find("^/") or name:find("[:*?]") then return end
    local match=native and native.PBRMap and relief:GetBool() and native.PBRMap()>0
    local cached=maps[name]
    if cached==false or (cached and (not match or cached.checked)) then return cached end
    local f=file.Open("materials/"..name..".vtf","rb","GAME")
    local map=false
    if f then
        local ok,result=pcall(readMap,f,match)
        f:Close()
        map=ok and result or false
    end
    if not cached then
        if #order>=16 then maps[table.remove(order,1)]=nil end
        order[#order+1]=name
    end
    maps[name]=map
    return map
end
local function intensity(c)
    return shr(c,11)*(.24/31)+band(shr(c,5),63)*(.66/63)+band(c,31)*(.10/31)
end
local function pixel(m,x,y)
    x,y=x%m.w,y%m.h
    local d=m.data
    if not m.block then
        local k=(x+y*m.w)*m.bpp
        local a,b,c=byte(d,k+1,k+3)
        if m.swap then a,c=c,a end
        return (.24*a+.66*b+.10*c)/255
    end
    local i=(floor(x/4)+floor(y/4)*math.ceil(m.w/4)+1)*m.block-8
    local code=band(shr(byte(d,i+5+y%4),2*(x%4)),3)
    local a,b=word(d,i),word(d,i+2)
    if code==0 then return intensity(a) end
    if code==1 then return intensity(b) end
    local t=(m.block==8 and a<=b) and .5 or (code-1)/3
    return intensity(a)*(1-t)+intensity(b)*t
end
local function sample(m,x,y)
    local u,v=floor(x),floor(y)
    local a,b=x-u,y-v
    return (pixel(m,u,v)*(1-a)+pixel(m,u+1,v)*a)*(1-b)+(pixel(m,u,v+1)*(1-a)+pixel(m,u+1,v+1)*a)*b
end
local function guideReady()
    return G.cv.surfbump:GetBool() and G.cv.wicking:GetFloat()>0 and G.BspTex and wallReady()
end
hook.Add("PostCleanupMap","ghmpb_wall_cache",function() maps,order={},{} end)
hook.Add("InitPostEntity","ghmpb_wall_map",function()
    timer.Simple(.03,function()
        if R.Wanted() and cv:GetBool() and G.cv.surfbump:GetBool() and G.BspTex and not G.BspTex.state then G.BspTex.Start() end
    end)
end)
local faceCache=setmetatable({},{__mode="k"})
local function materialBank(pos,n,info)
    if not info or not info.HitTexture or info.HitWorld==false then return end
    local B=G.BspTex
    local uv=B.Lookup(pos,n,info.HitTexture) or B.Lookup(pos,-n,info.HitTexture)
    if not uv then return end
    local key=uv
    if faceCache[key] then return faceCache[key] end
    local mat=Material(info.HitTexture)
    if not mat or mat:IsError() then return end
    local tex=mat:GetTexture("$basetexture")
    if not tex or tex:IsError() then return end
    local m=mapData(tex)
    if not m then return end
    local transform=mat:GetMatrix("$basetexturetransform")
    if transform then
        local a,b=transform:GetField(1,1),transform:GetField(1,2)
        local c,d=transform:GetField(2,1),transform:GetField(2,2)
        if math.abs(a*d-b*c)>1e-8 then
            uv={s=uv.s*a+uv.t*b,t=uv.s*c+uv.t*d,
                so=uv.so*a+uv.to*b+transform:GetField(1,4),to=uv.so*c+uv.to*d+transform:GetField(2,4)}
        end
    end
    local bank={uv=uv,m=m}
    if m.checked and m.relief then faceCache[key]=bank end
    return bank
end

local function allowRelief()
    return native and native.PBRMap and relief:GetBool() and G.cv.surfbump:GetBool() and
           G.BspTex and G.BspTex.state=="ready" and native.PBRMap()>0
end
local worldProbe={mask=MASK_SOLID_BRUSHONLY,output={}}
local function findFace(pos,n)
    worldProbe.start,worldProbe.endpos=pos+n*.55,pos-n*.55
    local tr=util.TraceLine(worldProbe) or worldProbe.output
    if tr.HitWorld and not tr.StartSolid and tr.HitNormal:Dot(n)>.97 then return tr end
end
local function projection(grid,i,g,pos,u,v)
    local uv=g.uv
    grid[i]=g.m.relief
    grid[i+1],grid[i+2]=pos:Dot(uv.s)+uv.so,pos:Dot(uv.t)+uv.to
    grid[i+3],grid[i+4]=u:Dot(uv.s),u:Dot(uv.t)
    grid[i+5],grid[i+6]=v:Dot(uv.s),v:Dot(uv.t)
end
local stampUV={}
wallBank=function(pos,n,u,tr,probe)
    if not pos or not allowRelief() then return end
    if not tr and probe then tr=findFace(pos,n) end
    local g=materialBank(pos,n,tr)
    if g and g.m.relief then
        projection(stampUV,1,g,pos,u,n:Cross(u))
        return stampUV
    end
end
local serial=0
floorBank=function(p)
    if p.rxProbe and p.rT<=p.rxProbe then return end
    if not p.rxWorld or not allowRelief() then return end
    local span=math.max(p.rT*1.22,1.9)
    local single=p.rT<=2
    local grid={single and 0 or 3/span}
    local any=false
    for j=0,(single and 0 or 48) do
        local pos=single and p.pos or (p.pos+p.U*((j%7-3)*span/3)+p.V*((math.floor(j/7)-3)*span/3))
        local tr=findFace(pos,p.n)
        local g=tr and materialBank(pos,p.n,tr)
        local i=j*7+2
        if g and g.m.relief then
            projection(grid,i,g,p.pos,p.U,p.V)
            any=true
        else
            grid[i]=0
        end
    end
    p.rxProbe=single and 2 or p.rT*1.25
    serial=serial+1
    p.rxGrid=any and grid or nil
    p.rxGridId=any and serial or 0
end
local function channel(h,g)
    local uv,m=g.uv,g.m
    if m.relief and native and native.PBRChannel and relief:GetBool() then
        local bias,groove,rough,hasHeight=native.PBRChannel(m.relief,h.pos:Dot(uv.s)+uv.so,h.pos:Dot(uv.t)+uv.to,
            h.T:Dot(uv.s),h.T:Dot(uv.t),h.D:Dot(uv.s),h.D:Dot(uv.t))
        if rough then
            h.rxRough=rough
            local stats=G.Runs.stats
            if hasHeight then stats.relief=(stats.relief or 0)+1 end
            if math.abs(bias)>.12 then stats.bankTurns=(stats.bankTurns or 0)+1 end
            return bias,groove
        end
    end
    local dx,dy=h.D:Dot(uv.s)*m.w,h.D:Dot(uv.t)*m.h
    local tx,ty=h.T:Dot(uv.s)*m.w,h.T:Dot(uv.t)*m.h
    local width=math.Clamp(1.25/math.max(.1,math.sqrt(tx*tx+ty*ty)),.22,.69)
    local a=(h.pos:Dot(uv.s)+uv.so)*m.w-.5+dx*.38
    local b=(h.pos:Dot(uv.t)+uv.to)*m.h-.5+dy*.38
    local mid=sample(m,a,b)
    local l=sample(m,a-tx*width,b-ty*width)
    local r=sample(m,a+tx*width,b+ty*width)
    local contrast=math.max(0,math.max(l,r,mid)-math.min(l,r,mid)-.025)
    local bias=math.Clamp((l-r)*5.8,-1,1)*math.min(1,contrast*13)
    local groove=math.Clamp((math.min(l,r)-mid-.02)*8,0,1)
    return bias,groove
end
local probe={mask=MASK_SOLID_BRUSHONLY,output={}}
local function recess(h,side)
    local p=h.pos+h.D*.47+h.T*side
    probe.start,probe.endpos=p+h.N*.6,p-h.N*.56
    local tr=util.TraceLine(probe)
    if tr and tr.HitWorld and not tr.StartSolid and tr.HitNormal:Dot(h.N)>.85 then
        return math.Clamp((tr.Fraction*1.16-.6)*3,-1,1)
    end
    return 0
end
local budgetFrame,probes=-1,0
function R.WallSteer(h,ds,theta)
    if math.abs(h.N.z)>=.6 or not guideReady() then return theta end
    local B=G.BspTex
    if not B.state then B.Start() end
    if B.state=="ready" and (h.rxInfo~=h.info or (h.rxBank and not h.rxBank.m.checked and allowRelief())) then
        h.rxInfo=h.info
        h.rxRough,h.rxTurn,h.rxBias,h.rxGroove=nil,nil,nil,nil
        h.rxBank=materialBank(h.pos,h.N,h.info)
        h.rxNext=0
    end
    local stats=G.Runs.stats
    if h.dist>=(h.rxNext or 0) then
        if h.rxBank then
            h.rxBias,h.rxGroove=channel(h,h.rxBank)
            stats.sampled=(stats.sampled or 0)+1
        else
            local fr=FrameNumber()
            if fr~=budgetFrame then budgetFrame,probes=fr,0 end
            if probes>=6 then return theta end
            probes=probes+1
            h.rxBias,h.rxGroove=recess(h,.33)-recess(h,-.33),0
        end
        h.rxNext=h.dist+(h.rxBank and .16 or .42)
    end
    if math.abs(h.rxBias or 0)<.025 and (h.rxGroove or 0)<.025 then h.rxTurn=nil return theta end
    local strength=math.min(G.cv.wicking:GetFloat(),1.5)
    local target=math.Clamp(theta*(1-.72*(h.rxGroove or 0))+(h.rxRough and .68 or .49)*strength*(h.rxBias or 0),-1.00,1.00)
    local angle=h.rxTurn or theta
    angle=angle+(target-angle)*math.min(1,ds*6.2)
    h.rxTurn=angle
    if math.abs(angle-theta)>.14 then stats.guided=(stats.guided or 0)+1 end
    return angle
end
