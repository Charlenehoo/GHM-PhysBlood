local G = GHMPB
local ZC = G.ZC

G.cv_sv_priority = CreateConVar("ghmpb_sv_hook_priority", "1", { FCVAR_ARCHIVE },
	"GHM PhysBlood: run the blood's damage hooks before other addons' (so an addon that answers damage events cannot hide hits from it)", 0, 1)

local PR = {}
G.Priority = PR
PR.mode = nil
PR.events = { EntityTakeDamage = "ghmpb_hit", PostEntityTakeDamage = "ghmpb_hit" }
PR.fn = G.HitHookFns or {}
PR.wrapped = PR.wrapped or setmetatable({}, { __mode = "k" })
local wrapped = PR.wrapped

local last = {}
local lastSeen = {}
local function RunOnceFor(event, hookKey, ent, dmg, ...)
	local f = PR.fn[event]
	if not f then return end
	if dmg ~= nil and isfunction(dmg.GetDamageType) then
		local dt = dmg:GetDamageType()
		local p = dmg:GetDamagePosition()
		local fv = dmg:GetDamageForce()
		local att = dmg:GetAttacker()
		local tick = engine.TickCount()
		local amt = dmg:GetDamage()
		local px, py, pz = p and p.x or 0, p and p.y or 0, p and p.z or 0
		local fx, fy, fz = fv and fv.x or 0, fv and fv.y or 0, fv and fv.z or 0
		local prev = last[event]
		local same = prev ~= nil
			and prev[1] == ent and prev[2] == dmg and prev[3] == dt
			and prev[4] == px and prev[5] == py and prev[6] == pz
			and prev[7] == fx and prev[8] == fy and prev[9] == fz
			and prev[10] == att and prev[11] == tick
			and (hookKey ~= nil or prev[12] == amt)
		if same then
			if hookKey == nil then return end
			local seen = lastSeen[event]
			if seen and not seen[hookKey] then
				seen[hookKey] = true
				return
			end
		end
		if not prev then
			prev = {}
			last[event] = prev
		end
		prev[1], prev[2], prev[3] = ent, dmg, dt
		prev[4], prev[5], prev[6] = px, py, pz
		prev[7], prev[8], prev[9] = fx, fy, fz
		prev[10], prev[11], prev[12] = att, tick, amt
		if hookKey ~= nil then
			local seen = lastSeen[event]
			if not seen then seen = {} lastSeen[event] = seen else table.Empty(seen) end
			seen[hookKey] = true
		else
			lastSeen[event] = nil
		end
	end
	local ok, err = pcall(f, ent, dmg, ...)
	if not ok then ErrorNoHalt("[GHMPB] " .. event .. ": " .. tostring(err) .. "\n") end
end
local function RunOnce(event, ent, dmg, ...)
	return RunOnceFor(event, nil, ent, dmg, ...)
end
PR.RunOnce = RunOnce
local ours = {}
local function Ours(event)
	ours[event] = ours[event] or function(...) RunOnceFor(event, PR.events[event] or "ghmpb_hit", ...) end
	return ours[event]
end

local function Unwrap()
	for event in pairs(PR.events) do
		local t = hook.GetTable()[event]
		if t then for k, f in pairs(t) do if wrapped[f] then t[k] = wrapped[f] end end end
	end
end

local function Plain()
	Unwrap()
	for event, id in pairs(PR.events) do
		local f = PR.fn[event]
		if f then hook.Remove(event, id) hook.Add(event, id, f) end
	end
	PR.mode = nil
end

local function Wrap()
	for event, id in pairs(PR.events) do
		if PR.fn[event] then
			local t = hook.GetTable()[event]
			if not t or t[id] ~= Ours(event) then hook.Add(event, id, Ours(event)) t = hook.GetTable()[event] end
			for k, f in pairs(t) do
				if k ~= id and isfunction(f) and not wrapped[f] then
					local own, byName, hk = f, isstring(k), k
					local w = function(...)
						if byName then RunOnceFor(event, hk, ...) else RunOnceFor(event, hk, select(2, ...)) end
						return own(...)
					end
					wrapped[w] = own
					t[k] = w
				end
			end
		end
	end
	PR.mode = "wrap"
end
PR.Wrap, PR.Unwrap = Wrap, Unwrap

function PR.Apply()
	if not G.cv_sv_priority:GetBool() then
		if PR.mode then Plain() end
		return
	end
	if isnumber(HOOK_MONITOR_HIGH) and ULib then
		if PR.mode ~= "ulib" then
			Unwrap()
			for event, id in pairs(PR.events) do
				local f = PR.fn[event]
				if f then hook.Remove(event, id) hook.Add(event, id, f, HOOK_MONITOR_HIGH) end
			end
			PR.mode = "ulib"
		end
		return
	end
	if PR.mode == "ulib" then Plain() end
	Wrap()
end

hook.Add("InitPostEntity", "ghmpb_priority", function() timer.Simple(0, PR.Apply) end)
timer.Create("ghmpb_priority", 1, 0, function()
	local ok, err = pcall(PR.Apply)
	if not ok then ErrorNoHalt("[GHMPB] hook priority: " .. tostring(err) .. "\n") end
end)
cvars.AddChangeCallback("ghmpb_sv_hook_priority", function() PR.Apply() end, "ghmpb")

hook.Add("Ragdoll_Create", "ghmpb_zcity", function(ply, rag)
	if not IsValid(ply) or not IsValid(rag) or not ply:IsPlayer() then return end
	if ply:GetNW2Int("ghmpb_blood", -2) == -2 and G.Setup then G.Setup(ply) end
	local bc = ply:GetNW2Int("ghmpb_blood", -2)
	if bc ~= -2 then rag:SetNW2Int("ghmpb_blood", bc) end
	rag.ghmpbHandled = true
	if G.TrackRag then G.TrackRag(rag) end
	if G.Hist then G.Hist.OnCorpse(ply, rag) end
end)

function ZC.TookHit(ent)
	if not ZC.Active() or not IsValid(ent) then return nil end
	if ent:IsPlayer() and (IsValid(ent.FakeRagdoll) or IsValid(ent:GetNWEntity("FakeRagdoll"))) then return "redirected" end
	if ent.ghmpbZCHitT == CurTime() then return true end
	local org = ent.organism
	if istable(org) and org.lasthit == CurTime() and not org.godmode then return true end
	return nil
end

hook.Add("HomigradDamage", "ghmpb_zcity", function(ply, dmgInfo, hitgroup, ent, harm, hitBoxs, inputHole)
	if not ZC.Active() then return end
	local now = CurTime()
	if IsValid(ent) then ent.ghmpbZCHitT = now end
	if IsValid(ply) then ply.ghmpbZCHitT = now end
	local pos = istable(inputHole) and isvector(inputHole[1]) and not inputHole[1]:IsZero() and Vector(inputHole[1]) or nil
	if pos then
		local f = dmgInfo and dmgInfo:GetDamageForce()
		local dir = (f and f:LengthSqr() > 1) and f:GetNormalized() or nil
		local shot = { pos = pos, dir = dir, hg = hitgroup or 0, t = now }
		if IsValid(ent) then ent.ghmpbLastShot = shot end
		if IsValid(ply) then ply.ghmpbLastShot = shot end
	end
end)

local saved = {}
local function TakeOver()
	local active = ZC.Active()
	local t = hook.GetTable().PostEntityTakeDamage
	if active then
		if t and t.ResponsiveHits_PostEntityTakeDamage then
			saved.responsive = t.ResponsiveHits_PostEntityTakeDamage
			hook.Remove("PostEntityTakeDamage", "ResponsiveHits_PostEntityTakeDamage")
		end
	elseif saved.responsive then
		if not (t and t.ResponsiveHits_PostEntityTakeDamage) then hook.Add("PostEntityTakeDamage", "ResponsiveHits_PostEntityTakeDamage", saved.responsive) end
		saved.responsive = nil
	end
end
timer.Create("ghmpb_zcity_sv", 2, 0, function()
	local ok, err = pcall(TakeOver)
	if not ok then ErrorNoHalt("[GHMPB] Z-City: " .. tostring(err) .. "\n") end
end)
hook.Add("HomigradRun", "ghmpb_zcity", function()
	timer.Simple(0, function()
		pcall(PR.Apply)
		pcall(TakeOver)
	end)
end)
