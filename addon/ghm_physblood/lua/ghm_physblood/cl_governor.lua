local G = GHMPB
G.Gov = G.Gov or {}
local V = G.Gov
V.p = V.p or 0
local nextT = 0

local function BloodLoad()
	if G.HasAnyBlood and not G.HasAnyBlood() then return false end
	local P = G.Prof
	local live = (G.Entities and next(G.Entities.domains) ~= nil) and (P.cavg["bodies live"] or 0) or 0
	local steps = (G.Surfaces and next(G.Surfaces.patches) ~= nil) and (P.cavg["world patch steps"] or 0) or 0
	local drops = P.cavg["drops flying"] or 0
	local visPatches = (P.cavg["world live drawn"] or 0) + (P.cavg["world old drawn"] or 0)
	return live >= 1 or steps >= 4 or drops >= 80 or visPatches >= 4
end

function V.Update()
	if G.Battle then G.Battle.Update() end
	local now = RealTime()
	if now < nextT then return end
	nextT = now + 0.35
	if not G.cv.perfadapt:GetBool() then V.p = 0 return end
	if V.force then V.p = V.force return end
	if system.HasFocus and not system.HasFocus() and not V.ignoreFocus then return end
	local target = 1000 / math.max(G.cv.perffps:GetFloat(), 10)
	local fm = GetConVar("fps_max")
	local cap = fm and fm:GetFloat() or 0
	if cap > 0 then target = math.max(target, 1000 / cap) end
	local P = G.Prof
	local ft = P.frame.avg
	local p = V.p
	local own = P.avg["=total"] or 0
	-- (2.1.0) include world sim + body sim + dent/nrm aux texels, calibrated for 256^2 patches (0.35M texels/frame)
	-- and fix inverted ft * 0.08 threshold so severe GPU frame drops engage adaptive scaling reliably.
	local hasPatches = G.Surfaces and next(G.Surfaces.patches) ~= nil
	local hasDoms = G.Entities and next(G.Entities.domains) ~= nil
	local texM = (hasPatches and ((P.cavg["world texels stepped (M)"] or 0) + (P.cavg["world aux texels (M)"] or 0)) or 0)
		+ (hasDoms and (P.cavg["body texels stepped (M)"] or 0) or 0)
	local hasLoad = BloodLoad()
	if ft > target * 1.08 and hasLoad and (own > 1.0 or texM >= 0.25 or ft > 20) then
		p = p + math.Clamp((ft / target - 1) * 0.28, 0.04, 0.22)
	elseif ft < target * 0.85 then
		p = p - 0.05
	elseif ft <= target * 1.03 then
		-- (1.26.8) the frame meets the target: the pressure comes down. With the frame rate locked (fps_max, vsync) at the
		-- target the frame can't get 15 % faster than it, so the pressure only ever went up and stayed there: blood settled
		-- and dried three times sooner, the world simulation ran at half its rate and every detail level was cut, at a
		-- steady 60 fps (GHM: "the new version looks horrible", ghmpb_prof: pressure 0.5-1.0 at 59-60 fps)
		p = p - 0.06
	elseif not hasLoad then
		p = p - 0.04
	end
	V.p = math.Clamp(p, 0, 1)
end

-- (1.26.8) on Ultra the size of the fight cuts quality only as far as the frame is actually slow (the highest preset keeps
-- its best quality while the frame rate holds: GHM, "best quality with highest preset")
local function Bt()
	local b = G.Battle
	local lv = b and b.level or 0
	if lv > 0 and G.cv.quality and G.cv.quality:GetInt() >= 4 then lv = lv * math.min(1, (V.p or 0) * 4) end
	return lv
end
local function Pg(k) return math.max(V.p, Bt() * k) end
local function Pl(dist, seen)
	local b = Bt()
	if b <= 0 then return V.p end
	local w
	if seen and dist < 700 then w = 0 elseif seen and dist < 1600 then w = 0.55 else w = 1 end
	return math.max(V.p, b * w)
end
V.Pl = Pl
local function PosLoad(pos)
	if not pos then return V.p end
	local eye = EyePos()
	local dist = pos:Distance(eye)
	local seen = true
	if G.U.InViewPos then seen = G.U.InViewPos(pos, 24) end
	return Pl(dist, seen)
end
V.rbMs = V.rbMs or 0
-- (2.1.3) base 0.65 s scaling to 2.0 s under pressure to reduce GPU CapturePixels() stalls while keeping outflow responsive
function V.ReadbackInterval()
	return math.Clamp(0.65 + 1.35 * Pg(0.7), V.rbMs * 0.06, 2.2)
end

function V.Pressure()
	return math.max(V.p or 0, Bt() * 0.5)
end

function V.VatDropCap()
	local p = V.Pressure()
	if p >= 0.70 then return 0 end
	if p >= 0.45 then return 16 end
	if p >= 0.20 then return 72 end
	return 220
end

-- A shader switch is visible across an entire patch. Debounce pressure
-- changes and use a lower threshold to recover. Keep emergency load shedding.
local radius, pendingRadius, pendingSince
-- Retain wet shading nearby even at emergency pressure. Keep adaptive state unchanged.
function V.TwoPassDist()
	local p = V.Pressure()
	local now = RealTime()
	if not radius then radius = p >= 0.60 and 0 or (p > 0.30 and 350 or 750) end
	local target = radius
	if p >= 0.90 then
		radius, pendingRadius = 0, nil
		return math.max(224, radius)
	elseif radius == 0 then
		if p < 0.48 then target = p < 0.24 and 750 or 350 end
	elseif p >= 0.65 then target = 0
	elseif radius == 750 and p > 0.36 then target = 350
	elseif radius == 350 and p < 0.24 then target = 750 end
	if target == radius then
		pendingRadius = nil
	elseif target ~= pendingRadius then
		pendingRadius, pendingSince = target, now
	elseif now - pendingSince >= (target < radius and 0.55 or 1.5) then
		radius, pendingRadius = target, nil
	end
	return math.max(224, radius)
end

function V.BodySimHz(hz, dist, seen, d)
	local p = Pl(dist, seen)
	if p <= 0 then return hz end
	if seen and d and dist<700 and G.Wounds and G.Wounds.bodies then
        local b=G.Wounds.bodies[d.ent]
        if b and b.priorityUntil and CurTime()<b.priorityUntil then p=p*.45 end
    end
    local k = 1 - p * (dist > 700 and 0.85 or 0.72)
	if not seen then k = k * (1 - 0.6 * p) end
	return math.max(hz * k, 4)
end

function V.BodyForceHz(rate, dist, seen)
	local p = Pl(dist, seen)
	if p <= 0 then return rate end
	return math.max(rate * (1 - 0.80 * p), 0.5)
end

-- (2.1.3) full 30 Hz when FPS holds (V.p == 0), gracefully shedding down to ~8.5 Hz under heavy GPU load
function V.WorldStepMul() return 1 + 2.5 * Pg(0.6) end

function V.SettleMul(dist, seen)
	if dist then return 1 - 0.72 * Pl(dist, seen) end
	return 1 - 0.72 * Pg(0.5)
end

function V.LiveCap(cap) return math.max(math.min(cap, 3), math.floor(cap * (1 - 0.65 * Pg(0.8)) + 0.5)) end

function V.TraceMs() return 2.5 - 1.7 * V.p end

function V.BedMul() return 1 - 0.65 * Pg(0.6) end

function V.TickMul() return 1 + Pg(0.5) end

function V.EmitMul(pos) return (1 + 2.2 * PosLoad(pos)) * (G.Particles and G.Particles.Thin and G.Particles.Thin() or 1) end

-- (2.1.3) tighter drop cap under load so pure-Lua particle traces stay sub-millisecond
function V.DropCap(cap) return math.max(120, math.floor(cap * (1 - 0.70 * math.max(V.p, Bt() * 0.6)))) end

function V.Pressed() return V.p > 0.1 or Bt() > 0.2 end

function V.WoundTickMul(ent)
	if V.p <= 0 and Bt() <= 0 then return 1 end
	local U = G.U
	local dist = IsValid(ent) and ent:GetPos():Distance(EyePos()) or 5000
	local seen = IsValid(ent) and U.InView(ent, 24)
	local p = Pl(dist, seen)
	if p <= 0 then return 1 end
	if dist < 700 and seen then return 1 + 1.5 * p end
	return 1 + 3.0 * p
end

function V.Describe()
	local s = string.format("adaptive quality: %s, target %d fps, pressure %.2f (readback every %.2f s, settle x%.2f, live bodies x%.2f)",
		G.cv.perfadapt:GetBool() and "on" or "off", G.cv.perffps:GetInt(), V.p, V.ReadbackInterval(), V.SettleMul(), 1 - 0.45 * Pg(0.8))
	if G.Battle then s = s .. " | " .. G.Battle.Describe() end
	return s
end

-- (1.26.8) a player: "the performance got way worse since the new update - I used to fight loads of NPCs on ultra with
-- barely any lag, now it gets unbearably laggy even with the settings on low". 1.26.7 brought back the 1.26.2 3D fluid
-- drops and splash crowns, added the continuous streams and the spurts after every gunshot, and the Lite pools: none of
-- them followed the quality setting, the frame rate or the size of the fight. How much of those costly parts there may
-- be now: 1 = all of it (Ultra, a quiet scene), less with a lower quality setting (Low 0.3, Medium 0.6, High 0.85) and
-- less the slower the frame (adaptive quality) and the bigger the fight round the player (down to a quarter).
-- Returns the detail and the load (0 = quiet, 1 = the frame is slow or a big battle).
local QK = { 0.3, 0.6, 0.85, 1 }
V.QK = QK
function V.Detail()
	local q = G.cv.quality and G.cv.quality:GetInt() or 2
	-- (1.26.8) the fight's size counts only as far as the frame is slow (the detail was cut by up to three quarters in
	-- every fight at a steady 60 fps)
	local load = math.max(V.p or 0, Bt() * math.min(1, (V.p or 0) * 4))
	return (QK[math.Clamp(q, 1, 4)] or 0.6) * (1 - 0.75 * load), load
end
