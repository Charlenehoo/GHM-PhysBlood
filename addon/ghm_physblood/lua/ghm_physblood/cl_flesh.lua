local G = GHMPB
G.Flesh = G.Flesh or {}
local FL = G.Flesh
local A = G.Anatomy
local U = G.U

FL.gibs = FL.gibs or {}
FL.vessels = FL.vessels or {}
FL.airways = FL.airways or {}
FL.craterWell = FL.craterWell or setmetatable({}, { __mode = "k" })
FL.stats = FL.stats or { severs = 0, stumps = 0, limbs = 0, clones = 0, vessels = 0, airways = 0, craters = 0 }

local REGION = { head = A.NECK, l_upperarm = A.UPPERARM, r_upperarm = A.UPPERARM, l_forearm = A.FOREARM, r_forearm = A.FOREARM,
	l_hand = A.HAND, r_hand = A.HAND, l_thigh = A.THIGH, r_thigh = A.THIGH, l_calf = A.CALF, r_calf = A.CALF,
	l_foot = A.FOOT, r_foot = A.FOOT }
local STRENGTH = { head = 1.6, l_upperarm = 1.3, r_upperarm = 1.3, l_forearm = 1.0, r_forearm = 1.0, l_hand = 0.6, r_hand = 0.6,
	l_thigh = 1.6, r_thigh = 1.6, l_calf = 1.1, r_calf = 1.1, l_foot = 0.7, r_foot = 0.7 }

function FL.Active() return GHMFL ~= nil end

local function Chain(ent, key)
	if GHMFL and GHMFL.Anatomy and GHMFL.Anatomy.Get then
		local ok, sk = pcall(GHMFL.Anatomy.Get, ent)
		if ok and sk and sk.chain and sk.chain[key] and #sk.chain[key] > 0 then return sk.chain[key] end
	end
	local region = REGION[key]
	if key == "head" then region = A.HEAD end
	local side = string.sub(key, 1, 2) == "l_" and -1 or (string.sub(key, 1, 2) == "r_" and 1 or 0)
	local sk = A.GetSkeleton(ent)
	if not sk or not region or not sk.regions[region] then return nil end
	local best, bestDepth
	for _, b in ipairs(sk.regions[region]) do
		if sk.bones[b].side == side then
			local dpt, p = 0, ent:GetBoneParent(b)
			while p and p >= 0 and dpt < 64 do dpt = dpt + 1 p = ent:GetBoneParent(p) end
			if not bestDepth or dpt < bestDepth then best, bestDepth = b, dpt end
		end
	end
	if not best then return nil end
	local out = { best }
	local function kids(b)
		for c = 0, (ent:GetBoneCount() or 0) - 1 do
			if ent:GetBoneParent(c) == b then out[#out + 1] = c kids(c) end
		end
	end
	kids(best)
	return out
end

local function movePiece(ent, gib, chain)
    local wb = G.Wounds.bodies[ent] or G.Wounds.Body(ent)
    if not chain or #chain == 0 then return end
    if G.Wounds.MoveEmitters then G.Wounds.MoveEmitters(ent, gib, chain) end
    if not wb then return end
    local moved = G.Wounds.bodies[gib] or G.Wounds.Body(gib)
    if moved and not moved.splitFrom then
        local selected={}
        for _,id in ipairs(chain) do selected[id]=true end
        local frac=math.Clamp(#chain/math.max(1,ent:GetBoneCount()),.035,.68)
        local split=math.max(0,wb.budget-wb.lostML)*frac
        moved.budget,moved.lostML,moved.splitFrom=split,0,true
        moved.dead,moved.deathTime=true,wb.deathTime or wb.corpseT0 or CurTime()
        moved.flowPhase,moved.flowTime,moved.fleshLinked=wb.flowPhase,wb.flowTime,wb.fleshLinked
        wb.budget=wb.budget-split
        for i=#wb.wounds,1,-1 do
            if selected[wb.wounds[i].bone] then moved.wounds[#moved.wounds+1]=table.remove(wb.wounds,i) end
        end
        for i=#FL.airways,1,-1 do
            local air=FL.airways[i]
            if air.ent==ent and selected[air.bone] then table.remove(FL.airways,i) end
        end
    end
    if not moved then return end
    for i = #FL.vessels, 1, -1 do
        local v = FL.vessels[i]
        if v.ent == ent and v.em then
            for _, em in ipairs(moved.emitters) do
                if v.em == em then table.remove(FL.vessels, i) break end
            end
        end
    end
end

local function OnSever(ent, key, gib)
    if key == "abdomen" and IsValid(gib) and gib.ghmflGore and gib.ghmflGore.bisected then return end
	if not IsValid(ent) or not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return end
	if G.BloodTypeOf(ent) == nil then return end
	FL.stats.severs = FL.stats.severs + 1
	local chain = IsValid(gib) and gib.ghmflGore and gib.ghmflGore.chainBones or Chain(ent,key)
	if not chain or not chain[1] then return end
	local root = chain[1]
	local rm = ent:GetBoneMatrix(root)
	if not rm then return end
	local joint = rm:GetTranslation()
	local parent = ent:GetBoneParent(root)
	local pm = parent and parent >= 0 and ent:GetBoneMatrix(parent)
	local out
	if pm then out = joint - pm:GetTranslation() end
	if not out or out:LengthSqr() < 0.01 then
		local cm = chain[2] and ent:GetBoneMatrix(chain[2])
		out = cm and (cm:GetTranslation() - joint) or Vector(0, 0, 1)
	end
	out:Normalize()
	local S = (STRENGTH[key] or 1) * G.cv.fleshbleed:GetFloat()
	local region = REGION[key] or A.OTHER
	if pm and S > 0 then
		G.Wounds.Stump(ent, parent, joint, out, region, S, false)
		FL.stats.stumps = FL.stats.stumps + 1
	end
	if not IsValid(gib) then return end
	local t = G.BloodTypeOf(ent)
	gib.ghmpbType = t == nil and false or t
	FL.gibs[gib] = true
	if G.Entities.domains[ent] and G.Entities.Clone(ent, gib) then FL.stats.clones = FL.stats.clones + 1 end
	movePiece(ent, gib, chain)
	if S > 0 then
		timer.Simple(0.05, function()
			if not IsValid(gib) then return end
			if not gib:GetBoneMatrix(root) then gib:SetupBones() end
			local gm = gib:GetBoneMatrix(root)
			if not gm then return end
			G.Wounds.Stump(gib, root, gm:GetTranslation(), -out, region, S * 0.6, true)
			FL.stats.limbs = FL.stats.limbs + 1
		end)
	end
	if G.Smear and G.Smear.state then G.Smear.state[gib] = nil end
	if U and U.RefreshCorpses then U.RefreshCorpses() end
end

hook.Add("GHMFL_ClientSever", "ghmpb_flesh", function(ent, key, gib)
	local ok, err = pcall(OnSever, ent, key, gib)
	if not ok then ErrorNoHalt("[GHMPB] GHM FLESH sever: " .. tostring(err) .. "\n") end
end)

function FL.IsGib(e) return IsValid(e) and (e.ghmflGib == true or FL.gibs[e] == true) end

-- (1.26.11) Visceral physiology & deep crater bridge to GHM FLESH 1.19+:
--   * Named severed arteries/veins (carotid, subclavian, brachial, aorta, femoral, vena cava) spawn pressure-coupled
--     PhysBlood arterial emitters + 3D streams modulated in real time by GHMFL's Windkessel pulse & tachycardia BPM.
--   * Punctured lungs & cut airways emit frothy oxygenated (oxy = 1.0) cough sprays that seed bubble rafts on floor pools.
--   * Deep cavernous craters well dark visceral blood from their lowest rim onto the body and floor below.
local function ArterialOn()
    return G.cv.arterial:GetBool() and G.cv.sArtery:GetFloat() > 0
end

local function OnVesselHit(ev)
	if not ev or not IsValid(ev.ent) or not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return false end
	if ev.arterial ~= false and not ArterialOn() then return false end
    local ent = ev.ent
    local bt = G.BloodTypeOf(ent)
    if bt == nil then return false end
	local W = G.Wounds
	if not W or not W.Body or not W.AddEmitter then return false end
	local b = W.Body(ent)
        b.priorityUntil=CurTime()+.32
	if not b then return false end

	local bone = ev.bone or 0
	local wpos = ev.worldPos or ent:WorldSpaceCenter()
	local jdir = ev.jetDir or Vector(0, 0, 1)
	local lp, ln
	if U and U.BoneToLocal then lp, ln = U.BoneToLocal(ent, bone, wpos, jdir) end
	lp = lp or (ev.localPos or Vector(0, 0, 0))
	ln = ln or (ev.localDir or Vector(0, 0, 1))

	local now = CurTime()
	local scale = G.cv.fleshbleed:GetFloat() * (G.cv.bleed and G.cv.bleed:GetFloat() or 1)
	local artMul = math.max(G.cv.sArtery:GetFloat(), 0)
	local mult = math.Clamp((ev.mult or 5.0) / 5.0, 0.5, 2.4)
	local bpm = 85
	if GHMFL and GHMFL.Physio and GHMFL.Physio.VitalsOf then
		local vb = GHMFL.Physio.VitalsOf(ent)
		if vb and vb > 10 then bpm = vb end
	end

	if scale<=0 then return false end
    local isArt = ev.arterial ~= false
	local oxy = ev.aerated and 1.0 or (isArt and 0.98 or 0.48)
	local baseRate = (isArt and 3.8 or 1.9) * mult * scale * (isArt and artMul or 1)
	local baseJet = isArt and (U.RandRange(175, 310) * math.min(math.sqrt(artMul * mult), 1.65)) or nil

	local em = W.AddEmitter(b, {
		kind = isArt and "artery" or "weep", event=ev.event,pellet=ev.pellet,rim=true,
		name = ev.id or "artery",
		bone = bone,
		lpos = lp,
		lnrm = ln,
		rate = baseRate,
		reservoir = (isArt and 95 or 48) * mult * scale,
		stop = now + (isArt and 36 or 22),
		surface = isArt and 0.18 or 0.52,
		radius = math.Clamp((ev.radiusCm or 0.38) * 0.95, 0.28, 0.65),
		pulseHz = bpm / 60,
		art = artMul,
		jet = baseJet,
		oxy = oxy,
		aerated = ev.aerated and true or nil,
	})

	for _,driver in ipairs(FL.vessels) do
        if driver.em==em then return true end
    end
    local perEnt = 0
	for i = #FL.vessels, 1, -1 do
		if FL.vessels[i].ent == ent then
			perEnt = perEnt + 1
			if perEnt >= 2 then table.remove(FL.vessels, i) end
		end
	end
	FL.vessels[#FL.vessels + 1] = {
		ent = ent, btype = bt, bone = bone, lpos = lp, lnrm = ln,
		em = em, baseRate = math.max(em.rate,baseRate), baseJet = baseJet,
		arterial = isArt, oxy = oxy, mult = mult,
		t0 = now, stop = now + (isArt and 24 or 12),
		streamKey = "ghmfl_v_" .. ent:EntIndex() .. "_" .. tostring(ev.idx or math.random(1, 99)),
	}
	if #FL.vessels > 12 then table.remove(FL.vessels, 1) end
	FL.stats.vessels = FL.stats.vessels + 1
	return true
end

local function OnAirwayHit(ev)
	if not ev or not IsValid(ev.ent) or not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return end
	local ent = ev.ent
	local bt = G.BloodTypeOf(ent)
	if bt == nil then return end
	local pos = ev.worldPos or ent:WorldSpaceCenter()
	local dir = ev.dir or Vector(0, 0, 1)
	local bone = ev.bone or 0
	local lp, ln
	if U and U.BoneToLocal then lp, ln = U.BoneToLocal(ent, bone, pos, dir) end
	if G.Wounds and G.Wounds.Spray then
		G.Wounds.Spray({
			pos = pos + dir * 1.0, dir = (dir + Vector(0, 0, 0.22)):GetNormalized(),
			cone = 0.72, count = ev.cervical and 14 or 9, speedMin = 65, speedMax = 195,
			r0 = 0.58, spread = 0.9, owner = ent, oxy = 1.0, btype = bt, stretch = 1.35, spin = 12, mist = 0.9,
		}, 1.0)
	end
	FL.airways[#FL.airways + 1] = {
		ent = ent, btype = bt, bone = bone,
		lpos = lp or Vector(0, 0, 0), lnrm = ln or Vector(0, 0, 1),
		cervical = ev.cervical and true or false,
		nextCough = CurTime() + U.RandRange(0.7, 1.5),
		stop = CurTime() + 18,
	}
	if #FL.airways > 20 then table.remove(FL.airways, 1) end
	FL.stats.airways = FL.stats.airways + 1
end

local physioSubbed = false
local function EnsurePhysioBridge()
	if physioSubbed then return end
	local P = GHMFL and GHMFL.Physio
	if not P or not P.SubscribeVessel or not P.SubscribeAirway then return end
	physioSubbed = true
	P.SubscribeVessel("ghmpb_flesh", OnVesselHit)
	P.SubscribeAirway("ghmpb_flesh", OnAirwayHit)
end

-- Live anatomical bridge from GHM FLESH wounds (GHMFL_ClientWound / GHMFL_ClientBisect):
-- Drives pressurized arterial jets, 3D liquid streams, airway blood coughs, and deep-crater seepage.
local VESSEL_PARTS = {
	neck       = { id = "carotid",    arterial = true,  mult = 8.5, radiusCm = 0.45, chance = 0.72, airway = true, cervical = true },
	chest      = { id = "aorta",      arterial = true,  mult = 7.0, radiusCm = 0.42, chance = 0.48, airway = true, cervical = false },
	l_thigh    = { id = "femoral_l",  arterial = true,  mult = 7.2, radiusCm = 0.40, chance = 0.52 },
	r_thigh    = { id = "femoral_r",  arterial = true,  mult = 7.2, radiusCm = 0.40, chance = 0.52 },
	l_upperarm = { id = "brachial_l", arterial = true,  mult = 4.8, radiusCm = 0.34, chance = 0.38 },
	r_upperarm = { id = "brachial_r", arterial = true,  mult = 4.8, radiusCm = 0.34, chance = 0.38 },
	head       = { id = "temporal",   arterial = true,  mult = 5.5, radiusCm = 0.36, chance = 0.42 },
	abdomen    = { id = "mesenteric", arterial = false, mult = 6.2, radiusCm = 0.42, chance = 0.50 },
	pelvis     = { id = "iliac",      arterial = true,  mult = 5.6, radiusCm = 0.38, chance = 0.36 },
}

local function DownRimVec(nrm)
	local n = nrm or Vector(0, 0, 1)
	local d = Vector(0, 0, -1) - n * (-n.z)
	if d:LengthSqr() > 1e-4 then d:Normalize() return d end
	return Vector(0, 0, -1)
end

local function OnFleshWound(ent, wpos, wnrm, dir, bone, hitPart, kind, s, fatal, amount, seq, pairID, pellet)
	if not IsValid(ent) or not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return end
	if G.BloodTypeOf(ent) == nil then return end
	local K = GHMFL and GHMFL.K
	if not K then return end
	local pen = (kind == K.BULLET or kind == K.SLASH or kind == K.STAB or kind == K.BLAST)
	if not pen then return end
	local now = CurTime()
    local wb=G.Wounds.Body(ent)
    local factor=G.cv.fleshbleed:GetFloat()*G.cv.bleed:GetFloat()*G.cv_sv_bleed:GetFloat()
    if factor<=0 or not wb or wb.lostML>=wb.budget then return end
    wb.fleshLinked=true
    wb.priorityUntil=now+.32
    local point = U.BoneToLocal(ent,bone or 0,wpos) or wpos
    local sites = wb.flSites or {}
    wb.flSites=sites
    local key = bone or hitPart or 0
    for _,site in ipairs(sites) do
        if pairID and site.event==pairID and pellet==site.pellet then return end
        if seq and seq>0 and seq==site.seq then return end
        if not pairID and not seq and now<site.expires and key==site.key and site.pos:DistToSqr(point)<9 then return end
    end
    local cursor=((wb.flCursor or 0)%24)+1
    wb.flCursor=cursor
    sites[cursor]={key=key,pos=point,expires=now+.08,seq=seq,event=pairID,pellet=pellet}
    local sevTag=pairID
    local sev = math.Clamp((s or 1) * (fatal and 1.35 or 1.0), 0.4, 2.6)
	local rimPos = wpos + DownRimVec(wnrm or -dir) * (0.75 + 0.35 * sev)
	local vdef = hitPart and VESSEL_PARTS[hitPart]
	if vdef then
		local pChance = math.min(1.0, vdef.chance * (0.65 + 0.45 * sev) * (kind == K.SLASH and 1.35 or 1.0))
		if math.random() < pChance then
			local jdir = ((wnrm or -dir) * 0.72 + Vector(0, 0, 0.28) - (dir or vector_origin) * 0.18):GetNormalized()
			OnVesselHit({
				ent = ent,
				bone = bone or 0,
				worldPos = rimPos,
				jetDir = jdir,
				id = vdef.id, event=sevTag,pellet=pellet,
				arterial = vdef.arterial,
				aerated = vdef.airway and math.random() < 0.45 or false,
				mult = vdef.mult * math.Clamp(0.65 + 0.35 * sev, 0.7, 1.8),
				radiusCm = vdef.radiusCm,
				idx = math.random(1, 999),
			})
		end
		if vdef.airway and not ent:IsRagdoll() and math.random() < (vdef.cervical and 0.65 or 0.38) * math.min(sev, 1.5) then
			OnAirwayHit({
				ent = ent,
				bone = bone or 0,
				worldPos = wpos,
				dir = wnrm or -dir,
				cervical = vdef.cervical,
			})
		end
	end
	-- Always anchor a subtle rim-adhering trickle to GHM FLESH's lower wound lip so blood streaks down from the wound edge
	local W = G.Wounds
	if W and W.Body and W.AddEmitter and U and U.BoneToLocal then
		local b = W.Body(ent)
        b.priorityUntil=CurTime()+.32
		if b then
			local lp, ln = U.BoneToLocal(ent, bone or 0, rimPos, wnrm or -dir)
			if lp and ln then
				local scale = G.cv.fleshbleed:GetFloat() * (G.cv.bleed and G.cv.bleed:GetFloat() or 1)
				W.AddEmitter(b, {
					kind = "weep", event=sevTag,pellet=pellet,rim=true, bone = bone or 0, lpos = lp, lnrm = ln,
					rate = 0.42 * sev * scale, reservoir = 16 * sev * scale, stop = CurTime() + 42,
					surface = 0.45, radius = 0.18, oxy = 0.82,
				})
			end
		end
	end
end

hook.Add("GHMFL_ClientWound", "ghmpb_flesh_wound", function(ent, wpos, wnrm, dir, bone, hitPart, kind, s, fatal, amount, seq, pairID, pellet)
	local ok, err = pcall(OnFleshWound, ent, wpos, wnrm, dir, bone, hitPart, kind, s, fatal, amount, seq, pairID, pellet)
	if not ok then ErrorNoHalt("[GHMPB] GHM FLESH wound bridge: " .. tostring(err) .. "\n") end
end)

hook.Add("GHMFL_ClientBisect", "ghmpb_flesh_bisect", function(ent, gib, cWorld, nWorld, boneId)
	if not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return end
	local ok, err = pcall(function()
		local n = (nWorld or Vector(0, 0, 1)):GetNormalized()
		if IsValid(gib) and IsValid(ent) and G.BloodTypeOf(ent) ~= nil then
            gib.ghmpbType = G.BloodTypeOf(ent)
            FL.gibs[gib] = true
            local piece = gib.ghmflGore
            if piece and piece.bisected then
                movePiece(ent, gib, piece.chainBones)
                FL.stats.splits=(FL.stats.splits or 0)+1
            end
			timer.Simple(0.04, function()
				if IsValid(gib) then
					G.Wounds.Stump(gib, boneId or 0, cWorld, n, A.PELVIS, 1.2 * G.cv.fleshbleed:GetFloat(), true)
				end
			end)
		end
		if IsValid(ent) and G.BloodTypeOf(ent) ~= nil then
            G.Wounds.Stump(ent, boneId or 0, cWorld, -n, A.ABDOMEN, 1.8 * G.cv.fleshbleed:GetFloat(), false)
        end
	end)
	if not ok then ErrorNoHalt("[GHMPB] GHM FLESH bisect bridge: " .. tostring(err) .. "\n") end
end)

local function WellTraceFilter(e)
	if not IsValid(e) then return true end
	if e:IsWorld() then return true end
	if G.Surfaces and G.Surfaces.IsGround and G.Surfaces.IsGround(e) then return true end
	if e:IsPlayer() or e:IsNPC() or e:IsRagdoll() or e:IsWeapon() or (e.IsNextBot and e:IsNextBot()) then return false end
	local c = e:GetClass()
	if c == "prop_ragdoll" or c == "class C_ClientRagdoll" or c == "gmod_hands" then return false end
	return true
end

local function HandoffEnt(e)
	if not e then return e end
	if IsValid(e) and not e:GetNoDraw() then return e end
	local rag = (IsValid(e.ghmflRagdoll) and e.ghmflRagdoll)
		or (GHMFL and GHMFL.Render and GHMFL.Render.ragOf and IsValid(GHMFL.Render.ragOf[e]) and GHMFL.Render.ragOf[e])
		or (G.Render and G.Render.ragOf and IsValid(G.Render.ragOf[e]) and G.Render.ragOf[e])
	if IsValid(rag) and rag ~= e then return rag end
	return e
end

local function AnchorDownDir(ent, pos, wn)
	if wn.z > 0.9 then
		local out = pos - ent:WorldSpaceCenter()
		out.z = 0
		if out:LengthSqr() > 0.25 then out:Normalize() return out end
		return Vector(1, 0, 0)
	end
	return DownRimVec(wn)
end

local wellTr = { mask = MASK_SOLID, filter = WellTraceFilter, output = {} }
local nextWellScan = 0

local function RimFeed(hole,fallback)
    if G.cv.classicstains:GetBool() then
        if fallback then return hole and .42 or .30, hole and 22 or 12 end
        return hole and .22 or .17, hole and 14 or 9
    end
    local size = math.Clamp(G.cv.stainsize:GetFloat() / .89,.42,3)
    return (hole and .11 or .084)*size, (hole and 3.2 or 1.9)*size*size
end

local metrics = {posed=0,requested=0,drawn=0,film=0,contact=0,free=0,visits=0}
G.PairCounts=metrics

local function outletSurface(ent,a)
    local d=G.Entities and G.Entities.domains[ent]
    if not d or not d.subs then return "skin" end
    local part=string.lower(tostring(a.part or ""))
    local face=part=="head" or part=="neck"
    local extremity=part:find("hand",1,true)
    local best,score="skin",-1
    for _,s in ipairs(d.subs) do
        local p=string.lower(s.path or "")
        local head=s.face or p:find("face",1,true) or p:find("head",1,true)
        local rank=head and (face and 4 or 0) or 1
        if extremity and (p:find("hand",1,true) or p:find("glove",1,true)) then rank=5 end
        if rank>score then
            best,score=s.kind or "skin",rank
            if best=="cloth" and (p:find("denim",1,true) or p:find("jean",1,true)) then best="denim" end
        end
    end
    return best
end

local function Feed(ent,body,a,bt,vel,moving,lying,age)
    local wn=a.nrm
    if not wn or wn:LengthSqr()<.001 then wn=Vector(0,0,1) end
    local dn=AnchorDownDir(ent,a.pos,wn)
    local hole,tip=a.isHole,a.kind=="peelTip"
    local oxy=hole and .58 or .76
    local radius,amount=RimFeed(hole,false)
    local runoff=(tip or a.kind=="tunnelExit") and (hole and 30 or 20) or (hole and 22 or 14)
    if tip then amount=0 end
    local vol=(amount+runoff)*G.Wounds.CorpseFactor(body)
    metrics.requested=metrics.requested+vol
    vol=math.min(vol,((body.budget or 4000)-(body.lostML or 0))*1000)
    if vol<.05 then return end
    if a.posed then metrics.posed=metrics.posed+1 end
    local surface=outletSurface(ent,a)
    local cloth=surface=="cloth" or surface=="denim"
    local bias=surface=="denim" and 1.65 or cloth and 1.36 or surface=="metal" and .42 or 1
    local film=math.min(vol*.82,vol*amount/(amount+runoff)*bias)
    if film>0 and not (G.Entities and G.Entities.Impact and
        G.Entities.Impact(ent,a.pos,wn,dn*48+Vector(0,0,-20),radius*math.sqrt(bias),film,1,0,
            cloth and 1.85 or 2.5,.22,a.bone or U.NearestBone(ent,a.pos) or 0,{btype=bt,oxy=oxy})) then film=0 end
    local free=vol-film
    local contact=0
    if not moving and (wn.z<.25 or lying and age>.8) and G.Surfaces and G.Surfaces.Impact then
        wellTr.start=a.pos+Vector(0,0,1)
        wellTr.endpos=a.pos-Vector(0,0,4)
        util.TraceLine(wellTr)
        local tr=wellTr.output
        if tr.Hit and not tr.StartSolid and not tr.HitSky and tr.HitNormal.z>.5
            and G.Surfaces.Impact(tr.HitPos,tr.HitNormal,Vector(0,0,-50),hole and .9 or .65,
                free,1,0,1.05,.1,tr,oxy,bt) then
            contact,free=free,0
            if G.Surfaces.WellWave then G.Surfaces.WellWave(tr.HitPos,.35) end
            FL.stats.craters=FL.stats.craters+1
        end
    end
    if free>0 then
        local pos=a.pos+wn*.32+dn*.45
        if moving then
            G.Particles.Spawn({pos=pos,vel=vel*.85+wn*10+VectorRand()*12+Vector(0,0,-24),
                r=(free/4.18879)^(1/3),owner=ent,oxy=oxy,btype=bt,stretch=1.45,spin=6,ownerGrace=.2})
        else
            G.Particles.Hang(pos,vel+wn*6+dn*4,free,ent,oxy,bt)
        end
    end
    body.lostML=(body.lostML or 0)+vol*.001
    metrics.film,metrics.free=metrics.film+film,metrics.free+free
    metrics.drawn,metrics.contact=metrics.drawn+vol,metrics.contact+contact
    metrics.visits=metrics.visits+1
end

local function Service(ent,fb,anchors,bt,vel,moving,lying,now,limit,cadence)
    local body=G.Wounds.Body(ent)
    local n=#anchors
    for pass=1,2 do
        local field=pass==1 and "ghmNextRim" or "ghmNextTip"
        local start=fb[field] or 0
        for offset=1,n do
            local idx=(start+offset-1)%n+1
            local a=anchors[idx]
            if a.pos and (a.kind=="peelTip")== (pass==2) then
                local hist=a.hist or a.patch or fb
                local age=a.age or now-(a.bakedAt or a.t0 or fb.touched or now)
                local slot=FL.craterWell[hist]
                local key=a.key or idx
                if age<38 and (not istable(slot) or now>=(slot[key] or 0)) then
                    if not istable(slot) then slot={} FL.craterWell[hist]=slot end
                    slot[key]=now+U.RandRange(.45,.95)*cadence
                    Feed(ent,body,a,bt,vel,moving,lying,age)
                    fb[field]=idx
                    limit=limit-1
                    if limit==0 then return end
                end
            end
        end
    end
end

function FL.Update()
	for e in pairs(FL.gibs) do if not IsValid(e) then FL.gibs[e] = nil end end
	if not FL.Active() or not G.cv.enable:GetBool() or not G.cv.flesh:GetBool() or (G.Lite and G.Lite.on) or G.cv.fleshbleed:GetFloat()<=0 or G.cv.bleed:GetFloat()<=0 or G.cv_sv_bleed:GetFloat()<=0 then return end
	EnsurePhysioBridge()

	local now = CurTime()
	local P = GHMFL and GHMFL.Physio

	-- 1. Modulate severed vessel emitters & 3D streams with live heart-rate / bleed severity (works natively with GHMFL NW2 bleed)
	for i = #FL.vessels, 1, -1 do
		local v = FL.vessels[i]
		local e = HandoffEnt(v.ent)
		if e ~= v.ent then v.ent = e end
		local body=G.Wounds.bodies[e]
        local attached=false
        if body then for _,em in ipairs(body.emitters) do if em==v.em then attached=true break end end end
        if not IsValid(e) or not attached or now>v.stop or (v.arterial and not ArterialOn()) then
			table.remove(FL.vessels, i)
		else
			local age = now - v.t0
			local dead = e:IsRagdoll() and not G.LivingRagdoll(e)
			local press, bpm = 1.0, 96
			local vb0,vp0,vl0,beat=G.Wounds.Pulse(e,now)
            if vb0 then
                press=vp0*(.45+.55*vl0)
                bpm=vb0
            elseif P and P.VitalsOf then
				local vb, vp, vbf = P.VitalsOf(e)
				press = math.Clamp((vp or 1) * (0.45 + 0.55 * (vbf or 1)), 0.05, 1.2)
				if vb and vb > 5 then bpm = vb elseif vb and vb <= 0 then press = press * 0.12 end
			else
				local nwBleed = e.GetNW2Float and e:GetNW2Float("ghmfl_bleed", 0) or 0
				if dead then
					-- Post-mortem pressure decay: 6-9s of fading systolic spurts -> venous ooze
					press = math.Clamp(math.exp(-age / 4.2), 0.08, 1.0)
					bpm = math.max(30, 90 - age * 8)
				else
					local hpFrac = (e.Health and e.GetMaxHealth and e:GetMaxHealth() > 0) and math.Clamp(e:Health() / e:GetMaxHealth(), 0.05, 1) or 0.7
					-- Tachycardia rises as wounded NPC loses health / bleeds heavily
					bpm = math.Clamp(88 + (1 - hpFrac) * 65 + nwBleed * 10, 82, 165)
					press = math.Clamp((0.55 + 0.45 * hpFrac) * math.exp(-age / 24), 0.18, 1.15)
				end
			end
			if v.em then
				v.em.pulseHz = math.max(bpm, 25) / 60
				v.em.rate = v.baseRate * (vb0 and (.45+.55*vl0) or press)
				if v.baseJet then v.em.jet = v.baseJet * (0.35 + 0.65 * press) end
			end
			if v.arterial and ArterialOn() and press > 0.20 and G.Streams and G.Streams.Feed and U and U.BoneToWorld then
				local pulse = beat or (P and P.PulseOf) and P.PulseOf(e, now) or (math.max(0, math.sin(now * bpm / 60 * 6.283)) ^ 1.6)
				if pulse > 0.45 then
					G.Streams.Feed(v.streamKey, function()
						if not IsValid(e) then return nil end
						local wp, wn = U.BoneToWorld(e, v.bone, v.lpos, v.lnrm)
						if not wp or not wn then return nil end
						local sp = (110 + 185 * pulse) * press * math.min(v.mult, 1.8)
						return wp + wn * 0.4, wn * sp + e:GetVelocity()
					end, v.btype, e, math.Clamp(0.68 * v.mult * press, 0.38, 1.45), 0.10)
				end
			end
		end
	end

	-- 2. Frothy oxygenated cough bursts from punctured lungs / cut airways
	for i = #FL.airways, 1, -1 do
		local a = FL.airways[i]
		local e = HandoffEnt(a.ent)
		if e ~= a.ent then a.ent = e end
		if not IsValid(e) or now > a.stop then
			table.remove(FL.airways, i)
		elseif now >= a.nextCough then
			local alive = not (e:IsRagdoll() and not G.LivingRagdoll(e))
			if P and P.VitalsOf then
				local vb = P.VitalsOf(e)
				if vb and vb <= 0 then alive = false end
			end
			if not alive then
				table.remove(FL.airways, i)
			else
				a.nextCough = now + U.RandRange(0.9, 2.0)
				if U and U.BoneToWorld and G.Wounds and G.Wounds.Spray then
					local wp, wn = U.BoneToWorld(e, a.bone, a.lpos, a.lnrm)
					if wp and wn then
						G.Wounds.Spray({
							pos = wp + wn * 0.8, dir = (wn + Vector(0, 0, 0.18)):GetNormalized(),
							cone = 0.68, count = a.cervical and 9 or 6, speedMin = 50, speedMax = 155,
							r0 = 0.54, spread = 0.85, owner = e, oxy = 1.0, btype = a.btype, stretch = 1.25, spin = 10, mist = 0.7,
						}, 0.9)
					end
				end
			end
		end
	end

	-- 3. Couple directly to GHM FLESH Next-Gen 3D carved / deformed mesh anchors (rims, wounds, peeled skin tips, exit tunnels),
	--    falling back cleanly to legacy fb.cr.patches when Next-Gen anchors are unavailable.
	if now >= nextWellScan and GHMFL and GHMFL.Bodies then
		local govP = G.Gov and (G.Gov.p or 0) or 0
		nextWellScan = now + 0.25 + 0.40 * govP
		local anchorCadence = 1 + 1.5 * govP
		local maxAnchors = govP > 0.5 and 3 or 4
		local eye = EyePos()
		local getNgAnchors = GHMFL.NextGen and GHMFL.NextGen.GetBleedAnchors
		for ent, fb in pairs(GHMFL.Bodies) do
			if IsValid(ent) and (fb.ent == nil or fb.ent == ent) and ent:GetPos():DistToSqr(eye) < 1100 * 1100 then
				local ngAnchors = nil
				if getNgAnchors then
					local okNg, resNg = pcall(getNgAnchors, ent)
					if okNg and istable(resNg) and #resNg > 0 then ngAnchors = resNg end
				end
				local patches = fb and fb.cr and fb.cr.patches
				if ngAnchors or (patches and #patches > 0) then
					local bt = G.BloodTypeOf(ent)
					if bt ~= nil then
						local vel = ent:GetVelocity()
						local moving = vel:Length2DSqr() > 256
						local lying = ent:IsRagdoll() and not G.LivingRagdoll(ent)
						if ngAnchors then
							Service(ent,fb,ngAnchors,bt,vel,moving,lying,now,maxAnchors,anchorCadence)
                  elseif patches and #patches > 0 then
							for pi = 1, math.min(#patches, 8) do
								local p = patches[pi]
								if p and p.built and not p.dead and ((p.holes or 0) > 0 or #(p.wounds or {}) >= 1) then
									local prevT = FL.craterWell[p]
									local nextT = type(prevT) == "number" and prevT or 0
									local age = now - (p.bakedAt or fb.touched or now)
									if age < 35 and now >= nextT then
										local bm = p.ref and ent:GetBoneMatrix(p.ref)
										if bm and p.centre then
											FL.craterWell[p] = now + U.RandRange(0.35, 0.85)
											local wp = bm * p.centre
											local wn = (wp - ent:WorldSpaceCenter())
											if wn:LengthSqr() > 1e-4 then wn:Normalize() else wn = Vector(0, 0, 1) end
											local dn = AnchorDownDir(ent, wp, wn)
											local rimLow = wp + dn * math.Clamp((p.r or 3) * 0.82, 1.4, 3.8)
											local isHole = (p.holes or 0) > 0
											local oxy = isHole and 0.56 or 0.72
											if G.Entities and G.Entities.Impact then
												local radius, amount = RimFeed(isHole,true)
                    G.Entities.Impact(ent, rimLow, wn, dn * 50 + Vector(0, 0, -25), radius, amount, 1, 0, 1.85, 0.2, p.ref, { btype = bt, oxy = oxy })
											end
											local directPool = false
											local maxGap = 4.0
											if not moving and (wn.z < 0.25 or (lying and age > 0.8)) then
												wellTr.start = rimLow + Vector(0, 0, 1)
												wellTr.endpos = rimLow - Vector(0, 0, maxGap + 1.5)
												util.TraceLine(wellTr)
												local r = wellTr.output
												local gap = (r and r.Hit) and (rimLow.z - r.HitPos.z) or math.huge
												if r and r.Hit and not r.StartSolid and not r.HitSky and r.HitNormal.z > 0.5 and gap < maxGap and G.Surfaces and G.Surfaces.Impact then
													local runoffScale = (wn.z < 0.25 and gap < 4.0) and 1.0 or 0.55
													G.Surfaces.Impact(r.HitPos, r.HitNormal, Vector(0, 0, -50), (isHole and 0.9 or 0.65) * (0.75 + 0.25 * runoffScale),
														(isHole and 26 or 14) * runoffScale, 1, 0, 1.05, 0.1, r, isHole and 0.54 or 0.68, bt)
													if G.Surfaces.WellWave then G.Surfaces.WellWave(r.HitPos, 0.35 * runoffScale) end
													FL.stats.craters = FL.stats.craters + 1
													directPool = true
												end
											end
											if not directPool then
												local dropPos = rimLow + wn * 0.6 + dn * 0.8
												if moving and G.Particles and G.Particles.Spawn then
													-- Wounded moving NPC sheds velocity-inheriting drips from every open crater
													G.Particles.Spawn({
														pos = dropPos, vel = vel * 0.85 + wn * 10 + VectorRand() * 14 + Vector(0, 0, -25),
														r = U.RandRange(1.2, 2.0), owner = ent, oxy = oxy, btype = bt,
														stretch = 1.45, spin = 6, ownerGrace = 0.2,
													})
												elseif G.Particles and G.Particles.Hang then
													G.Particles.Hang(dropPos, vel + wn * 6 + dn * 4, isHole and 28 or 18, ent, oxy, bt)
												elseif G.Particles and G.Particles.Spawn then
													G.Particles.Spawn({
														pos = dropPos, vel = vel * 0.4 + wn * 6 + Vector(0, 0, -18),
														r = U.RandRange(1.0, 1.6), owner = ent, oxy = oxy, btype = bt,
														stretch = 1.2, spin = 4, ownerGrace = 0.2,
													})
												end
											end
										end
									end
								end
							end
						end
					end
				end
			end
		end
	end
end

function FL.Clear()
	FL.gibs = {}
	FL.vessels = {}
	FL.airways = {}
end
