local G = GHMPB
G.Budget = G.Budget or {}
local B = G.Budget

local MB = 1 / (1024 * 1024)
B.RESERVE = 24
B.SMALL_PER_BODY = 2
B.BODY_BYTES = 80
B.PATCH_BYTES = 96
local function PatchMB(res)
	return (res * res * B.PATCH_BYTES + 128 * 128 * 8) * MB
end
B.AFT_BYTES = 8

function B.BodySizes(q)
	q = q or G.cv.quality:GetInt()
	-- (2.1.0) match documented spec (sh_config.lua / cl_menu.lua): 512/256 on Ultra (~20 MB per 512^2 slot, ~30 MB/body)
	if q <= 1 then return 256, 128 elseif q == 2 then return 320, 160 elseif q == 3 then return 384, 192 end
	return 512, 256
end

function B.PatchRes(q)
	q = q or G.cv.quality:GetInt()
	-- (2.0.0) 256x256 on 40 u patches = 3.0 mm/texel (5.6x finer than Arma 3's 16.7 mm cells) at 1/4 the GPU & VRAM cost of 512x512
	if q <= 1 then return 128 elseif q == 2 then return 192 elseif q == 3 then return 256 end
	if G.cv.ultra512 and G.cv.ultra512:GetBool() then return 512 end
	return 256
end

function B.AftRes()
	local r = G.cv.aftres:GetInt()
	if r <= 160 then return 128 end
	return math.max(r <= 320 and 256 or 512, B.PatchRes())
end

function B.Costs(q)
	local big, small = B.BodySizes(q)
	local res = B.PatchRes(q)
	local ar = B.AftRes()
	local bodyTex = big * big + B.SMALL_PER_BODY * small * small
	return {
		ents = bodyTex * B.BODY_BYTES * MB,
		patches = PatchMB(res),
		aft = ar * ar * B.AFT_BYTES * MB,
		aftb = bodyTex * B.AFT_BYTES * MB,
	}
end

local MIN = { ents = 2, patches = 8, aft = 16, aftb = 4 }
local ORDER = { "ents", "patches", "aft", "aftb" }

local function Requested()
	local aftOn = G.cv.aftermath:GetBool()
	return {
		ents = G.cv.maxents:GetInt(),
		patches = G.cv.maxpatches:GetInt(),
		aft = aftOn and G.cv.aftmax:GetInt() or 0,
		aftb = aftOn and G.cv.aftbodies:GetInt() or 0,
	}
end

local cache, cacheT = nil, 0
local cachedVars = {}
function B.Caps()
	local now = RealTime()
	local v = G.cv
	local a,b,c = v.vram:GetInt(),v.quality:GetInt(),v.aftres:GetInt()
	local d,e,f,h = v.maxents:GetInt(),v.maxpatches:GetInt(),v.aftmax:GetInt(),v.aftbodies:GetInt()
	local k,u = v.aftermath:GetBool(),v.ultra512 and v.ultra512:GetBool()
	local t=cachedVars
	if cache and now-cacheT<1 and t[1]==a and t[2]==b and t[3]==c and t[4]==d and t[5]==e
		and t[6]==f and t[7]==h and t[8]==k and t[9]==u then return cache end
	t[1],t[2],t[3],t[4],t[5],t[6],t[7],t[8],t[9]=a,b,c,d,e,f,h,k,u
	local req = Requested()
	local cost = B.Costs()
	local extra = math.max(0, req.patches - 128)
	req.patches = req.patches - extra
	local need = B.RESERVE
	for _, k in ipairs(ORDER) do need = need + req[k] * cost[k] end
	local budget = math.max(G.cv.vram:GetInt(), 128)
	local caps = { needMB = need, budgetMB = budget, scale = 1 }
	if need <= budget then
		for _, k in ipairs(ORDER) do caps[k] = req[k] end
	else
		local s = (budget - B.RESERVE) / math.max(need - B.RESERVE, 1)
		caps.scale = s
		local used = B.RESERVE
		for _, k in ipairs(ORDER) do
			caps[k] = req[k] > 0 and math.max(math.min(MIN[k], req[k]), math.floor(req[k] * s)) or 0
			used = used + caps[k] * cost[k]
		end
		if used > budget and caps.aft > MIN.aft then
			local before = caps.aft
			caps.aft = math.max(MIN.aft, before - math.ceil((used - budget) / cost.aft))
			used = used - (before - caps.aft) * cost.aft
		end
		if used > budget then
			for _, k in ipairs({ "patches", "aftb", "ents" }) do
				local floorN = k == "patches" and 4 or MIN[k]
				local cut = math.min(math.max(0, caps[k] - floorN), math.ceil((used - budget) / cost[k]))
				caps[k] = caps[k] - cut
				used = used - cut * cost[k]
				if used <= budget then break end
			end
		end
	end
	if extra > 0 then
		local room = math.max(0, math.floor((budget - need) / cost.patches))
		caps.patches = caps.patches + math.min(extra, room)
		caps.needMB = need + extra * cost.patches
		caps.scale = math.min(caps.scale, caps.patches / (req.patches + extra))
	end
	local res = B.PatchRes()
	local made = B.made.patch[res] or 0
	local unmade = caps.aft * cost.aft + caps.aftb * cost.aftb
	for size, n in pairs(B.made.aft) do
		unmade = unmade - n * size * size * B.AFT_BYTES * MB
	end
	local freeMB = budget - B.Allocated() - math.max(0, unmade)
	local available = math.floor(math.max(0, freeMB) / cost.patches)
	if caps.patches > math.max(4, made + available) then
		caps.patches = math.max(4, made + available)
		caps.scale = math.min(caps.scale, caps.patches / (req.patches + extra))
	end
	cache, cacheT = caps, now
	return caps
end

B.made = B.made or { body = {}, patch = {}, aft = {} }

local function made(kind, size) return B.made[kind][size] or 0 end
function B.Count(kind, size)
	B.made[kind][size] = made(kind, size) + 1
	if kind == "body" then cache = nil end
end

function B.MayCreateBody(size)
	local caps = B.Caps()
	local big = B.BodySizes()
	local limit = (caps.ents + 2) * (size == big and 2 or 3)
	return made("body", size) < limit
end

-- (1.26.8) new render-target slots (a patch's or a body's: 8 to 10 render targets and their materials, several ms each)
-- a frame: as many as fit into 3 ms, at least one. A magazine dump over a fresh wall made up to 32 in one frame
-- (ghmpb_prof with the shaders: a frame of 43 ms in the world impacts, 51 ms in the wounds)
B.CREATE_MS = 6
local crF, crN, crMs = -1, 0, 0
local batchFrame,spent=-1,0
function B.ModelSlice(want)
    if batchFrame~=FrameNumber() then batchFrame,spent=FrameNumber(),0 end
    return math.min(want,math.max(.00028,.0035-spent))
end
function B.ModelSpent(sec)
    if batchFrame~=FrameNumber() then batchFrame,spent=FrameNumber(),0 end
    spent=spent+sec
end
function B.MayCreateNow()
	local f = FrameNumber()
	if f ~= crF then crF, crN, crMs = f, 0, 0 end
	if crN==0 then return true end
	local model = GHMFL and GHMFL.Model
	local busy = (model and model.job) or RealFrameTime()>.025
	return crMs < (busy and math.min(B.CREATE_MS,2.0) or B.CREATE_MS)
end
function B.NoteCreated(ms)
	local f = FrameNumber()
	if f ~= crF then crF, crN, crMs = f, 0, 0 end
	B.ModelSpent(ms*.001)
    crN, crMs = crN + 1, crMs + ms
	B.createdStats = B.createdStats or { n = 0, ms = 0, deferred = 0 }
	B.createdStats.n, B.createdStats.ms = B.createdStats.n + 1, B.createdStats.ms + ms
end
function B.NoteDeferred()
	B.createdStats = B.createdStats or { n = 0, ms = 0, deferred = 0 }
	B.createdStats.deferred = B.createdStats.deferred + 1
end

function B.MayCreatePatch(res)
	local caps = B.Caps()
	local n = made("patch", res)
	return n < caps.patches and (n < 4 or B.Allocated() + PatchMB(res) <= caps.budgetMB)
end

function B.Allocated()
	local total = B.RESERVE
	for size, n in pairs(B.made.body) do total = total + n * size * size * B.BODY_BYTES * MB end
	for res, n in pairs(B.made.patch) do total = total + n * PatchMB(res) end
	for res, n in pairs(B.made.aft) do total = total + n * res * res * B.AFT_BYTES * MB end
	return total
end
