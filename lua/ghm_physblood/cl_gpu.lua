local G = GHMPB
G.GPU = G.GPU or {}
local GPU = G.GPU

local RT_FLAGS = bit.bor(4, 8, 256, 512, 32768)
GPU.FMT_F16 = IMAGE_FORMAT_RGBA16161616F
GPU.FMT_RGBA8 = IMAGE_FORMAT_RGBA8888

GPU.session = GPU.session or string.format("%x", math.floor(SysTime() * 1000) % 0xFFFFFF + math.random(0, 4095))
GPU.mats = GPU.mats or {}

local function DetectDX11()
	if ConVarExists("mat_dx11_deferred") or ConVarExists("r_dx11_simd") or ConVarExists("dx11_noslimcb") or ConVarExists("lux_dump_shaderparamhelp") then
		return true
	end
	return false
end
GPU.isDX11 = DetectDX11()

function GPU.Shader(name)
	if GPU.isDX11 then
		name = string.gsub(name, "_vs30$", "_vs50")
		name = string.gsub(name, "_ps30$", "_ps50")
	end
	return (G.ShaderPrefix or "ghmpb_") .. name
end
function GPU.Name(tag) return "ghmpb_" .. (G.ShaderPrefix or "") .. tag end
function GPU.MatName(tag) return "ghmpb_" .. (G.ShaderPrefix or "") .. GPU.session .. "_" .. tag end

function GPU.CreateMat(tag, shader, kv)
	local name = GPU.MatName(tag)
	local m = GPU.mats[name]
	if m then return m end
	m = CreateMaterial(name, shader, kv)
	GPU.mats[name] = m
	return m
end

function GPU.RT(tag, w, h, fmt)
	return GetRenderTargetEx(GPU.Name(tag), w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, RT_FLAGS, 0, fmt or GPU.FMT_F16)
end

function GPU.Mat(tag, vs, ps, kv, eight)
	local t = {
		["$vertexshader"] = GPU.Shader(vs),
		["$pixshader"] = GPU.Shader(ps),
		["$basetexture"] = "vgui/white",
		["$texture1"] = "vgui/white",
		["$texture2"] = "vgui/white",
		["$texture3"] = "vgui/white",
		["$copyalpha"] = 1,
		["$linearwrite"] = 1,
		["$linearread_basetexture"] = 1,
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$linearread_texture3"] = 1,
		["$cull"] = 0,
		["$depthtest"] = 0,
		["$c0_x"] = 0,
	}
	if eight then
		for i = 4, 7 do t["$texture" .. i] = "vgui/white" t["$linearread_texture" .. i] = 1 end
	end
	for k, v in pairs(kv or {}) do t[k] = v end
	return GPU.CreateMat(tag, eight and "screenspace_general_8tex" or "screenspace_general", t)
end

GPU.ModelFlags = { ["$model"] = 1, ["$softwareskin"] = 1, ["$vertexnormal"] = 1 }
function GPU.Merge(a, b) local t = {} for k, v in pairs(a) do t[k] = v end for k, v in pairs(b or {}) do t[k] = v end return t end

function GPU.FreshAbs() return 1.85 * (math.max(G.cv.colFresh:GetFloat(), 0.3) ^ -1.6) end
-- (1.26.6) the hue and absorption the shaders get: cl_util.lua fits them to the player's own colours; the plain settings
-- if it did not load
G.BloodHue = G.BloodHue or function() return math.Clamp(G.cv.colHue:GetFloat(), -1, 1) end
G.BloodAbsorb = G.BloodAbsorb or function() return G.cv.absorb:GetFloat() * GPU.FreshAbs() end
G.BloodHueFor = G.BloodHueFor or function() return G.BloodHue() end
G.BloodAbsorbFor = G.BloodAbsorbFor or function() return G.BloodAbsorb() end
G.AgeFrac = G.AgeFrac or function() return 0 end
G.AbsorbAged = G.AbsorbAged or function(btype) return G.BloodAbsorbFor(btype) end
G.ShineAged = G.ShineAged or function() return 1 end
G.ShineAt = G.ShineAt or function() return 1 end
-- (1.26.6) btype: the blood type of the patch / body (own colours apply to red blood only)
function GPU.PackZW(normalDepth, fabric, btype)
	local hue = btype ~= nil and G.BloodHueFor(btype) or (G.BloodHue and G.BloodHue() or math.Clamp(G.cv.colHue:GetFloat(), -1, 1))   -- (1.26.6) -1..2 with own colours
	local dryMul = 1.65 * (math.max(G.cv.colDry:GetFloat(), 0.3) ^ -1.5) * (G.ShaderComp and G.ShaderComp().dry or 1)   -- (1.26.9c)
	return math.floor((hue + 1) * 100 + 0.5) * 8 + math.Clamp(normalDepth, 0, 7.9),
		math.floor(dryMul * 100 + 0.5) + math.Clamp(fabric or 0, 0, 1) * 0.999
end

local CNAME = {}
for i = 0, 31 do CNAME[i] = { "$c" .. i .. "_x", "$c" .. i .. "_y", "$c" .. i .. "_z", "$c" .. i .. "_w" } end
GPU.cCache = setmetatable({}, { __mode = "k" })
function GPU.SetC(mat, i, x, y, z, w)
	local n = CNAME[i]
	local c = GPU.cCache[mat]
	if not c then c = {} GPU.cCache[mat] = c end
	local b = i * 4
	x, y, z, w = x or 0, y or 0, z or 0, w or 0
	if c[b] ~= x then c[b] = x mat:SetFloat(n[1], x) end
	if c[b + 1] ~= y then c[b + 1] = y mat:SetFloat(n[2], y) end
	if c[b + 2] ~= z then c[b + 2] = z mat:SetFloat(n[3], z) end
	if c[b + 3] ~= w then c[b + 3] = w mat:SetFloat(n[4], w) end
end

local mtmp = Matrix()
GPU.rCache = setmetatable({}, { __mode = "k" })
function GPU.SetRowsN(mat, param, a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4, d1, d2, d3, d4)
	local c = GPU.rCache[mat]
	if not c then c = {} GPU.rCache[mat] = c end
	local v = c[param]
	if not v then v = {} c[param] = v end
	if v[1] == a1 and v[2] == a2 and v[3] == a3 and v[4] == a4 and v[5] == b1 and v[6] == b2 and v[7] == b3 and v[8] == b4
		and v[9] == c1 and v[10] == c2 and v[11] == c3 and v[12] == c4 and v[13] == d1 and v[14] == d2 and v[15] == d3 and v[16] == d4 then
		return
	end
	v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8] = a1, a2, a3, a4, b1, b2, b3, b4
	v[9], v[10], v[11], v[12], v[13], v[14], v[15], v[16] = c1, c2, c3, c4, d1, d2, d3, d4
	mtmp:SetUnpacked(a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4, d1, d2, d3, d4)
	mat:SetMatrix(param, mtmp)
end
function GPU.SetRows(mat, param, r0, r1, r2, r3)
	GPU.SetRowsN(mat, param, r0[1] or 0, r0[2] or 0, r0[3] or 0, r0[4] or 0, r1[1] or 0, r1[2] or 0, r1[3] or 0, r1[4] or 0,
		r2[1] or 0, r2[2] or 0, r2[3] or 0, r2[4] or 0, r3[1] or 0, r3[2] or 0, r3[3] or 0, r3[4] or 0)
end

local CORNERS = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }
local mPos, mTC, mAdv = mesh.Position, mesh.TexCoord, mesh.AdvanceVertex
local vtmp = Vector()

local function EmitQuad(W, H, x0, y0, x1, y1, p1, p2, p3)
	for ci = 1, 4 do
		local c = CORNERS[ci]
		local px = c[1] == 0 and x0 or x1
		local py = c[2] == 0 and y0 or y1
		local u, v = px / W, py / H
		if GPU.isDX11 then
			vtmp:SetUnpacked(u * 2 - 1, 1 - v * 2, 0)
		else
			vtmp:SetUnpacked(u * 2 - 1 - 1 / W, 1 - v * 2 + 1 / H, 0)
		end
		mPos(vtmp)
		mTC(0, u, v, 0, 0)
		if p1 then local q = (type(p1) == "function") and p1(ci, u, v) or p1 mTC(1, q[1], q[2], q[3], q[4]) end
		if p2 then local q = (type(p2) == "function") and p2(ci, u, v) or p2 mTC(2, q[1], q[2], q[3], q[4]) end
		if p3 then local q = (type(p3) == "function") and p3(ci, u, v) or p3 mTC(3, q[1], q[2], q[3], q[4]) end
		mAdv()
	end
end
GPU.EmitQuad = EmitQuad

local function EmitList(W, H, list, from, to)
	for i = from, to do
		local q = list[i]
		EmitQuad(W, H, q[1], q[2], q[3], q[4], q[5], q[6], q[7])
	end
end
function GPU.Quads(W, H, list)
	local n = #list
	if n == 0 then return end
	cam.Start2D()
	local done = 0
	while done < n do
		local batch = math.min(n - done, 4096)
		mesh.Begin(MATERIAL_QUADS, batch)
		local ok, err = pcall(EmitList, W, H, list, done + 1, done + batch)
		mesh.End()
		if not ok then ErrorNoHalt("[GHMPB] quad batch error: " .. tostring(err) .. "\n") break end
		done = done + batch
	end
	cam.End2D()
end

local fqItem = { 0, 0, 0, 0 }
local fqList = { fqItem }
function GPU.FullQuad(W, H, p1, p2, p3)
	fqItem[1], fqItem[2], fqItem[3], fqItem[4], fqItem[5], fqItem[6], fqItem[7] = 0, 0, W, H, p1, p2, p3
	GPU.Quads(W, H, fqList)
	fqItem[5], fqItem[6], fqItem[7] = nil, nil, nil
end

function GPU.Blit()
	if not GPU.matBlit then
		GPU.matBlit = GPU.Mat("blit", "clip_vs30", "blit_ps30", { ["$tcsize0"] = 4, ["$tcsize1"] = 4 })
	end
	return GPU.matBlit
end

function GPU.ClearTo(rt, x, y, z, w)
	render.PushRenderTarget(rt)
	render.SetMaterial(GPU.Blit())
	GPU.FullQuad(rt:Width(), rt:Height(), { x or 0, y or 0, z or 0, w or 0 })
	render.PopRenderTarget()
end

function GPU.Additive(on)
	if on then
		render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD)
	else
		render.OverrideBlend(false)
	end
end

GPU.IMPACT_COLS = 64
function GPU.ImpactTable()
	if not GPU.rtImpacts then
		GPU.rtImpacts = GPU.RT("impacts", GPU.IMPACT_COLS, 4, GPU.FMT_F16)
	end
	return GPU.rtImpacts
end

local function EmitConst(W, H, x0, y0, a, b, c, d)
	local x1, y1 = x0 + 1, y0 + 1
	for ci = 1, 4 do
		local cc = CORNERS[ci]
		local u, v = (cc[1] == 0 and x0 or x1) / W, (cc[2] == 0 and y0 or y1) / H
		if GPU.isDX11 then
			vtmp:SetUnpacked(u * 2 - 1, 1 - v * 2, 0)
		else
			vtmp:SetUnpacked(u * 2 - 1 - 1 / W, 1 - v * 2 + 1 / H, 0)
		end
		mPos(vtmp)
		mTC(0, u, v, 0, 0)
		mTC(1, a, b, c, d)
		mAdv()
	end
end
local function EmitImpacts(W, H, list, first, count)
	for k = 0, count - 1 do
		local im = list[first + k]
		local v, n = im.vel, im.normal
		local px, py, pz = im.px, im.py, im.pz
		if not px then local p = im.pos px, py, pz = p.x, p.y, p.z end
		EmitConst(W, H, k, 0, px, py, pz, im.radius)
		EmitConst(W, H, k, 1, v.x, v.y, v.z, im.volume)
		local oxq = math.floor(math.Clamp(im.oxy or 0.75, 0, 1) * 10 + 0.5)
		EmitConst(W, H, k, 2, n.x, n.y, n.z, oxq + (im.seed or 0) * 0.99)
		local code = (im.kind or 0) + 8 * math.Clamp(math.floor(im.flags or 0), 0, 1) + 16 * math.Clamp(math.floor(im.spines or 0), 0, 60)
			+ (im.alt and 1024 or 0)
		local w = ((im.kind or 0) == 0 and im.K and im.K > 1.6) and math.min(im.K, 4000) or (im.residue or 0)
		EmitConst(W, H, k, 3, im.spin or 0, im.stretch or 1, code, w)
	end
end
function GPU.UploadImpacts(list, first, count)
	local rt = GPU.ImpactTable()
	local W, H = GPU.IMPACT_COLS, 4
	if count <= 0 then return rt end
	render.PushRenderTarget(rt)
	render.SetMaterial(GPU.Blit())
	cam.Start2D()
	mesh.Begin(MATERIAL_QUADS, count * 4)
	local ok, err = pcall(EmitImpacts, W, H, list, first, count)
	mesh.End()
	cam.End2D()
	render.PopRenderTarget()
	if not ok then ErrorNoHalt("[GHMPB] impact upload: " .. tostring(err) .. "\n") end
	return rt
end

GPU.MATTAB_W, GPU.MATTAB_H = 64, 16
-- (1.26.12) the pool detail of Cazanu Blood Pools (his blood-surface map, used with his permission), drawn the way GHM
-- PhysBlood for Arma 3 draws it (the shader side is ghmpb_caz.h): the world surface shaders have no free sampler, so the
-- material table moved into a 2048 x 2048 atlas that holds his map as well (packed by tools/make_caz_atlas.py into
-- materials/ghm_physblood/cazanu/pool_detail.vtf and copied in here; auto mip-mapped; layout in ghmpb_caz.h). The table
-- sits at (GPU.MATTAB_X, GPU.MATTAB_Y). DirectX 11 (_ps50) and shader packs older than 1.26.12 keep the 64 x 8 table
GPU.ATLAS_W, GPU.ATLAS_H = 2048, 2048
GPU.MATTAB_X, GPU.MATTAB_Y = 0, 0     -- (the far corner of the tile's gutter: the detail never reads it)
GPU.CAZ_TEX = "ghm_physblood/cazanu/pool_detail"
function GPU.MatTable()
	if not GPU.rtMatTable then
		GPU.atlasOn = not GPU.isDX11 and G.NewShaders and G.NewShaders() or false
		if GPU.atlasOn then
			GPU.rtMatTable = GetRenderTargetEx(GPU.Name("mattable_atlas2"), GPU.ATLAS_W, GPU.ATLAS_H, RT_SIZE_LITERAL,
				MATERIAL_RT_DEPTH_NONE, bit.bor(2, 4, 8, 32768), CREATERENDERTARGETFLAGS_AUTOMIPMAP or 2, GPU.FMT_F16)
			GPU.matTableT = 0   -- (filled in the same frame, before anything is drawn with it)
		else
			GPU.rtMatTable = GPU.RT("mattable", GPU.MATTAB_W, GPU.MATTAB_H, GPU.FMT_F16)
		end
	end
	return GPU.rtMatTable
end
GPU.matTableT = GPU.matTableT or 0
function GPU.MatTableList(ox, oy)
	ox, oy = ox or 0, oy or 0
	local list = {}
	for id = 0, 31 do
		for row, names in ipairs(G.SurfaceMatRows) do
			local v = {}
			for k = 1, 4 do v[k] = names[k] and G.SurfaceMatValue(id, names[k]) or 0 end
			list[#list + 1] = { ox + id * 2, oy + (row - 1) * 2, ox + id * 2 + 2, oy + row * 2, v }
		end
	end
	return list
end
-- the detail part of the atlas: Cazanu's map, or neutral (no change to the look) with "Pool detail" off or the file
-- missing. Done with every table upload: a render target can lose its contents (alt-tab, video settings)
function GPU.FillAtlas(rt)
	if GPU.cazOK == nil then GPU.cazOK = file.Exists("materials/" .. GPU.CAZ_TEX .. ".vtf", "GAME") end
	if GPU.cazOK and G.cv.pooldetail and G.cv.pooldetail:GetBool() then
		GPU.Copy(rt, GPU.CAZ_TEX)
	else
		GPU.ClearTo(rt, 0.4, 0.5, 0.5, 0.5)
	end
end
GPU.matTableDirty = true
function GPU.UploadMatTable(force)
	local now = RealTime()
	-- (2.0.0) eliminate the 2-second 42 MB 2048x2048 RGBA16F atlas re-blit & mipgen hitch:
	-- upload once on init / setting change / material rebuild, with a gentle 60 s alt-tab safety refresh
	if not force and not GPU.matTableDirty and now < GPU.matTableT then return end
	GPU.matTableDirty = false
	GPU.matTableT = now + 60
	local rt = GPU.MatTable()
	if GPU.atlasOn then
		GPU.matTableListA = GPU.matTableListA or GPU.MatTableList(GPU.MATTAB_X, GPU.MATTAB_Y)
		GPU.FillAtlas(rt)
		render.PushRenderTarget(rt)
		render.SetMaterial(GPU.Blit())
		GPU.Quads(GPU.ATLAS_W, GPU.ATLAS_H, GPU.matTableListA)
		render.PopRenderTarget()
		return
	end
	GPU.matTableList = GPU.matTableList or GPU.MatTableList()
	render.PushRenderTarget(rt)
	render.SetMaterial(GPU.Blit())
	GPU.Quads(GPU.MATTAB_W, GPU.MATTAB_H, GPU.matTableList)
	render.PopRenderTarget()
end
cvars.AddChangeCallback("ghmpb_pool_detail", function() GPU.matTableDirty = true end, "ghmpb_gpu_atlas")
-- (1.26.12) "Glossy blood" (ghmpb_glossy): Fresnel F0 0.065 instead of the physical 0.027 on wet world blood (+ 8192 in
-- the reflection word, read by the 1.26.12 world surface shaders only - not with DirectX 11 or an older shader pack)
function G.Glossy()
	return not GPU.isDX11 and G.cv.glossy ~= nil and G.cv.glossy:GetBool() and G.NewShaders ~= nil and G.NewShaders() or false
end

GPU.dustPool = GPU.dustPool or {}
GPU.dustCount = GPU.dustCount or 0
function GPU.TakeDust(res)
	GPU.dustPool[res] = GPU.dustPool[res] or {}
	local d = table.remove(GPU.dustPool[res])
	if not d then
		GPU.dustCount = GPU.dustCount + 1
		d = { res = res, rt = GPU.RT("dust" .. res .. "_" .. GPU.dustCount, res, res, GPU.FMT_RGBA8) }
	end
	render.PushRenderTarget(d.rt) render.Clear(0, 0, 0, 0) render.PopRenderTarget()
	return d
end
function GPU.FreeDust(d)
	if not d then return end
	GPU.dustPool[d.res] = GPU.dustPool[d.res] or {}
	table.insert(GPU.dustPool[d.res], d)
end
function GPU.Zero()
	if not GPU.rtZero then
		GPU.rtZero = GPU.RT("zero4", 4, 4, GPU.FMT_RGBA8)
		render.PushRenderTarget(GPU.rtZero) render.Clear(0, 0, 0, 0) render.PopRenderTarget()
	end
	return GPU.rtZero
end

-- (1.26.11) quarter-resolution linear-light scene low-pass for the enhanced two-pass world blood surface shader
function GPU.FBBlur(sw, sh)
	local w = math.Clamp(math.floor((sw or ScrW()) * 0.25), 64, 1024)
	local h = math.Clamp(math.floor((sh or ScrH()) * 0.25), 64, 1024)
	if not GPU.rtFBBlur or GPU.fbBlurW ~= w or GPU.fbBlurH ~= h then
		GPU.fbBlurW, GPU.fbBlurH = w, h
		GPU.rtFBBlur = GPU.RT("fbblur_" .. w .. "x" .. h, w, h, GPU.FMT_RGBA8)
	end
	return GPU.rtFBBlur
end

function GPU.FBBlurMat()
	if not GPU.matFBBlur then
		GPU.matFBBlur = GPU.Mat("fbblur", "clip_vs30", "fbblur_ps30", {
			["$basetexture"] = "_rt_FullFrameFB", ["$linearread_basetexture"] = 1,
			["$tcsize0"] = 4, ["$linearwrite"] = 1 })
	end
	return GPU.matFBBlur
end

function GPU.UpdateFBBlur(sw, sh, force)
	sw, sh = math.max(sw or ScrW(), 1), math.max(sh or ScrH(), 1)
	local rt = GPU.FBBlur(sw, sh)
	local f = FrameNumber()
	if not force and GPU.fbBlurFrame == f then return rt end
	GPU.fbBlurFrame = f
	local mat = GPU.FBBlurMat()
	GPU.SetC(mat, 0, 1 / sw, 1 / sh, 1, 0)
	render.PushRenderTarget(rt)
	render.SetMaterial(mat)
	GPU.FullQuad(rt:Width(), rt:Height())
	render.PopRenderTarget()
	return rt
end

GPU.READBACK = 128
GPU.TILE = 8
function GPU.Readback()
	if not GPU.rtReadback then GPU.rtReadback = GPU.RT("readback", GPU.READBACK, GPU.READBACK, GPU.FMT_RGBA8) end
	return GPU.rtReadback
end
function GPU.TileOrigin(index)
	local per = GPU.READBACK / GPU.TILE
	return (index % per) * GPU.TILE, math.floor(index / per) * GPU.TILE
end

-- (1.26.12) "Thick pools" (ghmpb_thick_pools, Look tab): world blood holds 1.8x the surface pinning of the Thickness setting
-- before it spreads - pools stand deeper and rounder, so the dark deep middle of the pool shader shows - and the film relief
-- of world blood is 1.5x (raised rims). Bodies are not changed
G.THICK_POOLS_PIN, G.THICK_POOLS_RELIEF = 1.8, 1.5
function G.ThickPools() return G.cv.thickpools ~= nil and G.cv.thickpools:GetBool() end
-- (Arma pools v15b) world floors pin and hold blood as the Arma solver does: a pool's edge stands at (0.5 + 2.2 pin) mm on
-- each surface (1.3 on sealed floors, 1.6 on concrete, 2 on soil, 2.7 on sand; GMod's stood at about 1.1 mm on the
-- construct tiles - pools spread thin and wide and looked flat), so the base pinning goes with that height squared (the
-- sim's front stands at the square root of its pinning); and moving blood leaves the Arma film behind (1.6 x hret)
G.ARMA_POOLS, G.ARMA_PIN_K = true, 0.2
function GPU.SimParams(mat, sf, size, dt, mask, voidFlag, ox, oy, hf, parity, water, el, soakK, fed)
	local tauInv = G.DryMult(sf) / G.DryTime()
	local thick = G.cv.thickness:GetFloat()
	local visc = G.cv.viscosity:GetFloat()
	local heat, frost = el and el.heat or 0, el and el.frost or 0
	local muM, pinM, dryM, absM, clotM = 1, 1, 1, 1, 1
	if heat > 0 or frost > 0 then
		frost = frost * math.max(1 - heat * 2, 0)
		muM = 1 + 80 * frost * frost
		pinM = 1 + 6 * frost
		dryM = (1 + 60 * heat) * (1 - 0.95 * frost)
		absM = 1 - frost
		clotM = (1 + 6 * heat) * (1 - frost)
	end
	local world = hf and hf[1] == 1
	-- (1.26.13) hf[4] is gravity along the plane's normal: negative on a floor (it presses the blood down), positive on a
	-- ceiling (the sim shader drips there). The test was "> 300" since 1.26.9d, so the floor settings below never reached floors
	-- (they went to ceilings), and GMod's floors ran with the wall pinning: the Arma front of 1.6 mm stood at 0.5. They now go
	-- to floors that step with the floor build (simfloor_ps30, S.StepAll); without it (the old DirectX 11 set) floors keep
	-- the settings they had
	local floorFlow = world and -(hf[4] or 0) > 300 and G.Surfaces ~= nil and G.Surfaces.FloorSimOK == true
	if world and G.ThickPools() then thick = math.min(thick * G.THICK_POOLS_PIN, 4.5) end   -- (1.26.12)
	-- (1.26.9d) a pool a bleeding body is still feeding (fed 1 -> 0 over 6 s after the last inflow): the fresh blood flowing in
	-- keeps the edge moving - it grips the floor less and runs a little thinner, so the pool keeps pushing out in lobes and fills
	-- the gaps while the body bleeds, and settles once the bleeding stops
	fed = math.Clamp(fed or 0, 0, 1)
	-- (1.26.13) floors run the Arma pool solver's edges (GHMPB_ARMA_FLOW in the sim shader): it has no such thinning
	if floorFlow and G.ARMA_POOLS then fed = 0 end
	if fed > 0 then muM, pinM = muM * (1 - 0.25 * fed), pinM * (1 - 0.38 * fed) end
	GPU.SetC(mat, 0, 1 / size, 1 / size, dt, mask or 0)
	local pinB, hretB = sf.pin * pinM * (floorFlow and 0.52 or 1), sf.hret
	if floorFlow and G.ARMA_POOLS then
		-- (1.26.13) c1.y is the Arma front itself, in mm: the depth a pool's edge must reach before it wets the next dry spot
		-- ((0.5 + 2.2 pin) mm: 1.3 on sealed floors, 1.6 on concrete, 2 on soil, 2.7 on sand), x the Thickness setting (1.6 = as
		-- Arma) and Thick pools; c1.z the film moving blood leaves behind (1.6 x hret)
		pinB = (0.5 + 2.2 * sf.pin) * pinM * thick / 1.6
		hretB = math.max(sf.hret, 0.02) * 1.6
	end
	GPU.SetC(mat, 1, sf.mu * visc * muM * (floorFlow and 0.58 or 1), pinB, hretB, sf.hdry)
	GPU.SetC(mat, 2, sf.lift * math.sqrt(thick), sf.liftk, tauInv * (sf.dryk or 1) * dryM, sf.kabs * absM * G.SoakMult() * (soakK or 1))
	GPU.SetC(mat, 3, sf.cap, sf.pressPin * (floorFlow and 0.55 or (world and 1.35 or 1)), 0.5, 0.5)
	local rate = G.cv.coag:GetBool() and (4.8 / G.CoagTime()) or 0
	rate = rate * clotM
	if heat > 0 and rate <= 0 then rate = 0.4 * heat end
	local w1, w2, w3 = -1e4, 0, 0
	if water then w1, w2, w3 = water[1], water[2] or 0, water[3] or 0 end
	local wash = G.cv.waterwash and G.cv.waterwash:GetFloat() or 1
	local p14 = (parity or 0) + 2 * math.floor(math.Clamp(wash, 0, 3) * 4 + 0.5)
	local h1, h2, h3, h4 = 0, 0, 0, 0
	if hf then h1, h2, h3, h4 = hf[1] or 0, hf[2] or 0, hf[3] or 0, hf[4] or 0 end
	GPU.SetRowsN(mat, "$viewprojmat", rate, G.CLOT_VISC or 30, G.CLOT_PIN or 4, math.Clamp(G.cv.crust:GetFloat(), 0, 0.95), voidFlag or 0, ox or 0, oy or 0, thick - 1,
		h1, h2, h3, h4, p14, w1, w2, w3)
end

GPU.aftPool = GPU.aftPool or {}
GPU.aftCount = GPU.aftCount or 0
function GPU.TakeAft(res, withDent)
	GPU.aftPool[res] = GPU.aftPool[res] or {}
	local a = table.remove(GPU.aftPool[res])
	if not a then
		GPU.aftCount = GPU.aftCount + 1
		if G.Budget then G.Budget.Count("aft", res) end
		a = { res = res, rt = GPU.RT("aft" .. res .. "_" .. GPU.aftCount, res, res, GPU.FMT_RGBA8) }
	end
	render.PushRenderTarget(a.rt) render.Clear(0, 0, 0, 0) render.PopRenderTarget()
	if withDent then
		if not a.dentRt then
			GPU.aftDentCount = (GPU.aftDentCount or 0) + 1
			a.dentRt = GPU.RT("aftd" .. res .. "_" .. GPU.aftDentCount, res, res, GPU.FMT_RGBA8)
		end
		GPU.ClearTo(a.dentRt, 0.5, 0.5, 0.5, 0.0)
	end
	a.used = false
	a.dentUsed = false
	return a
end

function GPU.FreeAft(a)
	if not a then return end
	GPU.aftPool[a.res] = GPU.aftPool[a.res] or {}
	table.insert(GPU.aftPool[a.res], a)
end

local scratch = {}
local function Scratch(res)
	if not scratch[res] then scratch[res] = GPU.RT("aftscratch" .. res, res, res, GPU.FMT_RGBA8) end
	return scratch[res]
end

function GPU.BakeDentInto(a, dentRt)
	if not a or not a.dentRt or not dentRt then return end
	local res = a.res
	if not GPU.matBakeDent then
		GPU.matBakeDent = GPU.Mat("bakedent", "clip_vs30", "bakedent_ps30", { ["$tcsize0"] = 4 })
	end
	if not GPU.matCopy then
		GPU.matCopy = GPU.Mat("aftcopy", "clip_vs30", "peek_ps30", { ["$tcsize0"] = 4, ["$tcsize1"] = 4 })
		GPU.SetC(GPU.matCopy, 0, 1, 1, 1, 1)
		GPU.SetC(GPU.matCopy, 1, 0, 0, 0, 0)
	end
	local old = nil
	if a.dentUsed then
		old = Scratch(res)
		GPU.matCopy:SetTexture("$basetexture", a.dentRt)
		render.PushRenderTarget(old)
		render.SetMaterial(GPU.matCopy)
		GPU.FullQuad(res, res, GPU.UVPayload)
		render.PopRenderTarget()
	end
	local m = GPU.matBakeDent
	m:SetTexture("$basetexture", dentRt)
	m:SetTexture("$texture1", old or "vgui/white")
	GPU.SetC(m, 0, old and 1 or 0, 0, 0, 0)
	render.PushRenderTarget(a.dentRt)
	render.SetMaterial(m)
	GPU.FullQuad(res, res)
	render.PopRenderTarget()
	a.dentUsed = true
end

local function uvPayload(ci, u, v) return { u, v, 0, 0 } end
GPU.UVPayload = uvPayload

function GPU.Copy(dst, src)
	if not GPU.matCopyF then
		GPU.matCopyF = GPU.Mat("copyf", "clip_vs30", "copy_ps30", { ["$tcsize0"] = 4, ["$tcsize1"] = 4 })
	end
	GPU.matCopyF:SetTexture("$basetexture", src)
	render.PushRenderTarget(dst)
	render.SetMaterial(GPU.matCopyF)
	GPU.FullQuad(dst:Width(), dst:Height(), uvPayload)
	render.PopRenderTarget()
end

function GPU.BakeInto(a, state, aux, bed, dryT, acc)
	local res = a.res
	if not GPU.matBake then
		GPU.matBake = GPU.Mat("bake", "clip_vs30", "bake_ps30", { ["$tcsize0"] = 4 })
		GPU.matCopy = GPU.Mat("aftcopy", "clip_vs30", "peek_ps30", { ["$tcsize0"] = 4, ["$tcsize1"] = 4 })
		GPU.SetC(GPU.matCopy, 0, 1, 1, 1, 1)
		GPU.SetC(GPU.matCopy, 1, 0, 0, 0, 0)
	end
	local old = nil
	if a.used then
		old = Scratch(res)
		GPU.matCopy:SetTexture("$basetexture", a.rt)
		render.PushRenderTarget(old)
		render.SetMaterial(GPU.matCopy)
		GPU.FullQuad(res, res, uvPayload)
		render.PopRenderTarget()
	end
	local m = GPU.matBake
	m:SetTexture("$basetexture", state)
	m:SetTexture("$texture1", aux)
	m:SetTexture("$texture2", old or "vgui/white")
	m:SetTexture("$texture3", bed or acc or "vgui/white")
	GPU.SetC(m, 0, old and 1 or 0, bed and 1 or 0, old and (dryT or 0) or 0, (not bed and acc) and 1 or 0)
	render.PushRenderTarget(a.rt)
	render.SetMaterial(m)
	GPU.FullQuad(res, res)
	render.PopRenderTarget()
	a.used = true
end

function GPU.LayerWord(fade, dry)
	return math.floor(math.Clamp(dry or 0, 0, 250) * 64) + math.Clamp(fade or 1, 0, 1) * 0.999
end
