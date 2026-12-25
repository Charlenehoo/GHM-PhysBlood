--[[----------------------------------------------------------------------------
	GHM PhysBlood <-> First Person Body (2-dev-first-person_body) compatibility.

	First Person Body creates:
	  - FirstPersonBody:GetBody(): a clientside prop whose non-hand bones copy the
	    player's bones by index, so it overlaps the player exactly. Its arm/hand
	    bones are hidden (NaN bone scale) in normal first person and become
	    visible while the player is in a vehicle.
	  - FirstPersonBody:GetHands(): a clientside prop that copies the pose of
	    player:GetHands() (the engine gmod_hands entity) while not in a vehicle.
	    Its model and skeleton differ from the player model.

	Blood targets the currently visible arm representation:
	  - IsHandBone(player, bone) == true -> fpbHands, with the hit point and ray
	    direction carried by the hit bone's local frame (same bone name on both
	    skeletons)
	  - otherwise -> Body, at the original pos/dir (no positional remap)

	The hand boundary is owned by FirstPersonBody:IsHandBone(player, bone), so the
	blood addon does not duplicate FPB's hand-bone list.

	PhysBlood emits four delegation points:
	  - ghmpb_hit_entity(hit): returns (ent, pos, dir); the tuple is all-or-nothing
	  - ghmpb_death_entity(death): returns an override entity
	  - ghmpb_rag_entity(ctx): notification before the ragdoll handover
	  - ghmpb_history_body(ctx): returns the entity used for catch-up blood

	On fatal hits and death, blood keyed on the clientside props is moved back to
	the player before the normal player -> ragdoll handover. fpbHands uses a
	different model, so its E-domain textures cannot be transferred to the player
	model; its wound/emitter data is remapped by bone name and merged by PhysBlood,
	which keeps the bleeding on the ragdoll at the corresponding bones.

	When the visible arm representation changes, FirstPersonBody emits
	FirstPersonBody.HandBoneVisibilityChanged. This listener moves hand-bone
	wounds/emitters and bullet holes (bone remapped by name) from change.source
	to change.target. E-domain surface blood cannot cross between the two models:
	the old FpbHands domain is dropped, while the Body domain stays on Body.
----------------------------------------------------------------------------]] --

if SERVER then return end

local function seedType(target, player)
	local G = GHMPB
	if not (G and G.BloodTypeOf and IsValid(target) and IsValid(player)) then return false end
	local btype = G.BloodTypeOf(player)
	if btype == nil then return false end
	target.ghmpbType = btype
	return true
end

local function rawBody()
	local fpb = FirstPersonBody
	if not (fpb and fpb.GetBody) then return nil end
	local body = fpb:GetBody()
	return IsValid(body) and body or nil
end

local function rawHands()
	local fpb = FirstPersonBody
	if not (fpb and fpb.GetHands) then return nil end
	local hands = fpb:GetHands()
	return IsValid(hands) and hands or nil
end

local function canMap(ent)
	if not IsValid(ent) or ent ~= LocalPlayer() or not ent:Alive() then return false end
	if ent:ShouldDrawLocalPlayer() then return false end
	local fpb = FirstPersonBody
	if not (fpb ~= nil and fpb.Config ~= nil and fpb.Config.Enabled == true) then return false end
	if fpb.IsFirstPersonActive and not fpb:IsFirstPersonActive(ent) then return false end
	return true
end

local function bodyOf(ent)
	if not canMap(ent) then return nil end
	return rawBody()
end

-- Resolve the player-side hit bone and surface exactly like W.OnHit does, so the
-- hand boundary is applied to the same bone the blood effects would use.
---@param player Player
---@param hit GHMPHitContext
---@return integer? bone
---@return Vector? surf
local function playerHit(player, hit)
	local G = GHMPB
	local U = G and G.U
	if not (U and U.EntitySurface) then return nil end
	if U.EnsureBones then U.EnsureBones(player) end
	local surf, nrm, hitBone = U.EntitySurface(player, hit.pos, hit.dir)
	if not surf then return nil end
	local shot = bit.band(hit.dmgtype or 0, bit.bor(DMG_BULLET, DMG_BUCKSHOT, DMG_SNIPER, DMG_AIRBOAT)) ~= 0
	local bone = hitBone
	if not bone and U.NearestBone then bone = U.NearestBone(player, surf, shot and hit.hg or nil) end
	if not bone then return nil end
	if U.SnapToMesh then surf, nrm, bone = U.SnapToMesh(player, surf, nrm, bone, true) end
	if not surf or not bone then return nil end
	return bone, surf
end

-- Carry the hit to fpbHands through the hit bone's local frame: the same local
-- position and direction on the same-named fpbHands bone are the two hits'
-- conjugation. Returns nil when this is not a mappable hand hit, so the caller
-- can fall back to Body.
---@param player Player
---@param hit GHMPHitContext
---@param bone integer
---@param surf Vector
---@return Entity? handEnt
---@return Vector? pos
---@return Vector? dir
local function mapHandHit(player, hit, bone, surf)
	local fpb = FirstPersonBody
	if not (fpb and fpb.GetHands and fpb.IsHandBone) then return nil end
	if not fpb:IsHandBone(player, bone) then return nil end
	local name = player.GetBoneName and player:GetBoneName(bone)
	if not name then return nil end
	local fpbHands = rawHands()
	if not fpbHands then return nil end
	local handBone = fpbHands.LookupBone and fpbHands:LookupBone(name)
	if not handBone then return nil end
	local G = GHMPB
	local U = G and G.U
	if not (U and U.BoneToLocal and U.BoneToWorld) then return nil end
	if U.EnsureBones then U.EnsureBones(fpbHands) end
	local lp, ld = U.BoneToLocal(player, bone, surf, hit.dir)
	if not lp or not ld then return nil end
	local wpos, wdir = U.BoneToWorld(fpbHands, handBone, lp, ld)
	if not wpos or not wdir then return nil end
	if not seedType(fpbHands, player) then return nil end
	return fpbHands, wpos, wdir
end

local function mapBoneByName(source, target, bone)
	if type(bone) ~= "number" then return nil end
	local name = source.GetBoneName and source:GetBoneName(bone)
	if not name or name == "__INVALIDBONE__" then return nil end
	return target.LookupBone and target:LookupBone(name) or nil
end

local function remapHandBody(player, handEnt)
	local G = GHMPB
	local W = G and G.Wounds
	local b = W and W.bodies and W.bodies[handEnt]
	if not b then return end
	for i = #b.wounds, 1, -1 do
		local wound = b.wounds[i]
		local mapped = mapBoneByName(handEnt, player, wound.bone)
		if mapped then
			wound.bone = mapped
		else
			table.remove(b.wounds, i)
		end
	end
	for i = #b.emitters, 1, -1 do
		local emitter = b.emitters[i]
		if emitter.bone ~= nil then
			local mapped = mapBoneByName(handEnt, player, emitter.bone)
			if mapped then
				emitter.bone = mapped
			else
				table.remove(b.emitters, i)
			end
		end
	end
end

local function isActiveHandBone(player, bone)
	local fpb = FirstPersonBody
	if not (fpb and fpb.IsHandBone and type(bone) == "number") then return false end
	return fpb:IsHandBone(player, bone) == true
end

local function moveBodyBlood(source, target, player, onlyActiveHandBones)
	local G = GHMPB
	local W = G and G.Wounds
	if not (W and W.Body and W.bodies and IsValid(source) and IsValid(target) and source ~= target) then return end
	local sourceBody = W.bodies[source]
	if not sourceBody then return end
	local movedWounds, movedEmitters = {}, {}
	for _, wound in ipairs(sourceBody.wounds) do
		if not onlyActiveHandBones or isActiveHandBone(player, wound.bone) then
			local mapped = mapBoneByName(source, target, wound.bone)
			if mapped then movedWounds[#movedWounds + 1] = { wound = wound, bone = mapped } end
		end
	end
	for _, emitter in ipairs(sourceBody.emitters) do
		if emitter.bone ~= nil and (not onlyActiveHandBones or isActiveHandBone(player, emitter.bone)) then
			local mapped = mapBoneByName(source, target, emitter.bone)
			if mapped then movedEmitters[#movedEmitters + 1] = { emitter = emitter, bone = mapped } end
		end
	end
	if #movedWounds == 0 and #movedEmitters == 0 then return end
	if target.ghmpbType == nil then seedType(target, player) end
	local targetBody = W.Body(target)
	if not targetBody then return end
	local woundMap = {}
	for _, rec in ipairs(movedWounds) do woundMap[rec.wound] = rec.bone end
	for i = #sourceBody.wounds, 1, -1 do
		local wound = sourceBody.wounds[i]
		local mapped = woundMap[wound]
		if mapped then
			wound.bone = mapped
			targetBody.wounds[#targetBody.wounds + 1] = wound
			table.remove(sourceBody.wounds, i)
		end
	end
	local emitterMap = {}
	for _, rec in ipairs(movedEmitters) do emitterMap[rec.emitter] = rec.bone end
	for i = #sourceBody.emitters, 1, -1 do
		local emitter = sourceBody.emitters[i]
		local mapped = emitterMap[emitter]
		if mapped then
			emitter.bone = mapped
			targetBody.emitters[#targetBody.emitters + 1] = emitter
			table.remove(sourceBody.emitters, i)
		end
	end
	while #targetBody.wounds > 12 do table.remove(targetBody.wounds, 1) end
	while #targetBody.emitters > 8 do table.remove(targetBody.emitters, 1) end
end

local function moveHandHoles(source, target, player, onlyActiveHandBones)
	local G = GHMPB
	local H = G and G.Holes
	if not (H and H.bodies and IsValid(source) and IsValid(target) and source ~= target) then return end
	local sourceBody = H.bodies[source]
	if not sourceBody then return end
	local moved = {}
	for _, hole in ipairs(sourceBody.holes) do
		if hole.bone and (not onlyActiveHandBones or isActiveHandBone(player, hole.bone)) then
			local name = hole.bname or (source.GetBoneName and source:GetBoneName(hole.bone))
			if name and name ~= "__INVALIDBONE__" then
				local mapped = target.LookupBone and target:LookupBone(name)
				if mapped then moved[#moved + 1] = { hole = hole, bone = mapped } end
			end
		end
	end
	if #moved == 0 then return end
	local targetBody = H.bodies[target]
	if not targetBody then
		targetBody = { holes = {}, model = target:GetModel(), t = CurTime() }
		H.bodies[target] = targetBody
	end
	local holeMap = {}
	for _, rec in ipairs(moved) do holeMap[rec.hole] = rec.bone end
	for i = #sourceBody.holes, 1, -1 do
		local hole = sourceBody.holes[i]
		local mapped = holeMap[hole]
		if mapped then
			hole.bone = mapped
			targetBody.holes[#targetBody.holes + 1] = hole
			table.remove(sourceBody.holes, i)
		end
	end
	local cap = H.PER_BODY or 20
	while #targetBody.holes > cap do table.remove(targetBody.holes, 1) end
	targetBody.t = CurTime()
	sourceBody.t = CurTime()
	if #sourceBody.holes == 0 then H.bodies[source] = nil end
end

local function clearHandsSource(source)
	local G = GHMPB
	if not (G and IsValid(source)) then return end
	if G.Wounds and G.Wounds.bodies then G.Wounds.bodies[source] = nil end
	if G.Holes and G.Holes.bodies then G.Holes.bodies[source] = nil end
	if G.Lite and G.Lite.bodies then G.Lite.bodies[source] = nil end
	local E = G.Entities
	if E and E.domains and E.domains[source] and E.Remove then E.Remove(source) end
end

local function migrateFpbBlood(player)
	local G = GHMPB
	if not (IsValid(player) and G and G.Render and G.Render.Transfer) then return end
	local hands = rawHands()
	if hands and hands ~= player then
		local hasWounds = G.Wounds and G.Wounds.bodies[hands]
		local hasDomain = G.Entities and G.Entities.domains[hands]
		if hasWounds or hasDomain then
			if hasWounds then remapHandBody(player, hands) end
			G.Render.Transfer(hands, player, true)
		end
		-- fpbHands uses the arms model, so E.Transfer cannot move its domain to
		-- the player/ragdoll. Drop the leftover surface blood instead of leaving
		-- it on the hands prop after death/respawn.
		if G.Entities and G.Entities.domains[hands] and G.Entities.Remove then G.Entities.Remove(hands) end
	end
	local body = rawBody()
	if body and body ~= player and ((G.Wounds and G.Wounds.bodies[body]) or (G.Entities and G.Entities.domains[body])) then
		G.Render.Transfer(body, player, true)
	end
end

---@param hit GHMPHitContext
---@return Entity? ent
---@return Vector? pos
---@return Vector? dir
local function onGMBHHitEntity(hit)
	local ent = hit.ent
	if not IsValid(ent) or ent ~= LocalPlayer() then return nil end
	if hit.fatal then
		migrateFpbBlood(ent)
		return nil
	end
	if not canMap(ent) then return nil end
	local bone, surf = playerHit(ent, hit)
	if bone and surf then
		local handEnt, handPos, handDir = mapHandHit(ent, hit, bone, surf)
		if handEnt then return handEnt, handPos, handDir end
	end
	local body = bodyOf(ent)
	if not IsValid(body) then return nil end
	if not seedType(body, ent) then return nil end
	return body, hit.pos, hit.dir
end

hook.Add("ghmpb_hit_entity", "ghmpb_fpb", onGMBHHitEntity)

---@param ctx GHMPDeathContext
---@return Entity? ent
local function onGMBHDeathEntity(ctx)
	local ent = ctx.ent
	if IsValid(ent) and ent == LocalPlayer() then migrateFpbBlood(ent) end
	return nil
end

hook.Add("ghmpb_death_entity", "ghmpb_fpb", onGMBHDeathEntity)

---@param ctx GHMPRagContext
local function onGMBHRagEntity(ctx)
	local ent = ctx.ent
	if IsValid(ent) and ent == LocalPlayer() then migrateFpbBlood(ent) end
end

hook.Add("ghmpb_rag_entity", "ghmpb_fpb", onGMBHRagEntity)

---@param ctx GHMPHistoryContext
---@return Entity? body
local function onGMBHHistoryBody(ctx)
	-- sv_history.lua excludes the recipient's own player entity from history
	-- bodies (ent ~= pl), so this LocalPlayer path is normally not exercised.
	local body = bodyOf(ctx.ent)
	if not IsValid(body) then return nil end
	if not seedType(body, ctx.ent) then return nil end
	return body
end

hook.Add("ghmpb_history_body", "ghmpb_fpb", onGMBHHistoryBody)

---@param player Player
---@param change FpbHandBoneVisibilityChange
local function onFPBHandBoneVisibilityChanged(player, change)
	if not IsValid(player) or player ~= LocalPlayer() or not change then return end
	local source, target = change.source, change.target
	if not IsValid(source) or not IsValid(target) or source == target then return end
	-- Leaving a vehicle: target is the new FpbHands, so only hand-bone entries
	-- in the Body are moved. Entering a vehicle: source is the old FpbHands and
	-- everything on it belongs to the hand representation.
	local targetIsHands = change.hands ~= nil and target == change.hands
	moveBodyBlood(source, target, player, targetIsHands)
	moveHandHoles(source, target, player, targetIsHands)
	-- The old FpbHands is about to be cleared by FPB; drop leftovers and its
	-- untransferable E domain now.
	if change.previousHands ~= nil and source == change.previousHands then clearHandsSource(source) end
end

hook.Add("FirstPersonBody.HandBoneVisibilityChanged", "ghmpb_fpb", onFPBHandBoneVisibilityChanged)
