local G = GHMPB
G.Surfaces = G.Surfaces or {}
local S = G.Surfaces
local GPU = G.GPU

S.PATCH_UNITS = 40
S.BED = 16
S.patches = S.patches or {}
S.bedJobs = S.bedJobs or {}
S.after = S.after or {}
S.pool = S.pool or {}
S.slotCount = S.slotCount or 0
S.clock = S.clock or 0
S.stepId = S.stepId or 0

local function PatchRes() return G.Budget.PatchRes() end
local function AftRes() return G.Budget.AftRes() end

S.albedoQueue = S.albedoQueue or {}
if S.albedoV ~= 3 then
	S.albedoV = 3
	S.albedo = {}
	for _, p in pairs(S.patches or {}) do if p.albedoTex then S.albedoQueue[p.albedoTex] = true end end
	for _, p in pairs(S.after or {}) do if p.albedoTex then S.albedoQueue[p.albedoTex] = true end end
end
S.albedo = S.albedo or {}
local DEFAULT_ALBEDO = Vector(0.24, 0.24, 0.24)
local function SRGBToLinear(c) c = c / 255 return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4 end
local function NormAlbedo(r, g, b)
	local lum = r * 0.2126 + g * 0.7152 + b * 0.0722
	if lum < 0.025 then return DEFAULT_ALBEDO end
	local tLum = math.Clamp(0.18 + 0.14 * (lum ^ 0.45), 0.18, 0.30)
	local k = tLum / lum
	r, g, b = r * k, g * k, b * k
	r = tLum + (r - tLum) * 0.35
	g = tLum + (g - tLum) * 0.35
	b = tLum + (b - tLum) * 0.35
	return Vector(math.Clamp(r, 0.14, 0.36), math.Clamp(g, 0.14, 0.36), math.Clamp(b, 0.14, 0.36))
end

function S.Albedo(texName)
	if not texName or texName == "" then return DEFAULT_ALBEDO end
	local a = S.albedo[texName]
	if a then return a end
	S.albedoQueue[texName] = true
	return DEFAULT_ALBEDO
end

local albRT, albMat
local function Measure(texName)
	local m = Material(texName)
	if not m or m:IsError() then return DEFAULT_ALBEDO end
	local t = m:GetTexture("$basetexture")
	if not t or t:IsError() then return DEFAULT_ALBEDO end
	if not albRT then
		albRT = GetRenderTargetEx(GPU.Name("albedo8"), 8, 8, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, bit.bor(4, 8, 256, 512), 0, IMAGE_FORMAT_RGBA8888)
		albMat = GPU.CreateMat("albedo", "UnlitGeneric", { ["$basetexture"] = "vgui/white", ["$ignorez"] = 1 })
	end
	albMat:SetTexture("$basetexture", t)
	render.PushRenderTarget(albRT)
	render.Clear(0, 0, 0, 255)
	cam.Start2D()
	render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
	surface.SetDrawColor(255, 255, 255, 255)
	surface.SetMaterial(albMat)
	surface.DrawTexturedRect(0, 0, 8, 8)
	render.OverrideBlend(false)
	cam.End2D()
	render.CapturePixels()
	local r, g, b, n = 0, 0, 0, 0
	for y = 0, 7 do
		for x = 0, 7 do
			local cr, cg, cb = render.ReadPixel(x, y)
			if cr then r = r + SRGBToLinear(cr) g = g + SRGBToLinear(cg) b = b + SRGBToLinear(cb) n = n + 1 end
		end
	end
	render.PopRenderTarget()
	if n == 0 then return DEFAULT_ALBEDO end
	return NormAlbedo(r / n, g / n, b / n)
end

local function StoreAlbedo(texName, r, g, b)
	local a = NormAlbedo(r, g, b)
	S.albedo[texName] = a
	for _, p in pairs(S.patches) do if p.albedoTex == texName then p.albedo = a end end
	for _, p in pairs(S.after) do if p.albedoTex == texName then p.albedo = a end end
end

function S.AlbedoTiles(tiles)
	if not next(S.albedoQueue) then return end
	if not albMat then albMat = GPU.CreateMat("albedo", "UnlitGeneric", { ["$basetexture"] = "vgui/white", ["$ignorez"] = 1 }) end
	local n = 0
	for texName in pairs(S.albedoQueue) do
		if n >= 4 or #tiles >= 240 then break end
		S.albedoQueue[texName] = nil
		local m = Material(texName)
		local t = (m and not m:IsError()) and m:GetTexture("$basetexture")
		if not t or t:IsError() then
			S.albedo[texName] = DEFAULT_ALBEDO
		else
			local x0, y0 = GPU.TileOrigin(#tiles)
			albMat:SetTexture("$basetexture", t)
			cam.Start2D()
			render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
			surface.SetDrawColor(255, 255, 255, 255)
			surface.SetMaterial(albMat)
			surface.DrawTexturedRect(x0, y0, GPU.TILE, GPU.TILE)
			render.OverrideBlend(false)
			cam.End2D()
			tiles[#tiles + 1] = { kind = "albedo", tex = texName, x0 = x0, y0 = y0 }
			n = n + 1
		end
	end
end

function S.AlbedoRead(t)
	local r, g, b, n = 0, 0, 0, 0
	for y = 0, GPU.TILE - 1 do
		for x = 0, GPU.TILE - 1 do
			local cr, cg, cb = render.ReadPixel(t.x0 + x, t.y0 + y)
			if cr then r = r + SRGBToLinear(cr) g = g + SRGBToLinear(cg) b = b + SRGBToLinear(cb) n = n + 1 end
		end
	end
	if n == 0 then S.albedo[t.tex] = DEFAULT_ALBEDO return end
	StoreAlbedo(t.tex, r / n, g / n, b / n)
end

function S.ProcessAlbedo()
	local done = 0
	for texName in pairs(S.albedoQueue) do
		S.albedoQueue[texName] = nil
		local ok, a = pcall(Measure, texName)
		S.albedo[texName] = ok and a or DEFAULT_ALBEDO
		for _, p in pairs(S.patches) do if p.albedoTex == texName then p.albedo = S.albedo[texName] end end
		for _, p in pairs(S.after) do if p.albedoTex == texName then p.albedo = S.albedo[texName] end end
		done = done + 1
		if done >= 2 then break end
	end
end

function S.EnhancedReady()
	if S.enhReady == nil then
		if not GPU or not GPU.Shader or GPU.isDX11 then
			S.enhReady = false
		else
			local ok = true
			for _, sh in ipairs({ "fbblur_ps30", "surfbase_ps30", "surfcoat_ps30", "dent_ps30", "footstamp_ps30", "fluidnrm_ps30" }) do
				local rel = "shaders/fxc/" .. GPU.Shader(sh) .. ".vcs"
				if not file.Exists(rel, "GAME") and not file.Exists("garrysmod/" .. rel, "BASE_PATH") then
					ok = false
					break
				end
			end
			S.enhReady = ok
		end
	end
	return S.enhReady
end

local function NewSlot(res)
	GPU.ClearMesh(res)
	S.slotCount = S.slotCount + 1
	G.Budget.Count("patch", res)
	local id = S.slotCount
	local tag = "w" .. id .. "_" .. res
	local s = { id = id, res = res }
	s.st = { GPU.RT(tag .. "_stA", res, res), GPU.RT(tag .. "_stB", res, res) }
	s.ac = { GPU.RT(tag .. "_acA", res, res), GPU.RT(tag .. "_acB", res, res) }
	s.aux = { GPU.RT(tag .. "_axA", res, res), GPU.RT(tag .. "_axB", res, res) }
	s.ex = { GPU.RT(tag .. "_exA", res, res), GPU.RT(tag .. "_exB", res, res) }
	s.dent = { GPU.RT(tag .. "_dnA", res, res), GPU.RT(tag .. "_dnB", res, res) }
	s.nrm = GPU.RT(tag .. "_nrm", res, res)
	s.force = GPU.RT(tag .. "_frc", res, res)
	s.bed = GPU.RT(tag .. "_bed", S.BEDRES or 128, S.BEDRES or 128)
	s.sim, s.overlay, s.surfbase, s.surfcoat, s.reduce = {}, {}, {}, {}, {}
	-- (1.26.13) floors (planes up to about 75 degrees) step with their own build, simfloor_ps30: the Arma pool solver's edges
	-- (S.StepAll picks it; not in the old DirectX 11 _ps50 set, which keeps sim_ps30 everywhere)
	if S.FloorSimOK == nil then
		S.FloorSimOK = not GPU.isDX11 and file.Exists("shaders/fxc/" .. GPU.Shader("simfloor_ps30") .. ".vcs", "GAME") or false
	end
	if S.FloorSimOK then s.simF = {} end
	local enhOK = S.EnhancedReady and S.EnhancedReady()
	local fbBlurName = enhOK and GPU.FBBlur and GPU.FBBlur():GetName() or "vgui/white"
	for k = 1, 2 do
		s.sim[k] = GPU.Mat(tag .. "_sim" .. k, "clip_vs30", "sim_ps30", {
			["$basetexture"] = s.st[k]:GetName(), ["$texture1"] = s.force:GetName(), ["$texture2"] = s.ac[k]:GetName(),
			["$texture3"] = s.aux[k]:GetName(), ["$tcsize0"] = 4, ["$tcsize1"] = 4,
			["$c15_y"] = 1, ["$c15_w"] = 1, ["$c16_y"] = 1, ["$c16_w"] = 1 }, true)
		if s.simF then
			s.simF[k] = GPU.Mat(tag .. "_simf" .. k, "clip_vs30", "simfloor_ps30", {
				["$basetexture"] = s.st[k]:GetName(), ["$texture1"] = s.force:GetName(), ["$texture2"] = s.ac[k]:GetName(),
				["$texture3"] = s.aux[k]:GetName(), ["$tcsize0"] = 4, ["$tcsize1"] = 4,
				["$c15_y"] = 1, ["$c15_w"] = 1, ["$c16_y"] = 1, ["$c16_w"] = 1 }, true)
		end
		s.overlay[k] = GPU.Mat(tag .. "_ov" .. k, "world_vs30", "surface_ps30", {
			["$basetexture"] = s.st[k]:GetName(), ["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
			["$texture2"] = s.bed:GetName(), ["$texture3"] = "vgui/white", ["$texture4"] = s.aux[k]:GetName(),
			["$texture5"] = "ghm_physblood/probe_default", ["$linearread_texture5"] = 1, ["$texture6"] = s.ac[k]:GetName(),
			["$texture7"] = GPU.MatTable():GetName(),
			["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
			["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1 }, true)
		if enhOK then
			s.surfbase[k] = GPU.Mat(tag .. "_sb" .. k, "world_vs30", "surfbase_ps30", {
				["$basetexture"] = s.st[k]:GetName(), ["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
				["$texture2"] = s.nrm:GetName(), ["$texture3"] = s.dent[1]:GetName(), ["$texture4"] = s.aux[k]:GetName(),
				["$texture5"] = fbBlurName, ["$linearread_texture5"] = 1, ["$texture6"] = s.ac[k]:GetName(),
				["$texture7"] = GPU.MatTable():GetName(),
				["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
				["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1 }, true)
			s.surfcoat[k] = GPU.Mat(tag .. "_sc" .. k, "world_vs30", "surfcoat_ps30", {
				["$basetexture"] = s.st[k]:GetName(), ["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
				["$texture2"] = s.nrm:GetName(), ["$texture3"] = s.dent[1]:GetName(), ["$texture4"] = s.aux[k]:GetName(),
				["$texture5"] = "ghm_physblood/probe_default", ["$linearread_texture5"] = 1,
				["$texture6"] = fbBlurName, ["$linearread_texture6"] = 1,
				["$texture7"] = GPU.MatTable():GetName(),
				["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
				["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1 }, true)
		end
		s.reduce[k] = GPU.Mat(tag .. "_red" .. k, "clip_vs30", "reduce_ps30", {
			["$basetexture"] = s.ac[k]:GetName(), ["$texture1"] = s.force:GetName(), ["$texture2"] = s.force:GetName(),
			["$tcsize0"] = 4, ["$tcsize1"] = 4 })
	end
	s.pforce = GPU.Mat(tag .. "_pf", "clip_vs30", "pforce_ps30", {
		["$basetexture"] = s.bed:GetName(), ["$texture1"] = "vgui/white", ["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4 })
	return s
end



local activeSlots = 0
for _, p in pairs(S.patches) do
	if p.slot then activeSlots = activeSlots + 1 end
end

local function ResetSlot(s)
	if GPU.isDX11 then
		s.allReset = s.allReset or {s.st[1],s.ac[1],s.aux[1],s.ex[1],s.st[2],s.ac[2],s.aux[2],s.ex[2],s.dent[1],s.dent[2],s.nrm}
		GPU.ClearBuffers(s.allReset)
	else
		-- The stamp shader reads the opposite state. The solver overwrites its other outputs before any reads.
		s.firstReset = s.firstReset or {s.st[1],s.ac[1],s.aux[1],s.ex[1],s.st[2],s.dent[1],s.nrm}
		GPU.ClearBuffers(s.firstReset)
	end
end

local function TakeSlot()
	if activeSlots >= G.Budget.Caps().patches then return nil end
	local res = PatchRes()
	S.pool[res] = S.pool[res] or {}
	local s = table.remove(S.pool[res])
	if not s then
		if not G.Budget.MayCreatePatch(res) then return nil end
		-- (1.26.8) as many new ones a frame as fit into a few ms (up to 32 before); the patch waits for its slot
		if not G.Budget.MayCreateNow() then G.Budget.NoteDeferred() return nil end
		local t0 = SysTime()
		s = NewSlot(res)
		G.Budget.NoteCreated((SysTime() - t0) * 1000)
	end
	if not s.clean then ResetSlot(s) end
	s.clean=nil
	activeSlots = activeSlots + 1
	return s
end

local function FreeSlot(s)
	if not s then return end
	S.pool[s.res] = S.pool[s.res] or {}
	table.insert(S.pool[s.res], s)
end

local function PrepareSlot(res)
	local spare=NewSlot(res)
	ResetSlot(spare)
	spare.clean=true
	FreeSlot(spare)
end

function S.KeepReserve(want)
	local res = PatchRes()
	local free = S.pool[res] and #S.pool[res] or 0
	if free >= want or not G.Budget.MayCreatePatch(res) then return false end
	local t0 = SysTime()
	PrepareSlot(res)
	G.Budget.NoteCreated((SysTime() - t0) * 1000)
	return true
end

function S.WarmSlot(want)
	local res = PatchRes()
	if (G.Budget.made.patch[res] or 0) < want and G.Budget.MayCreatePatch(res) then
		PrepareSlot(res)
		return true
	end
	return false
end

local stampMat, staticMat, elemMat, dentMat, footStampMat, fluidNrmMat
local function Shared()
	if not stampMat then
		stampMat = GPU.Mat("wstamp", "clip_vs30", "stamp_ps30", {
			["$basetexture"] = GPU.ImpactTable():GetName(), ["$texture1"] = "vgui/white", ["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4 })
		elemMat = GPU.Mat("welem", "clip_vs30", "elem_ps30", {
			["$basetexture"] = GPU.ImpactTable():GetName(), ["$texture1"] = "vgui/white", ["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4 })
		staticMat = GPU.Mat("wstatic", "world_vs30", "surfstatic_ps30", {
			["$basetexture"] = "vgui/white", ["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
			["$texture2"] = "vgui/white", ["$linearread_texture2"] = 1,
			["$texture5"] = "ghm_physblood/probe_default", ["$linearread_texture5"] = 1, ["$texture7"] = GPU.MatTable():GetName(),
			["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
			["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1 }, true)
		if S.EnhancedReady() then
			dentMat = GPU.Mat("wdent", "clip_vs30", "dent_ps30", { ["$tcsize0"] = 4 })
			footStampMat = GPU.Mat("wfoot", "clip_vs30", "footstamp_ps30", {
				["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4 })
			fluidNrmMat = GPU.Mat("wfnrm", "clip_vs30", "fluidnrm_ps30", {
				["$texture6"] = GPU.MatTable():GetName(), ["$tcsize0"] = 4 }, true)
		end
	end
end

S.PrepareMaterials = Shared

local function Basis(n)
	local U
	if math.abs(n.z) > 0.7 then
		U = Vector(1, 0, 0) - n * n.x
	else
		U = Vector(0, 0, 1):Cross(n)
	end
	U:Normalize()
	local V = n:Cross(U) V:Normalize()
	return U, V
end

local function PlaneKey(n, dist)
	return string.format("%d,%d,%d,%d", math.Round(n.x * 40), math.Round(n.y * 40), math.Round(n.z * 40), math.Round(dist * 2))
end

local function Count() local c = 0 for _ in pairs(S.patches) do c = c + 1 end return c end

local NB4 = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }
local retireKeys,retireScores={},{}
local function RetirePatches(want, minQuiet)
	if want < 1 then return end
	local eye, now = EyePos(), CurTime()
	local best, scores, n = retireKeys, retireScores, 0
	for key, p in pairs(S.patches) do
		if p.slot and not p.bakeNow and not p.pendingBake and not S.bedJobs[key] and #p.impacts == 0 then
			local quiet = now - p.touched
			if quiet >= minQuiet then
				local pool = (p.vol or 0) >= 4000
				for m = 1, 4 do
					local q = S.patches[S.NbKey(p, m)]
					if q then
						quiet = math.min(quiet, now - q.touched)
						if quiet < minQuiet then break end
						pool = pool or (q.vol or 0) >= 4000
					end
				end
				if quiet >= minQuiet then
					local score = quiet + p.center:Distance(eye) * 0.004 + (now > p.wetUntil and 60 or 0) + (pool and 0 or 8)
					if n < want or score > scores[n] then
						n = math.min(n + 1, want)
						local i = n
						while i > 1 and score > scores[i-1] do
							best[i], scores[i] = best[i-1], scores[i-1]
							i = i - 1
						end
						best[i], scores[i] = key, score
					end
				end
			end
		end
	end
	for i = 1, n do
		if G.cv.aftermath:GetBool() then S.patches[best[i]].bakeNow = true
		else S.RemovePatch(best[i]) end
	end
end

local CELL = 64
S.cells = S.cells or {}
local function CKey(x, y, z) return ((x + 1024) * 2048 + (y + 1024)) * 2048 + (z + 1024) end
local function CellOf(v) return math.floor(v.x / CELL), math.floor(v.y / CELL), math.floor(v.z / CELL) end
function S.IndexAdd(p)
	if p.cellKey then return end
	local k = CKey(CellOf(p.center))
	local c = S.cells[k]
	if not c then c = {} S.cells[k] = c end
	c[p] = true
	p.cellKey = k
	S.ageDirty = true
end
function S.IndexRemove(p)
	local k = p.cellKey
	if not k then return end
	local c = S.cells[k]
	if c then
		c[p] = nil
		if next(c) == nil then S.cells[k] = nil end
	end
	p.cellKey = nil
	S.ageDirty = true
end

local spareBeds={}
local function takeFine(p)
    local n=#spareBeds
    local j=spareBeds[n]
    if j then spareBeds[n]=nil else j={fine=true,fh={},fu={},fv={}} end
    j.k,j.p,j.ents=0,p,p.groundEnts or {}
    return j
end
local function releaseFine(job)
    if not job or not job.fine or not job.p then return end
    job.p,job.ents=nil,nil
    if #spareBeds<3 then spareBeds[#spareBeds+1]=job end
end

function S.RemovePatch(key)
	local p = S.patches[key]
	if not p then return end
	S.IndexRemove(p)
	releaseFine(S.bedJobs[key])
	S.bedJobs[key] = nil
	if p.slot then activeSlots = activeSlots - 1 end
	FreeSlot(p.slot)
	S.FreeMeshes(p)
	S.patches[key] = nil
	S.connectionsDirty=true
end

S.BEDRES = 128
S.PROBE = 32
S.BED_MS = 1.2
S.bedJobs = S.bedJobs or {}

local GROUND_CLASSES = { prop_dynamic = true,
	prop_dynamic_override = true, prop_static = true, prop_door_rotating = true, func_physbox = true, func_brush = true }
function S.IsGround(ent)
	if not IsValid(ent) or ent:IsWorld() then return false end
	local c = ent:GetClass()
	if string.sub(c, 1, 15) == "ghmpb_bricktest" then return true end
	if ent:IsRagdoll() or ent:IsNPC() or ent:IsPlayer() or ent:IsWeapon() then return false end
	local mdl = ent:GetModel()
	local brush = mdl ~= nil and string.sub(mdl, 1, 1) == "*"
	if not brush then
		if not GROUND_CLASSES[c] then return false end
		if ent:BoundingRadius() < 20 then return false end
	end
	return ent:GetVelocity():LengthSqr() < 4
end
function S.GroundFilter(e) return not IsValid(e) or e:IsWorld() or S.IsGround(e) end

local bedOut = {}
local bedFilter = {}
local bedTr = { mask = MASK_SOLID, output = bedOut, filter = bedFilter }
local function BedFilterFor(p)
	for k = #bedFilter, 1, -1 do bedFilter[k] = nil end
	local mins, maxs = p.bedMins, p.bedMaxs
	if not mins then
		local P=S.PATCH_UNITS
		mins,maxs=Vector(math.huge,math.huge,math.huge),Vector(-math.huge,-math.huge,-math.huge)
		for _,c in ipairs({p.origin,p.origin+p.U*P,p.origin+p.V*P,p.origin+p.U*P+p.V*P}) do
			for _,q in ipairs({c+p.N*10,c-p.N*10}) do
				mins.x,mins.y,mins.z=math.min(mins.x,q.x),math.min(mins.y,q.y),math.min(mins.z,q.z)
				maxs.x,maxs.y,maxs.z=math.max(maxs.x,q.x),math.max(maxs.y,q.y),math.max(maxs.z,q.z)
			end
		end
		p.bedMins,p.bedMaxs=mins,maxs
	end
	for _, e in ipairs(ents.FindInBox(mins, maxs)) do
		if IsValid(e) then
			if S.IsGround(e) then p.dynamicBed=true
			else bedFilter[#bedFilter + 1] = e end
		end
	end
end

local bedS, bedE = Vector(), Vector()
bedTr.start, bedTr.endpos = bedS, bedE
local function BedSample(p, a, b, ents)
	if not p.geo then S.GeoNums(p) end
	local nx, ny, nz = p.gnx, p.gny, p.gnz
	local ox, oy, oz = p.gox + p.gux * a + p.gvx * b, p.goy + p.guy * a + p.gvy * b, p.goz + p.guz * a + p.gvz * b
	bedS:SetUnpacked(ox + nx * 5, oy + ny * 5, oz + nz * 5)
	bedE:SetUnpacked(ox - nx * 9, oy - ny * 9, oz - nz * 9)
	util.TraceLine(bedTr)
	local tr = bedOut
	if tr.StartSolid then return nil, true end
	if tr.Hit and not tr.HitSky then
		local hp, hn = tr.HitPos, tr.HitNormal
		local px, py, pz = hp:Unpack()
		local h = (px - ox) * nx + (py - oy) * ny + (pz - oz) * nz
		local hx, hy, hz = hn:Unpack()
		if hx * nx + hy * ny + hz * nz > 0.55 then
			-- (1.26.6) +-6 u as in 1.26.0: a patch takes the plane of any impact within +-5 u of it (FindPatch), so the
			-- surface under it has to be accepted that far; +-1.35 u turned slopes into patches full of holes
			if math.abs(h) < 6 then
				local e = tr.Entity
				if ents and IsValid(e) and not e:IsWorld() and not ents[e] then ents[e] = { e:GetPos(), e:GetAngles() } end
				return h, hx * p.gux + hy * p.guy + hz * p.guz, hx * p.gvx + hy * p.gvy + hz * p.gvz
			end
		elseif h > -0.5 then
			return nil, true
		end
	end
	return nil
end
S.BLOCKED_MASK = 0.35

local function CoarseFrom(p, arr, res, edge)
	local N = S.BED
	local per = res / N
	local stride = edge and res + 1 or res
	local lim = edge and res or res - 1
	local cMax, cMin = {}, {}
	for cy = 0, N - 1 do
		local y0, y1 = cy * per, math.min((cy + 1) * per, lim)
		for cx = 0, N - 1 do
			local x0, x1 = cx * per, math.min((cx + 1) * per, lim)
			local mx, mn = -math.huge, math.huge
			for y = y0, y1 do
				local row = y * stride
				for x = x0, x1 do
					local h = arr[row + x]
					if h then
						if h > mx then mx = h end
						if h < mn then mn = h end
					end
				end
			end
			cMax[cy * N + cx] = mx > -math.huge and mx or nil
			cMin[cy * N + cx] = mn < math.huge and mn or nil
		end
	end
	p.cMax, p.cMin = cMax, cMin
end

local function NewProbe(p)
	return { h = {}, u = {}, v = {}, blk = {}, ents = {}, hits = 0, hmin = math.huge, hmax = -math.huge, ndev = 0, k = 0 }
end
local function ProbeSample(p, pr, x, y)
	local M, P = S.PROBE, S.PATCH_UNITS
	local k = y * (M + 1) + x
	local h, nu, nv = BedSample(p, x / M * P, y / M * P, pr.ents)
	if not h and nu then pr.blk[k] = true end
	if h then
		pr.h[k], pr.u[k], pr.v[k] = h, nu, nv
		pr.hits = pr.hits + 1
		if h < pr.hmin then pr.hmin = h end
		if h > pr.hmax then pr.hmax = h end
		pr.ndev = math.max(pr.ndev, nu * nu + nv * nv)
	end
end
local PROBE_C = 8
local function ProbeCoarse(p)
	BedFilterFor(p)
	local a=S.after[p.key]
	if not p.dynamicBed and a and a.fixedBed and a.origin==p.origin and a.U==p.U and a.V==p.V and a.N==p.N then
		p.fixedBed=true
		return "flat",a.bedH0
	end
	local M = S.PROBE
	local pr = NewProbe(p)
	p.probe = pr
	for y = 0, M, PROBE_C do for x = 0, M, PROBE_C do ProbeSample(p, pr, x, y) end end
	p.groundEnts = next(pr.ents) and pr.ents or nil
	local coarse = (M / PROBE_C + 1) * (M / PROBE_C + 1)
	if pr.hits == 0 then
		local nb = 0 for _ in pairs(pr.blk) do nb = nb + 1 end
		return "empty", nil, nb > coarse * 0.5
	end
	if pr.hits == coarse and pr.hmax - pr.hmin < 0.03 and pr.ndev < 0.001 then
		p.fixedBed=not p.dynamicBed and not p.groundEnts
		return "flat", (pr.hmin + pr.hmax) * 0.5
	end
	return "more"
end
local function ProbeRest(p, tEnd)
	local M = S.PROBE
	local pr = p.probe
	local total = (M + 1) * (M + 1)
	local k = pr.k
	local n = 0
	while k < total do
		local x, y = k % (M + 1), (k - k % (M + 1)) / (M + 1)
		if x % PROBE_C ~= 0 or y % PROBE_C ~= 0 then
			ProbeSample(p, pr, x, y)
			n = n + 1
			if n % 24 == 0 and SysTime() > tEnd then k = k + 1 break end
		end
		k = k + 1
	end
	pr.k = k
	return k >= total
end
local function ProbeClassify(p)
	local M = S.PROBE
	local pr = p.probe
	local ph, pu, pv = pr.h, pr.u, pr.v
	p.groundEnts = next(pr.ents) and pr.ents or nil
	local total = (M + 1) * (M + 1)
	if pr.hits < 3 then
		local nb = 0 for _ in pairs(pr.blk) do nb = nb + 1 end
		return "empty", nil, nb > total * 0.5
	end
	local disc = pr.hits < total
	if not disc then
		for y = 0, M do
			for x = 0, M do
				local k = y * (M + 1) + x
				for _, d in ipairs({ 1, M + 1 }) do
					local j = k + d
					if (d == 1 and x < M) or (d > 1 and y < M) then
						if math.abs(ph[k] - ph[j]) > 0.35 or (pu[k] - pu[j]) ^ 2 + (pv[k] - pv[j]) ^ 2 > 0.06 then disc = true break end
					end
				end
				if disc then break end
			end
			if disc then break end
		end
	end
	if not disc and pr.hmax - pr.hmin < 0.03 and pr.ndev < 0.001 then return "flat", (pr.hmin + pr.hmax) * 0.5 end
	return disc and "fine" or "smooth"
end

local function UploadProbe(p)
	local M, R = S.PROBE, S.BEDRES
	local pr = p.probe
	local cell = R / M
	local function val(x, y)
		local k = y * (M + 1) + x
		local h = pr.h[k]
		if h then return h, 1, pr.u[k], pr.v[k] end
		local s, c = 0, 0
		for dy = -1, 1 do for dx = -1, 1 do
			local xx, yy = x + dx, y + dy
			if xx >= 0 and xx <= M and yy >= 0 and yy <= M then
				local hh = pr.h[yy * (M + 1) + xx]
				if hh then s = s + hh c = c + 1 end
			end
		end end
		return c > 0 and s / c or 0, pr.blk[k] and S.BLOCKED_MASK or 0, 0, 0   -- (1.26.6) open void = 0, as the shaders expect
	end
	local cache=S.bedGrid
	if not cache or cache.M~=M then
		cache={ M=M, nodes={}, quads={} }
		S.bedGrid=cache
		for i=0,(M+1)*(M+1)-1 do cache.nodes[i]={} end
		for y=0,M-1 do
			for x=0,M-1 do
				local k=y*(M+1)+x
				local a=cache.nodes
				local c={a[k],a[k+1],a[k+M+2],a[k+M+1]}
				cache.quads[#cache.quads+1]={ x*cell,y*cell,(x+1)*cell,(y+1)*cell,function(ci) return c[ci] end }
			end
		end
	end
	for y=0,M do
		for x=0,M do
			local v=cache.nodes[y*(M+1)+x]
			v[1],v[2],v[3],v[4]=val(x,y)
		end
	end
	render.PushRenderTarget(p.slot.bed)
	render.SetMaterial(GPU.Blit())
	GPU.Quads(R,R,cache.quads)
	render.PopRenderTarget()
	CoarseFrom(p, pr.h, M, true)
end

local fineRuns, finePrev, fineQuads, finePool={},{},{},{}
local function UploadFine(p, fh, fu, fv)
	local R = S.BEDRES
	local quads=fineQuads
    local count=0
    local function same(a, b)
		local ha, hb = fh[a], fh[b]
		if (ha == false) ~= (hb == false) then return false end
		if ha == false then return fu[a] == fu[b] end
		return math.abs(ha - hb) < 0.01 and math.abs(fu[a] - fu[b]) < 0.02 and math.abs(fv[a] - fv[b]) < 0.02
	end
	local runs,prev,nprev=fineRuns,finePrev,0
    local hmin,hmax=math.huge,-math.huge
    for y=0,R-1 do
        local n,x,base=0,0,y*R
        while x<R do
            local k=base+x
            local x1=x+1
            while x1<R and same(k,base+x1) do x1=x1+1 end
            n=n+1
            runs[n]=k
            x=x1
        end
        local extend=n==nprev
        if extend then
            for i=1,n do
                if prev[i]%R~=runs[i]%R or not same(prev[i],runs[i]) then extend=false break end
            end
        end
        if extend then
            for i=count-n+1,count do quads[i][4]=y+1 end
        else
            for i=1,n do
                local k=runs[i]
                local h=fh[k]
                count=count+1
                local q=finePool[count]
                if not q then q={0,0,0,0,{0,0,0,0}} finePool[count]=q end
                local pay=q[5]
                q[1],q[2],q[3],q[4]=k-base,y,i<n and (runs[i+1]-base) or R,y+1
                if h==false then
                    pay[1],pay[2],pay[3],pay[4]=0,fu[k]==1 and S.BLOCKED_MASK or 0,0,0
                else
                    pay[1],pay[2],pay[3],pay[4]=h,1,fu[k],fv[k]
                end
                quads[count]=q
            end
            prev,runs,nprev=runs,prev,n
        end
    end
    for i=#quads,count+1,-1 do quads[i]=nil end
    render.PushRenderTarget(p.slot.bed)
	render.SetMaterial(GPU.Blit())
	GPU.Quads(R, R, quads)
	render.PopRenderTarget()
	CoarseFrom(p, fh, R, false)
	for k = 0, R * R - 1 do
		local h = fh[k]
		if h then
			if h < hmin then hmin = h end
			if h > hmax then hmax = h end
		end
	end
	return #quads, hmin, hmax
end

S.solidCells = S.solidCells or {}
S.emptyCells = S.emptyCells or {}

local function SmoothGrid(p)
	local M, N = S.PROBE, S.BED
	local st = M / N
	local pr = p.probe
	local mid, nrm = {}, {}
	for y = 0, N do
		for x = 0, N do
			local k = (y * st) * (M + 1) + x * st
			mid[y * (N + 1) + x] = pr.h[k] or 0
			nrm[y * (N + 1) + x] = { pr.u[k] or 0, pr.v[k] or 0 }
		end
	end
	local dev = 0
	for y = 0, M do
		for x = 0, M do
			if x % st ~= 0 or y % st ~= 0 then
				local h = pr.h[y * (M + 1) + x]
				if h then
					local cx, cy = math.min(math.floor(x / st), N - 1), math.min(math.floor(y / st), N - 1)
					local fx, fy = x / st - cx, y / st - cy
					local a, b = mid[cy * (N + 1) + cx], mid[cy * (N + 1) + cx + 1]
					local c, d = mid[(cy + 1) * (N + 1) + cx], mid[(cy + 1) * (N + 1) + cx + 1]
					local hi = (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
					dev = math.max(dev, math.abs(h - hi))
				end
			end
		end
	end
	return mid, nrm, dev
end
S.SMOOTH_DEV = 0.08

local function EmptyPatch(p, solid)
	G.DiagCount(solid and "patch: probe found solid (removed)" or "patch: probe found no surface (removed)")
	if solid then S.solidCells[p.key] = CurTime() + 120 else S.emptyCells[p.key] = CurTime() + 8 end
end

local function SetFlat(p, h0)
	GPU.ClearTo(p.slot.bed, h0, 1, 0, 0)
	p.flat, p.relief = true, false
	p.meshKind, p.cMid, p.cNrm = "quad", nil, nil
	p.cMax, p.cMin = nil, nil
	p.bedH0 = h0
	p.probe = nil
	p.meshDirty = true
end

local function FinishProbe(p)
	local kind, h0, solid = ProbeClassify(p)
	if kind == "empty" then EmptyPatch(p, solid) return false end
	if kind == "flat" then SetFlat(p, h0) return true end
	p.flat, p.relief = false, false
	p.meshKind, p.cMid, p.cNrm = nil, nil, nil
	UploadProbe(p)
	if kind == "fine" then
		-- Under pressure, skip the 16,384-trace 128x128 fine bed job: the 33x33 UploadProbe bed is already uploaded
		if not (G.Gov and (G.Gov.p or 0) > 0.55) then
			S.bedJobs[p.key] = takeFine(p)
		end
		p.relief = true
		p.meshKind = "relief"
	else
		local mid, nrm, dev = SmoothGrid(p)
		if dev > S.SMOOTH_DEV then
			p.relief = true
			p.meshKind = "relief"
		else
			p.meshKind = "surf"
			p.cMid, p.cNrm = mid, nrm
		end
	end
	p.probe = nil
	p.forceDirty = true
	p.meshDirty = true
	return true
end

local function StartBed(p)
	local kind, h0, solid = ProbeCoarse(p)
	if kind == "empty" then EmptyPatch(p, solid) p.probe = nil return false end
	if kind == "flat" then SetFlat(p, h0) return true end
	-- (2.1.0) Never run 1,064 traces synchronously: initialize a temporary coarse bed so blood paints immediately
	-- and finish ProbeRest incrementally via RunBedJobs under S.BED_MS budget.
	local pr = p.probe
	local hInit = (pr and pr.hits > 0 and pr.hmin <= pr.hmax) and ((pr.hmin + pr.hmax) * 0.5) or 0
	GPU.ClearTo(p.slot.bed, hInit, 1, 0, 0)
	p.flat, p.relief = true, false
	p.meshKind, p.cMid, p.cNrm = "quad", nil, nil
	p.cMax, p.cMin = nil, nil
	p.bedH0 = hInit
	p.meshDirty = true
	p.forceDirty = true
	S.bedJobs[p.key] = { p = p, probe = true }
	return true
end

local function RunBedJobs(tEnd)
	local R, P = S.BEDRES, S.PATCH_UNITS
	for key, job in pairs(S.bedJobs) do
		if SysTime() > tEnd then break end
		local p = job.p
		if S.patches[key] ~= p or not p.slot then
			releaseFine(job)
			S.bedJobs[key] = nil
		elseif job.probe then
			BedFilterFor(p)
			if ProbeRest(p, tEnd) then
				local ok = FinishProbe(p)
				if S.bedJobs[key] == job then S.bedJobs[key] = nil end
				if not ok then S.RemovePatch(key) end
			end
		else
			local fh, fu, fv = job.fh, job.fu, job.fv
			local n = R * R
			local k = job.k
			BedFilterFor(p)
			local c = 0
			while k < n do
				local x, y = k % R, (k - k % R) / R
				local h, nu, nv = BedSample(p, (x + 0.5) / R * P, (y + 0.5) / R * P, job.ents)
				if h then fh[k], fu[k], fv[k] = h, nu, nv else fh[k], fu[k], fv[k] = false, nu and 1 or 0, 0 end
				k = k + 1
				c = c + 1
				if c % 32 == 0 and SysTime() > tEnd then break end
			end
			job.k = k
			if k >= n then
				S.bedJobs[key] = nil
				p.groundEnts = next(job.ents) and job.ents or nil
				local _, hmin, hmax = UploadFine(p, fh, fu, fv)
				releaseFine(job)
				if hmax >= hmin and hmax - hmin < 0.05 then
					p.relief, p.meshKind, p.bedH0 = false, "quad", (hmin + hmax) * 0.5
				else
					p.relief, p.meshKind = true, "relief"
				end
				p.forceDirty = true
				p.meshDirty = true
				S.FreeMeshes(p)
			end
		end
	end
end
S.RunBedJobs = RunBedJobs

local WHITE = "vgui/white"
local function BumpUV(p, pos)
	local m = p.bmap or p.channelMap
	if not m then return 0, 0 end
	return pos:Dot(m.s) + m.so, pos:Dot(m.t) + m.to
end

-- Only the force bake uses the substrate family. A narrow bright line
-- can be mortar on masonry, while woven or loose media absorb it locally.
local floorFamilies={
    wood=1, brick=2, stone=2, carpet=3, cloth=3, grass=3, snow=3,
    sand=3, soil=3, paper=3, gravel=3, metal=4, grate=4, glass=4, ice=4
}
local function UsableMap(t)
    if not t or t:IsError() then return false end
    -- Several LightmappedGeneric materials return a non-nil ITexture
    -- named "error" even when the VMT has no bump entry.
    local name=string.lower(t:GetName() or "")
    return name~="" and name~="error" and name~="__error" and
        name~="debug/debugempty" and name~="debug/debugerror"
end
local function ForceBake(p)
	local s = p.slot
	local g = -(GetConVarNumber("sv_gravity") or 600) * G.UNITS_TO_CM
	local texCm = S.PATCH_UNITS / s.res * G.UNITS_TO_CM
	-- Bake on the same axis basis used for the optical pass.
	local P = S.PATCH_UNITS
	local o, U, V, n = p.origin, p.U, p.V, p.N
	local kind = (G.cv.surfbump:GetBool() and p.bumpTex and p.bmap) and p.bumpKind or 0
	local bu0, bv0 = BumpUV(p, o)
	local bu1, bv1 = BumpUV(p, o + U * P)
	local bu2, bv2 = BumpUV(p, o + V * P)
	GPU.SetC(s.pforce, 1, 1 / S.BEDRES, texCm, bu0, bv0)
	GPU.SetC(s.pforce, 3, bu1 - bu0, bu2 - bu0, bv1 - bv0, bv2 - bv0)
	s.pforce:SetTexture("$texture1", kind > 0 and p.bumpTex or WHITE)
	local mid = G.SurfaceMatId[p.surfName or "sealed"] or 0
	local strength = math.Clamp(G.SurfaceMatValue(mid, "relief") / 0.9, 0.15, 1)
	GPU.SetC(s.pforce, 2, p.i * s.res, p.j * s.res, s.res, kind > 0 and (kind + 0.99 * strength) or 0)
	-- (Arma pools v15) the surface's roughness: the Arma ground relief and pinning scale with it (pforce_ps30, GHMPB_ARMA_BED)
	local tx, ty = 0, 0
	if kind > 0 then
		tx, ty = 1 / math.max(p.bumpTex:Width(), 1), 1 / math.max(p.bumpTex:Height(), 1)
		if string.find(string.lower(p.bumpTex:GetName()), "gdx12n/", 1, true) then tx = -tx end
	end
	-- Only the infrequent bed bake samples the actual mapped base.
	-- Keep the previous bed when the normal-map switch is off.
	local wick = G.cv.surfbump:GetBool() and G.cv.wicking:GetFloat() or 0
	local tex = wick > 0 and p.channelMap and p.channelTex
	local b,m = p.bmap,p.channelMap
	if tex and b and m and ((b.s-m.s):LengthSqr()+(b.t-m.t):LengthSqr()>1e-10
			or math.abs(b.so-m.so)+math.abs(b.to-m.to)>1e-5) then tex = nil end
	s.pforce:SetTexture("$texture2", tex or WHITE)
	-- The four-sampler helper binds c0..c3 only. Gravity is always vertical.
	-- Encode the remaster flag in the sign and the power-of-two dimensions
	-- in the whole part of y, leaving the fraction for material roughness.
	local family=floorFamilies[p.surfName] or 0
    if family==0 and p.surfName=="sealed" and string.find(string.lower(p.albedoTex or ""),"tile/",1,true) then family=2 end
    local x = (tex and 4 or 0) + wick + 8*family
	local dims = 0
	if kind > 0 then
		local function exponent(r) return math.Clamp(math.floor(.5-math.log(math.abs(r))/math.log(2)),0,15) end
		dims = exponent(tx) + 16 * exponent(ty)
	end
	local roughness = math.Clamp((p.surf and p.surf.rough) or .5,0,1)
	GPU.SetC(s.pforce,0,tx<0 and -(x+1) or x, dims+roughness*.99, g, G.cv.unevenness:GetFloat())
	p.forceDirty = nil
	render.PushRenderTarget(s.force)
	render.Clear(0, 0, 0, 0)
	render.SetMaterial(s.pforce)
	GPU.FullQuad(s.res, s.res,
		function(ci, u, v) local w = o + U * (u * P) + V * (v * P) return { w.x, w.y, w.z, 1 } end,
		{ n.x, n.y, n.z, 0 })
	render.PopRenderTarget()
	p.nrmDirty = true
	p.stepN = (p.stepN or 0) + 1
end

function S.PlaneGravity(p)
	local g = Vector(0, 0, -(GetConVarNumber("sv_gravity") or 600) * G.UNITS_TO_CM)
	local an = g:Dot(p.N)
	local gt = g - p.N * an
	return gt:Dot(p.U), gt:Dot(p.V), an
end

function S.CheckGroundEnts()
	local now = CurTime()
	if (S.nextGroundCheck or 0) > now then return end
	S.nextGroundCheck = now + 0.05
	local function moved(ents)
		for e, pa in pairs(ents) do
			if not IsValid(e) then return true end
			if e:GetPos():DistToSqr(pa[1]) > 0.25 then return true end
			local a = e:GetAngles()
			if math.abs(math.AngleDifference(a.p, pa[2].p)) + math.abs(math.AngleDifference(a.y, pa[2].y)) + math.abs(math.AngleDifference(a.r, pa[2].r)) > 0.5 then return true end
		end
		return false
	end
	for key, p in pairs(S.patches) do if p.groundEnts and moved(p.groundEnts) then S.RemovePatch(key) end end
	for key, a in pairs(S.after) do if a.groundEnts and moved(a.groundEnts) then S.RemoveAfter(key) end end
end

local function GeoNums(p)
	local N, U, V, o = p.N, p.U, p.V, p.origin
	p.gnx, p.gny, p.gnz = N.x, N.y, N.z
	p.gux, p.guy, p.guz = U.x, U.y, U.z
	p.gvx, p.gvy, p.gvz = V.x, V.y, V.z
	p.gox, p.goy, p.goz = o.x, o.y, o.z
	p.geo = true
end
S.GeoNums = GeoNums
local mru = nil
local floor, huge = math.floor, math.huge
local function FindPatch(pos, n)
	local P = S.PATCH_UNITS
	local px, py, pz = pos.x, pos.y, pos.z
	local nx, ny, nz = n.x, n.y, n.z
	local live = S.patches
	local m = mru
	if m and live[m.key] == m and m.gnx * nx + m.gny * ny + m.gnz * nz > 0.9 then
		local rx, ry, rz = px - m.gox, py - m.goy, pz - m.goz
		local h = rx * m.gnx + ry * m.gny + rz * m.gnz
		if h > -5 and h < 5 then
			local u, v = rx * m.gux + ry * m.guy + rz * m.guz, rx * m.gvx + ry * m.gvy + rz * m.gvz
			if u >= 0 and u < P and v >= 0 and v < P then return m, m end
		end
	end
	local cx, cy, cz = floor(px / CELL), floor(py / CELL), floor(pz / CELL)
	local cells = S.cells
	for k = 0, 26 do
		local dx, dy, dz = 0, 0, 0
		if k > 0 then
			local q = k <= 13 and k - 1 or k
			dx, dy, dz = q % 3 - 1, floor(q / 3) % 3 - 1, floor(q / 9) - 1
		end
		local c = cells[CKey(cx + dx, cy + dy, cz + dz)]
		if c then
			for p in pairs(c) do
				if p.impacts and live[p.key] == p then
					if not p.geo then GeoNums(p) end
					if p.gnx * nx + p.gny * ny + p.gnz * nz > 0.9 then
						local rx, ry, rz = px - p.gox, py - p.goy, pz - p.goz
						local h = rx * p.gnx + ry * p.gny + rz * p.gnz
						if h > -5 and h < 5 then
							local u, v = rx * p.gux + ry * p.guy + rz * p.guz, rx * p.gvx + ry * p.gvy + rz * p.gvz
							if u >= 0 and u < P and v >= 0 and v < P then mru = p return p, p end
						end
					end
				end
			end
		end
	end
	local ref, refD = nil, huge
	for dx = -1, 1 do for dy = -1, 1 do for dz = -1, 1 do
		local c = cells[CKey(cx + dx, cy + dy, cz + dz)]
		if c then
			for p in pairs(c) do
				if not p.geo then GeoNums(p) end
				if p.gnx * nx + p.gny * ny + p.gnz * nz > 0.9 then
					local rx, ry, rz = px - p.gox, py - p.goy, pz - p.goz
					local h = rx * p.gnx + ry * p.gny + rz * p.gnz
					if h > -5 and h < 5 then
						local u, v = rx * p.gux + ry * p.guy + rz * p.guz, rx * p.gvx + ry * p.gvy + rz * p.gvz
						local inside = u >= 0 and u < P and v >= 0 and v < P
						local dd = inside and 0 or (math.max(0, -u, u - P) + math.max(0, -v, v - P))
						if dd < refD then ref, refD = p, dd end
					end
				end
			end
		end
	end end end
	return nil, ref
end

local function SnapNormal(n)
	if n.z > 0.97 then return Vector(0, 0, 1) end
	if n.z < -0.97 then return Vector(0, 0, -1) end
	if math.abs(n.z) < 0.03 then local h = Vector(n.x, n.y, 0) h:Normalize() return h end
	return n
end

local slOut = {}
local slTr = { mask = MASK_SOLID, output = slOut }
local function Sliver(pos, n, U, V)
	slTr.filter = S.GroundFilter
	local function on(d)
		local o = pos + d * 1.25
		slTr.start, slTr.endpos = o + n * 1.5, o - n * 1.5
		util.TraceLine(slTr)
		return slOut.Hit and not slOut.StartSolid and not slOut.HitSky and slOut.HitNormal:Dot(n) > 0.55
	end
	return not ((on(U) or on(-U)) and (on(V) or on(-V)))
end

-- Source applies material transforms after BSP mappings. Build patch-local
-- axes once. A texinfo record can be shared by numerous faces.
local function MatrixUV(ti, mat, key)
	local m = mat:GetMatrix(key)
	if not m then return ti end
	local a, b = m:GetField(1,1), m:GetField(1,2)
	local c, d = m:GetField(2,1), m:GetField(2,2)
	local ox, oy = m:GetField(1,4), m:GetField(2,4)
	if not (math.abs(a*d-b*c) > 1e-8) then return ti end
	if a==1 and d==1 and b==0 and c==0 and ox==0 and oy==0 then return ti end
	return { s=ti.s*a + ti.t*b, t=ti.s*c + ti.t*d,
		so=ti.so*a + ti.to*b + ox, to=ti.so*c + ti.to*d + oy }
end

function S.AssignBump(p)
	if p.bumpDone then return end
	local B = G.BspTex
	if not G.cv.surfbump:GetBool() or not B then p.bumpDone = true return end
	if B.state == nil then B.Start() end
	if B.state == "loading" then return end
	p.bumpDone = true
	if B.state ~= "ready" or not p.albedoTex then return end
	local m = Material(p.albedoTex)
	if not m or m:IsError() then return end
	local bt = m:GetTexture("$bumpmap")
	local kind = ((m:GetInt("$ssbump") or 0) ~= 0) and 2 or 1
	-- another addon (gmod-dx12's remaster) may have a better normal map in the same UVs: (ITexture, kind)
	local alt, altKind = hook.Run("GHMPB_SurfaceNormal", p.albedoTex, m)
	if UsableMap(alt) then bt, kind = alt, altKind or 1 else alt=nil end
	local ti = B.Lookup(p.center, p.N, p.albedoTex)
	if not ti then G.DiagCount("patch: surface normal map - no face found") return end
	local baseMap = MatrixUV(ti,m,"$basetexturetransform")
	local baseTex = m:GetTexture("$basetexture")
	if p.N.z > -.35 and UsableMap(baseTex) then
		p.channelMap, p.channelTex = baseMap, baseTex
		p.forceDirty = true
	end
	if not UsableMap(bt) then return end
	ti = alt and baseMap or MatrixUV(ti,m,"$bumptransform")
	p.bumpTex, p.bumpKind, p.bmap = bt, kind, ti
	p.meshDirty = true
	p.forceDirty = true
	p.nrmDirty = true
	p.stepN = (p.stepN or 0) + 1
	G.DiagCount("patch: surface normal map")
end
GPU.texCache = GPU.texCache or setmetatable({}, { __mode = "k" })
local function SetBump(mat, p)
	local t = (G.cv.surfbump:GetBool() and p.bumpTex) or WHITE
	if GPU.texCache[mat] ~= t then GPU.texCache[mat] = t mat:SetTexture("$texture3", t) end
end

function S.GetPatch(pos, normal, create, surfTex, surfKind)
	local n = normal:GetNormalized()
	local found, ref = FindPatch(pos, n)
	if found then return found, found.key end
	if ref then n = ref.N else n = SnapNormal(n) end
	local dist = ref and ref.N:Dot(ref.origin) or math.Round(n:Dot(pos) * 2) / 2
	local key0 = ref and ref.plane or PlaneKey(n, dist)
	local U, V
	if ref then U, V = ref.U, ref.V else U, V = Basis(n) end
	local P = S.PATCH_UNITS
	local i = math.floor(pos:Dot(U) / P)
	local j = math.floor(pos:Dot(V) / P)
	local key = key0 .. "|" .. i .. "|" .. j
	local p = S.patches[key]
	if p or not create then return p, key end
	if (S.solidCells[key] or 0) > CurTime() then G.DiagCount("patch: square inside solid") return nil end
	if (S.emptyCells[key] or 0) > CurTime() then G.DiagCount("patch: square without surface (remembered)") return nil end
	if not G.cv.pools:GetBool() then return nil end
	if not ref and Sliver(pos, n, U, V) then G.DiagCount("patch: face too narrow (sliver)") S.emptyCells[key] = CurTime() + 8 return nil end
	G.DiagCount("patch: created")
	Shared()
	local origin = n * dist + U * (i * P) + V * (j * P)
	local slot = TakeSlot()
	p = { key = key, plane = key0, i = i, j = j, N = n, U = U, V = V, origin = origin,
		center = origin + U * (P * 0.5) + V * (P * 0.5), slot = slot, cur = 1, dentCur = 1, impacts = {}, dentStamps = {},
		nrmDirty = true, nrmBuilt = false,
		touched = CurTime(), made = CurTime(), wetUntil = 0, simAcc = 0, hasBlood = false, oxy = 0.75, btype = 0 }
	if not slot then p.needSlot = true G.DiagCount("patch: waiting for video memory (slot)") end
	if type(surfKind) == "number" then surfKind = G.MatTypeSurface[surfKind] end
	p.surfName = (surfKind and G.Surface[surfKind]) and surfKind or "sealed"
	p.surf = G.Surface[p.surfName] or G.Surface.sealed
	p.porosity = G.SurfaceMatValue(G.SurfaceMatId[p.surfName] or 0, "porosity")
	p.albedoTex = surfTex
	p.albedo = S.Albedo(surfTex)
	S.AssignBump(p)
	p.pendingBake = true
	p.water = G.Water and G.Water.PatchWater(p) or nil
	S.patches[key] = p
	S.connectionsDirty=true
	S.IndexAdd(p)
	return p, key
end

S.planeTypes = S.planeTypes or {}
-- (1.26.10e) GHM: "raise it" - the blood types (two per region: SC1.y = type A + 8 * type B) are kept per floor patch now
-- (40 u, ~76 cm), not per 4 x 4 patches (160 u, ~3 m). A third blood type was drawn in the colour of one of the two a region
-- already held; now that only happens when three types land on the same patch. Flows across patches are mapped by Remap
S.TYPE_REGION = 1
function S.MatId(kind)
	if not G.cv.matlook:GetBool() then return 0 end
	return G.SurfaceMatId[kind or "sealed"] or 0
end

function S.TypeKey(p)
	local k = p.tkey
	if k then return k end
	local R = S.TYPE_REGION
	k = p.plane .. "#" .. math.floor(p.i / R) .. "," .. math.floor(p.j / R)
	p.tkey = k
	return k
end
local function NeighbourPair(p, t)
	local R = S.TYPE_REGION
	local ri, rj = math.floor(p.i / R), math.floor(p.j / R)
	local best, openQ
	for di = -1, 1 do
		for dj = -1, 1 do
			if di ~= 0 or dj ~= 0 then
				local q = S.planeTypes[p.plane .. "#" .. (ri + di) .. "," .. (rj + dj)]
				if q then
					if q.a == t then return q end
					if q.b == t then best = best or q
					elseif q.b == nil then openQ = openQ or q end
				end
			end
		end
	end
	if not best and openQ then
		openQ.b = t
		return openQ
	end
	return best
end
function S.TypeSlot(p, t, vol)
	t = t or 0
	vol = math.max(vol or 0, 0)
	local key = S.TypeKey(p)
	local pt = S.planeTypes[key]
	if not pt then
		local q = NeighbourPair(p, t)
		pt = q and { a = q.a, b = q.b, va = 0, vb = 0 } or { a = t, va = 0, vb = 0 }
		S.planeTypes[key] = pt
	end
	local alt
	if t == pt.a then alt = false
	elseif pt.b == nil or t == pt.b then pt.b = t alt = true
	else
		if pt.vb < 0.1 * pt.va then pt.b = t end
		alt = true
	end
	if alt then pt.vb = pt.vb + vol else pt.va = pt.va + vol end
	return alt
end
function S.PairCode(plane, fallback)
	local pt = S.planeTypes[plane]
	if not pt then
		local fb = fallback or 0
		return fb + 8 * fb
	end
	return pt.a + 8 * (pt.b or pt.a)
end
function S.FrothOK(p)
	local gravity = GetConVarNumber("sv_gravity") or 600
	if p.frothGravity ~= gravity then
		local ax, ay = S.PlaneGravity(p)
		p.frothAllowed, p.frothGravity = ax*ax + ay*ay <= 40000, gravity
	end
	return p.frothAllowed
end
-- (1.26.6) wetMul: fresh blood looks wetter (G.FreshWet); the shaders take a wetness of up to 3.1
-- (1.26.9d) froth amount for the live layer (bubbles on fresh pools): floors and gentle slopes, new shader pack only
function S.FrothAmt(p)
	if not (p and G.cv.froth and G.NewShaders and G.NewShaders() and S.FrothOK(p)) then return 0 end
	return math.Clamp(G.cv.froth:GetFloat(), 0, 2)
end
function S.LookPair(pair, p, static, wetMul)
	local pool = math.min(math.floor(math.Clamp(G.cv.poollook:GetFloat(), 0, 2) * (wetMul or 1) * 10 + 0.5), 31)
	local froth = static and 0 or math.floor(S.FrothAmt(p) * 10 + 0.5)
	return pair + 64 * (pool + 32 * froth)
end

function S.MainType(plane, fallback)
	local pt = S.planeTypes[plane]
	if not pt then return fallback or 0 end
	return (pt.b and pt.vb > pt.va) and pt.b or pt.a
end

local function SplatReach(radiusU, vel, n, stretch)
	local sp = vel:Length()
	local sinA = sp > 1e-3 and math.abs(vel:Dot(n)) / sp or 1
	local e = math.min(math.Clamp(1 / math.max(sinA, 0.12), 1, 8) * math.Clamp(stretch or 1, 1, 8), 10)
	return math.min(radiusU * (2.6 * e + 5.0) + 0.5, S.PATCH_UNITS * 0.9)
end

local clipOut = {}
local clipTr = { mask = MASK_SOLID, output = clipOut }
local function OnSurfAt(q, n, refP)
	clipTr.filter = S.GroundFilter
	clipTr.start = q + n * 2.5
	clipTr.endpos = q - n * 2.5
	util.TraceLine(clipTr)
	return clipOut.Hit and not clipOut.StartSolid and not clipOut.HitSky
		and clipOut.HitNormal:Dot(n) > 0.75 and math.abs((clipOut.HitPos - refP):Dot(n)) < 1.25
end

-- A boot, paw or palm is a centered stamp. Its vector is an orientation,
-- not a segment. A zero vector collapses both sole coordinates in stamp_ps30
-- and paints every pixel inside the circular early-out radius.
local function PrintSpace(pos, n, axis, extent)
	if OnSurfAt(pos + axis * extent, n, pos) then return extent end
	local lo, hi = 0, extent
	for i = 1, 3 do
		local mid = (lo + hi) * 0.5
		if OnSurfAt(pos + axis * mid, n, pos) then lo = mid else hi = mid end
	end
	return lo
end

function S.ClipPrint(pos, n, vel, r, volume, variant)
	if not pos or not n or not r or r < 0.05 or not vel then return nil end
	local forward = vel - n * vel:Dot(n)
	local mag = forward:Length()
	-- An invalid foot pose is preferable to skip for one tick.
	if not (mag > 0.0001 and mag < math.huge) then return nil end
	forward = forward * (1 / mag)
	local side = n:Cross(forward)
	local toe = PrintSpace(pos, n, forward, r)
	local heel = PrintSpace(pos, n, -forward, r)
	local half = (toe + heel) * 0.5
	if half < r * 0.45 then return nil end
	local center = pos + forward * ((toe - heel) * 0.5)
	local aspect = math.abs(variant or 1) == 1 and 0.39 or 0.68
	local left = PrintSpace(center, n, side, half * aspect)
	local right = PrintSpace(center, n, -side, half * aspect)
	local size = math.min(half, (left + right) * 0.5 / aspect)
	if size < r * 0.45 then return nil end
	center = center + side * ((left - right) * 0.5)
	-- Scale volume with contact area. Cropping a print must not cause pooling.
	return center, forward, size, (volume or 0) * (size / r) ^ 2
end

function S.ClipStroke(pos, n, vel, r)
	if not pos or not n or not r or r <= 0.1 then return pos, vel, r end
	local v = vel or vector_origin
	local vt = v - n * v:Dot(n)
	local L = vt:Length()
	local dir
	if L > 0.05 then
		dir = vt * (1 / L)
	else
		local u = math.abs(n.z) < 0.9 and Vector(0, 0, 1):Cross(n) or Vector(1, 0, 0):Cross(n)
		u:Normalize()
		dir = u
	end
	local side = n:Cross(dir)
	side:Normalize()
	local p0 = Vector(pos)
	local p1 = p0 + dir * L
	-- Check front cap (p0 - dir * r) and back cap (p1 + dir * r)
	if not OnSurfAt(p0 - dir * r, n, pos) then
		local best = 0
		for f = 0.2, 1.0, 0.2 do
			if OnSurfAt(p0 - dir * (r * (1 - f)), n, pos) then best = f break end
		end
		if best == 0 then
			-- Even p0 is at the very lip; pull p0 inward toward p1
			local pull = math.min(r * 0.9, math.max(L * 0.6, r * 0.5))
			p0 = p0 + dir * pull
			L = math.max(0, L - pull)
		else
			local shift = r * best * 0.85
			p0 = p0 + dir * shift
			L = math.max(0, L - shift * 0.5)
		end
	end
	p1 = p0 + dir * L
	if not OnSurfAt(p1 + dir * r, n, pos) then
		local best = 0
		for f = 0.2, 1.0, 0.2 do
			if OnSurfAt(p1 + dir * (r * (1 - f)), n, pos) then best = f break end
		end
		local trim = best == 0 and r * 0.9 or (r * best * 0.85)
		if L > trim then
			L = L - trim
		else
			p0 = p0 - dir * (trim - L)
			L = 0
		end
	end
	-- Check lateral overhang (+/- side * r)
	local latP = OnSurfAt(p0 + side * r, n, pos)
	local latN = OnSurfAt(p0 - side * r, n, pos)
	if not latP and latN then
		p0 = p0 - side * (r * 0.45)
		r = r * 0.82
	elseif not latN and latP then
		p0 = p0 + side * (r * 0.45)
		r = r * 0.82
	elseif not latP and not latN then
		r = r * 0.65
	end
	return p0, dir * L, r
end

-- (1.26.9b) WET GROUND: where blood has landed in the last while, on a coarse grid of 4 u (7.6 cm) cells, as the volume
-- that is still wet there (it fades with the drying time). A drop that lands where the ground already holds a wet film
-- (about 0.1 mm and more) falls into wet blood: it merges with it and leaves no dried stain of its own. Before, every
-- landing drop turned a fifth to over a third of itself into dried stain at once (the stain share of a splat on dry
-- ground), also in the middle of a pool, so where a lot of blood kept hitting the same place a dried crust built up
-- under the wet blood: it lost its shine and turned brown and patchy instead of looking like a fresh pool.
S.wet = S.wet or {}
S.wetN = S.wetN or 0
local WET_CELL = 4
local WET_AREA = (WET_CELL * 19.05) ^ 2       -- mm2 of one cell
local function WetKey(x, y, z)
	return (math.floor(x / WET_CELL) + 8192) + (math.floor(y / WET_CELL) + 8192) * 16384
		+ (math.floor(z / WET_CELL) + 8192) * 268435456
end
-- how long a film stays wet enough to merge into (s): half the drying time, at least 8 s
function S.WetTau()
	return math.max((G.DryTime and G.DryTime() or 240) * 0.5, 8)
end
local function WetVol(c, now, tau)
	return c.v * math.exp(-math.max(now - c.t, 0) / tau)
end
local function WetCellAdd(key, v, now, tau)
	local c = S.wet[key]
	if c then
		c.v, c.t = WetVol(c, now, tau) + v, now
	else
		S.wet[key] = { v = v, t = now }
		S.wetN = S.wetN + 1
	end
end
-- blood (mm3) arriving at pos; on floors, pools spread it over the cells their puddle covers (a film of ~1.5 mm)
function S.WetAdd(pos, volume, radiusU, now, normal)
	if not pos or not volume or volume <= 0 then return end
	local tau = S.WetTau()
	local N = G.Native
	if N and N.v6 then
		N.WetAdd(pos.x, pos.y, pos.z, volume, radiusU or 0, now or CurTime(), tau, normal and normal.z or 0)
		return
	end
	if S.wetN > 6000 then
		for k, c in pairs(S.wet) do if WetVol(c, now, tau) < 5 then S.wet[k] = nil S.wetN = S.wetN - 1 end end
	end
	local r = math.max(radiusU or 0, math.sqrt(volume / (math.pi * 1.5)) / 19.05)
	if r <= WET_CELL * 0.5 or not normal or normal.z < 0.7 then
		WetCellAdd(WetKey(pos.x, pos.y, pos.z), volume, now, tau)
		return
	end
	r = math.min(r, WET_CELL * 4)
	local n = math.ceil(r / WET_CELL)
	local step2 = WET_CELL * WET_CELL
	local r2Lim = r * r + step2 * 0.5
	local count = 0
	for i = -n, n do
		local i2 = i * i
		for j = -n, n do
			if (i2 + j * j) * step2 <= r2Lim then count = count + 1 end
		end
	end
	if count == 0 then return end
	local share = volume / count
	local gx0 = floor(pos.x / WET_CELL) + 8192
	local gy0 = floor(pos.y / WET_CELL) + 8192
	local gzOff = (floor(pos.z / WET_CELL) + 8192) * 268435456
	for i = -n, n do
		local i2 = i * i
		local kx = gx0 + i
		for j = -n, n do
			if (i2 + j * j) * step2 <= r2Lim then
				WetCellAdd(kx + (gy0 + j) * 16384 + gzOff, share, now, tau)
			end
		end
	end
end
-- 0..1: how surely pos lies in wet blood (0 = dry ground, 1 = a wet film of 0.2 mm or more)
function S.WetAt(pos, now)
	if not pos then return 0 end
	local N = G.Native
	if N and N.v6 then
		return N.WetAt(pos.x, pos.y, pos.z, now or CurTime(), S.WetTau()) or 0
	end
	local c = S.wet[WetKey(pos.x, pos.y, pos.z)]
	if not c then return 0 end
	local hmm = WetVol(c, now or CurTime(), S.WetTau()) / WET_AREA
	local x = math.Clamp((hmm - 0.05) / 0.15, 0, 1)
	return x * x * (3 - 2 * x)
end
-- (1.26.9b) the age of blood: how long the freshness of blood that arrived earlier counts against blood arriving now (s):
-- its weight falls to a third over a clotting time. Blood that came in long ago has clotted and dried (the simulation draws
-- that per texel); it should not make a lot of fresh blood landing on the same place look old - dull and darkened - as one
-- volume-weighted mean over all of it did
function S.AgeMemory()
	return math.max(G.CoagTime and G.CoagTime() or 180, 30)
end

-- Local travelling normals for the enhanced world layer. Events have no
-- volume of their own. Keep the simulation's mass/colour grid authoritative.
function S.PoolDisturb(p,pos,energy,feed)
    if not p or not p.N or p.N.z<=.45 or energy<=0 or not G.cv.surfaceenh:GetBool() then return end
    if G.cv.ripples:GetFloat()<=0 or not S.EnhancedReady() then return end
    local now=CurTime()
    local size=S.PATCH_UNITS
    local u,v=pos:Dot(p.U)/size-p.i,pos:Dot(p.V)/size-p.j
    local viscosity=math.Clamp(G.cv.viscosity:GetFloat(),.3,5)
    local speed=(feed and 108 or 141)/math.sqrt(.6+.4*viscosity)
    local duration=(feed and .89 or 1.18)/math.sqrt(.74+.26*viscosity)
    local reach=(duration*speed+32)/(size*G.UNITS_TO_CM*10)
    local minI,maxI=(u<reach and -1 or 0),(u>1-reach and 1 or 0)
    local minJ,maxJ=(v<reach and -1 or 0),(v>1-reach and 1 or 0)
    for di=minI,maxI do
        for dj=minJ,maxJ do
            local q=(di==0 and dj==0) and p or S.patches[p.plane.."|"..(p.i+di).."|"..(p.j+dj)]
            if q then
                local list=q.poolWaves or {}
                local x,y=u-di,v-dj
                local skip=false
                local slot,weak=1,math.huge
                for n=1,3 do
                    local e=list[n]
                    if e then
                        local age=now-e.t
                        -- Coalesce repeated feed stamps without resetting the moving crest.
                        if (x-e.x)^2+(y-e.y)^2 < (.95/size)^2 and age<(feed and .238 or .065) and energy<=e.k*1.35 then skip=true break end
                        local weight=e.k*math.max(0,1-age/e.life)^2
                        if weight<weak then slot,weak=n,weight end
                    else slot,weak=n,0 break end
                end
                if not skip and weak<energy then
                    list[slot]={x=x,y=y,t=now,k=energy,life=duration,speed=speed}
                    q.poolWaves=list
                    q.waveEnd=math.max(q.waveEnd or 0,now+duration)
                    q.nrmDirty=true
                end
            end
        end
    end
end

function S.WaveRow(e,now,strength)
    if e and strength>0 then
        local age=now-e.t
        local t=age/e.life
        if t>=0 and t<1 then
            local gain=math.min(1,age*22)*(1-t)^2
            return e.x,e.y,age*e.speed,(.5*e.k*strength/(.62+e.k*strength))*gain
        end
    end
    return 0,0,0,0
end

function S.Impact(pos, normal, vel, radiusU, volume, kind, spin, stretch, residue, tr, oxy, btype, extra)
	if not G.cv.enable:GetBool() or not G.cv.pools:GetBool() then G.DiagCount("world: impact ignored (ghmpb_pools / ghmpb_enable off)") return false end
	if tr and IsValid(tr.Entity) and not tr.Entity:IsWorld() and not S.IsGround(tr.Entity) then
		if kind == 4 then return false end
		local ek = (kind == 3 or kind == 5 or kind == 7) and 0 or (kind or 0)
		if G.Entities and G.Entities.Impact then
			return G.Entities.Impact(tr.Entity, pos, normal, vel, radiusU, volume, ek, spin, stretch, residue, nil,
				{ oxy = oxy, btype = btype, K = extra and extra.K, flags = extra and extra.flags, spines = extra and extra.spines })
		end
	end
	if kind == 5 and math.abs(spin or 1) ~= 3 then
		pos, vel, radiusU, volume = S.ClipPrint(pos, normal, vel, radiusU, volume, spin)
		if not pos then return false end
	elseif (kind == 3 or kind == 5 or kind == 7) and pos and normal then
		pos, vel, radiusU = S.ClipStroke(pos, normal, vel, radiusU)
	end
	if (kind or 0) == 1 and normal and normal.z > 0.45 and not (extra and extra.seepStep) and ((radiusU or 0) > 0.90 or (volume or 0) > 200) then
        -- Feed the exact remainder. The previous 28-unit cap lost part of large pours.
        local initial = math.min((volume or 0)*.06, 28)
        S.SeepPool(pos,normal,(volume or 0)-initial,math.Clamp((radiusU or 1)*.45,.48,1.25),tr,oxy,btype,vel)
        radiusU = math.Clamp((radiusU or .5)*.22,.22,.38)
        volume = initial
	end
	if (kind or 0) == 0 and vel and normal and normal.z > 0.85 and (volume or 0) >= 2 and not (extra and extra.noWave) then
		S.DripWave(pos, normal, vel, volume)
	end
	if (kind or 0) == 0 and vel and G.U and G.U.SplatShape then vel, stretch = G.U.SplatShape(vel, normal, stretch) end
	local surfTex = tr and tr.HitTexture
	if tr and IsValid(tr.Entity) and not tr.Entity:IsWorld() then
		local mats = tr.Entity:GetMaterials()
		surfTex = tr.Entity:GetMaterial() ~= "" and tr.Entity:GetMaterial() or (mats and mats[#mats]) or surfTex
	end
	local kindName = tr and G.SurfaceKindOf(tr) or "sealed"
	local sf = G.Surface[kindName] or G.Surface.sealed
	local carries = (kind or 0) <= 2 or kind == 6
	if sf.nostain then
		G.DiagCount("world: impact on a water / slime surface (no stain)")
		if carries and G.Water then G.Water.Enter(pos + normal * 0.3, vel, volume, btype, oxy) end
		return true
	end
	if bit.band(util.PointContents(pos + normal * 0.5), bit.bor(CONTENTS_WATER, CONTENTS_SLIME)) ~= 0 then
		G.DiagCount("world: impact under water (no stain)")
		if carries and G.Water then G.Water.Enter(pos + normal * 0.5, vel, volume, btype, oxy) end
		return true
	end
	if sf.drain and normal.z > 0.3 and (volume or 0) > 0 and (kind == 0 or kind == 1 or kind == 6) then
		local through = volume * sf.drain
		volume = volume - through
		local below = pos - normal * 2
		for _ = 1, 4 do
			if bit.band(util.PointContents(below), CONTENTS_SOLID) == 0 then break end
			below = below - normal * 2
		end
		if through > 1500 then
			local tr2 = util.TraceLine({ start = below, endpos = below - Vector(0, 0, 600), mask = MASK_SOLID_BRUSHONLY })
			if tr2.Hit and not tr2.StartSolid and not tr2.HitSky then
				S.Impact(Vector(tr2.HitPos), Vector(tr2.HitNormal), Vector(0, 0, -60), math.max(radiusU, 1), through - 1500, 1, 0, 1, 0, tr2, oxy, btype)
			end
			through = 1500
		end
		if through > 3 and G.Particles and G.Particles.Drips then
			G.Particles.Drips(below, Vector(vel.x * 0.3, vel.y * 0.3, math.min(vel.z * 0.4, -20)), through, nil, oxy, btype)
		end
		if volume < 1 then return true end
	end
	local p = S.GetPatch(pos, normal, true, surfTex, kindName)
	if not p then G.DiagCount("world: impact without a patch") return false end
	-- (2.1.3) Same-frame spatial coalescing (matching cl_entities.lua): merge nearby pending splats/pours on the same patch
	-- so high-rate buckshot & dripping corpses don't trigger hundreds of redundant WetAdd/Runs/GPU stamp passes per frame.
	local k0 = kind or 0
    local flowFront = k0==1 and extra and extra.seepStep and (stretch or 1)>1
    if p.hasBlood and not (extra and extra.noWave) then
        if k0==1 and (volume or 0)>=8 then
            local gain=math.Clamp(math.sqrt(volume/450)*.090,.028,.16)
            S.PoolDisturb(p,pos,gain*(flowFront and .66 or 1),true)
        elseif k0==0 and vel and (volume or 0)>=2 then
            local vn=math.max(0,-vel:Dot(p.N))
            if vn>28 then
                S.PoolDisturb(p,pos,math.Clamp(.23*math.sqrt(volume/30)*vn/145,.028,.44),false)
            end
        end
    end
    -- Keep travelling and stationary deposits separate within one simulation step.
    if not flowFront and (k0 == 0 or k0 == 1) and pos and #p.impacts > 0 then
		local list = p.impacts
		local nI = #list
		local govP = G.Gov and (G.Gov.p or 0) or 0
		local isFloor = normal and normal.z > 0.7
		local mr = k0 == 1 and (2.0 + 3.0 * govP) or (isFloor and (0.75 + 2.0 * govP) or (0.45 + 1.1 * govP))
		local px, py, pz = pos.x, pos.y, pos.z
		local bt0 = btype or 0
		local rCap = k0 == 1 and 2.6 or 1.4
		for idx = nI, math.max(1, nI - 7), -1 do
			local im = list[idx]
			if im.rx and im.kind == k0 and im.bt == bt0 and not im.flowFront then
				local dx, dy, dz = im.rx - px, im.ry - py, im.rz - pz
				local rr = mr + 0.45 * math.min(im.radius or 0, radiusU or 0)
				if dx * dx + dy * dy + dz * dz < rr * rr then
					local v0, v1 = im.volume or 0, volume or 0
					if v1 > 0 then
						im.oxy = ((im.oxy or p.oxy or 0.75) * v0 + (oxy or p.oxy or 0.75) * v1) / (v0 + v1)
						im.volume = v0 + v1
						im.radius = math.min(((im.radius or 0) ^ 3 + (radiusU or 0) ^ 3) ^ (1 / 3), rCap)
					end
					local nowM = CurTime()
					p.touched = nowM
					p.vol = (p.vol or 0) + v1
					if extra and extra._seep then p.fedT = nowM end
					G.Prof.Count("world impacts merged")
					return true
				end
			end
		end
	end
	if (kind == 0 or kind == 1 or kind == 3 or kind == 6) and G.Runs and (volume or 0) > 1 then
		local taken = G.Runs.Feed(p, pos, volume, radiusU, kind, tr, oxy, btype)
		if taken > 0 then
			volume = volume - taken
			if volume < 0.05 then return true end
		end
	end
	G.DiagCount("world: impacts painted")
	if carries and (volume or 0) >= 30 and G.Flies and G.Flies.Note then G.Flies.Note(pos, volume, radiusU, p.center) end
	local now = CurTime()
	-- 1.26.0: a patch that starts as pooling blood (kind 1) fades in instead of popping up (S.DrawOverlays)
	if not p.firstT then p.firstT, p.firstKind = now, kind or 0
	elseif (kind or 0) ~= 1 then p.firstKind = 0 end
	local seed = math.random()
	-- (1.26.9c) splats: a fresh drop on a floor keeps only a small stain share (about 5 %, a quarter of what the caller
	-- asks for); the rest is wet blood that dries on the drying clock like the pool next to it. Before, every splat was made
	-- at least 38 % dried stain the moment it landed, so spatter and droplets looked dark and dry beside a fresh, wet pool.
	-- On walls the caller's share is kept (no 38 % floor any more): the stain holds the forensic shape where the wet part
	-- runs down
	local resEff
	if k0 == 1 then
		resEff = math.Clamp(residue or 0.02, 0, 0.12)
	elseif k0 == 3 and normal and normal.z > 0.7 then
		-- Wet contact transfer should age with the pool, like a fresh drop.
		-- Keep the stronger residue on vertical streaks and leave wipes alone.
		resEff = math.Clamp(residue or 0.25, 0, 0.45) * 0.1
	elseif k0 == 3 or k0 == 4 or k0 == 5 or k0 == 7 then
		resEff = residue or 0.25
	elseif k0 == 0 then
		local r0 = math.Clamp(residue or 0.22, 0, 0.45)
		local newSh = G.NewShaders and G.NewShaders()
		resEff = (normal and normal.z > 0.7 and newSh) and math.min(r0, 0.22) * 0.25 or (newSh and r0 or math.max(residue or 0.38, 0.38))
	else
		resEff = math.max(residue or 0.38, 0.38)
	end
	-- (1.26.9b) a drop that falls into wet blood merges with it: (almost) no stain of its own, and its splash number is not
	-- sent (the shaders take a stain share of a fifth from every splat that carries one)
	local intoWet = (k0 == 0 and pos) and S.WetAt(pos, now) or 0
	local splK = extra and extra.K
	if intoWet > 0 then
		resEff = resEff + (0.02 - resEff) * intoWet
		if intoWet > 0.5 then splK = nil end
		S.mergedDrops = (S.mergedDrops or 0) + 1
	end
	-- (1.26.13) on floors, pooling blood lands as the Arma pool solver pours it: a round cap at the pool's own depth, 2.5 to
	-- 10 cm across whatever its volume (gpb_pool.cpp pour: radius sqrt(volume / (pi x front depth)), at least 2.5 cm). It
	-- landed in 1 to 5 cm and had to run out from there, and the fine squares (1.5 mm on Ultra) carry blood out more slowly
	-- per second than Arma's 1.7 cm cells: GMod's pools grew slower and stood deeper round the wound. (A source stamp is a
	-- Gaussian of radius R, Arma's cap a paraboloid of radius rc: R = rc / sqrt 3 spreads the blood the same way)
	if flowFront then
        -- A thick pour widens its leading edge. Avoid a fixed minimum diameter for fine branches.
        radiusU=math.max(radiusU, math.min(1.75,math.sqrt(volume/(math.pi*2.35))/19.05))
    elseif G.ARMA_POOLS and k0 == 1 and normal and normal.z > 0.85 and (volume or 0) > 0 then
		local hp = 0.5 + 2.2 * math.Clamp(sf.pin or 0.5, 0, 1)
		radiusU = math.max(radiusU or 0, math.Clamp(math.sqrt(volume / (math.pi * hp)), 25, 100) / 19.05 * 0.577)
	end
	if k0 ~= 4 and k0 ~= 6 and pos then S.WetAdd(pos, (volume or 0) * (1 - resEff), radiusU, now, normal) end
	local rec
	local function add(pp)
		local ppAlt = kind ~= 4 and S.TypeSlot(pp, btype, volume) or false
		pp.touched = now
		S.ageDirty = true
		if (volume or 0) > 10 then pp.soakT0 = now end
		if k0 ~= 1 then pp.firstKind = 0 end
		pp.vol = (pp.vol or 0) + (volume or 0)
		-- (1.26.6) the (volume-weighted) time its blood arrived: blood darkens and loses its shine as it ages, and a few
		-- fresh drops on an old pool hardly make it look fresh again
		if kind ~= 4 and (volume or 0) > 0 then
			local w0 = pp.ageVol or 0
			-- (1.26.9b) the blood that came in earlier counts less the longer ago it arrived (S.AgeMemory): a lot of fresh
			-- blood on a patch that already held blood looks fresh, not as old as the mean of all of it
			if w0 > 0 and pp.ageT then w0 = w0 * math.exp(-math.max(now - pp.ageT, 0) / S.AgeMemory()) end
			pp.bornT = (w0 > 0 and pp.bornT) and (pp.bornT * w0 + now * volume) / (w0 + volume) or now
			pp.ageVol = math.min(w0 + volume, 1e7)
			pp.ageT = now
		end
		S.emptyAt=nil pp.wetUntil = math.max(pp.wetUntil, now + G.DryTime() / G.DryMult(pp.surfName) * 1.4 + 5)
		-- (1.26.9c) the patch's oxygenation is the volume-weighted mix of the blood that came in (blood that came in long ago
		-- counts less): the settled layer of a pool fed by two bodies, or by an arterial and a venous wound, keeps a mixed red,
		-- not the colour of whatever landed last
		if oxy then
			local v = math.max(volume or 0, 1)
			local w0 = pp.oxyW or 0
			if w0 > 0 and pp.oxyT then w0 = w0 * math.exp(-math.max(now - pp.oxyT, 0) / 90) end
			pp.oxy = ((pp.oxy or oxy) * w0 + oxy * v) / (w0 + v)
			pp.oxyW, pp.oxyT = math.min(w0 + v, 1e7), now
		end
		if extra and extra.wound and (kind or 0) == 1 then pp.woundPool = true end
		-- (1.26.9d) a patch a bleeding body keeps feeding: its blood stays mobile (see GPU.SimParams fed)
		if extra and extra._seep then pp.fedT = now end
		if btype ~= nil and kind ~= 4 and (volume or 0) > 0 then
			local tv = pp.tvol or {}
			pp.tvol = tv
			tv[btype] = (tv[btype] or 0) + volume
			local best, bv = pp.btype, -1
			for t, v in pairs(tv) do if v > bv then best, bv = t, v end end
			pp.btype = best
		elseif not pp.tvol then
			pp.btype = btype or pp.btype
		end
		pp.bakeNow = nil
		if #pp.impacts < 128 then
			local im = rec
			if not im or im.normal ~= pp.N or im.alt ~= ppAlt or not oxy then
				im = { wpos = pos, normal = pp.N, vel = vel, radius = radiusU, volume = volume,
					kind = k0, flowFront = flowFront, spin = spin or 0, stretch = (k0 == 1 and not flowFront) and 1 or (stretch or 1), residue = resEff, seed = seed,
					spines = extra and extra.spines, K = splK, flags = extra and extra.flags, alt = ppAlt,
					oxy = oxy or pp.oxy, rx = pos and pos.x, ry = pos and pos.y, rz = pos and pos.z, bt = btype or 0 }
				if not rec then rec = im end
			end
			pp.impacts[#pp.impacts + 1] = im
		end
	end
	add(p)
	if (kind == 0 or kind == 1) and (volume or 0) > 150 and G.Elem and G.Elem.NoteFresh then G.Elem.NoteFresh(p, pos, volume) end
	local reach
	if kind == 1 then
		local poolR = math.sqrt((p.vol or 0) / (math.pi * 2.0)) / 19.05 + 2
		reach = math.min(math.max(radiusU * 2.6 * (flowFront and math.sqrt(stretch) or 1) + 0.5, poolR), S.PATCH_UNITS * 0.9)
	elseif kind == 6 then reach = math.min(radiusU + 0.5, S.PATCH_UNITS * 0.9)
	elseif (kind or 0) >= 3 then reach = math.min(radiusU * 1.4 + vel:Length() + 0.5, S.PATCH_UNITS * 0.9)
	else reach = SplatReach(radiusU, vel, p.N, stretch) end
	local P = S.PATCH_UNITS
	if not p.geo then GeoNums(p) end
	local rx, ry, rz = pos.x - p.gox, pos.y - p.goy, pos.z - p.goz
	local lu = rx * p.gux + ry * p.guy + rz * p.guz
	local lv = rx * p.gvx + ry * p.gvy + rz * p.gvz
	if lu < reach or lu > P - reach or lv < reach or lv > P - reach then
		local live = S.patches
		for du = -1, 1 do
			for dv = -1, 1 do
				if du ~= 0 or dv ~= 0 then
					local nearU = (du == -1 and lu < reach) or (du == 1 and lu > P - reach) or du == 0
					local nearV = (dv == -1 and lv < reach) or (dv == 1 and lv > P - reach) or dv == 0
					if nearU and nearV then
						local q = live[p.plane .. "|" .. (p.i + du) .. "|" .. (p.j + dv)]
						if not q then
							local tu = du == 0 and lu or (du < 0 and -1 or P + 1)
							local tv = dv == 0 and lv or (dv < 0 and -1 or P + 1)
							q = S.GetPatch(p.origin + p.U * tu + p.V * tv, p.N, true, surfTex, kindName)
						end
						if q and q ~= p then add(q) end
					end
				end
			end
		end
	end
	return true
end

S.seepList = S.seepList or {}
function S.SeepPool(pos, normal, volume, targetR, tr, oxy, btype, vel)
	if not pos or not normal or (volume or 0) <= 1 then return end
	local now = CurTime()
	for i = #S.seepList, 1, -1 do
		local s = S.seepList[i]
		if s.n:Dot(normal) > 0.9 and s.pos:DistToSqr(pos) < 16 and s.btype == (btype or 0) then
			local rem = math.max(s.vol - s.emitted, 0) + volume
			-- Keep the committed position of each front on a refill.
            if s.fronts and #s.fronts==0 then s.fronts=nil end
            if s.fronts then
                for _,f in ipairs(s.fronts) do
                    f.run=math.min(s.branch and 42 or 24,math.max(f.run,f.travel+math.sqrt(volume)*.016))
                end
            end
            if oxy then s.oxy=(s.oxy*(rem-volume)+oxy*volume)/rem end
            s.vol = rem
			s.emitted = 0
			s.t0 = now - math.min(now - s.t0, 0.35)
			s.dur = math.Clamp(1.35 + math.sqrt(rem) * 0.020, 1.35, 4.2)
			s.rMax = math.Clamp(math.max(s.rMax, targetR or 0.85), 0.45, 1.30)
			return
		end
	end
	if #S.seepList >= 48 then table.remove(S.seepList, 1) end
	S.seepList[#S.seepList + 1] = {
		pos = Vector(pos),
		n = Vector(normal),
		vol = volume,
		emitted = 0,
		r0 = 0.26,
		rMax = math.Clamp(targetR or 0.85, 0.45, 1.30),
		t0 = now,
		dur = math.Clamp(1.35 + math.sqrt(volume) * 0.022, 1.35, 4.4),
		lastT = now,
		nextT = now + 0.06,
		tr = tr,
		oxy = oxy or 0.75,
		btype = btype or 0,
		vel = vel and Vector(vel) or vector_origin,
	}
end

-- Pools feed a central patch and up to three travelling fronts. They all stamp the
-- same fluid grid so a confluence has one depth, one normal and one wet edge.
local function newFront(s, dir, length, phase, thin)
    return {pos=s.pos,axis=dir,side=s.n:Cross(dir),run=length,
        phase=phase,thin=thin,travel=0,stopped=false}
end

local function prepareFronts(s)
    if s.fronts then return end
    s.fronts={}
    if s.n.z < .88 or s.vol < 2100 or not s.tr or not s.tr.HitWorld then return end
    local sf=G.Surface[G.SurfaceKindOf(s.tr)] or G.Surface.sealed
    if sf.drain and sf.drain>0 then return end
    local n=s.n
    local seed=(s.pos.x*.146 + s.pos.y*.285 + s.pos.z*.19) % (2*math.pi)
    local down=n*n.z-Vector(0,0,1)
    local along=s.vel-n*n:Dot(s.vel)
    local t=Vector(math.cos(seed),math.sin(seed),0)
    t=(t-n*n:Dot(t)):GetNormalized()
    local speed=along:Length()
    local inertia=math.Clamp(speed/90,0,1)
    local dir=(t*(1-.83*inertia)+along:GetNormalized()*inertia+down*5):GetNormalized()
    if dir:LengthSqr()<.8 then dir=t end
    local grip=math.Clamp(sf.pin or .5,0,1)
    local span=math.Clamp(math.sqrt(s.vol/(math.pi*1.35))/19.05,1,13)
    local run=math.min(24,span*(1.55+.72*inertia+down:Length()*1.65)*(1.12-.33*grip))
    local lean=math.sin(seed*3.13)
    local side=n:Cross(dir)
    -- A backward branch on level ground turns across the fall on an incline.
    local fork=(dir*(-.73+.24*lean)+side*(lean<0 and -.58 or .58)+down*3.1):GetNormalized()
    -- A low-volume stream with substantial momentum makes a narrow runnel.
    s.slender=s.vol<18000 and speed>57
    if s.slender then run=math.min(15,run*1.72) end
    -- On hard floors leave a thread of liquid behind an advancing lobe.
    -- A later fork starts at the same moving position, so it stays connected.
    local strength=G.cv.branching:GetFloat()
    local kind=G.SurfaceKindOf(s.tr)
    if strength>0 and s.vol>=6700 and n.z>.94 and
        (kind=="concrete" or kind=="sealed" or kind=="stone" or kind=="brick"
         or kind=="metal" or kind=="glass" or kind=="wood" or kind=="plaster") then
        local k=math.min(1,math.sqrt(s.vol/42000))*strength
        s.branch=k
        local length=math.min(38,run*(1+1.18*k)+k*3.1)
        s.fronts[1]=newFront(s,dir,length,seed,s.slender)
        if s.vol>=13500 and not s.slender and fork:LengthSqr()>.8 then
            local spread=.49+.14*math.cos(seed*2.7)
            s.fronts[2]=newFront(s,fork,length*spread,seed+3.4,true)
        end
        return
    end
    s.fronts[1]=newFront(s,dir,run,seed,s.slender)
    if s.vol>=8500 and not s.slender and fork:LengthSqr()>.8 then
        s.fronts[2]=newFront(s,fork,run*(.79+.16*math.cos(seed*2.7)),seed+3.4,true)
    end
end

local function advanceFront(s,f,progress)
    if f.stopped then return end
    -- Limit the distance per update even at low frame rates. Follow the floor
    -- and pin to walls, gaps and ledges instead of bridging disconnected faces.
    local stepMax=f.thin and .76 or 1.16
    if s.branch then stepMax=f.thin and 1.22 or 1.58 end
    local delta=math.min(progress*f.run-f.travel,stepMax)
    if delta<.015 then return end
    local x=f.travel
    local bend=.47*math.sin(f.phase+.52*x)+.16*math.cos(.99*x-1.6*f.phase)
    if s.branch then
        bend=bend+math.min(1,s.branch)*(.54*math.sin(f.phase*2+.24*x)+.12*math.sin(x*1.57-f.phase))
    end
    local dir=(f.axis+f.side*bend):GetNormalized()
    local target=f.pos+dir*delta
    local up=s.n*.34
    local wall=util.TraceLine({start=f.pos+up,endpos=target+up,mask=MASK_SOLID_BRUSHONLY})
    if wall.Hit or wall.StartSolid then f.stopped=true return end
    local ground=util.TraceLine({start=target+up,endpos=target-up,mask=MASK_SOLID_BRUSHONLY})
    if not ground.HitWorld or ground.HitSky or ground.StartSolid or ground.HitNormal:Dot(s.n)<.994
        or math.abs((ground.HitPos-target):Dot(s.n))>.105 then f.stopped=true return end
    local mid=(f.pos+ground.HitPos)*.5
    f.pos=ground.HitPos
    f.travel=x+delta
    return mid,dir,delta
end

local SEEP_EXTRA={seepStep=true,_seep=true}
local function feedPool(s,dVol,u,rCur,pressure)
    prepareFronts(s)
    local left=dVol
    local frontCount=#s.fronts
    if frontCount>0 and pressure<.95 then
        -- A thick moving head narrows as supply falls. A less well fed branch
        -- leaves a slender, meandering trace. Unused portions stay at the source.
        local fill=math.Clamp(s.emitted/s.vol,0,1)
        local prog=.34*u+.66*fill
        local limit=(pressure>.54 and 1 or frontCount)
        if s.branch and pressure<.38 and frontCount==2 and s.vol>=36000 then
            local main=s.fronts[1]
            if not main.stopped and main.travel>main.run*.32 then
                local lateral=math.cos(main.phase*1.49)>0 and 1 or -1
                local fork=newFront(s,(main.axis*.52+main.side*lateral):GetNormalized(),
                    main.run*(.29+.06*math.sin(main.phase)),main.phase+1.8,true)
                fork.pos=Vector(main.pos)
                fork.born=prog
                s.fronts[3]=fork
            end
        end
        for j=1,limit do
            local f=s.fronts[j]
            local start=(f.thin and not s.slender) and .105 or .035
            if f.born then start=f.born end
            local phase=math.Clamp((prog-start)/math.max(.001,1-start),0,1)
            if s.branch then
                -- Retain liquid at the tip during the last part of the pour.
                phase=math.min(1,phase*1.28)
            end
            local pos,dir,step=advanceFront(s,f,phase)
            if pos then
                local wave=math.sin(.93*f.travel+f.phase)
                local share=(s.slender and .36 or (f.thin and .062 or (.40+.066*wave))) * math.min(phase*7,1)
                if s.branch then
                    local swell=.5+.5*math.sin(f.phase+.49*f.travel)
                    local bulb=math.Clamp((phase-.68)/.25,0,1)
                    local weight=j==1 and (.255+.22*swell+.12*bulb) or
                        (j==2 and (.069+.067*swell+.06*bulb) or (.048+.054*swell+.043*bulb))
                    share=share+(weight-share)*math.min(1,s.branch)
                end
                local amount=math.min(left,dVol*share)
                if amount>.15 then
                    local taper=1-.43*phase^2
                    local width=math.Clamp((f.thin and .225 or .52)*taper*(1+.19*wave),.19,.82)
                    if s.branch then
                        local swell=(.5+.5*math.sin(.49*f.travel+f.phase))^2
                        local lobe=math.max(swell,math.Clamp((phase-.68)/.25,0,1))
                        local desired=f.thin and (.18+.25*lobe) or (.25+.73*lobe)
                        width=width+(desired-width)*math.min(1,s.branch)
                    end
                    local major=math.max(width*1.42,step*.86+.15)
                    local radius=math.sqrt(width*major)
                    local stretch=math.Clamp(major/width,1.08,4.4)
                    local ok=S.Impact(pos,s.n,dir*(6+10*(1-phase)),radius,amount,1,0,stretch,.018,
                        s.tr,s.oxy,s.btype,SEEP_EXTRA)
                    if ok then left=left-amount end
                end
            elseif s.branch and phase>=1 and not f.stopped and f.travel>=f.run-.03 then
                local amount=math.min(left,dVol*(j==1 and .40 or .12))
                if amount>.15 and S.Impact(f.pos,s.n,vector_origin,f.thin and .48 or .85,amount,1,0,1.08,.018,
                        s.tr,s.oxy,s.btype,SEEP_EXTRA) then left=left-amount end
            end
        end
    end
    if left>0 then
        local push=s.vel*.12
        S.Impact(s.pos,s.n,push,rCur,left,1,0,1,.02,s.tr,s.oxy,s.btype,SEEP_EXTRA)
    end
end


function S.StepSeep(now)
	if #S.seepList == 0 then return end
	local U = G.U
	for i = #S.seepList, 1, -1 do
		local s = S.seepList[i]
		if now >= s.nextT then
			local dt = math.max(now - s.lastT, 0.04)
			s.lastT = now
			local govP = G.Gov and (G.Gov.p or 0) or 0
			s.nextT = now + 0.12 * (1 + govP)
			local u = math.Clamp((now - s.t0) / s.dur, 0, 1)
			local w = math.max(6 * u * (1 - u), 0.18)
			local dVol = math.min(s.vol - s.emitted, s.vol * (dt / s.dur) * w)
			if u >= 1 then dVol = s.vol - s.emitted end
			if dVol > 0 then
				s.emitted = s.emitted + dVol
				local rCur = s.r0 + (s.rMax - s.r0) * (u ^ 0.65)
				feedPool(s,dVol,u,rCur,govP)
			end
			if s.emitted >= s.vol - .00001 or u >= 1 then
				table.remove(S.seepList, i)
			end
		end
	end
end

function S.Element(pos, R, op, k, path, vol, btype)
	local n = 0
	local now = CurTime()
	local P = S.PATCH_UNITS
	local reach = R + (path and path:Length() or 0) + P * 0.75
	local reach2 = reach * reach
	local seed = math.random()
	for _, p in pairs(S.patches) do
		if p.hasBlood and p.slot and not p.pendingBake and #p.impacts < 500 and p.center:DistToSqr(pos) < reach2 then
			local rel = pos - p.origin
			if math.abs(rel:Dot(p.N)) < math.max(R * 0.7, 12) then
				local alt = false
				if op == 12 and (vol or 0) > 0 then alt = S.TypeSlot(p, btype or G.ACID_TYPE, vol) end
				p.impacts[#p.impacts + 1] = { wpos = pos, normal = p.N, vel = path or Vector(0, 0, 0), radius = R,
					volume = vol or 0, kind = 4, spin = op, stretch = math.Clamp(k, 0, 1), residue = 0, seed = seed,
					alt = alt, oxy = p.oxy }
				if op ~= 13 and op ~= 14 then p.touched = now end
				S.emptyAt=nil p.wetUntil = math.max(p.wetUntil, now + 6)
				n = n + 1
			end
		end
	end
	return n
end

-- (1.26.9d) a drop falling into wet blood sends a ring wave out through it: a short outward shove of the blood around
-- the spot (the element "wave" op - momentum only, the blood keeps its volume), which the surface shader draws as ripples
-- running out across the flow. Dry floor is untouched (the op only moves wet blood). Steep falls only (spray skimming in
-- at a low angle does not ring), at most one every 0.06 s; new shader pack only
S.waveT = S.waveT or 0
function S.DripWave(pos, normal, vel, volume)
	local m = G.cv.ripples and G.cv.ripples:GetFloat() or 1
	if m <= 0 or not (G.NewShaders and G.NewShaders()) then return end
	local now = CurTime()
	if now < S.waveT then return end
	local sp = vel:Length()
	local vn = -vel:Dot(normal)
	if sp < 60 or vn < 0.7 * sp then return end
	S.waveT = now + 0.06
	local k = math.Clamp(0.014 * m * math.sqrt(volume / 30) * (vn / 220), 0.004, 0.06)
	return S.Element(pos, math.Clamp(2.2 + 0.5 * volume ^ (1 / 3), 2.5, 6), 13, k)
end
-- (1.26.9d) blood welling into a pool from a body (cl_wounds.lua): a gentle, repeated stir round the spot it comes in at
function S.WellWave(pos, k)
	local m = G.cv.ripples and G.cv.ripples:GetFloat() or 1
	if m <= 0 or not (G.NewShaders and G.NewShaders()) then return end
	local p=FindPatch(pos,Vector(0,0,1))
    if p and p.hasBlood then S.PoolDisturb(p,pos,math.Clamp(k*11,.065,.37),false) end
    S.Element(pos, 3.5, 13, math.Clamp(k * m, 0.003, 0.04))
end

-- (2.1.0) Check whether live wet blood exists at pos/normal (used by cl_footprints.lua for stepping/smudging inside pools)
function S.HasLiveBloodAt(pos, normal)
	if not pos then return nil, 0 end
	local p = FindPatch(pos, (normal or Vector(0, 0, 1)):GetNormalized())
	if p and p.hasBlood and not p.pendingBake and CurTime() < (p.wetUntil or 0) then
		local hApprox = math.max(math.Clamp((p.vol or 0) / 14000, 0.06, 1.5), S.WetAt(pos) * 0.45)
		return p, hApprox
	end
	local w = S.WetAt(pos)
	if w > 0.05 then return nil, w * 0.35 end
	return nil, 0
end

local function QueueDentOnNear(pos, n, reach, rec)
	local P = S.PATCH_UNITS
	local px, py, pz = pos.x, pos.y, pos.z
	local nx, ny, nz = n.x, n.y, n.z
	local cx, cy, cz = floor(px / CELL), floor(py / CELL), floor(pz / CELL)
	local cells, live = S.cells, S.patches
	local now = CurTime()
	local hits, maxVol = 0, 0
	for dx = -1, 1 do
		for dy = -1, 1 do
			for dz = -1, 1 do
				local c = cells[CKey(cx + dx, cy + dy, cz + dz)]
				if c then
					for p in pairs(c) do
						if p.impacts and live[p.key] == p and p.hasBlood and not p.pendingBake and p.slot and p.slot.dent then
							if not p.geo then GeoNums(p) end
							if p.gnx * nx + p.gny * ny + p.gnz * nz > 0.82 then
								local rx, ry, rz = px - p.gox, py - p.goy, pz - p.goz
								local h = rx * p.gnx + ry * p.gny + rz * p.gnz
								if h > -5 and h < 5 then
									local lu = rx * p.gux + ry * p.guy + rz * p.guz
									local lv = rx * p.gvx + ry * p.gvy + rz * p.gvz
									if lu >= -reach and lu <= P + reach and lv >= -reach and lv <= P + reach then
										p.dentStamps = p.dentStamps or {}
										if #p.dentStamps < 32 then
											p.dentStamps[#p.dentStamps + 1] = rec
										end
										p.hasDent = true
										p.dentUntil = now + 20
										p.touched = now
										p.bakeNow = nil
										S.emptyAt=nil p.wetUntil = math.max(p.wetUntil or 0, now + 12)
										hits = hits + 1
										if (p.vol or 0) > maxVol then maxVol = p.vol or 0 end
									end
								end
							end
						end
					end
				end
			end
		end
	end
	return hits, maxVol
end

-- (2.1.0) Stamp a shoe sole / boot lug / creature paw depression + raised annular rim + directional smudge into s.dent
S.footWaveT = S.footWaveT or 0
function S.FootDent(pos, normal, dir, slideVel, R, sideOrShape, isCreature, isRunning)
	if not G.cv.enable:GetBool() or not G.cv.pools:GetBool() or not pos or not normal then return false end
	if not S.EnhancedReady() then return false end
	local n = normal:GetNormalized()
	local fdir = dir and dir:LengthSqr() > 1e-6 and dir:GetNormalized() or Vector(1, 0, 0)
	local sv = slideVel and Vector(slideVel) or vector_origin
	local rad = math.max(R or 5.5, 0.4)
	local slideSp = sv:Length()
	local weight = isRunning and 1.25 or math.Clamp(0.92 + slideSp / 260, 0.92, 1.35)
	if isCreature then weight = weight * 0.95 end
	local rec = {
		pos = Vector(pos), dir = fdir, slide = sv, r = rad,
		side = sideOrShape or 1, weight = weight, seed = math.random(), isDrag = false,
	}
	local hits, maxVol = QueueDentOnNear(pos, n, rad * 1.65 + 1.0, rec)
	if hits == 0 then return false end
	local now = CurTime()
	if now >= S.footWaveT then
		S.footWaveT = now + 0.065
		local wk = isRunning and 0.028 or (slideSp > 25 and 0.020 or 0.012)
		S.WellWave(pos, wk)
		-- In thick pools, inject a gentle mass-conserving outward radial push so pool edges visibly ripple/bulge outward
		if maxVol > 4000 then
			local m = G.cv.ripples and G.cv.ripples:GetFloat() or 1
			if m > 0 then
				S.Element(pos, math.Clamp(rad * 1.05, 2.5, 8.5), 13, math.Clamp((isRunning and 0.034 or 0.018) * m, 0.005, 0.05))
			end
		end
	end
	return true
end

-- (2.1.0) Stamp a smooth ragdoll limb drag furrow + raised side banks + directional smudge vector into s.dent
function S.DragDent(pos, normal, seg, R, speed)
	if not G.cv.enable:GetBool() or not G.cv.pools:GetBool() or not pos or not normal or not seg then return false end
	if not S.EnhancedReady() then return false end
	local n = normal:GetNormalized()
	local sv = Vector(seg)
	local rad = math.max(R or 2.4, 0.45)
	local segLen = sv:Length()
	if segLen < 0.05 then return false end
	local rec = {
		pos = Vector(pos), dir = vector_origin, slide = sv, r = rad,
		side = 0, weight = math.Clamp(0.68 + (speed or 0) / 140, 0.68, 1.35), seed = math.random(), isDrag = true,
	}
	local hits = QueueDentOnNear(pos, n, rad * 1.65 + segLen + 1.0, rec)
	if hits>0 then S.PoolDisturb(FindPatch(pos,n),pos,math.Clamp((speed or 0)*.002,.08,.28),true) end
    return hits > 0
end

local cornerW = { 0, 0, 0, 1 }
local function FlushDentStamps(p)
	local list = p.dentStamps
	if not list or #list == 0 then return end
	p.dentStamps = {}
	if not footStampMat or not p.slot or not p.slot.dent then return end
	if not p.geo then GeoNums(p) end
	local s = p.slot
	local P = S.PATCH_UNITS
	local nx, ny, nz = p.gnx, p.gny, p.gnz
	for _, st in ipairs(list) do
		local dSrc = p.dentCur or 1
		local dDst = 3 - dSrc
		footStampMat:SetTexture("$basetexture", s.st[p.cur])
		footStampMat:SetTexture("$texture1", s.dent[dSrc])
		footStampMat:SetTexture("$texture2", s.aux[p.cur])
		GPU.SetC(footStampMat, 0, st.pos.x, st.pos.y, st.pos.z, st.r)
		GPU.SetC(footStampMat, 1, st.dir.x, st.dir.y, st.dir.z, st.side)
		GPU.SetC(footStampMat, 2, st.slide.x, st.slide.y, st.slide.z, st.weight)
		GPU.SetC(footStampMat, 3, st.seed, st.isDrag and 1 or 0, 0, 0)
		render.PushRenderTarget(s.dent[dDst])
		render.SetMaterial(footStampMat)
		GPU.FullQuad(s.res, s.res, function(ci, u, v)
			local a, b = u * P, v * P
			cornerW[1], cornerW[2], cornerW[3] = p.gox + p.gux * a + p.gvx * b, p.goy + p.guy * a + p.gvy * b, p.goz + p.guz * a + p.gvz * b
			return cornerW
		end, { nx, ny, nz, 0 })
		render.PopRenderTarget()
		p.dentCur, p.wroteDent = dDst, true
	end
	p.hasDent = true
	p.dentUntil = CurTime() + 20
	p.nrmDirty = true
	p.stepN = (p.stepN or 0) + 1
end

local function StepDent(p, dt, now)
	if not dentMat or not p.slot or not p.slot.dent then return end
	local s = p.slot
	local dSrc = p.dentCur or 1
	local dDst = 3 - dSrc
	local physMid = G.SurfaceMatId[p.surfName or "sealed"] or 0
	local porosity = G.SurfaceMatValue(physMid, "porosity")
	local wickSpeed = G.SurfaceMatValue(physMid, "wickSpeed")
	local soakRamp = G.SoakRamp and G.SoakRamp(p.surfName, now - (p.soakT0 or p.firstT or now)) or 1
	local dryHint = math.Clamp((now - (p.bornT or p.firstT or now)) / math.max(G.DryTime and G.DryTime() or 240, 10), 0, 1)
	local isFloor = (p.N and p.N.z > 0.45) and 1 or 0
	dentMat:SetTexture("$basetexture", s.st[p.cur])
	dentMat:SetTexture("$texture1", s.aux[p.cur])
	dentMat:SetTexture("$texture2", s.dent[dSrc])
	dentMat:SetTexture("$texture3", s.force)
	GPU.SetC(dentMat, 0, 1 / s.res, dt, porosity, wickSpeed)
	GPU.SetC(dentMat, 1, soakRamp, now, p.i, p.j)
	GPU.SetC(dentMat, 2, isFloor, dryHint, 0, 0)
	render.PushRenderTarget(s.dent[dDst])
	render.SetMaterial(dentMat)
	GPU.SimQuad(s.res)
	render.PopRenderTarget()
	p.dentCur, p.wroteDent = dDst, true
	p.nrmDirty = true
end

local coneHalf = math.rad(60)
local cc, ss = math.cos(coneHalf + .05), math.sin(coneHalf + .05)
local function UpdateCone()
	local fov = 90
	local vs = render.GetViewSetup and render.GetViewSetup()
	if vs and vs.fov then fov = vs.fov elseif IsValid(LocalPlayer()) then fov = LocalPlayer():GetFOV() end
	local aspect = ScrW() / math.max(ScrH(), 1)
	local th = math.tan(math.rad(math.Clamp(fov, 10, 170)) * 0.5) * aspect / (4 / 3)
	local tv = th / aspect
	coneHalf = math.atan(math.sqrt(th * th + tv * tv))
	cc, ss = math.cos(coneHalf + .05), math.sin(coneHalf + .05)
end
local PATCH_R = 32
local ex, ey, ez, fx, fy, fz = 0, 0, 0, 1, 0, 0
local function SetEye(eye, fwd)
	ex, ey, ez = eye.x, eye.y, eye.z
	fx, fy, fz = fwd.x, fwd.y, fwd.z
end
local function Nums(p)
	local c, n = p.center, p.N
	p.cx, p.cy, p.cz, p.nx, p.ny, p.nz = c.x, c.y, c.z, n.x, n.y, n.z
	p.probePos = c + n * 4
end
local function InView(p)
	if not p.cx then Nums(p) end
	local dx, dy, dz = p.cx - ex, p.cy - ey, p.cz - ez
	local d2 = dx*dx + dy*dy + dz*dz
	if d2 > 5000*5000 or dx*p.nx + dy*p.ny + dz*p.nz >= 0 then return false end
	if d2 < PATCH_R*PATCH_R*2.25 then return true end
	return dx*fx + dy*fy + dz*fz > cc * math.sqrt(d2 - PATCH_R*PATCH_R) - ss * PATCH_R
end
S.InView = function(p, eye, fwd) SetEye(eye, fwd) return InView(p) end

function S.UpdateFluidNormals(p, ndepth, now)
	if not fluidNrmMat or not p or not p.slot or not p.slot.nrm or p.pendingBake then return end
	if not p.bumpDone then S.AssignBump(p) end
	local s = p.slot
	local P = S.PATCH_UNITS
	local texCm = P / s.res * G.UNITS_TO_CM
	ndepth = ndepth or (G.cv.normaldepth:GetFloat() * (G.ThickPools() and G.THICK_POOLS_RELIEF or 1))
	now = now or CurTime()
	local kind = (G.cv.surfbump:GetBool() and p.bumpTex and p.bmap) and p.bumpKind or 0
	local mapping = p.bmap or p.channelMap
	if p.nrmMap ~= mapping or not p.nrmUV then
		local bu0, bv0 = BumpUV(p, p.origin)
		local bu1, bv1 = BumpUV(p, p.origin + p.U * P)
		local bu2, bv2 = BumpUV(p, p.origin + p.V * P)
		p.nrmUV = { bu0, bv0, bu1 - bu0, bu2 - bu0, bv1 - bv0, bv2 - bv0 }
		p.nrmMap = mapping
	end
	local uv = p.nrmUV
	local matId = S.MatId(p.surfName)
	local physMid = G.SurfaceMatId[p.surfName or "sealed"] or 0
	local porosity = G.SurfaceMatValue(physMid, "porosity")
	local dryRough = G.SurfaceMatValue(physMid, "dryRough")
	local gAge = now - (p.groupBorn or p.bornT or p.touched or now)
	local poolLook = math.Clamp(G.cv.poollook:GetFloat(), 0, 2) * (G.FreshWet and G.FreshWet(gAge) or 1)
    local normalShader=fluidNrmMat
    local bump=kind>0 and p.bumpTex or WHITE
    local dent=s.dent[p.dentCur or 1]
    if not GPU.isDX11 then
        local pass=s.normalPass
        if not pass then pass={} s.normalPass=pass end
        local k=p.cur
        local mat=pass[k]
        if not mat then
            mat=GPU.Mat("wfnrm_"..s.id.."_"..s.res.."_"..k,"clip_vs30","fluidnrm_ps30",{
                ["$basetexture"]=s.st[k]:GetName(), ["$texture1"]=s.aux[k]:GetName(),
                ["$texture2"]=s.bed:GetName(), ["$texture4"]=dent:GetName(),
                ["$texture5"]=s.force:GetName(), ["$texture6"]=GPU.MatTable():GetName(), ["$tcsize0"]=4},true)
            pass[k]=mat
        end
        if pass[k+2]~=bump then mat:SetTexture("$texture3",bump) pass[k+2]=bump end
        if pass[k+4]~=dent then mat:SetTexture("$texture4",dent) pass[k+4]=dent end
        normalShader=mat
    else
        normalShader:SetTexture("$basetexture",s.st[p.cur])
        normalShader:SetTexture("$texture1",s.aux[p.cur])
        normalShader:SetTexture("$texture2",s.bed)
        normalShader:SetTexture("$texture3",bump)
        normalShader:SetTexture("$texture4",dent)
        normalShader:SetTexture("$texture5",s.force)
    end
	local mt = GPU.MatTable()
	if GPU.texCache[normalShader] ~= mt then GPU.texCache[normalShader] = mt normalShader:SetTexture("$texture6", mt) end
	GPU.SetC(normalShader, 0, 1 / s.res, texCm, ndepth, now)
	GPU.SetC(normalShader, 1, uv[1], uv[2], kind, matId)
	GPU.SetC(normalShader, 2, uv[3], uv[4], uv[5], uv[6])
	GPU.SetC(normalShader, 3, p.surf.rough or 0.4, p.surf.fabric or 0, porosity, dryRough)
	local waves=p.poolWaves
    local strength=G.cv.ripples:GetFloat()
    if waves and (now>=p.waveEnd or strength<=0) then
        p.poolWaves,p.waveEnd=nil,nil
        waves=nil
    end
    local ax,ay,az,aw=S.WaveRow(waves and waves[1],now,strength)
    local bx,by,bz,bw=S.WaveRow(waves and waves[2],now,strength)
    local cx,cy,cz,cw=S.WaveRow(waves and waves[3],now,strength)
    GPU.SetRowsN(normalShader, "$viewprojmat", 0, poolLook, p.i, p.j,
        ax,ay,az,aw, bx,by,bz,bw, cx,cy,cz,cw)
	render.PushRenderTarget(s.nrm)
	render.SetMaterial(normalShader)
	GPU.SimQuad(s.res)
	render.PopRenderTarget()
	p.nrmDirty = false
	p.nrmBuilt = true
	p.nrmNDepth = ndepth
	p.lastNrmT = now
	p.lastNrmStepN = p.stepN or 0
	G.Prof.Count("world aux texels (M)", (s.res * s.res) / 1e6)
end

-- Keep a small close-up film budget when scene cost alone drives the
-- governor to zero. A busy fight or a heavy blood frame still sheds it.
-- Resolve once per frame for simulation, normals and the optical draw.
local filmFrame, filmRadius, filmCooldown = nil, nil, 0
local function FilmRange()
	local frame = FrameNumber()
	if filmFrame == frame then return filmRadius end
	filmFrame = frame
	filmRadius = (G.Gov and G.Gov.TwoPassDist) and G.Gov.TwoPassDist() or 750
	if filmRadius > 0 then return filmRadius end
	local cost = G.Prof and G.Prof.avg and G.Prof.avg["=total"] or 0
	if cost > 3.5 or (G.Battle and (G.Battle.level or 0) >= 2) or Count() > 8 then
		filmCooldown = RealTime()+1.25
		return 0
	end
	if RealTime()<filmCooldown then return 0 end
	filmRadius = 118
	return filmRadius
end

function S.UpdateVisibleNormals(now)
	if not G.cv.enable:GetBool() or not (G.cv.surfaceenh and G.cv.surfaceenh:GetBool()) or not S.EnhancedReady() then return end
	if next(S.patches) == nil then return end
	local twoPassDist = FilmRange()
	if twoPassDist <= 0 then return end
	Shared()
	if not fluidNrmMat then return end
	now = now or CurTime()
	local govP = G.Gov and (G.Gov.p or 0) or 0
	local nrmIv = 0.07 + 0.13 * govP
	local maxNormalJobs = twoPassDist <= 118 and 2 or 4
	local normalDepth = G.cv.normaldepth:GetFloat() * (G.ThickPools() and G.THICK_POOLS_RELIEF or 1)
	UpdateCone()
	SetEye(EyePos(), EyeAngles():Forward())
	local maxD2 = twoPassDist * twoPassDist
	-- Take the four most overdue targets. A busy patch must not starve
    -- its neighbours, especially when a wave crosses a tile border.
    local due=S.normalDue or {}
    S.normalDue=due
    for _,p in pairs(S.patches) do
        if p.hasBlood and not p.pendingBake and p.slot and p.slot.nrm then
            if not p.cx then Nums(p) end
            local dx,dy,dz=p.cx-ex,p.cy-ey,p.cz-ez
            local d2=dx*dx+dy*dy+dz*dz
            if d2<=maxD2 and InView(p) then
                local urgent=p.poolWaves and d2<360*360
                local interval=urgent and (.013+.047*govP) or nrmIv
                local age=now-(p.lastNrmT or -1)
                local changed=p.poolWaves or p.nrmDirty or (p.stepN or 0)~=(p.lastNrmStepN or -1) or p.nrmNDepth~=normalDepth
                if not p.nrmBuilt or (changed and age>=interval) then
                    p.normalRank=not p.nrmBuilt and 1000 or (age/interval)
                    local idx=1
                    while idx<=4 and due[idx] and due[idx].normalRank>=p.normalRank do idx=idx+1 end
                    if idx<=maxNormalJobs then
                        for z=maxNormalJobs,idx+1,-1 do due[z]=due[z-1] end
                        due[idx]=p
                    end
                end
            end
        end
    end
    for z=1,4 do
        local p=due[z]
        due[z]=nil
        if p then S.UpdateFluidNormals(p,normalDepth,now) end
    end
end

local stampPatch
local stampNormal={0,0,0,0}
local function StampVertex(ci,u,v)
	local p=stampPatch
	local a,b=u*S.PATCH_UNITS,v*S.PATCH_UNITS
	cornerW[1]=p.gox+p.gux*a+p.gvx*b
	cornerW[2]=p.goy+p.guy*a+p.gvy*b
	cornerW[3]=p.goz+p.guz*a+p.gvz*b
	return cornerW
end
local function StampBounds(p,list,first,count,size)
    if GPU.isDX11 or G.ShaderPrefix~="ghmpbc22_" or not render.SetScissorRect then return end
    local W=S.PATCH_UNITS
    local x0,y0,x1,y1=W,W,0,0
    for i=first,first+count-1 do
        local im=list[i]
        local r=math.max(.01,im.radius)*1.003
        local k=im.kind or 0
        local v,n=im.vel,im.normal
        local reach
        if k==6 then
            reach=r
        elseif k==3 or k==4 or k==5 then
            reach=r*1.4+v:Length()*1.003
        elseif k==0 or k==1 or k==2 then
            local speed=v:Length()
            local extension=10
            if speed>=1 and n:LengthSqr()>.5 then
                local sin=math.Clamp(math.abs(v:Dot(n))/(speed*n:Length())-.012,.12,1)
                extension=math.min(10,math.min(8,1/sin)*math.max(1,(im.stretch or 1)*1.003))
            end
            reach=r*(2.6*extension+5)
        else return end
        -- Pad for half precision impact data and two neighbouring pixel pairs.
        local margin=reach+1+(math.abs(im.px)+math.abs(im.py)+math.abs(im.pz))*.002+4*W/size
        local u=im.px*p.gux+im.py*p.guy+im.pz*p.guz
        local v=im.px*p.gvx+im.py*p.gvy+im.pz*p.gvz
        if not (margin<W and u==u and v==v) then return end
        x0,y0=math.min(x0,u-margin),math.min(y0,v-margin)
        x1,y1=math.max(x1,u+margin),math.max(y1,v+margin)
        if x0<=0 and y0<=0 and x1>=W and y1>=W then return end
    end
    local scale=size/W
    x0,y0=math.max(0,floor(x0*scale)),math.max(0,floor(y0*scale))
    x1,y1=math.min(size,math.ceil(x1*scale)),math.min(size,math.ceil(y1*scale))
    if x1>x0 and y1>y0 and (x1-x0)*(y1-y0)<size*size*.86 then return x0,y0,x1,y1 end
end

local impactLists={{},{},{}}
local function StampPass(p)
	local all = p.impacts
	if #all == 0 then return end
	local o = p.origin
	local list,elist,flist=impactLists[1],impactLists[3],impactLists[2]
    if #list+#elist+#flist>0 then for _,a in ipairs(impactLists) do for i=#a,1,-1 do a[i]=nil end end end
	-- (1.26.9d) froth: only the impacts flagged as carrying air (coughed blood, the frothy part of a wound's seep) are
	-- stamped with a froth amount, in a pass of their own; spray and plain pours bring none (no pale dotted rims)
	local fAmt = S.FrothAmt(p)
	if not p.geo then GeoNums(p) end
	local nx, ny, nz = p.gnx, p.gny, p.gnz
	for _, im in ipairs(all) do
		local w = im.wpos
		local rx, ry, rz = w.x - p.gox, w.y - p.goy, w.z - p.goz
		local dn = rx * nx + ry * ny + rz * nz
		im.px, im.py, im.pz = rx - nx * dn, ry - ny * dn, rz - nz * dn
		if im.kind == 4 and (im.spin or 0) >= 10 then elist[#elist + 1] = im
		elseif fAmt > 0 and (im.flags or 0) >= 1 and (im.kind or 0) <= 1 then flist[#flist + 1] = im
		else list[#list + 1] = im end
	end
	local s = p.slot
	local P = S.PATCH_UNITS
	local U, V, n = p.U, p.V, p.N
	local first = 1
    for group=1,3 do
        list,first=impactLists[group],1
        local mat=group==3 and elemMat or stampMat
        local frothC=group==2 and fAmt or 0
		while first <= #list do
			local cnt = math.min(GPU.IMPACT_COLS, #list - first + 1)
			GPU.UploadImpacts(list, first, cnt)
			GPU.SetC(mat, 0, cnt, o.x, o.y, o.z)
			GPU.SetC(mat, 1, 1 / GPU.IMPACT_COLS, 1 / 4, CurTime(), 1)
			GPU.SetC(mat, 2, 1, -2, frothC, 0)
			GPU.SetC(mat, 3, p.surf.rough or 0.4, p.surf.fabric or 0, 1 / s.res, 1)
            local prior=s.st[3-p.cur]
            if GPU.texCache[mat]~=prior then
                mat:SetTexture("$texture1",prior)
                GPU.texCache[mat]=prior
            end
			render.PushRenderTarget(s.st[p.cur])
			render.SetRenderTargetEx(1, s.aux[p.cur])
			render.SetRenderTargetEx(2, s.ac[p.cur])
			render.SetRenderTargetEx(3, s.ex[p.cur])
			render.SetMaterial(mat)
			GPU.Additive(true)
			stampPatch=p
			stampNormal[1],stampNormal[2],stampNormal[3]=nx,ny,nz
			local x0,y0,x1,y1
            if mat==stampMat then x0,y0,x1,y1=StampBounds(p,list,first,cnt,s.res) end
            if x0 then render.SetScissorRect(x0,y0,x1,y1,true) end
            GPU.FullQuad(s.res,s.res,StampVertex,stampNormal)
            if x0 then render.SetScissorRect(0,0,0,0,false) end
			stampPatch=nil
			GPU.Additive(false)
			render.SetRenderTargetEx(3, nil)
			render.SetRenderTargetEx(2, nil)
			render.SetRenderTargetEx(1, nil)
			render.PopRenderTarget()
			first = first + cnt
		end
        for i=#list,1,-1 do list[i]=nil end
	end
	for i=#all,1,-1 do all[i]=nil end
	p.hasBlood = true
	p.nrmDirty = true
	p.acDirty = true
	p.stepN = (p.stepN or 0) + 1
	S.simStepSeq = (S.simStepSeq or 0) + 1
end

local NB = { { -1, 0, 1, 4, "$texture4" }, { 1, 0, 2, 5, "$texture5" }, { 0, -1, 4, 6, "$texture6" }, { 0, 1, 8, 7, "$texture7" } }
local function NbKey(p, k)
	local keys = p.nbKeys
	if not keys then
		keys = {}
		for m, nb in ipairs(NB) do keys[m] = p.plane .. "|" .. (p.i + nb[1]) .. "|" .. (p.j + nb[2]) end
		p.nbKeys = keys
	end
	return keys[k]
end
S.NbKey = NbKey
local function Neighbour(p, nb, k) return S.patches[NbKey(p, k or (nb[1] == -1 and 1 or nb[1] == 1 and 2 or nb[2] == -1 and 3 or 4))] end

local REMAP_ID = { 0, 1, 0, 1, 0, 1, 0, 1 }
local function Remap(p, q)
	local kp, kq = S.TypeKey(p), S.TypeKey(q)
	if kp == kq then return 0, 1 end
	local tp, tq = S.planeTypes[kp], S.planeTypes[kq]
	if not tq then return 0, 1 end
	if not tp then
		tp = { a = tq.a, b = tq.b, va = 0, vb = 0 }
		S.planeTypes[kp] = tp
		return 0, 1
	end
	-- (1.26.10e) blood of another type running in from a neighbour takes this region's free second slot instead of being
	-- recoloured to this region's type at the border (with a region per patch, pools of two types meet at patch edges)
	if tp.b == nil then
		local cand = tq.a ~= tp.a and tq.a or tq.b
		if cand ~= nil and cand ~= tp.a then tp.b = cand end
	end
	local b = tp.b
	if tp.a == tq.a and b == tq.b then return 0, 1 end
	if b == nil then return 0, 0 end
	local m0 = tq.a == b and 1 or 0
	local m1 = ((tq.b ~= nil and tq.b == b) and 1 or 0) - m0
	return m0, m1
end

-- Scratch is indexed by the order of this step only. Rebuild connectivity and
-- all wetness/visibility decisions every step, even when reusing the slots.
local stepList, stepGroups = {}, {}
local function GroupRoot(g)
	local r = g
	while r.parent ~= r do r = r.parent end
	while g.parent ~= r do local n = g.parent g.parent = r g = n end
	return r
end

-- Neighbour samplers are owned exclusively by the two simulation materials
-- per variant. Track the actual source texture, never just the patch/slot id.
local simBindings = setmetatable({}, { __mode = "k" })
local remapTemp = {}
local function BindNeighbour(mat, bound, k, name, tex)
	if not rawequal(bound[k], tex) then
		mat:SetTexture(name, tex)
		bound[k] = tex
	end
end

function S.StepAll(dt, now)
    if S.emptyAt==now and now~=nil and not S.ageDirty then return 0 end
	S.stepId = S.stepId + 1
	local id = S.stepId
	local act = stepList
	-- Also recover from an interrupted simulation step without keeping old patches.
	for i = #act, 1, -1 do act[i] = nil end
	for _, p in pairs(S.patches) do
		if not p.pendingBake and not p.bakeNow and p.hasBlood and now < p.wetUntil then
			p.stepMark = id
			act[#act + 1] = p
		end
	end
	local n0 = #act
	if n0 == 0 then
        S.emptyAt=now
		G.Prof.Count("world patch steps", 0)
		return 0
	end
	for k = 1, n0 do
		local p = act[k]
		for m = 1, 4 do
			local q = S.patches[NbKey(p, m)]
			if q and q.stepMark ~= id and not q.pendingBake and not q.bakeNow and q.slot.res == p.slot.res then
				q.stepMark = id
				if not q.tvol and not q.inherited then q.btype, q.oxy, q.inherited = p.btype, p.oxy, true end
				local kp, kq = S.TypeKey(p), S.TypeKey(q)
				if kp ~= kq and S.planeTypes[kp] and not S.planeTypes[kq] then
					local tp = S.planeTypes[kp]
					S.planeTypes[kq] = { a = tp.a, b = tp.b, va = 0, vb = 0 }
				end
				if not q.hasBlood then q.hasBlood=true S.ageDirty=true end
				act[#act + 1] = q
			end
		end
	end
	-- (1.26.13) performance: the squares joined by blood (a pool, and the squares round it) form a group. A group that no new
	-- blood has reached for a while steps less often, with a longer step: 1 step in 2 after 12 s, 1 in 3 after 30 s, 1 in 4
	-- after a minute, 1 in 6 after two minutes. A bleeding body's pool, and every square joined to it, still steps every time.
	-- Before, every square stepped at the full rate as long as any blood anywhere was new, so old pools round the map cost
	-- as much as the fresh one. A group always steps together (the blood crossing between its squares still adds up), its
	-- squares share one step count (the levelling's alternate steps match across their borders), and no step is longer
	-- than 0.15 s, as before.
	local count=#act
    local rebuild=S.stepTopologyN~=count
    S.stepTopologyN=count
    for i=1,count do
        local g=stepGroups[i]
        if not g then g={} stepGroups[i]=g end
        local p=act[i]
        local res=p.slot.res
        if not p.key or g.key~=p.key or g.res~=res then
            g.key,g.res=p.key,res
            rebuild=true
        end
        g.touched,g.lag,g.n,g.vol,g.vis,g.dt=nil,0,0,0,false,nil
        p.simIndex=i
    end
    if rebuild then
        for i=1,count do stepGroups[i].parent=stepGroups[i] end
        for i = 1, count do
		local p = act[i]
		for m = 2, 4, 2 do
			local q = S.patches[NbKey(p, m)]
			if q and q.stepMark == id and act[q.simIndex] == q and q.slot.res == p.slot.res then
				local a, b = GroupRoot(stepGroups[i]), GroupRoot(stepGroups[q.simIndex])
				if a ~= b then a.parent = b end
			end
		end
	end
		for i=1,count do stepGroups[i].parent=GroupRoot(stepGroups[i]) end
	end
    UpdateCone()
	SetEye(EyePos(), EyeAngles():Forward())
	local farD2 = 1400 * 1400
	for i = 1, count do
		local p, r = act[i], stepGroups[i].parent
		if i <= n0 and (r.touched or -1e9) < p.touched then r.touched = p.touched end
		r.lag = math.max(r.lag, p.simLag or 0)
		r.n = math.max(r.n, p.simN or 0)
		if (p.vol or 0) > r.vol then r.vol = p.vol end
		if not r.vis then
			if not p.cx then Nums(p) end
			local dx, dy, dz = p.cx - ex, p.cy - ey, p.cz - ez
			if dx * dx + dy * dy + dz * dz <= farD2 and InView(p) then
				r.vis = true
			end
		end
	end
	local kMax = math.max(math.floor(0.15 / dt + 1e-3), 1)
	local govP = G.Gov and (G.Gov.p or 0) or 0
	local govK = govP > 0.25 and (1 + math.floor(govP * 3 + 0.5)) or 1
	for i = 1, count do
		local r = stepGroups[i]
		if r.parent == r then
			local quiet = now - (r.touched or now)
			local k = quiet > 120 and 6 or quiet > 60 and 4 or quiet > 30 and 3 or quiet > 12 and 2 or 1
			if r.vol < 2000 and quiet > 1.2 then k = math.max(k, 4) end
			if govK > k then k = govK end
			if not r.vis then k = math.max(k, 4) end
			k = math.min(k, kMax)
			local acc = r.lag + dt
			if acc >= dt * k - 1e-6 then r.dt = math.min(acc, 0.15) else r.lag = acc end
		end
	end
	-- Compact in original order. All neighbour decisions precede any buffer swap.
	local nr = 0
	for i = 1, count do
		local p, r = act[i], stepGroups[i].parent
		if r.dt then
			p.simLag, p.simN, p.stepDt = 0, r.n + 1, r.dt
			nr = nr + 1
			act[nr] = p
		else
			p.simLag, p.simN, p.stepMark = r.lag, r.n, nil
		end
	end
	for i = count, nr + 1, -1 do act[i] = nil end
	if nr == 0 then G.Prof.Count("world patch steps", 0) return 0 end
	local g = GetConVarNumber("sv_gravity") or 600
	local tNow=CurTime()
	local batch=not GPU.isDX11 and render.SetRenderTarget and nr>1
	local inView=false
	for i, p in ipairs(act) do
		local s = p.slot
		local src, dst = p.cur, 3 - p.cur
		if p.gravG ~= g then p.gravG = g p.grav = { 1, S.PlaneGravity(p) } end
		local mat = (s.simF and -(p.grav[4] or 0) > 300) and s.simF[src] or s.sim[src]
		local mask = 0
		local bound = simBindings[mat]
		if not bound then bound = {} simBindings[mat] = bound end
		local rm = REMAP_ID
		for k, nb in ipairs(NB) do
			local nk = NbKey(p, k)
			local q = S.patches[nk]
			if q and q.stepMark == id and q.slot.res == s.res then
				mask = mask + nb[3]
				BindNeighbour(mat, bound, k, nb[5], q.slot.ex[q.cur])
				local m0, m1 = Remap(p, q)
				if m0 ~= 0 or m1 ~= 1 then
					if rm == REMAP_ID then rm = remapTemp for t = 1, 8 do rm[t] = REMAP_ID[t] end end
					rm[k * 2 - 1], rm[k * 2] = m0, m1
				end
			else
				BindNeighbour(mat, bound, k, nb[5], "vgui/white")
				if not q and (S.solidCells[nk] or 0) > now then mask = mask + nb[3] * 16 end
				-- (1.26.13) the patch beyond is there but not ready yet (its ground is still being measured, or it waits for video
				-- memory): the blood is held at the border for now, as by a wall, instead of running off into nothing.
				-- Only while its ground is measured, and at most 1.5 s: GHM, "pools cut off" - a square that waited for video
				-- memory (all squares in use, the ones along a run down a slope too fresh to be let go) held the pool at its
				-- border for as long as it waited, and the pool stood in a straight-edged block. Past that, and while it waits for
				-- memory, the border is open: the blood running off is poured into that square (it keeps it until it can draw)
				if q and q.pendingBake and not q.needSlot and q.slot and now - (q.made or 0) < 1.5 then mask = mask + nb[3] * 16 end
			end
		end
		local ax, ay, an = p.grav[2], p.grav[3], p.grav[4]
		-- (1.26.1) the age of the blood here sets how readily the ground drinks it (G.SoakRamp)
		p.soakT0 = p.soakT0 or p.firstT or tNow
		GPU.SimParams(mat, p.surf, s.res, p.stepDt or dt, mask, -1, p.i * s.res, p.j * s.res, p.grav, p.simN % 2, p.water, p.el,
			G.SoakRamp(p.surfName, tNow - p.soakT0), p.fedT and math.Clamp(1 - (tNow - p.fedT) / 6, 0, 1) or 0)
		GPU.SetC(mat, 15, rm[1], rm[2], rm[3], rm[4])
		GPU.SetC(mat, 16, rm[5], rm[6], rm[7], rm[8])
		if inView then
			render.SetRenderTarget(s.st[dst])
		else
			render.PushRenderTarget(s.st[dst])
		end
		render.SetRenderTargetEx(1,s.ac[dst])
		render.SetRenderTargetEx(2,s.aux[dst])
		render.SetRenderTargetEx(3,s.ex[dst])
		render.SetMaterial(mat)
		local more=batch and i<nr and act[i+1].slot.res==s.res
		if more and not inView then cam.Start2D() inView=true end
		GPU.SimQuad(s.res,inView)
		if not more then
			if inView then cam.End2D() inView=false end
			render.SetRenderTargetEx(3,nil)
			render.SetRenderTargetEx(2,nil)
			render.SetRenderTargetEx(1,nil)
			render.PopRenderTarget()
		end
	end
	local tex, auxTex = 0, 0
	local soakOn = G.SoakMult() > 0
	local govP = G.Gov and (G.Gov.p or 0) or 0
	for _, p in ipairs(act) do
		p.cur = 3 - p.cur
		p.nrmDirty = true
		p.acDirty = true
		p.stepN = (p.stepN or 0) + 1
		if p.porosity == nil then
			p.porosity = G.SurfaceMatValue(G.SurfaceMatId[p.surfName or "sealed"] or 0, "porosity")
		end
		if p.hasDent and now > (p.dentUntil or 0) then p.hasDent = false end
		local stepDt = p.stepDt or dt
		local runDent, dentDt = false, stepDt
		if p.hasDent then
			-- Active footprint / drag dent: step every sim tick for responsive 1-2s relaxation
			runDent = true
			p.soakDentAcc = 0
		elseif soakOn and p.porosity > 0.05 and p.soakActive ~= false and now < (p.wetUntil or 0) then
			-- Slow capillary soaking into porous stone/concrete: ~3 Hz cadence saves ~85% dent_ps30 GPU passes
			p.soakDentAcc = (p.soakDentAcc or 0) + stepDt
			if now >= (p.nextSoakDentT or 0) then
				p.nextSoakDentT = now + 0.35 * (1 + govP)
				dentDt = math.min(p.soakDentAcc, 0.45)
				p.soakDentAcc = 0
				runDent = true
			end
		end
		if runDent and dentMat and p.slot and p.slot.dent then
			StepDent(p, dentDt, now)
			auxTex = auxTex + p.slot.res * p.slot.res
		end
		tex = tex + p.slot.res * p.slot.res
	end
	if #act > 0 then S.simStepSeq = (S.simStepSeq or 0) + 1 end
	G.Prof.Count("world patch steps", #act)
	G.Prof.Count("world texels stepped (M)", tex / 1e6)
	if auxTex > 0 then G.Prof.Count("world aux texels (M)", auxTex / 1e6) end
	for i = nr, 1, -1 do act[i] = nil end
	return nr
end

local function NewAfter(p)
	return { key = p.key, plane = p.plane, i = p.i, j = p.j, N = p.N, U = p.U, V = p.V, origin = p.origin, center = p.center,
		fixedBed=p.fixedBed, flat = p.flat, cMax = p.cMax, cMin = p.cMin, relief = p.relief, bedH0 = p.bedH0, groundEnts = p.groundEnts,
		meshKind = p.meshKind, cMid = p.cMid, cNrm = p.cNrm,
		grid = nil, albedo = p.albedo, albedoTex = p.albedoTex, bumpTex = p.bumpTex, bumpKind = p.bumpKind, bmap = p.bmap, bumpDone = p.bumpDone,
		surfName = p.surfName, surf = p.surf, oxy = p.oxy, btype = p.btype, aft = GPU.TakeAft(AftRes(), true), bakedAt = CurTime(), water = p.water,
		woundPool = p.woundPool,
		el = p.el and { frost = p.el.frost, glowT = p.el.glowT, glow = p.el.glow, cold = p.el.cold, coldRate = p.el.coldRate } or nil }
end

local function BakePatch(p)
	if p.hasBlood then
		local a = S.after[p.key]
		if a and not p.fixedBed then a.fixedBed=nil end
		local dryT = a and G.DryAge(a, G.DryMult(a.surfName)) or 0
		if not a then
			a = NewAfter(p)
			a.meshes, p.meshes = p.meshes, nil
			if a.meshes and a.meshes[0.07] then
				local m=a.meshes[0.07]
				a.meshes[0.07]=nil
				if not p.meshDirty and p.meshKind=="relief" and not p.flat and p.cMax and not a.meshes[0.035] then
					a.meshes[0.035]=m
				else
					pcall(m.Destroy,m)
				end
			end
			S.after[p.key] = a
			S.IndexAdd(a)
		end
		GPU.BakeInto(a.aft, p.slot.st[p.cur], p.slot.aux[p.cur], p.slot.bed, dryT)
		if p.wroteDent and p.slot.dent and a.aft.dentRt and GPU.BakeDentInto then
			GPU.BakeDentInto(a.aft, p.slot.dent[p.dentCur or 1])
		end
		if p.dust and G.Dust then G.Dust.BakeWorld(p, a) end
		a.bakedAt = CurTime()
		S.ageDirty = true
		if p.tvol then
			a.tvol = a.tvol or {}
			for t, v in pairs(p.tvol) do a.tvol[t] = (a.tvol[t] or 0) + v end
		end
		local best, bv = p.btype, -1
		for t, v in pairs(a.tvol or {}) do if v > bv then best, bv = t, v end end
		a.oxy, a.btype = p.oxy, best
		-- (1.26.9c) a wound's pool that ran over a patch border: the patches of the same plane next to the wound's patch show
		-- its serum fringe too, so the fringe does not stop at the seam
		local wp = p.woundPool
		if not wp and not a.woundPool and p.plane and p.i and p.j then
			for i=1,4 do
				local k=NbKey(p,i)
				local q=S.patches[k] or S.after[k]
				if q and q.woundPool then wp=true break end
			end
			if not wp then
				for di=-1,1,2 do
					local prefix=p.plane .. "|" .. (p.i+di) .. "|"
					for dj=-1,1,2 do
						local k=prefix..(p.j+dj)
						local q=S.patches[k] or S.after[k]
						if q and q.woundPool then wp=true break end
					end
					if wp then break end
				end
			end
		end
		a.woundPool = a.woundPool or wp
		local pv, av = p.ageVol or 0, a.ageVol or 0
		if pv > 0 and p.bornT then
			-- (1.26.9b) both weights as they are now (S.AgeMemory)
			local mem, now = S.AgeMemory(), CurTime()
			if p.ageT then pv = pv * math.exp(-math.max(now - p.ageT, 0) / mem) end
			if av > 0 and a.ageT then av = av * math.exp(-math.max(now - a.ageT, 0) / mem) end
			pv = math.max(pv, 1e-3)
			a.bornT = (av > 0 and a.bornT) and (a.bornT * av + p.bornT * pv) / (av + pv) or p.bornT
			a.ageVol = av + pv
			a.ageT = now
		end
		a.pair = S.PairCode(S.TypeKey(p), p.btype)
		a.dVer, a.kT = nil, nil
		if p.el then
			a.el = a.el or {}
			a.el.frost, a.el.cold, a.el.coldRate = math.max(a.el.frost or 0, p.el.frost or 0), p.el.cold, p.el.coldRate
			if (p.el.glow or 0) > (a.el.glow or 0) then a.el.glow, a.el.glowT = p.el.glow, p.el.glowT end
		end
	end
	S.RemovePatch(p.key)
end

function S.TrimAftermath()
	local n = 0
	for _ in pairs(S.after) do n = n + 1 end
	local cap = G.Budget.Caps().aft
	if n <= cap then return end
	local eye = EyePos()
	local list = {}
	for key, a in pairs(S.after) do list[#list + 1] = { key, a.center:Distance(eye) + (CurTime() - a.bakedAt) * 2 } end
	table.sort(list, function(x, y) return x[2] > y[2] end)
	for k = 1, n - cap do S.RemoveAfter(list[k][1]) end
end

function S.RemoveAfter(key)
	local a = S.after[key]
	if not a then return end
	S.IndexRemove(a)
	GPU.FreeAft(a.aft)
	if a.dust then GPU.FreeDust(a.dust.rt) a.dust = nil end
	S.FreeMeshes(a)
	S.after[key] = nil
end

function S.HasStatic() return next(S.after) ~= nil end
-- (1.26.6) any live (simulated) square with blood to draw
function S.HasLive()
	for _, p in pairs(S.patches) do if p.hasBlood and not p.pendingBake then return true end end
	return false
end

function S.HasVisibleStatic()
	if not G.cv.enable:GetBool() or next(S.after) == nil then return false end
	UpdateCone()
	SetEye(EyePos(), EyeAngles():Forward())
	local refr = G.refractionView
	local forever = G.cv.forever:GetBool()
	local now = CurTime()
	local fadeStart = G.cv.aftfade:GetFloat() * 60
	for _, a in pairs(S.after) do
		if (a.water or not refr) and InView(a) then
			if forever or (now - a.bakedAt - fadeStart) < 30 then return true end
		end
	end
	return false
end

function S.HasVisibleLive()
	if not G.cv.enable:GetBool() or next(S.patches) == nil then return false end
	UpdateCone()
	SetEye(EyePos(), EyeAngles():Forward())
	local refr = G.refractionView
	for _, p in pairs(S.patches) do
		if p.hasBlood and not p.pendingBake and (p.water or not refr) and InView(p) then
			return true
		end
	end
	return false
end

-- (1.26.6) blood that lies together ages together: squares of world blood (live and settled) within ~1.5 squares of each
-- other form one group and share one age, the volume-weighted mean time their blood arrived - each square ageing on its
-- own drew a seam at every square's border. Regrouped every 0.5 s.
S.groupT = 0
S.ageDirty = true
function S.UpdateAgeGroups(now)
	if now < (S.groupT or 0) and now > (S.groupT or 0) - 1 then return end
	S.groupT = now + 0.5
	-- (1.26.6) regrouped only when blood was added, settled or removed, or a setting changed (at least every 5 s): with
	-- nothing new the groups come out the same - with a lot of old blood the grouping took a few ms twice a second
	local settleT = G.PoolSettleTime and G.PoolSettleTime() or G.SettleTime()
	if not S.ageDirty and S.groupSettle == settleT and now < (S.groupForceT or 0) then return end
	S.ageDirty, S.groupSettle, S.groupForceT = false, settleT, now + 5
	local scratch=S.ageScratch
    if not scratch then scratch={{},{},{},{},{},{},{},{}} S.ageScratch=scratch end
    local list,idx,parent,born,live,sw,sb,names=unpack(scratch)
	for _, p in pairs(S.patches) do if p.hasBlood and p.center then list[#list + 1] = p end end
	for _, a in pairs(S.after) do if a.center then list[#list + 1] = a end end
	if #list == 0 then return end

	for i = 1, #list do parent[i] = i idx[list[i]] = i end
	local function find(i)
		while parent[i] ~= i do parent[i] = parent[parent[i]] i = parent[i] end
		return i
	end
	local reach2 = (S.PATCH_UNITS * 1.55) ^ 2
	local cells = S.cells
	-- (1.26.6) the centres as plain numbers (kept on the record: squares do not move) - a Vector method per pair was most
	-- of the cost
	-- (1.26.9b) live blood joins settled blood only when it is about as old (within a clotting time): fresh blood next to
	-- (or on) blood from an earlier fight kept the old blood's age - it looked dull and old. Live squares among themselves
	-- and settled ones among themselves still always age together (no seams across one pool)

	local joinT = S.AgeMemory()
	for i = 1, #list do
		local p = list[i]
		if not p.gx then local c = p.center p.gx, p.gy, p.gz = c.x, c.y, c.z end
		born[i] = p.bornT or (p.bakedAt and (p.bakedAt - settleT)) or p.touched or now
		live[i] = S.patches[p.key] == p
	end
	for i = 1, #list do
		local p = list[i]
		local px, py, pz = p.gx, p.gy, p.gz
		local bi = born[i]
		local at = CKey(math.floor(px / CELL), math.floor(py / CELL), math.floor(pz / CELL))
		for dx = -1, 1 do for dy = -1, 1 do for dz = -1, 1 do
			local cl = cells[at + dx * 4194304 + dy * 2048 + dz]
			if cl then
				for q in pairs(cl) do
					local j = idx[q]
					if j and j > i then
						local qx, qy, qz = q.gx - px, q.gy - py, q.gz - pz
						if qx * qx + qy * qy + qz * qz < reach2 and (live[j] == live[i] or math.abs(born[j] - bi) <= joinT) then
							local ri, rj = find(i), find(j)
							if ri ~= rj then parent[rj] = ri end
						end
					end
				end
			end
		end end end
	end

	for i = 1, #list do
		local p = list[i]
		-- (the weights as they are now, S.AgeMemory)
		local w = math.max(p.ageVol or p.vol or 1, 1)
		if p.ageT then w = math.max(w * math.exp(-math.max(now - p.ageT, 0) / joinT), 1e-3) end
		local r = find(i)
		sw[r] = (sw[r] or 0) + w
		sb[r] = (sb[r] or 0) + born[i] * w
	end
	-- (Arma pools v18) the same groups share one light (S.PoolLight)
	S.lightGen = (S.lightGen or 0) + 1
	local lg = {}
	for i = 1, #list do
		local r = find(i)
		list[i].groupBorn = sb[r] / sw[r]
		local gid = names[r]
		if not gid then gid = S.lightGen .. ":" .. r names[r] = gid end
		local m = lg[gid]
		if not m then m = {} lg[gid] = m end
		m[#m + 1] = list[i]
		list[i].lightGroup = gid
	end
	for i=#list,1,-1 do
        idx[list[i]]=nil
        list[i],sw[i],sb[i],names[i]=nil,nil,nil,nil
    end
    S.lightGroups = lg
	S.poolLight = {}
end

-- (Arma pools v18) GHM: a lighter square in the pool. Each square took its light from one point 4 u above its own centre
-- (G.Light.Get: the engine's light there in six directions, and a trace to the sun). Under and next to a body those points
-- disagree - one is in the body's shadow or inside the head, the next is not - and the coat pass scales the sun's and the
-- lamps' highlights with them, so one square of a pool shone (a lighter, glossier square with straight edges) or went dull.
-- The squares of one pool (an age group: touching squares of about the same age) now share one light: the mean of their
-- squares' samples. Where the light really changes inside the pool the shaders still see it per pixel (the scene's own
-- brightness, E, against that light: k in the coat pass), as the Arma shader takes its shadows from the scene
local function MeanLight(grp)
	local n, sv = 0, 0
	local r, g, b = { 0, 0, 0, 0 }, { 0, 0, 0, 0 }, { 0, 0, 0, 0 }
	local dir, col, amb, sc = Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0)
	local sd, pos
	for _, m in ipairs(grp) do
		local pp = m.probePos or (m.center and m.N and (m.center + m.N * 4))
		if pp then
			local li = G.Light.Get(m, pp, 0.5)
			if li and li.r then
				n = n + 1
				for c = 1, 4 do r[c] = r[c] + li.r[c] g[c] = g[c] + li.g[c] b[c] = b[c] + li.b[c] end
				dir:Add(li.dir) col:Add(li.col) amb:Add(li.amb) sc:Add(li.sunCol or vector_origin)
				sv = sv + (li.sunVis or 0)
				sd = sd or li.sunDir
				pos = pos or pp
			end
		end
	end
	if n == 0 then return nil end
	local k = 1 / n
	for c = 1, 4 do r[c], g[c], b[c] = r[c] * k, g[c] * k, b[c] * k end
	if dir:LengthSqr() < 1e-8 then dir = Vector(0.3, 0.2, 0.93) end
	dir:Normalize()
	return { r = r, g = g, b = b, dir = dir, col = col * k, amb = amb * k, sunDir = sd or Vector(0, 0, 1), sunVis = sv * k,
		sunCol = sc * k, t = RealTime(), pos = pos }
end
function S.PoolLight(p, maxAge)
	local gid = p.lightGroup
	local grp = gid and S.lightGroups and S.lightGroups[gid]
	if not grp or #grp < 2 then return G.Light.Get(p, p.probePos, maxAge) end
	local now = RealTime()
	S.poolLight = S.poolLight or {}
	local e = S.poolLight[gid]
	if e and now - e.t < (maxAge or 0.3) then return e.info end
	local info = MeanLight(grp)
	if not info then return G.Light.Get(p, p.probePos, maxAge) end
	S.poolLight[gid] = { info = info, t = now }
	return info
end

cvars.AddChangeCallback("ghmpb_floor_unevenness", function()
	for _, p in pairs(S.patches) do p.forceDirty = true p.nrmDirty = true p.stepN = (p.stepN or 0) + 1 end
end, "ghmpb_surfaces")
local function InvalidateGroundNormals()
	for _, group in ipairs({S.patches, S.after}) do
		for _, p in pairs(group) do
			p.nrmMap, p.nrmUV = nil, nil
			p.wallBank,p.bankTried=nil,nil
			p.bumpDone, p.bumpTex, p.bumpKind, p.bmap, p.channelMap, p.channelTex = nil, nil, nil, nil, nil, nil
			p.meshDirty, p.forceDirty, p.nrmDirty = true, true, true
			p.stepN = (p.stepN or 0) + 1
			S.AssignBump(p)
		end
	end
end
cvars.AddChangeCallback("ghmpb_surface_normals", InvalidateGroundNormals, "ghmpb_surfaces")
cvars.AddChangeCallback("ghmpb_wicking", function()
	for _,p in pairs(S.patches) do
		p.forceDirty, p.nrmDirty = true, true
		p.stepN = (p.stepN or 0)+1
	end
end, "ghmpb_wick")
cvars.AddChangeCallback("gmod_dx12_blood_remaster_normals", InvalidateGroundNormals, "ghmpb_surfaces")
cvars.AddChangeCallback("ghmpb_poollook", function()
	for _, p in pairs(S.patches) do p.nrmDirty = true p.stepN = (p.stepN or 0) + 1 end
end, "ghmpb_surfaces")

function S.ClearAftermath()
	for key in pairs(S.after) do S.RemoveAfter(key) end
end

local function AfterFade(a, now)
	if G.cv.forever:GetBool() then return 1 end
	local age = now - a.bakedAt - G.cv.aftfade:GetFloat() * 60
	return 1 - math.Clamp(age / 30, 0, 1)
end

function S.FlushPending()
	if not G.cv.enable:GetBool() or (G.Lite and G.Lite.on) then return end
	-- Only flush brand-new patches (not p.hasBlood) or interactive footprint dents in PreRender;
	-- already-live patches are stamped once per frame in PostRender's S.Update() without double cam.Start3D/StampPass!
	local any = false
	for _, p in pairs(S.patches) do
		local needFresh = (not p.hasBlood) and #p.impacts > 0 and (p.pendingBake or p.needSlot or p.slot)
		local needDent = p.slot and not p.pendingBake and p.dentStamps and #p.dentStamps > 0
		if needFresh or needDent then
			any = true
			break
		end
	end
	if not any then return end
	Shared()
	local eye = EyePos()
	cam.Start3D(eye, EyeAngles())
	local clip = render.EnableClipping(false)
	local rt0 = render.GetRenderTarget()
	local ok = pcall(function()
		local bedsStarted, full = 0, false
		local twoPassDist = FilmRange()
		local twoPassD2 = twoPassDist * twoPassDist
		local enhOn = twoPassD2 > 0 and (G.cv.surfaceenh and G.cv.surfaceenh:GetBool()) and S.EnhancedReady() and fluidNrmMat ~= nil
		for key, p in pairs(S.patches) do
			local fresh = not p.hasBlood
			if not full and fresh and p.needSlot and #p.impacts > 0 then
				local s = TakeSlot()
				if s then p.slot, p.needSlot = s, nil else full = true end
			end
			if fresh and p.pendingBake and not p.needSlot and #p.impacts > 0 and bedsStarted < 2 then
				bedsStarted = bedsStarted + 1
				p.pendingBake = false
				if not StartBed(p) then
					S.RemovePatch(key)
					p = nil
				else
					ForceBake(p)
				end
			end
			if p and fresh and p.forceDirty and p.slot and not p.pendingBake then ForceBake(p) end
			if p and fresh and p.slot and not p.pendingBake and #p.impacts > 0 then StampPass(p) end
			if p and p.slot and not p.pendingBake and p.dentStamps and #p.dentStamps > 0 then FlushDentStamps(p) end
			if p and fresh and enhOn and p.hasBlood and not p.pendingBake and not p.nrmBuilt and p.slot and p.slot.nrm
				and p.center and p.center:DistToSqr(eye) <= twoPassD2 then
				S.UpdateFluidNormals(p)
			end
		end
	end)
	if not ok then
		for _ = 1, 8 do
			if render.GetRenderTarget() == rt0 then break end
			if not pcall(render.PopRenderTarget) then break end
		end
		for k = 1, 3 do pcall(render.SetRenderTargetEx, k, nil) end
		pcall(render.OverrideAlphaWriteEnable, false)
		pcall(render.OverrideBlend, false)
	end
	render.EnableClipping(clip)
	cam.End3D()
end

local function mark(tag)
	local pf=S.prof
	if not pf then return end
	local t=SysTime()
	local e=pf[tag] or {0,0}
	pf[tag]=e
	local dt=t-S.measureT
	e[1]=e[1]+dt
	if dt>e[2] then e[2]=dt end
	S.measureT=t
end
function S.Update(frameDt)
	if not G.cv.enable:GetBool() then return end
	Shared()
	if S.prof then S.measureT=SysTime() end
	mark("albedo")
	S.CheckGroundEnts()
	mark("ground")
	local now = CurTime()
	S.StepSeep(now)
	local waiting, evicting, full = 0, 0, false
	for _, p in pairs(S.patches) do
		if p.needSlot then
			local s = not full and TakeSlot()
			if s then p.slot, p.needSlot = s, nil
			else
				full = true
				if #p.impacts > 0 then
					waiting = waiting + 1
				elseif now - p.touched > 1 then
					S.RemovePatch(p.key)
				end
			end
		elseif p.bakeNow then evicting = evicting + 1 end
	end
	mark("slots")
	local tBed = SysTime() + S.BED_MS * (G.Gov and G.Gov.BedMul and G.Gov.BedMul() or 1) / 1000
	local probes = 0
	for key, p in pairs(S.patches) do
		if p.pendingBake and not p.needSlot and (probes < 2 or SysTime() < tBed) then
			probes = probes + 1
			p.pendingBake = false
			mark("loop")
			if not StartBed(p) then
				S.RemovePatch(key)
				p = nil
			else
				ForceBake(p)
			end
			mark("startbed")
		end
		if p and p.forceDirty and p.slot and not p.pendingBake then ForceBake(p) mark("force") end
		if p and p.slot and not p.pendingBake and #p.impacts > 0 then StampPass(p) mark("stamp") end
		if p and p.slot and not p.pendingBake and p.dentStamps and #p.dentStamps > 0 then FlushDentStamps(p) mark("dent") end
	end
	mark("loop")
	if next(S.bedJobs) and SysTime() < tBed then RunBedJobs(tBed) end
	mark("bedjobs")
	-- (1.26.13) quiet pools step less often group by group (S.StepAll), no longer all of them only once nothing anywhere is new
	local div = 1
	if G.Gov then div = div * G.Gov.WorldStepMul() end
	G.Prof.Count("world texels stepped (M)", 0)   -- (a frame without a step counts as none in the average)
	G.Prof.Count("world aux texels (M)", 0)
	local step = math.min(div / G.cv.simhz:GetFloat(), 0.15)
	S.clock = math.min(S.clock + frameDt, step * 3)
	if frameDt > step * 1.25 and S.clock >= step then
		local long = math.min(S.clock, math.max(step, math.min(step * 2.5, 0.1)))
		S.StepAll(long, now)
		S.clock = math.max(S.clock - long, 0)
	else
		local n = 0
		while S.clock >= step and n < 2 do
			S.StepAll(step, now)
			S.clock = S.clock - step
			n = n + 1
		end
	end
	mark("step")
	local aftermath = G.cv.aftermath:GetBool()
	-- (1.26.6) a pool stays live until it has nearly clotted (G.PoolSettleTime): the aftermath layer draws settled blood
	-- clotted and dull, so a pool that settled after half the clotting time - or after 27 s when the governor cut it -
	-- looked dry while it was still fresh. A square that only holds blood which flowed in from a pool next to it counts as
	-- part of that pool (its own impact volume is small). The governor settles blood sooner only when it is far away.
	local settleLong = G.PoolSettleTime and G.PoolSettleTime() or G.SettleTime()
	local settleShort = G.cv.settle:GetFloat()
	local nearLong, nearShort = settleLong * 0.6, math.min(settleShort, 25)
	if G.Gov then
		local m = G.Gov.SettleMul()
		settleLong, settleShort = math.max(settleLong * m, 10), math.max(settleShort * m, 8)
	end
	local eyeP = EyePos()
	local function isPool(p)
		local v = (p.vol or 0) >= 4000
		if not v then
			for _, nb in ipairs(NB) do
				local q = Neighbour(p, nb)
				if q and (q.vol or 0) >= 4000 then v = true break end
			end
		end
		return v
	end
	local govP = G.Gov and (G.Gov.p or 0) or 0
	local limit = G.Budget.Caps().patches
	local excess = activeSlots - limit
	if waiting > 0 and not G.Budget.MayCreatePatch(PatchRes()) then
		excess = math.max(excess + waiting, waiting)
	end
	if excess > evicting then
		RetirePatches(math.min(excess - evicting, 6), 0)
	elseif govP > 0.35 and G.cv.aftermath:GetBool() then
		local softCap = math.floor(40 - 24 * govP + 0.5)
		RetirePatches(math.min(activeSlots - softCap - evicting, 4), 1.8)
	end
	local function settleOf(p)
		local near = p.center:DistToSqr(eyeP) < 1600 * 1600
		if isPool(p) then return near and math.max(settleLong, nearLong) or settleLong end
		-- Tiny scattered droplets (e.g. buckshot specks) bake into crisp static aftermath quickly instead of
		-- burning 10-RT active fluid simulation slots forever
		if (p.vol or 0) < 2200 then
			return govP > 0.35 and 2.2 or math.min(settleShort, 6.0)
		end
		return near and math.max(settleShort, nearShort) or settleShort
	end
	local baked = 0
	for key, p in pairs(S.patches) do
		if baked >= 6 then break end
		if p.bakeNow and not p.pendingBake and not S.bedJobs[key] then
			if aftermath then BakePatch(p) else S.RemovePatch(key) end
			baked = baked + 1
		end
	end
	-- (2.0.0) Connected-component pool settling: a multi-patch pool settles together once every patch in the pool is quiet,
	-- eliminating half-live / half-settled square boundaries inside a single pool.
	local pGrp, gQuiet = S.settleLinks or {}, S.settleQuiet or {}
	S.settleLinks, S.settleQuiet = pGrp, gQuiet
	local refresh=S.connectionsDirty or not S.connected or S.connected~=S.patches
	if refresh then
		S.connected,S.connectionsDirty=S.patches,false
		for p in pairs(pGrp) do pGrp[p]=nil end
		local function find(p)
			while pGrp[p]~=p do pGrp[p]=pGrp[pGrp[p]] p=pGrp[p] end
			return p
		end
		for _,p in pairs(S.patches) do pGrp[p]=p end
		for _,p in pairs(S.patches) do
			for i=2,4,2 do
				local q=S.patches[NbKey(p,i)]
				if q then
					local a,b=find(p),find(q)
					if a~=b then pGrp[a]=b end
				end
			end
		end
		for p in pairs(pGrp) do pGrp[p]=find(p) end
	end
	for key, p in pairs(S.patches) do
		local r = pGrp[p]
		if gQuiet[r] == nil then gQuiet[r] = true end
		if p.pendingBake or S.bedJobs[key] or #p.impacts > 0 or (not p.bakeNow and now - p.touched <= settleOf(p)) then
			gQuiet[r] = false
		end
	end
	for key, p in pairs(S.patches) do
		if baked >= 8 then break end
		if not p.pendingBake and not p.bakeNow and not S.bedJobs[key] and #p.impacts == 0 and gQuiet[pGrp[p]] then
			if aftermath then BakePatch(p) baked = baked + 1
			elseif now > p.wetUntil + 60 then S.RemovePatch(key) end
		end
	end
	for k in pairs(gQuiet) do gQuiet[k]=nil end
	mark("bake")
	if baked > 0 then S.TrimAftermath() end
	mark("trim")
	if not G.cv.forever:GetBool() then
		for key, a in pairs(S.after) do if AfterFade(a, now) <= 0 then S.RemoveAfter(key) end end
	end
end

function S.Reduce(tiles)
	for key, p in pairs(S.patches) do
		if p.hasBlood and p.acDirty and not p.pendingBake and CurTime() < p.wetUntil and #tiles < 240 then
			p.acDirty = false
			local s = p.slot
			local mat = s.reduce[p.cur]
			local bs = s.res / GPU.TILE
			GPU.SetC(mat, 0, 1 / s.res, 1 / s.res, bs, 1)
			GPU.SetC(mat, 1, 0, 0, 0, 2500)
			GPU.SetC(mat, 2, 1, 1, 1, 0)
			local x0, y0 = GPU.TileOrigin(#tiles)
			render.SetMaterial(mat)
			GPU.ReduceTile(#tiles,x0,y0)
			tiles[#tiles + 1] = { kind = "patch", p = p, key = key, x0 = x0, y0 = y0, volNorm = 2500 }
		end
	end
end

local groundFilter = S.GroundFilter
local ofTr, ofOut = { mask = MASK_SOLID, filter = groundFilter }, {}
ofTr.output = ofOut
local function Trace(a, b)
	ofTr.start, ofTr.endpos = a, b
	util.TraceLine(ofTr)
	return ofOut
end

local function OutwardDir(p, pos, uv)
	local ax, ay = S.PlaneGravity(p)
	if ax * ax + ay * ay > 300 * 300 then
		local d = p.U * ax + p.V * ay
		d:Normalize()
		return d
	end
	for _, r in ipairs({ 0.7, 1.4, 2.4 }) do
		local acc = Vector(0, 0, 0)
		local any = false
		for k = 0, 7 do
			local a = k * math.pi / 4
			local d = p.U * math.cos(a) + p.V * math.sin(a)
			local q = pos + d * r
			local tr = Trace(q + p.N * 3, q - p.N * 1.2)
			if not tr.Hit or tr.StartSolid then acc = acc + d any = true end
		end
		if any and acc:LengthSqr() > 1e-4 then acc:Normalize() return acc end
	end
	local ox, oy = uv[1] - 0.5, uv[2] - 0.5
	local d = math.abs(ox) > math.abs(oy) and p.U * (ox > 0 and 1 or -1) or p.V * (oy > 0 and 1 or -1)
	return d
end
S.OutwardDir = OutwardDir

local function FindLip(p, pos, dir)
	local last = pos
	for t = 0, 3, 0.25 do
		local q = pos + dir * t
		local tr = Trace(q + p.N * 3, q - p.N * 1.2)
		if not tr.Hit or tr.StartSolid or tr.HitNormal:Dot(p.N) < 0.8 then return last end
		last = q
	end
	return last
end

function S.HandleOutflow(p, uv, vol, edgeFrac)
	local P = S.PATCH_UNITS
	local pos = p.origin + p.U * (uv[1] * P) + p.V * (uv[2] * P)
	local liftVol = vol * (1 - edgeFrac)
	local edgeVol = vol * edgeFrac
	local ent = p.groundEnts and next(p.groundEnts) or nil
	if liftVol > 3 then
		G.Particles.Hang(pos + p.N * 0.3, p.N * 2, liftVol, ent, p.oxy, p.btype)
	end
	if edgeVol <= 1 then return end
	local N = p.N
	local dirW = OutwardDir(p, pos, uv)
	S.stats = S.stats or { cont = 0, corner = 0, wrap = 0, drip = 0 }
	local probe = pos + dirW * 1.5
	local tr = Trace(probe + N * 4, probe - N * 6)
	if tr.Hit and not tr.StartSolid and tr.HitNormal:Dot(N) > 0.8 then
		S.stats.cont = S.stats.cont + 1
		S.Impact(Vector(tr.HitPos), Vector(tr.HitNormal), dirW * 5, 0.35, edgeVol, 1, 0, 1, 0, tr, p.oxy, p.btype)
		return
	end
	if dirW.z < -0.3 then
		local a = pos + N * 0.3 - dirW * 0.6
		tr = Trace(a, a + dirW * 3.6)
		if tr.Hit and not tr.StartSolid and tr.HitNormal:Dot(-dirW) > 0.5 then
			S.stats.corner = S.stats.corner + 1
			S.Impact(Vector(tr.HitPos), Vector(tr.HitNormal), dirW * 8, 0.5, edgeVol, 1, 0, 1, 0, tr, p.oxy, p.btype)
			return
		end
	end
	local lip = FindLip(p, pos, dirW)
	local q = lip + dirW * 0.4 - N * 0.8
	tr = Trace(q + dirW * 1.6, q - dirW * 2.2)
	if tr.Hit and not tr.StartSolid and tr.HitNormal:Dot(dirW) > 0.6 then
		local runF = math.Clamp(1.4 - edgeVol / 2500, 0.35, 1)
		local hitPos, hitN = Vector(tr.HitPos), Vector(tr.HitNormal)
		local info = { HitTexture = tr.HitTexture, Entity = tr.Entity, MatType = tr.MatType }
		local down = -N - hitN * (-N):Dot(hitN)
		if down:LengthSqr() < 1e-3 then down = Vector(0, 0, -1) end
		down:Normalize()
		S.stats.wrap = S.stats.wrap + 1
		local T = N:Cross(dirW)
		if T:LengthSqr() > 1e-4 then
			T:Normalize()
			local sp = 2.2
			local sc = hitPos:Dot(T)
			local k = math.floor(sc / sp)
			local jit = (math.sin(k * 12.9898 + 78.233) * 43758.5453) % 1
			local off = (k + 0.5 + (jit - 0.5) * 0.6) * sp - sc
			local site = Trace(q + dirW * 1.6 + T * off, q - dirW * 2.2 + T * off)
			if site.Hit and not site.StartSolid and site.HitNormal:Dot(dirW) > 0.6 then
				hitPos, hitN = Vector(site.HitPos), Vector(site.HitNormal)
			end
		end
		info.HitPos, info.HitNormal = hitPos, hitN
		S.Impact(hitPos + down * 0.4, hitN, down * 6, 0.4, edgeVol * runF, 1, 0, 1, 0, info, p.oxy, p.btype)
		if runF < 1 then
			G.Particles.Hang(lip + dirW * 0.6 - N * 0.3, dirW * 10 - N * 4, edgeVol * (1 - runF), ent, p.oxy, p.btype)
		end
		return
	end
	local dripAt = lip + dirW * 0.6 - N * 0.3
	if bit.band(util.PointContents(dripAt), CONTENTS_SOLID) ~= 0 then
		tr = Trace(pos + N * 2, pos - N * 2)
		if tr.Hit and not tr.StartSolid then
			S.stats.back = (S.stats.back or 0) + 1
			S.Impact(Vector(tr.HitPos), Vector(tr.HitNormal), vector_origin, 0.35, edgeVol, 1, 0, 1, 0, tr, p.oxy, p.btype)
		end
		return
	end
	S.stats.drip = S.stats.drip + 1
	S.stats.lastDrip = lip
	G.Particles.Hang(dripAt, dirW * 6 - N * 4, edgeVol, ent, p.oxy, p.btype)
end

-- (1.26.13, the Arma solver's rule) blood running off a patch's border into nothing brings the patch beyond that border into
-- being at once. Before, the next patch only came once a readback (every ~0.3 s) caught more than 2.5 mm3 running off one
-- block (S.HandleOutflow pours it there), and smaller run-off was cleared away each time: a front creeping up to a seam lost
-- its blood there and the next patch never came, so the pool ended in a straight line along the border. The run-off below
-- the threshold is now kept and poured on the far side once there is enough of it.
S.EDGE_NEAR = 1 / 16
function S.EdgeSeen(p, uv, vol, ef)
	if not (p and p.plane and p.i and p.j and p.slot) or S.patches[p.key] ~= p then return end
	local u, v = uv[1], uv[2]
	local n = S.EDGE_NEAR
	local du = u < n and -1 or (u > 1 - n and 1 or 0)
	local dv = v < n and -1 or (v > 1 - n and 1 or 0)
	if du == 0 and dv == 0 then return end
	local P = S.PATCH_UNITS
	local function ensure(di, dj)
		if S.patches[p.plane .. "|" .. (p.i + di) .. "|" .. (p.j + dj)] then return end
		local tu = di == 0 and u * P or (di < 0 and -1 or P + 1)
		local tv = dj == 0 and v * P or (dj < 0 and -1 or P + 1)
		local q = S.GetPatch(p.origin + p.U * tu + p.V * tv, p.N, true, p.albedoTex, p.surfName)
		if q and q ~= p then
			q.touched = CurTime()
			if not q.tvol and not q.inherited then q.btype, q.oxy, q.inherited = p.btype, p.oxy, true end
			G.DiagCount("patch: made by run-off at its border")
		end
	end
	if du ~= 0 then ensure(du, 0) end
	if dv ~= 0 then ensure(0, dv) end
	if vol <= 2.5 then
		p.edgeKeep = (p.edgeKeep or 0) + vol * (ef or 1)
		if p.edgeKeep > 2.5 then
			local keep = p.edgeKeep
			p.edgeKeep = 0
			S.HandleOutflow(p, uv, keep, 1)
		end
	end
end

local function CornerAt(p, x, y)
	local N = S.BED
	local mx, mn = nil, nil
	for dy = -1, 0 do for dx = -1, 0 do
		local cx, cy = x + dx, y + dy
		if cx >= 0 and cx < N and cy >= 0 and cy < N then
			local k = cy * N + cx
			local a, b = p.cMax and p.cMax[k], p.cMin and p.cMin[k]
			if a and (not mx or a > mx) then mx = a end
			if b and (not mn or b < mn) then mn = b end
		end
	end end
	return mx or 0, mn or 0
end

local reliefPos, reliefLow = {}, {}
local smoothPos,smoothNormal,smoothUV,smoothV={},{},{},{}
local function EmitSurfaceGrid(N,tu,tv,pd,bk)
	local position,tex,advance=mesh.Position,mesh.TexCoord,mesh.AdvanceVertex
	for y=0,N-1 do
		for x=0,N-1 do
			local first=y*(N+1)+x
			for c=1,4 do
				local k=first+((c==2 or c==3) and 1 or 0)+(c>=3 and N+1 or 0)
				local nn=smoothNormal[k]
				position(smoothPos[k])
				tex(0,(x+((c==2 or c==3) and 1 or 0))/N,(y+(c>=3 and 1 or 0))/N,0,smoothUV[k])
				tex(1,tu.x,tu.y,tu.z,smoothV[k])
				tex(2,tv.x,tv.y,tv.z,2*bk)
				tex(3,nn.x,nn.y,nn.z,pd)
				advance()
			end
		end
	end
end
local function BuildMesh(p, lift)
	Shared()
	local P = S.PATCH_UNITS
	local U, V, n = p.U, p.V, p.N
	local tu, tv = U * P, V * P
	local pd = n:Dot(p.origin)
	local relief = p.relief and 1 or 0
	local bk = (p.bumpTex and p.bmap) and p.bumpKind or 0
	local bu0, bv0 = BumpUV(p, p.origin)
	local bu1, bv1 = BumpUV(p, p.origin + U * P)
	local bu2, bv2 = BumpUV(p, p.origin + V * P)
	local function B(cu, cv) return bu0 + (bu1 - bu0) * cu + (bu2 - bu0) * cv, bv0 + (bv1 - bv0) * cu + (bv2 - bv0) * cv end
	local m = Mesh(staticMat)
	local N = S.BED
	if p.meshKind == "surf" and p.cMid then
		lift = lift + S.SMOOTH_DEV
		local delta=Vector()
		for y=0,N do
			for x=0,N do
				local k=y*(N+1)+x
				local nr=p.cNrm[k]
				if not smoothPos[k] then smoothPos[k],smoothNormal[k]=Vector(),Vector() end
				local v,nn=smoothPos[k],smoothNormal[k]
				v:Set(p.origin)
				delta:Set(U) delta:Mul(x/N*P) v:Add(delta)
				delta:Set(V) delta:Mul(y/N*P) v:Add(delta)
				delta:Set(n) delta:Mul(p.cMid[k]+lift) v:Add(delta)
				nn:Set(n) nn:Mul(math.sqrt(math.max(1-nr[1]*nr[1]-nr[2]*nr[2],0)))
				delta:Set(U) delta:Mul(nr[1]) nn:Add(delta)
				delta:Set(V) delta:Mul(nr[2]) nn:Add(delta)
				smoothUV[k],smoothV[k]=B(x/N,y/N)
			end
		end
		mesh.Begin(m,MATERIAL_QUADS,N*N)
		local ok=pcall(EmitSurfaceGrid,N,tu,tv,pd,bk)
		mesh.End()
		return ok and m or nil
	end
	if p.flat or not p.cMax or p.meshKind == "quad" then
		local o = p.origin + n * ((p.bedH0 or 0) + lift)
		mesh.Begin(m, MATERIAL_QUADS, 1)
		local ok = pcall(function()
			for ci = 1, 4 do
				local cu = (ci == 2 or ci == 3) and 1 or 0
				local cv = (ci >= 3) and 1 or 0
				mesh.Position(o + U * (cu * P) + V * (cv * P))
				local bu, bv = B(cu, cv)
				mesh.TexCoord(0, cu, cv, 0, bu)
				mesh.TexCoord(1, tu.x, tu.y, tu.z, bv)
				mesh.TexCoord(2, tv.x, tv.y, tv.z, 2 * bk)
				mesh.TexCoord(3, n.x, n.y, n.z, pd)
				mesh.AdvanceVertex()
			end
		end)
		mesh.End()
		return ok and m or nil
	end
	lift = math.max(lift, 0.35)
	local g, lo, delta = reliefPos, reliefLow, Vector()
	for y = 0, N do
		for x = 0, N do
			local mx, mn = CornerAt(p, x, y)
			local k=y*(N+1)+x
			local pos=g[k]
			if not pos then pos=Vector() g[k]=pos end
			local dx,dy,h=x/N*P,y/N*P,mx+lift
			pos:Set(p.origin)
			delta:Set(U) delta:Mul(dx) pos:Add(delta)
			delta:Set(V) delta:Mul(dy) pos:Add(delta)
			delta:Set(n) delta:Mul(h) pos:Add(delta)
			lo[y * (N + 1) + x] = mn
		end
	end
	mesh.Begin(m, MATERIAL_QUADS, N * N)
	local ok = pcall(function()
		for y = 0, N - 1 do
			for x = 0, N - 1 do
				local low = math.min(lo[y * (N + 1) + x], lo[y * (N + 1) + x + 1], lo[(y + 1) * (N + 1) + x], lo[(y + 1) * (N + 1) + x + 1])
				for ci = 1, 4 do
					local cx = x + ((ci == 2 or ci == 3) and 1 or 0)
					local cy = y + ((ci >= 3) and 1 or 0)
					mesh.Position(g[cy * (N + 1) + cx])
					local bu, bv = B(cx / N, cy / N)
					mesh.TexCoord(0, cx / N, cy / N, low, bu)
					mesh.TexCoord(1, tu.x, tu.y, tu.z, bv)
					mesh.TexCoord(2, tv.x, tv.y, tv.z, relief + 2 * bk)
					mesh.TexCoord(3, n.x, n.y, n.z, pd)
					mesh.AdvanceVertex()
				end
			end
		end
	end)
	mesh.End()
	return ok and m or nil
end

function S.FreeMeshes(p)
	if p and p.meshes then
		for _, m in pairs(p.meshes) do if m then pcall(m.Destroy,m) end end
	end
	if p then p.meshes = nil end
end

local buildFrame, builds = -1, 0
function S.DrawPatchMesh(p, lift)
	lift = lift or 0.07
	if p.meshDirty then p.meshDirty = nil S.FreeMeshes(p) end
	p.meshes = p.meshes or {}
	local m = p.meshes[lift]
	if m == nil then
		local frame=FrameNumber()
		if frame ~= buildFrame then buildFrame, builds = frame, 0 end
		local isFlat = p.flat or not p.cMax or p.meshKind == "quad"
		if not isFlat then
			if builds >= 48 then return end
			builds = builds + 1
		end
		m = BuildMesh(p, lift) or false
		p.meshes[lift] = m
	end
	if m then m:Draw() end
end

function S.PrepareFilm(pass)
	local bucket = S.pool[PatchRes()]
	local slot = bucket and bucket[#bucket]
	if not slot or not slot.overlay or not slot.overlay[1] then return end
	local rt = GPU.RT("filmcheck", 8, 8, GPU.FMT_RGBA8)
	local a, c = EyeAngles(), EyePos()
	local u, v, n = a:Right(), a:Up(), -a:Forward()
	local m = BuildMesh({origin = c - n*24 - (u+v)*(S.PATCH_UNITS*.5), U=u,V=v,N=n,flat=true}, .07)
	if not m then return end
	render.PushRenderTarget(rt)
	local ok, err=pcall(function()
		local mat
		if pass==1 then mat=slot.overlay[1]
		elseif pass==2 then mat=slot.surfbase[1]
		elseif pass==3 then mat=slot.surfcoat[1]
		elseif pass==4 then mat=staticMat
		elseif G.SplatMesh and G.SplatMesh.PrepareWall then mat=G.SplatMesh.PrepareWall() end
		if mat then render.SetMaterial(mat) m:Draw() end
	end)
	render.PopRenderTarget()
	m:Destroy()
	if not ok then error(err) end
end

local function AftMat(aft, fbBlurRT, blurName)
	local m = aft.mat
	if not m then
		GPU.aftMatN = (GPU.aftMatN or 0) + 1
		m = GPU.Mat("wst" .. GPU.aftMatN, "world_vs30", "surfstatic_ps30", {
			["$basetexture"] = aft.rt:GetName(), ["$texture1"] = "_rt_FullFrameFB", ["$linearread_texture1"] = 1,
			["$texture2"] = aft.dentRt and aft.dentRt:GetName() or "vgui/white", ["$linearread_texture2"] = 1,
			["$texture5"] = "ghm_physblood/probe_default", ["$linearread_texture5"] = 1,
			["$texture6"] = blurName or "_rt_FullFrameFB", ["$linearread_texture6"] = 1,
			["$texture7"] = GPU.MatTable():GetName(),
			["$tcsize0"] = 4, ["$tcsize1"] = 4, ["$tcsize2"] = 4, ["$tcsize3"] = 4,
			["$depthtest"] = 1, ["$cull"] = 0, ["$linearwrite"] = 1 }, true)
		aft.mat = m
		aft.fbBlurName = blurName or nil
	elseif fbBlurRT then
		local bn = blurName
		if aft.fbBlurName ~= bn then
			aft.fbBlurName = bn
			m:SetTexture("$texture6", fbBlurRT)
		end
	end
	return m
end

S.drawVer = S.drawVer or 0
local gPrev = {}
local function DrawGlobals()
	local cv = G.cv
	local fpos, fdir = G.Light.Flashlight()
	local g1, g2, g3, g4 = GPU.HDRMix(), 0, cv.normaldepth:GetFloat() * (G.ThickPools() and G.THICK_POOLS_RELIEF or 1), G.BloodAbsorb()
	local g5, g6, g7, g8 = cv.smooth:GetInt(), cv.dbgview:GetInt(), cv.reflect:GetFloat(), G.BloodHue()
	local g9, g10, g11 = cv.colDry:GetFloat(), cv.matlook:GetBool(), cv.poollook:GetFloat()
	local g12 = G.Glossy()   -- (1.26.12)
	if fpos or g1 ~= gPrev[1] or g2 ~= gPrev[2] or g3 ~= gPrev[3] or g4 ~= gPrev[4] or g5 ~= gPrev[5] or g6 ~= gPrev[6]
		or g7 ~= gPrev[7] or g8 ~= gPrev[8] or g9 ~= gPrev[9] or g10 ~= gPrev[10] or g11 ~= gPrev[11] or g12 ~= gPrev[12] or gPrev.fl then
		S.drawVer = S.drawVer + 1
		gPrev[1], gPrev[2], gPrev[3], gPrev[4], gPrev[5], gPrev[6], gPrev[7], gPrev[8], gPrev[9], gPrev[10] = g1, g2, g3, g4, g5, g6, g7, g8, g9, g10
		gPrev[11], gPrev[12] = g11, g12
	end
	gPrev.fl = fpos ~= nil
	return g3, g4, g5, g6 * 4
end

function S.DrawStatic()
	if not G.cv.enable:GetBool() or not next(S.after) then return end
	Shared()
	UpdateCone()
	local sw, sh = G.ViewSize()
	local now = CurTime()
	local rt = RealTime()
	SetEye(EyePos(), EyeAngles():Forward())
	local normalDepth, absorb, smooth, dbg = DrawGlobals()
	local ver = S.drawVer
	local refr = G.refractionView
	local dry = G.DryTime()
	local poolSettle = G.PoolSettleTime and G.PoolSettleTime() or G.SettleTime()
	S.UpdateAgeGroups(now)
	local forever = G.cv.forever:GetBool()
	local fadeStart = G.cv.aftfade:GetFloat() * 60
	local SetMaterial, LightGet = render.SetMaterial, G.Light.Get
	local Probes = G.Probes
	local Elem = G.Elem and G.Elem.Word and G.Elem
	local fbBlurRT, blurName
	local drawn, updated = 0, 0
	local useFBBlur = (not G.Gov or (G.Gov.p or 0) <= 0.60) and GPU.UpdateFBBlur ~= nil
	for _, a in pairs(S.after) do
		if (a.water or not refr) and InView(a) then
			local fade = forever and 1 or 1 - math.Clamp((now - a.bakedAt - fadeStart) / 30, 0, 1)
			if fade > 0 then
				if not fbBlurRT and useFBBlur and not refr and render.GetRenderTarget() == nil then
					fbBlurRT = GPU.UpdateFBBlur(sw, sh)
					blurName = fbBlurRT and fbBlurRT:GetName()
				end
				local mat = AftMat(a.aft, fbBlurRT, blurName)
				local light = a.dLight
				if not light or rt - a.dLightT > 0.5 then
					light = S.PoolLight(a, 0.5)
					a.dLight, a.dLightT = light, light.t or rt
				end
				local fq = math.floor(fade * 128 + 0.5)
				-- (1.26.6) what changes only over seconds (drying, age, shine, wetness, type) is worked out every ~0.4 s,
				-- not every frame (and at once after a re-bake)
				if not a.kT or now >= a.kT or now < a.kT - 1 then
					a.kT = now + 0.3 + 0.2 * math.random()
					a.kAge = G.DryAge(a, G.DryMult(a.surfName))
					a.kDq = math.floor(math.Clamp(a.kAge, 0, 250) * 64)
					a.kPair = S.PairCode(a.tkey or S.TypeKey(a), a.pair or a.btype)
					-- old blood is darker and duller: age since its blood arrived (older layers: since it settled)
					local gAge = now - (a.groupBorn or a.bornT or (a.bakedAt - poolSettle))
					a.kAq = math.floor(G.AgeFrac(gAge) * 32 + 0.5)
					a.kRq = math.floor(G.ShineAt(gAge) * 64 + 0.5)
					a.kWq = math.floor((G.FreshWet and G.FreshWet(gAge) or 1) * 16 + 0.5)
				end
				local aAge, dq, pair, aq, rq, wq = a.kAge, a.kDq, a.kPair, a.kAq, a.kRq, a.kWq
				local ew = a.el and Elem and Elem.Word(a.el) or 0
				local animated = ew >= 16
				if animated or a.dEw ~= ew or a.dVer ~= ver or a.dLit ~= light or a.dFq ~= fq or a.dDq ~= dq or a.dPair ~= pair
					or a.aft.mat ~= a.dMat or a.dSw ~= sw or a.dSh ~= sh or a.dAq ~= aq or a.dRq ~= rq or a.dWq ~= wq or a.dWp ~= a.woundPool then
					a.dWp = a.woundPool
					a.dVer, a.dLit, a.dFq, a.dDq, a.dPair, a.dMat, a.dSw, a.dSh, a.dEw = ver, light, fq, dq, pair, mat, sw, sh, ew
					a.dAq, a.dRq, a.dWq = aq, rq, wq
					GPU.SetC(mat, 0, 1 / sw, 1 / sh, GPU.FilmTexel(a.aft.res), animated and now or 0)
					GPU.SetC(mat, 1, a.oxy, S.LookPair(pair, a, true, wq / 16), GPU.PackZW(normalDepth, a.surf.fabric or 0, a.btype or 0))
					-- (1.26.9c) + 1024: a wounded body bled into this pool - its serum ring may show (ghmpb_serumOn in the shader)
					G.Light.Apply(mat, light, a.surf.rough, smooth + dbg + 32 * S.MatId(a.surfName) + ((a.woundPool and G.NewShaders and G.NewShaders()) and 1024 or 0),
						GPU.LayerWord(fq / 128, aAge), ew, rq / 64, G.Glossy())
					G.Light.ApplySH4(mat, light, a.albedo.x, a.albedo.y, a.albedo.z, G.AbsorbAged(a.btype or 0, aq / 32))
					updated = updated + 1
				end
				if not a.bumpDone then S.AssignBump(a) end
				SetBump(mat, a)
				if Probes then Probes.Bind(mat, Probes.TexFor(a)) end
				SetMaterial(mat)
				S.DrawPatchMesh(a, 0.035)
				drawn = drawn + 1
			end
		end
	end
	G.Prof.Count("world old drawn", drawn)
	G.Prof.Count("world old constants set", updated)
	return drawn
end

S.POOL_FADEIN = 0.55
local enhVis, farVis = {}, {}

local ageCache={}
local ageEpoch=0
local function liveAbsorption(btype,fraction)
	local pair=ageCache[btype]
	if not pair then pair={} ageCache[btype]=pair end
	if pair.epoch~=ageEpoch then
		pair.a,pair.b=G.AgedAbsorb(btype)
		pair.epoch=ageEpoch
	end
	local fresh,aged=pair.a,pair.b
	if fraction<=0 or aged<=fresh*1.001 then return fresh end
	return fresh*(aged/fresh)^math.min(fraction,1)
end

local livePack={}
local function liveFilm(p,age,normalDepth)
	local bt=p.btype or 0
	local fabric=p.surf.fabric or 0
	local pack=livePack[bt]
	if not pack then pack={} livePack[bt]=pack end
	if pack.epoch~=ageEpoch or pack.depth~=normalDepth or pack.fabric~=fabric then
		pack.z,pack.w=GPU.PackZW(normalDepth,fabric,bt)
		pack.epoch,pack.depth,pack.fabric=ageEpoch,normalDepth,fabric
	end
	local bucket=p.lightGroup and S.poolLight and S.poolLight[p.lightGroup]
	if bucket and bucket.epoch==ageEpoch and bucket.age==age then
		return bucket.wet,bucket.frac,bucket.shine,pack.z,pack.w
	end
	local wet=G.FreshWet and G.FreshWet(age) or 1
	local frac,shine=G.AgeFrac(age),G.ShineAt(age)
	if bucket then
		bucket.wet,bucket.frac,bucket.shine,bucket.epoch,bucket.age=wet,frac,shine,ageEpoch,age
	end
	return wet,frac,shine,pack.z,pack.w
end
local function ApplyPatchUniforms(mat, p, s, sw, sh, now, normalDepth, smooth, dbg, Probes, bindProbe, enh)
	local light = S.PoolLight(p, 0.3)
	GPU.SetC(mat, 0, 1 / sw, 1 / sh, GPU.FilmTexel(s.res), now)
	local gAge = now - (p.groupBorn or p.bornT or p.touched or now)
	local wet,ageF,shine,packZ,packW=liveFilm(p,gAge,normalDepth)
	GPU.SetC(mat, 1, p.oxy, S.LookPair(S.PairCode(p.tkey or S.TypeKey(p), p.btype), p, false, wet),
		packZ,packW)
	local fadeIn = 0.999
	if p.firstKind == 1 and p.firstT then
		local t = math.Clamp((now - p.firstT) / S.POOL_FADEIN, 0, 1)
		fadeIn = 0.999 * t * t * (3 - 2 * t)
	end
	local fedW = (p.fedT and now - p.fedT < 6 and G.NewShaders and G.NewShaders()
		and (not G.cv.ripples or G.cv.ripples:GetFloat() > 0)) and 1024 or 0
	G.Light.Apply(mat, light, p.surf.rough, smooth + dbg + 32 * S.MatId(p.surfName) + fedW, fadeIn,
		p.el and G.Elem and G.Elem.Word(p.el) or 0, shine, enh and G.Glossy())
	G.Light.ApplySH4(mat, light, p.albedo.x, p.albedo.y, p.albedo.z, liveAbsorption(p.btype or 0, ageF))
	if not p.bumpDone then S.AssignBump(p) end
	if enh then
		local dt = s.dent and s.dent[p.dentCur or 1]
		if dt and GPU.texCache[mat] ~= dt then
			GPU.texCache[mat] = dt
			mat:SetTexture("$texture3", dt)
		end
	else
		SetBump(mat, p)
	end
	if bindProbe and Probes then Probes.Bind(mat, Probes.TexFor(p)) end
end

-- (2.1.0) Compute per-patch uniforms ONCE and apply to both surfbase (Pass 1) and surfcoat (Pass 2)
local function ApplyPatchUniformsPair(matBase, matCoat, p, s, sw, sh, now, normalDepth, smooth, dbg, Probes)
	local light = S.PoolLight(p, 0.3)
	local invSw, invSh, invRes = 1 / sw, 1 / sh, 1 / s.res
	local gAge = now - (p.groupBorn or p.bornT or p.touched or now)
	local wet,ageF,shine,packZ,packW=liveFilm(p,gAge,normalDepth)
	local lookPair = S.LookPair(S.PairCode(p.tkey or S.TypeKey(p), p.btype), p, false, wet)

	local fadeIn = 0.999
	if p.firstKind == 1 and p.firstT then
		local t = math.Clamp((now - p.firstT) / S.POOL_FADEIN, 0, 1)
		fadeIn = 0.999 * t * t * (3 - 2 * t)
	end
	local fedW = (p.fedT and now - p.fedT < 6 and G.NewShaders and G.NewShaders()
		and (not G.cv.ripples or G.cv.ripples:GetFloat() > 0)) and 1024 or 0
	local flags = smooth + dbg + 32 * S.MatId(p.surfName) + fedW
	local ew = p.el and G.Elem and G.Elem.Word(p.el) or 0
	local glossy = G.Glossy()
	local absAged = liveAbsorption(p.btype or 0, ageF)
	local rough = p.surf.rough
	local ax, ay, az = p.albedo:Unpack()
	if not p.bumpDone then S.AssignBump(p) end
	local dt = s.dent and s.dent[p.dentCur or 1]

	GPU.SetC(matBase, 0, invSw, invSh, GPU.FilmTexel(s.res), now)
	GPU.SetC(matBase, 1, p.oxy, lookPair, packZ, packW)
	G.Light.ApplyPair(matBase, light, rough, flags, fadeIn, ew, shine, glossy, matCoat)
	G.Light.ApplySH4Pair(matBase, light, ax, ay, az, absAged, matCoat)
	if dt and GPU.texCache[matBase] ~= dt then
		GPU.texCache[matBase] = dt
		matBase:SetTexture("$texture3", dt)
	end

	GPU.SetC(matCoat, 0, invSw, invSh, invRes, now)
	GPU.SetC(matCoat, 1, p.oxy, lookPair, packZ, packW)
	if dt and GPU.texCache[matCoat] ~= dt then
		GPU.texCache[matCoat] = dt
		matCoat:SetTexture("$texture3", dt)
	end
	if Probes then Probes.Bind(matCoat, Probes.TexFor(p)) end
end

function S.DrawOverlays()
	ageEpoch=ageEpoch+1
	if not G.cv.enable:GetBool() then return end
	Shared()
	UpdateCone()
	local sw, sh = G.ViewSize()
	local now = CurTime()
	SetEye(EyePos(), EyeAngles():Forward())
	local normalDepth = G.cv.normaldepth:GetFloat() * (G.ThickPools() and G.THICK_POOLS_RELIEF or 1)   -- (1.26.12)
	local smooth = G.cv.smooth:GetInt()
	local dbg = 4 * G.cv.dbgview:GetInt()
	local refr = G.refractionView
	local Probes = G.Probes
	S.UpdateAgeGroups(now)

	local useEnh = not refr and render.GetRenderTarget() == nil
		and G.cv.surfaceenh and G.cv.surfaceenh:GetBool()
		and S.EnhancedReady() and GPU.UpdateFBBlur ~= nil

	if useEnh then
		local twoPassDist = FilmRange()
		local twoPassD2 = twoPassDist * twoPassDist
		local nEnh, nFar = 0, 0
		for _, p in pairs(S.patches) do
			if p.hasBlood and not p.pendingBake and InView(p) and p.slot then
				local dx, dy, dz = p.cx - ex, p.cy - ey, p.cz - ez
				local d2 = dx * dx + dy * dy + dz * dz
				-- Keep both halves of the optical pass together. Use a smaller
				-- re-entry radius to prevent camera jitter at the LOD boundary.
				local limit = p.enhancedLastDraw == false and twoPassD2 * 0.81 or twoPassD2
				local pairReady = p.nrmBuilt and p.slot.surfbase and p.slot.surfbase[p.cur]
					and p.slot.surfcoat and p.slot.surfcoat[p.cur]
				p.enhancedLastDraw = limit > 0 and d2 <= limit and pairReady ~= nil and pairReady ~= false
				if p.enhancedLastDraw then
					nEnh = nEnh + 1
					enhVis[nEnh] = p
				else
					nFar = nFar + 1
					farVis[nFar] = p
				end
			end
		end
		for i = nEnh + 1, #enhVis do enhVis[i] = nil end
		for i = nFar + 1, #farVis do farVis[i] = nil end
		G.Prof.Count("world live drawn", nEnh + nFar)
		if nEnh == 0 and nFar == 0 then return end

		-- Distant live patches (where 2-pass SSR meniscus is sub-pixel) use cheap 1-pass surface_ps30
		for i = 1, nFar do
			local p = farVis[i]
			local s = p.slot
			local mat = s.overlay[p.cur]
			ApplyPatchUniforms(mat, p, s, sw, sh, now, normalDepth, smooth, dbg, Probes, true)
			render.SetMaterial(mat)
			S.DrawPatchMesh(p, 0.07)
		end

		if nEnh == 0 then return end

		local fbBlurRT = GPU.UpdateFBBlur(sw, sh)
		local fbBlurName = fbBlurRT:GetName()

		-- Pass 1: optical body, meniscus refraction, sunlit rim caustics & substrate Kubelka-Munk
		for i = 1, nEnh do
			local p = enhVis[i]
			local s = p.slot
			local matBase = s.surfbase[p.cur]
			local matCoat = s.surfcoat[p.cur]
			if s.fbBlurTex ~= fbBlurName then
				s.fbBlurTex = fbBlurName
				for k = 1, 2 do
					if s.surfbase[k] then s.surfbase[k]:SetTexture("$texture5", fbBlurRT) end
					if s.surfcoat[k] then s.surfcoat[k]:SetTexture("$texture6", fbBlurRT) end
				end
			end
			ApplyPatchUniformsPair(matBase, matCoat, p, s, sw, sh, now, normalDepth, smooth, dbg, Probes)
			render.SetMaterial(matBase)
			S.DrawPatchMesh(p, 0.07)
		end

		-- Refresh _rt_FullFrameFB so Pass 2 composites specular, 3D bubbles & 6-tap SSR in linear light over Pass 1
		render.UpdateScreenEffectTexture()
		if G.Render then G.Render.copyFrame = FrameNumber() end

		-- Pass 2: dual-scale capillary ripples, 3D bubbles, full world meniscus glints & 6-step SSR
		for i = 1, nEnh do
			local p = enhVis[i]
			render.SetMaterial(p.slot.surfcoat[p.cur])
			S.DrawPatchMesh(p, 0.07)
		end
		return
	end

	local drawn = 0
	for _, p in pairs(S.patches) do
		if p.hasBlood and not p.pendingBake and (p.water or not refr) and InView(p) then
			local s = p.slot
			local mat = s.overlay[p.cur]
			ApplyPatchUniforms(mat, p, s, sw, sh, now, normalDepth, smooth, dbg, Probes, true)
			render.SetMaterial(mat)
			S.DrawPatchMesh(p, 0.07)
			drawn = drawn + 1
		end
	end
	G.Prof.Count("world live drawn", drawn)
end

function S.Clear()
    spareBeds,fineRuns,finePrev,fineQuads,finePool={},{},{},{},{}
	S.connected, S.settleLinks=nil,nil
	for key in pairs(S.patches) do S.RemovePatch(key) end
	S.ClearAftermath()
	S.planeTypes = {}
	S.seepList = {}
	S.wet, S.wetN = {}, 0
	if G.Native and G.Native.WetClear then G.Native.WetClear() end
end

function S.Counts()
	local a, b = 0, 0
	for _ in pairs(S.patches) do a = a + 1 end
	for _ in pairs(S.after) do b = b + 1 end
	return activeSlots, b, a - activeSlots
end

if not next(S.cells) then
	for _, p in pairs(S.patches) do p.cellKey = nil S.IndexAdd(p) end
	for _, a in pairs(S.after) do a.cellKey = nil S.IndexAdd(a) end
end
