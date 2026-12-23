-- GHM PhysBlood 1.26.7 (Claude, Cowork chat, 2026-10-27): the Crisis Response Blood splats drawn by PhysBlood itself.
--
-- GHM: "the decals disappear, I know it's an engine issue, but can we do something about it". Engine decals are
-- limited (mp_decals, 200 in multiplayer; r_decals in single player) and the engine also removes a decal when newer
-- ones cover it, so splats vanished while the shooting went on. On the world, the splats are now meshes PhysBlood keeps
-- and draws (in both renderers): the same textures, drawn with the Modulate shader (the wall times twice the texture,
-- blending to no change where the texture is clear - what DecalModulate does), laid on the surface in a 6 x 6 grid of
-- cells that each follow the surface and are left out where it ends (edges, corners, steps), so a splat does not hang
-- in the air. They stay until "splats kept" (ghmpb_splats_kept) is used up, the oldest going first, and ghmpb_clear
-- removes them. On props and brush entities (they move) the splats stay engine decals.
-- As meshes they can also turn: along the way the blood travelled (stretched up to 2x at a glancing hit), else at any
-- angle, and mirrored at random.
local G = GHMPB
G.SplatMesh = G.SplatMesh or {}
local SM = G.SplatMesh
local U = G.U
local abs, max, min = math.abs, math.max, math.min

local cvOn = CreateClientConVar("ghmpb_splat_mesh", "1", true, false, "GHM PhysBlood: draw the Crisis Response splats on the world itself, so they do not vanish (the engine's decal limit); 0 = engine decals", 0, 1)
local cvKeep = CreateClientConVar("ghmpb_splats_kept", "3000", true, false, "GHM PhysBlood: how many Crisis Response splats stay on the world when PhysBlood draws them (the oldest go first)", 100)
SM.cvOn, SM.cvKeep = cvOn, cvKeep
SM.stats = SM.stats or { laid = 0, missed = 0, cells = 0, baked = 0, removed = 0 }
SM.open = SM.open or {}
SM.batches = SM.batches or {}
SM.total = SM.total or 0

function SM.On() return cvOn:GetBool() end

-- (2.1.0) Per-pixel wall blood shader (wallblood_ps30) replacing flat Modulate CRB splats (convar fallback: ghmpb_wall_shader 0)
local wallShOK = nil
function SM.ShaderReady()
	if G.cv and G.cv.wallshader and not G.cv.wallshader:GetBool() then return false end
	if G.Lite and G.Lite.on then return false end
	local GPU = G.GPU
	if not GPU or not GPU.Shader or GPU.isDX11 then return false end
	if wallShOK == nil then
		local rel = "shaders/fxc/" .. GPU.Shader("wallblood_ps30") .. ".vcs"
		wallShOK = file.Exists(rel, "GAME") or file.Exists("garrysmod/" .. rel, "BASE_PATH")
	end
	return wallShOK == true
end

local modMats = {}
local shaderMats = {}
local shaderRes = {}
local probeBound = setmetatable({}, { __mode = "k" })
local blurBound = setmetatable({}, { __mode = "k" })
local matTabBound = setmetatable({}, { __mode = "k" })

function SM.RebuildMats()
	wallShOK = nil
	modMats = {}
	shaderMats = {}
	shaderRes = {}
	probeBound = setmetatable({}, { __mode = "k" })
	blurBound = setmetatable({}, { __mode = "k" })
	matTabBound = setmetatable({}, { __mode = "k" })
end

local function ModMat(tex)
    if G.Lite and G.Lite.remix then return G.Remix.Get("wall_"..string.gsub(tex,"[^%w]","_"),tex) end
	local m = modMats[tex]
	if m == nil then
		m = CreateMaterial and CreateMaterial("ghmpb_splat_" .. string.gsub(tex, "[^%w]", "_"), "Modulate", {
			["$basetexture"] = tex,
			["$mod2x"] = "1",
			["$vertexcolor"] = "1",
			["$vertexalpha"] = "1",
			["$decal"] = "1",
			["$nocull"] = "1",
		}) or false
		if m and m.IsError and m:IsError() then m = false end
		modMats[tex] = m
	end
	return m
end

local shaderMatN = 0
local function WallShaderMat(tex, bumpTex)
	local GPU = G.GPU
	local bname = (bumpTex and bumpTex.GetName) and bumpTex:GetName() or "vgui/white"
	local key = tex .. "|" .. bname
	local m = shaderMats[key]
	if m == nil then
		shaderMatN = shaderMatN + 1
		local fbBlurName = (GPU.FBBlur and GPU.FBBlur():GetName()) or "_rt_FullFrameFB"
		m = GPU.Mat("wbs_" .. shaderMatN, "world_vs30", "wallblood_ps30", {
			["$basetexture"] = tex,
			["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
			["$texture2"] = bname, ["$linearread_texture2"] = 1,
			["$texture3"] = "ghm_physblood/probe_default", ["$linearread_texture3"] = 1,
			["$texture4"] = fbBlurName, ["$linearread_texture4"] = 1,
			["$texture5"] = GPU.MatTable():GetName(), ["$linearread_texture5"] = 1,
			["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
			["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1,
		}, true)
		if m and m.IsError and m:IsError() then
			m = false
		else
			local bt = m and m:GetTexture("$basetexture")
			local res = (bt and bt.Width and bt:Width() > 0) and bt:Width() or 512
			shaderRes[m] = res
		end
		shaderMats[key] = m
	end
	return m
end

function SM.PrepareWall()
	return WallShaderMat("vgui/white")
end
local GRID = 6
local BAKE_N, BAKE_T = 12, 2.0
local tr = { mask = MASK_SOLID_BRUSHONLY }
local CORNER_U = { -1, 1, 1, -1 }
local CORNER_V = { -1, -1, 1, 1 }
local flatZ = { 0, 0, 0, 0 }

local function OpenFor(m, isShader, nrm, alb, rough)
	local o = SM.open[m]
	if not o then
		o = { mat = m, shader = isShader and true or false, verts = {}, n = 0, t0 = CurTime(),
			pts = {}, nrm = Vector(nrm), albedo = Vector(alb.x, alb.y, alb.z), rough = rough or 0.45,
			splatRes = shaderRes[m] or 512, dirty = false,
			mn = Vector(math.huge, math.huge, math.huge), mx = Vector(-math.huge, -math.huge, -math.huge) }
		SM.open[m] = o
	end
	return o
end

local function ExpandBounds(o, x, y, z, r)
	local mn, mx = o.mn, o.mx
	mn.x, mn.y, mn.z = min(mn.x, x - r), min(mn.y, y - r), min(mn.z, z - r)
	mx.x, mx.y, mx.z = max(mx.x, x + r), max(mx.y, y + r), max(mx.z, z + r)
	o.center = (mn + mx) * 0.5
	o.radius = (mx - mn):Length() * 0.5
end

local function Bounds(pts)
	local mn = Vector(math.huge, math.huge, math.huge)
	local mx = Vector(-math.huge, -math.huge, -math.huge)
	for _, p in ipairs(pts) do
		local r = p.r
		mn.x, mn.y, mn.z = min(mn.x, p.x - r), min(mn.y, p.y - r), min(mn.z, p.z - r)
		mx.x, mx.y, mx.z = max(mx.x, p.x + r), max(mx.y, p.y + r), max(mx.z, p.z + r)
	end
	return (mn + mx) * 0.5, (mx - mn):Length() * 0.5
end

local function Rebuild(o)
	if o.mesh then o.mesh:Destroy() o.mesh = nil end
	if #o.verts > 0 then
		if o.shader then
			local m = Mesh(o.mat)
			local nTris = math.floor(#o.verts / 3)
			if nTris > 0 then
				mesh.Begin(m, MATERIAL_TRIANGLES, nTris)
				local ok = pcall(function()
					for i = 1, nTris * 3 do
						local v = o.verts[i]
						mesh.Position(v.pos)
						mesh.TexCoord(0, v.u, v.v, v.born, v.bu)
						mesh.TexCoord(1, v.tux, v.tuy, v.tuz, v.bv)
						mesh.TexCoord(2, v.bvx, v.bvy, v.bvz, v.code)
						mesh.TexCoord(3, v.nx, v.ny, v.nz, v.isTyped)
						mesh.AdvanceVertex()
					end
				end)
				mesh.End()
				if ok then o.mesh = m else pcall(function() m:Destroy() end) end
			end
		else
			o.mesh = Mesh(o.mat)
			o.mesh:BuildFromTriangles(o.verts)
		end
	end
	o.dirty = false
	if not o.center then o.center, o.radius = Bounds(o.pts) end
end

local function Count()
	local n = SM.total
	for _, o in pairs(SM.open) do n = n + o.n end
	return n
end
SM.Count = Count

local function Store(m, o)
	if o.n == 0 then return end
	if not o.mesh or o.dirty then Rebuild(o) end
	SM.batches[#SM.batches + 1] = {
		mat = m, shader = o.shader, mesh = o.mesh, n = o.n, wallStamp=o.wallStamp,
		center = o.center, radius = o.radius, t = o.t0,
		nrm = o.nrm, albedo = o.albedo, rough = o.rough, splatRes = o.splatRes,
	}
	SM.total = SM.total + o.n
	SM.open[m] = nil
	SM.stats.baked = SM.stats.baked + 1
end

-- over the budget: the oldest go first (the oldest stored batch, or else the oldest splats still open)
local function Cap()
	local keep = cvKeep:GetInt()
	while Count() > keep do
		if #SM.batches == 0 then
			local om, oo
			for m, o in pairs(SM.open) do if not oo or o.t0 < oo.t0 then om, oo = m, o end end
			if not oo then break end
			Store(om, oo)
		end
		local b = table.remove(SM.batches, 1)
        if b.wallStamp then G.Remix.ForgetWalls(b.wallStamp,1) end
		if b.mesh then b.mesh:Destroy() end
		SM.total = SM.total - b.n
		SM.stats.removed = SM.stats.removed + b.n
	end
end

local function Bake(m, o)
	Store(m, o)
	Cap()
end

local function LookupWallBump(pos, n, hitTex)
	if not hitTex or hitTex == "" then return nil, 0, nil end
	if not (G.cv and G.cv.surfbump and G.cv.surfbump:GetBool()) then return nil, 0, nil end
	local B = G.BspTex
	if not B then return nil, 0, nil end
	if B.state == nil then B.Start() end
	if B.state ~= "ready" then return nil, 0, nil end
	local wm = Material(hitTex)
	if not wm or wm:IsError() then return nil, 0, nil end
	local bt = wm:GetTexture("$bumpmap")
	local bk = ((wm:GetInt("$ssbump") or 0) ~= 0) and 2 or 1
	local alt, altKind = hook.Run("GHMPB_SurfaceNormal", hitTex, wm)
	if alt then bt, bk = alt, altKind or 1 end
	if not bt or bt:IsError() then return nil, 0, nil end
	local ti = B.Lookup(pos, n, hitTex)
	if not ti then return nil, 0, nil end
	return bt, bk, ti
end

-- lay a splat: tex = the material / texture path, w x h its size in units, dir = the way the blood travelled (or nil)
function SM.Lay(pos, n, tex, w, h, dir)
	if not pos or not n or not tex or not w or not h then return false end
	n = n:GetNormalized()
	local Ua, E = nil, 1
	if dir and dir:LengthSqr() > 1e-6 then
		local d = dir:GetNormalized()
		local t = d - n * d:Dot(n)
		if t:LengthSqr() > 1e-4 then
			t:Normalize()
			E = math.Clamp(1 / max(abs(d:Dot(n)), 0.4), 1, 2.0)
			local a = (math.random() - 0.5) * 0.6
			Ua = t * math.cos(a) + n:Cross(t) * math.sin(a)
		end
	end
	if not Ua then
		local base = abs(n.z) < 0.9 and Vector(0, 0, 1) or Vector(1, 0, 0)
		local u = base:Cross(n) u:Normalize()
		local v = n:Cross(u)
		local a = math.random() * 6.2831853
		Ua = u * math.cos(a) + v * math.sin(a)
	end
	local Va = n:Cross(Ua)
	local hu, hv = w * 0.5 * E, h * 0.5
	local mirror = math.random() < 0.5
	local useShader = SM.ShaderReady()

	-- 4-corner flat-wall fast path: 4 traces + 1 quad instead of 36 traces + 36 cells when all 4 corners lie on one plane
	local flatOk = true
	local c0, p0, n0, e0
	for i = 1, 4 do
		local c = pos + Ua * (CORNER_U[i] * hu) + Va * (CORNER_V[i] * hv)
		tr.start = c + n * 3
		tr.endpos = c - n * 3
		local t = util.TraceLine(tr)
		if not (t.Hit and t.HitWorld and not t.StartSolid and not t.HitSky and t.HitNormal:Dot(n) > 0.99
			and abs((t.HitPos - pos):Dot(n)) < 1.5) then
			flatOk = false
			break
		end
		if i == 1 then
			c0, p0, n0, e0 = t, t.HitPos, t.HitNormal, t.Entity
			if abs((pos - p0):Dot(n0)) >= 0.4 then
				flatOk = false
				break
			end
		else
			if t.Entity ~= e0 or t.HitNormal:Dot(n0) <= 0.99 or abs((t.HitPos - p0):Dot(n0)) >= 0.4 then
				flatOk = false
				break
			end
		end
		flatZ[i] = (t.HitPos - pos):Dot(n) + ((G.Lite and G.Lite.remix and n.z>=-.35 and n.z<.63) and .019 or .06)
	end

	local cells = nil
	local hitTr = flatOk and c0 or nil
	local step = 2 / GRID
	if not flatOk then
		cells = {}
		for a = 0, GRID - 1 do
			for b = 0, GRID - 1 do
				local cu, cv = -1 + (a + 0.5) * step, -1 + (b + 0.5) * step
				local c = pos + Ua * (cu * hu) + Va * (cv * hv)
				tr.start = c + n * 3
				tr.endpos = c - n * 3
				local t = util.TraceLine(tr)
				if t.Hit and t.HitWorld and not t.StartSolid and not t.HitSky and t.HitNormal:Dot(n) > 0.85
					and abs((t.HitPos - pos):Dot(n)) < 1.5 then
					if not hitTr then hitTr = t end
					local z = (t.HitPos - pos):Dot(n) + 0.06
					cells[#cells + 1] = { a, b, z }
				end
			end
		end
		if #cells == 0 then SM.stats.missed = SM.stats.missed + 1 return false end
	end

	local hitTex = hitTr and hitTr.HitTexture or nil
	local surfKind = (hitTr and G.SurfaceKindOf) and G.SurfaceKindOf(hitTr) or "concrete"
	local surfObj = (G.Surface and G.Surface[surfKind]) or (G.Surface and G.Surface.concrete)
	local matId = (G.SurfaceMatId and G.SurfaceMatId[surfKind]) or 0
	local alb = (G.Surfaces and G.Surfaces.Albedo) and G.Surfaces.Albedo(hitTex) or Vector(0.24, 0.24, 0.24)
	local rough = surfObj and surfObj.rough or 0.5

	local bumpTex, bumpKind, bmap = nil, 0, nil
	local m
	if useShader then
		bumpTex, bumpKind, bmap = LookupWallBump(pos, n, hitTex)
		m = WallShaderMat(tex, bumpTex)
		if not m then
			useShader = false
			m = ModMat(tex)
		end
	else
		m = ModMat(tex)
	end
	if not m then return false end

	local function TU(u) local t = (u + 1) * 0.5 return mirror and 1 - t or t end
	local function TV(v) return 1 - (v + 1) * 0.5 end
	local new = {}
	if useShader then
		local now = CurTime()
		local isTyped = string.find(tex, "/t%d+_bp") ~= nil and 1 or 0
		local code = matId * 4 + bumpKind
		local tuVec = mirror and -Ua or Ua
		local bvVec = -Va
		local tux, tuy, tuz = tuVec.x, tuVec.y, tuVec.z
		local bvx, bvy, bvz = bvVec.x, bvVec.y, bvVec.z
		local nx, ny, nz = n.x, n.y, n.z
		local function MakeV(p, u, v)
			local bu, bv = 0, 0
			if bmap then bu, bv = p:Dot(bmap.s) + bmap.so, p:Dot(bmap.t) + bmap.to end
			return {
				pos = p, u = u, v = v, born = now, bu = bu, bv = bv,
				tux = tux, tuy = tuy, tuz = tuz,
				bvx = bvx, bvy = bvy, bvz = bvz,
				nx = nx, ny = ny, nz = nz, code = code, isTyped = isTyped,
			}
		end
		if flatOk then
			local q00 = MakeV(pos + Ua * (-hu) + Va * (-hv) + n * flatZ[1], TU(-1), TV(-1))
			local q10 = MakeV(pos + Ua * hu    + Va * (-hv) + n * flatZ[2], TU(1),  TV(-1))
			local q11 = MakeV(pos + Ua * hu    + Va * hv    + n * flatZ[3], TU(1),  TV(1))
			local q01 = MakeV(pos + Ua * (-hu) + Va * hv    + n * flatZ[4], TU(-1), TV(1))
			new[1], new[2], new[3] = q00, q10, q11
			new[4], new[5], new[6] = q00, q11, q01
		else
			for _, cell in ipairs(cells) do
				local a, b, z = cell[1], cell[2], cell[3]
				local u0, u1, v0, v1 = -1 + a * step, -1 + (a + 1) * step, -1 + b * step, -1 + (b + 1) * step
				local function P(u, v) return pos + Ua * (u * hu) + Va * (v * hv) + n * z end
				local q00 = MakeV(P(u0, v0), TU(u0), TV(v0))
				local q10 = MakeV(P(u1, v0), TU(u1), TV(v0))
				local q11 = MakeV(P(u1, v1), TU(u1), TV(v1))
				local q01 = MakeV(P(u0, v1), TU(u0), TV(v1))
				new[#new + 1] = q00 new[#new + 1] = q10 new[#new + 1] = q11
				new[#new + 1] = q00 new[#new + 1] = q11 new[#new + 1] = q01
			end
		end
	else
		local col = Color(255, 255, 255, 255)
		local nrm = Vector(n)
		if flatOk then
			local q00 = { pos = pos + Ua * (-hu) + Va * (-hv) + n * flatZ[1], normal = nrm, u = TU(-1), v = TV(-1), color = col }
			local q10 = { pos = pos + Ua * hu    + Va * (-hv) + n * flatZ[2], normal = nrm, u = TU(1),  v = TV(-1), color = col }
			local q11 = { pos = pos + Ua * hu    + Va * hv    + n * flatZ[3], normal = nrm, u = TU(1),  v = TV(1),  color = col }
			local q01 = { pos = pos + Ua * (-hu) + Va * hv    + n * flatZ[4], normal = nrm, u = TU(-1), v = TV(1),  color = col }
			new[1], new[2], new[3] = q00, q10, q11
			new[4], new[5], new[6] = q00, q11, q01
		else
			for _, cell in ipairs(cells) do
				local a, b, z = cell[1], cell[2], cell[3]
				local u0, u1, v0, v1 = -1 + a * step, -1 + (a + 1) * step, -1 + b * step, -1 + (b + 1) * step
				local function P(u, v) return pos + Ua * (u * hu) + Va * (v * hv) + n * z end
				local q00 = { pos = P(u0, v0), normal = nrm, u = TU(u0), v = TV(v0), color = col }
				local q10 = { pos = P(u1, v0), normal = nrm, u = TU(u1), v = TV(v0), color = col }
				local q11 = { pos = P(u1, v1), normal = nrm, u = TU(u1), v = TV(v1), color = col }
				local q01 = { pos = P(u0, v1), normal = nrm, u = TU(u0), v = TV(v1), color = col }
				new[#new + 1] = q00 new[#new + 1] = q10 new[#new + 1] = q11
				new[#new + 1] = q00 new[#new + 1] = q11 new[#new + 1] = q01
			end
		end
	end

	local o = OpenFor(m, useShader, n, alb, rough)
    if G.Lite and G.Lite.remix and flatOk and n.z>=-.35 and n.z<.63 then
        local stamp=G.Remix.WallSplat(pos,n,Ua,hu,hv,tex,mirror,surfObj)
        if stamp and stamp>0 then o.wallStamp=stamp end
    end
	for i = 1, #new do o.verts[#o.verts + 1] = new[i] end
	o.n = o.n + 1
	local pr = max(hu, hv)
	o.pts[#o.pts + 1] = { x = pos.x, y = pos.y, z = pos.z, r = pr }
	ExpandBounds(o, pos.x, pos.y, pos.z, pr)
	SM.stats.laid = SM.stats.laid + 1
	SM.stats.cells = SM.stats.cells + #new / 6
	o.dirty = true
	if o.n >= BAKE_N then Bake(m, o) else Cap() end
	return true
end

function SM.Update()
	local now = CurTime()
	local baked, t0 = 0, SysTime()
	for m, o in pairs(SM.open) do
		if o.n > 0 and now - o.t0 > BAKE_T then
			Bake(m, o)
			baked = baked + 1
			if baked >= 2 or (SysTime() - t0) > 0.0015 then break end
		end
	end
end

local function InView(c, r, eye)
	if not c then return false end
	if c:DistToSqr(eye) > (6000 + r) ^ 2 then return false end
	return not U.InViewPos or U.InViewPos(c, r)
end

function SM.HasShaderBatches()
	for _, b in ipairs(SM.batches) do if b.shader then return true end end
	for _, o in pairs(SM.open) do if o.shader then return true end end
	return false
end

function SM.HasVisibleShaderBatches()
	if #SM.batches == 0 and next(SM.open) == nil then return false end
	local eye = EyePos()
	for _, b in ipairs(SM.batches) do
		if b.shader and b.mesh and InView(b.center, b.radius, eye) then return true end
	end
	for _, o in pairs(SM.open) do
		if o.shader and (o.mesh or o.dirty) and InView(o.center, o.radius, eye) then return true end
	end
	return false
end

function SM.FlushDirty()
	for _, o in pairs(SM.open) do
		if o.dirty then Rebuild(o) end
	end
end

local function ApplyWallUniforms(m, b, sw, sh, now, normalDepth, dryT, coagT, fbBlurRT, matTab)
	local GPU = G.GPU
	local probePos = b.center + (b.nrm or Vector(0, 0, 1)) * 4
	local light = G.Light.Get(b, probePos, 0.5)
	GPU.SetC(m, 0, 1 / sw, 1 / sh, GPU.FilmTexel(b.splatRes or 512), now)
	GPU.SetC(m, 1, dryT, coagT, normalDepth, 0)
	G.Light.Apply(m, light, b.rough or 0.45, 0, 0.999, 0, 1, false)
	local alb = b.albedo or Vector(0.24, 0.24, 0.24)
	G.Light.ApplySH4(m, light, alb.x, alb.y, alb.z, 1)
	if G.Probes and G.Probes.TexAt then
		local pt = G.Probes.TexAt(b.center)
		if pt and probeBound[m] ~= pt then probeBound[m] = pt m:SetTexture("$texture3", pt) end
	end
	if fbBlurRT and blurBound[m] ~= fbBlurRT then
		blurBound[m] = fbBlurRT
		m:SetTexture("$texture4", fbBlurRT)
	end
	if matTab and matTabBound[m] ~= matTab then
		matTabBound[m] = matTab
		m:SetTexture("$texture5", matTab)
	end
end

function SM.Draw()
	if #SM.batches == 0 and next(SM.open) == nil then return 0 end
	local eye = EyePos()
	local drawn = 0
	local sw, sh, now, normalDepth, dryT, coagT, fbBlurRT, matTab
	local function prepShader()
		if sw then return end
		sw, sh = G.ViewSize()
		now = CurTime()
		normalDepth = G.cv.normaldepth:GetFloat() * (G.ThickPools() and G.THICK_POOLS_RELIEF or 1)
		dryT = G.DryTime()
		coagT = G.CoagTime()
		if G.GPU and G.GPU.UpdateFBBlur and render.GetRenderTarget() == nil then
			fbBlurRT = G.GPU.UpdateFBBlur(sw, sh)
		end
		matTab = G.GPU and G.GPU.MatTable and G.GPU.MatTable()
	end
	for _, b in ipairs(SM.batches) do
		if b.mesh and InView(b.center, b.radius, eye) then
			if b.shader then
				prepShader()
				ApplyWallUniforms(b.mat, b, sw, sh, now, normalDepth, dryT, coagT, fbBlurRT, matTab)
			end
			render.SetMaterial(b.mat)
			b.mesh:Draw()
			drawn = drawn + 1
		end
	end
	local rebuilt, tReb = 0, SysTime()
	for m, o in pairs(SM.open) do
		if (o.mesh or o.dirty) and InView(o.center, o.radius, eye) then
			if o.dirty and rebuilt < 2 and (rebuilt == 0 or (SysTime() - tReb) < 0.0015) then
				Rebuild(o)
				rebuilt = rebuilt + 1
			end
			if o.mesh then
				if o.shader then
					prepShader()
					ApplyWallUniforms(m, o, sw, sh, now, normalDepth, dryT, coagT, fbBlurRT, matTab)
				end
				render.SetMaterial(m)
				o.mesh:Draw()
				drawn = drawn + 1
			end
		end
	end
	return drawn
end

function SM.Clear()
    if G.Remix and G.Remix.ForgetWalls then G.Remix.ForgetWalls(1000000000,1) end
	for _, b in ipairs(SM.batches) do if b.mesh then b.mesh:Destroy() end end
	for _, o in pairs(SM.open) do if o.mesh then o.mesh:Destroy() end end
	SM.batches, SM.open, SM.total = {}, {}, 0
end

hook.Add("Think", "ghmpb_splatmesh", function() if next(SM.open) ~= nil then SM.Update() end end)
cvars.AddChangeCallback("ghmpb_splats_kept", function() Cap() end, "ghmpb_splatmesh")

concommand.Add("ghmpb_splats_info", function()
	MsgN(string.format("[GHMPB] splats drawn by PhysBlood: %s (wall shader: %s) | %d kept (of %d), %d batches | laid %d, missed (no surface) %d, removed (oldest) %d",
		cvOn:GetBool() and "on" or "off (engine decals)", SM.ShaderReady() and "on (wallblood_ps30)" or "Modulate fallback",
		Count(), cvKeep:GetInt(), #SM.batches, SM.stats.laid, SM.stats.missed, SM.stats.removed))
end, nil, "GHM PhysBlood: the Crisis Response splats PhysBlood draws on the world")
