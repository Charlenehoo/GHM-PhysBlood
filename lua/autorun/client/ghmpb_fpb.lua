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

	Blood targets the currently visible representation:
	  - IsHandBoneMappable(player, bone) == true -> fpbHands, with the hit point
	    and ray direction carried by the hit bone's local frame
	  - IsBodyBoneHidden(player, bone) == true -> Player (the Body bone is
	    shrunk; this includes head and BodyExclusive arm bones)
	  - otherwise -> Body, at the original pos/dir (no positional remap)

	The mappable hand-bone set is owned by FPB. Only Mappable bones are switched
	between Body and FpbHands by name; IsHandBoneMappable / MappableStatic are
	the remap promise. Other shrunk Body bones are handled through
	IsBodyBoneHidden instead of a hand-region name list.

	PhysBlood emits five delegation points:
	  - ghmpb_hit_entity(hit): returns (ent, pos, dir); the tuple is all-or-nothing
	  - ghmpb_death_entity(death): returns an override entity
	  - ghmpb_rag_entity(ctx): notification before the ragdoll handover
	  - ghmpb_history_body(ctx): returns the entity used for catch-up blood
	  - ghmpb_impact(ent, pos, normal, vel, radiusU, volume, kind, spin, stretch,
	    residue, bone, extra): an E.Impact call on a clientside prop or the local
	    player, exposed so the FPB compat can replay its surface blood later

	On fatal hits and death, blood keyed on the clientside props is moved back to
	the player before the normal player -> ragdoll handover. fpbHands uses a
	different model, so its E-domain textures cannot be transferred. Its wound,
	emitter and hole records are remapped by bone name, and its surface blood is
	regenerated on the player by replaying recorded E.Impact calls for Mappable
	bones only.

	When the visible arm representation changes, FirstPersonBody emits
	FirstPersonBody.HandBoneVisibilityChanged. This listener moves hand-bone
	wounds/emitters and bullet holes (bone remapped by name) from change.source
	to change.target, then replays the recorded hand E.Impact calls that are not
	already on the target. E-domain textures themselves cannot cross models: the
	old FpbHands domain is dropped, while the Body domain stays on Body. The same
	event also moves non-mappable Body-hidden bones between Body and Player when
	Hands availability changes their visibility, replaying their "hidden" E
	records on the newly visible side.

	FirstPersonBody.FirstPersonActiveChanged migrates blood between the player and
	the props covered by death, third person, observer mode or fpb_disabled.
	Deactivation moves old Body/Hands data to the player before FPB clears them;
	activation moves player blood to the new Body/Hands except non-mappable Body
	hidden bones (head subtree, BodyExclusive and future hide rules), which stay
	on Player. Their E.Impact calls are recorded separately as "hidden" and
	replayed on Player, since the Body -> Player domain transfer replaces
	Player's whole E domain. E.Impact records are kept for the player's current
	life and cleared on death; surface blood created before recording, or
	through paths other than E.Impact, is not recoverable.
----------------------------------------------------------------------------]] --

if SERVER then return end

local MAX_IMPACT_RECORDS = 256

local impactRecords = {}
local replayingImpact = false
local diagHits = false

local function isFiniteNumber(n)
	return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function isFiniteVector(v)
	if not v then return false end
	return isFiniteNumber(v.x) and isFiniteNumber(v.y) and isFiniteNumber(v.z)
end

local function isHandMappableStatic(ent, bone)
	local fpb = FirstPersonBody
	if (type(bone) ~= "number" and type(bone) ~= "string") or not (fpb and fpb.IsHandBoneMappableStatic) then return false end
	return fpb:IsHandBoneMappableStatic(ent, bone) == true
end

local function isBodyBoneHidden(ent, bone)
	local fpb = FirstPersonBody
	if (type(bone) ~= "number" and type(bone) ~= "string") or not (fpb and fpb.IsBodyBoneHidden) then return false end
	return fpb:IsBodyBoneHidden(ent, bone) == true
end

local function isBodyBoneHiddenStatic(ent, bone)
	local fpb = FirstPersonBody
	if (type(bone) ~= "number" and type(bone) ~= "string") or not (fpb and fpb.IsBodyBoneHiddenStatic) then return false end
	return fpb:IsBodyBoneHiddenStatic(ent, bone) == true
end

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

local function clearImpactRecords()
	for i = #impactRecords, 1, -1 do impactRecords[i] = nil end
end

local function copyExtra(extra)
	if not extra then return nil end
	local copy = {}
	for k, v in pairs(extra) do copy[k] = v end
	return copy
end

---@param target Entity
---@param player Player
---@param scope string
---@param boneAllowed (fun(bone: string): boolean)?
local function replayImpacts(target, player, scope, boneAllowed)
	local G = GHMPB
	local U = G and G.U
	local E = G and G.Entities
	if not (IsValid(target) and IsValid(player) and U and U.EnsureBones and U.BoneToWorld and E and E.Impact) then return end
	if #impactRecords == 0 then return end
	if target ~= player then seedType(target, player) end
	U.EnsureBones(target)
	replayingImpact = true
	local ok, err = pcall(function()
		for _, rec in ipairs(impactRecords) do
			if (rec.scope or "hand") == scope and not rec.applied[target] and (not boneAllowed or boneAllowed(rec.bone)) then
				local bone = target.LookupBone and target:LookupBone(rec.bone)
				if bone and isFiniteVector(rec.lp) then
					local wpos, wnrm = U.BoneToWorld(target, bone, rec.lp, rec.ln)
					if isFiniteVector(wpos) then
						if wnrm and not isFiniteVector(wnrm) then wnrm = nil end
						if E.Impact(target, wpos, wnrm, rec.vel, rec.radius, rec.volume, rec.kind, rec.spin, rec.stretch,
								rec.residue, bone, rec.extra) then
							rec.applied[target] = true
						end
					end
				end
			end
		end
	end)
	replayingImpact = false
	if not ok then ErrorNoHalt("GHM PhysBlood FPB " .. scope .. " impact replay: " .. tostring(err) .. "\n") end
end

local function replayHandImpacts(target, player)
	replayImpacts(target, player, "hand")
end

local function replayHiddenImpacts(player)
	replayImpacts(player, player, "hidden")
end

local function onGMBPImpact(ent, pos, normal, vel, radiusU, volume, kind, spin, stretch, residue, bone, extra)
	if replayingImpact then return end
	local G = GHMPB
	local U = G and G.U
	local fpb = FirstPersonBody
	local player = LocalPlayer()
	if not (U and U.BoneToLocal and fpb and IsValid(ent) and IsValid(player) and player:Alive() and pos) then return end
	if not isFiniteVector(pos) then return end
	local hands = rawHands()
	local isHands = ent == hands and hands ~= nil
	if not isHands and ent ~= rawBody() and ent ~= player then return end
	if not bone then
		if not U.NearestBone then return end
		bone = U.NearestBone(ent, pos)
	end
	if not bone then return end
	local mappable = isHandMappableStatic(ent, bone)
	local hidden = not mappable and isBodyBoneHiddenStatic(ent, bone)
	if not mappable and not hidden then return end
	local name = ent.GetBoneName and ent:GetBoneName(bone)
	if not name or name == "__INVALIDBONE__" then return end
	local lp, ln = U.BoneToLocal(ent, bone, pos, normal)
	if not isFiniteVector(lp) then return end
	if ln and not isFiniteVector(ln) then ln = nil end
	if normal and not isFiniteVector(normal) then normal = nil end
	if vel and not isFiniteVector(vel) then vel = nil end
	local rec = {
		bone = name,
		scope = mappable and "hand" or "hidden",
		lp = Vector(lp),
		ln = ln and Vector(ln) or nil,
		vel = vel and Vector(vel) or nil,
		radius = radiusU,
		volume = volume,
		kind = kind,
		spin = spin,
		stretch = stretch,
		residue = residue,
		extra = copyExtra(extra),
		applied = setmetatable({}, { __mode = "k" }),
	}
	rec.applied[ent] = true
	impactRecords[#impactRecords + 1] = rec
	while #impactRecords > MAX_IMPACT_RECORDS do table.remove(impactRecords, 1) end
end

hook.Add("ghmpb_impact", "ghmpb_fpb", onGMBPImpact)

local function canMap(ent)
	if not IsValid(ent) or ent ~= LocalPlayer() or not ent:Alive() then return false end
	if ent:ShouldDrawLocalPlayer() then return false end
	local fpb = FirstPersonBody
	if not (fpb and fpb.IsFirstPersonActive) then return false end
	return fpb:IsFirstPersonActive(ent) == true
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
	if not (fpb and fpb.GetHands) then return nil end
	if not (fpb.IsHandBoneMappable and fpb:IsHandBoneMappable(player, bone)) then return nil end
	local name = player.GetBoneName and player:GetBoneName(bone)
	if not name then return nil end
	local fpbHands = rawHands()
	if not fpbHands then return nil end
	local handBone = fpbHands.LookupBone and fpbHands:LookupBone(name)
	if not handBone then return nil end
	local G = GHMPB
	local U = G and G.U
	if not (U and U.BoneToLocal and U.BoneToWorld) then return nil end
	if not isFiniteVector(surf) or not isFiniteVector(hit.dir) then return nil end
	if U.EnsureBones then U.EnsureBones(fpbHands) end
	local lp, ld = U.BoneToLocal(player, bone, surf, hit.dir)
	if not isFiniteVector(lp) or not isFiniteVector(ld) then return nil end
	local wpos, wdir = U.BoneToWorld(fpbHands, handBone, lp, ld)
	if not isFiniteVector(wpos) or not isFiniteVector(wdir) then return nil end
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
	if type(bone) ~= "number" then return false end
	if fpb and fpb.IsHandBoneMappable then return fpb:IsHandBoneMappable(player, bone) == true end
	return false
end

local function moveBodyBlood(source, target, player, onlyActiveHandBones, boneFilter)
	local G = GHMPB
	local W = G and G.Wounds
	if not (W and W.Body and W.bodies and IsValid(source) and IsValid(target) and source ~= target) then return end
	local sourceBody = W.bodies[source]
	if not sourceBody then return end
	local function allowed(bone)
		if boneFilter and not boneFilter(bone) then return false end
		if onlyActiveHandBones and not isActiveHandBone(player, bone) then return false end
		return true
	end
	local movedWounds, movedEmitters = {}, {}
	for _, wound in ipairs(sourceBody.wounds) do
		if allowed(wound.bone) then
			local mapped = mapBoneByName(source, target, wound.bone)
			if mapped then movedWounds[#movedWounds + 1] = { wound = wound, bone = mapped } end
		end
	end
	for _, emitter in ipairs(sourceBody.emitters) do
		if emitter.bone ~= nil and allowed(emitter.bone) then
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

local function moveHandHoles(source, target, player, onlyActiveHandBones, boneFilter)
	local G = GHMPB
	local H = G and G.Holes
	if not (H and H.bodies and IsValid(source) and IsValid(target) and source ~= target) then return end
	local sourceBody = H.bodies[source]
	if not sourceBody then return end
	local function allowed(bone)
		if boneFilter and not boneFilter(bone) then return false end
		if onlyActiveHandBones and not isActiveHandBone(player, bone) then return false end
		return true
	end
	local moved = {}
	for _, hole in ipairs(sourceBody.holes) do
		if hole.bone and allowed(hole.bone) then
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

local function hasBloodData(ent)
	local G = GHMPB
	if not (G and IsValid(ent)) then return false end
	if G.Entities and G.Entities.domains[ent] then return true end
	if G.Wounds and G.Wounds.bodies and G.Wounds.bodies[ent] then return true end
	if G.Holes and G.Holes.bodies and G.Holes.bodies[ent] then return true end
	return false
end

local function syncImpactsAfterTransfer(source, target)
	for _, rec in ipairs(impactRecords) do
		rec.applied[target] = rec.applied[source] == true
	end
end

local function migrateFpbBlood(player, clearRecords)
	local G = GHMPB
	if not (IsValid(player) and G and G.Render and G.Render.Transfer) then return end
	-- Move the Body's E domain first. hand E is not transferred; it is replayed
	-- after the hand W/H records have been merged into the player.
	local body = rawBody()
	if body and body ~= player and hasBloodData(body) then
		local hadDomain = G.Entities and G.Entities.domains[body]
		G.Render.Transfer(body, player, true)
		if hadDomain and not G.Entities.domains[body] then syncImpactsAfterTransfer(body, player) end
	end
	local hands = rawHands()
	if hands and hands ~= player then
		local hasWounds = G.Wounds and G.Wounds.bodies[hands]
		if hasBloodData(hands) then
			if hasWounds then remapHandBody(player, hands) end
			G.Render.Transfer(hands, player, true)
		end
	end
	replayHandImpacts(player, player)
	replayHiddenImpacts(player)
	-- fpbHands uses the arms model; its E domain is left on the prop after the
	-- failed E.Transfer. Replayed hand impacts are already in the player's domain.
	if hands and hands ~= player then clearHandsSource(hands) end
	if clearRecords then clearImpactRecords() end
end

local function migratePlayerToFpb(player, body, hands)
	local G = GHMPB
	if not (IsValid(player) and IsValid(body) and G and G.Render and G.Render.Transfer) then return end
	if body.ghmpbType == nil then seedType(body, player) end
	if hasBloodData(player) then
		local hadDomain = G.Entities and G.Entities.domains[player]
		G.Render.Transfer(player, body, true)
		if hadDomain and not G.Entities.domains[player] then syncImpactsAfterTransfer(player, body) end
	end
	-- Hidden non-mappable Body bones (head subtree, BodyExclusive and future
	-- hide rules) stay on Player. Mappable hidden hand bones are split to
	-- Hands below; move only the hidden non-mappable data back after the
	-- same-model R.Transfer.
	local function hiddenNotMappable(bone)
		return isBodyBoneHidden(body, bone) and not isHandMappableStatic(body, bone)
	end
	moveBodyBlood(body, player, player, false, hiddenNotMappable)
	moveHandHoles(body, player, player, false, hiddenNotMappable)
	for _, rec in ipairs(impactRecords) do
		if rec.scope == "hidden" then rec.applied[player] = nil end
	end
	replayHiddenImpacts(player)
	if IsValid(hands) then
		-- The Body and player share a model. Split the hand W/H records out of the
		-- transferred Body data, then regenerate hand E on the arms model.
		moveBodyBlood(body, hands, player, true)
		moveHandHoles(body, hands, player, true)
		replayHandImpacts(hands, player)
	else
		replayHandImpacts(body, player)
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
		migrateFpbBlood(ent, true)
		return nil
	end
	if not canMap(ent) then return nil end
	local bone, surf = playerHit(ent, hit)
	local handEnt, handPos, handDir
	if bone and surf then handEnt, handPos, handDir = mapHandHit(ent, hit, bone, surf) end
	local hiddenPlayer = bone ~= nil and isBodyBoneHidden(ent, bone)
	local body = bodyOf(ent)
	local bodyBone, bodySurf, bodyHidden, bodyBoneName
	if IsValid(body) and (diagHits or (not handEnt and not hiddenPlayer)) then
		bodyBone, bodySurf = playerHit(body, hit)
		if bodyBone then
			bodyHidden = isBodyBoneHidden(body, bodyBone)
			bodyBoneName = body.GetBoneName and body:GetBoneName(bodyBone) or "?"
		end
	end
	if diagHits then
		local name = bone and ent.GetBoneName and ent:GetBoneName(bone) or "nil"
		print(string.format(
			"[GHMPB][FPB] hit hg=%s playerBone=%s(%s) handsMap=%s hidden=%s bodyBone=%s(%s) bodyHidden=%s",
			tostring(hit.hg), tostring(bone), tostring(name), tostring(IsValid(handEnt)), tostring(hiddenPlayer),
			tostring(bodyBone), tostring(bodyBoneName), tostring(bodyHidden)))
	end
	if handEnt then return handEnt, handPos, handDir end
	if hiddenPlayer then return nil end
	if not IsValid(body) then return nil end
	-- The Body shares Player's model, but hidden bones keep their hitboxes and
	-- can capture the Body-side surface lookup. Re-resolve on the Body before
	-- choosing it; a hidden BodyBone must go to Hands or Player instead.
	if bodyBone and bodySurf and bodyHidden then
		local bodyHandEnt, bodyHandPos, bodyHandDir = mapHandHit(ent, hit, bodyBone, bodySurf)
		if bodyHandEnt then return bodyHandEnt, bodyHandPos, bodyHandDir end
		return nil
	end
	if not seedType(body, ent) then return nil end
	return body, hit.pos, hit.dir
end

hook.Add("ghmpb_hit_entity", "ghmpb_fpb", onGMBHHitEntity)

---@param ctx GHMPDeathContext
---@return Entity? ent
local function onGMBHDeathEntity(ctx)
	local ent = ctx.ent
	if IsValid(ent) and ent == LocalPlayer() then migrateFpbBlood(ent, true) end
	return nil
end

hook.Add("ghmpb_death_entity", "ghmpb_fpb", onGMBHDeathEntity)

---@param ctx GHMPRagContext
local function onGMBHRagEntity(ctx)
	local ent = ctx.ent
	if IsValid(ent) and ent == LocalPlayer() then migrateFpbBlood(ent, true) end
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
	if not IsValid(target) or (IsValid(source) and source == target) then return end
	-- Leaving a vehicle: target is the new FpbHands, so only hand-bone entries
	-- in the Body are moved. Entering a vehicle: source is the old FpbHands and
	-- everything on it belongs to the hand representation.
	local targetIsHands = change.hands ~= nil and target == change.hands
	local hasSource = IsValid(source)
	if hasSource then
		moveBodyBlood(source, target, player, targetIsHands)
		moveHandHoles(source, target, player, targetIsHands)
		replayHandImpacts(target, player)
	end
	if targetIsHands then
		-- Body bones that just became shrunk and are not mappable (BodyExclusive
		-- etc.) keep their effects on Player while hidden.
		if hasSource then
			local function hiddenNotMappable(bone)
				return isBodyBoneHidden(source, bone) and not isHandMappableStatic(source, bone)
			end
			moveBodyBlood(source, player, player, false, hiddenNotMappable)
			moveHandHoles(source, player, player, false, hiddenNotMappable)
		end
		replayHiddenImpacts(player)
	else
		-- Non-mappable hidden bones that just became visible on Body (vehicle
		-- entry / Hands becoming unavailable) take their effects back from Player.
		local function visibleNotMappable(bone)
			return isBodyBoneHiddenStatic(player, bone) and not isHandMappableStatic(player, bone) and
				not isBodyBoneHidden(target, bone)
		end
		moveBodyBlood(player, target, player, false, visibleNotMappable)
		moveHandHoles(player, target, player, false, visibleNotMappable)
		replayImpacts(target, player, "hidden", function(bone)
			return not isBodyBoneHidden(target, bone)
		end)
	end
	-- The old FpbHands is about to be cleared by FPB; drop leftovers and its
	-- untransferable E domain now.
	if hasSource and change.previousHands ~= nil and source == change.previousHands then clearHandsSource(source) end
end

hook.Add("FirstPersonBody.HandBoneVisibilityChanged", "ghmpb_fpb", onFPBHandBoneVisibilityChanged)

---@param player Player
---@param change FpbFirstPersonActiveChange
local function onFPBFirstPersonActiveChanged(player, change)
	if not IsValid(player) or player ~= LocalPlayer() or not change then return end
	if change.active then
		if not hasBloodData(player) then clearImpactRecords() end
		migratePlayerToFpb(player, change.body, change.hands)
		return
	end
	migrateFpbBlood(player, not player:Alive())
end

hook.Add("FirstPersonBody.FirstPersonActiveChanged", "ghmpb_fpb", onFPBFirstPersonActiveChanged)

concommand.Add("ghmpb_fpb_diag", function()
	local fpb = FirstPersonBody
	local player = LocalPlayer()
	local body = fpb and fpb.GetBody and fpb:GetBody() or nil
	local hands = fpb and fpb.GetHands and fpb:GetHands() or nil
	local active = fpb and fpb.IsFirstPersonActive and fpb:IsFirstPersonActive(player) or false
	local disabled = GetConVar("fpb_disabled")
	local boneCount = IsValid(player) and player:GetBoneCount() or 0
	print(string.format(
		"[GHMPB][FPB] installed=%s active=%s body=%s hands=%s disabled=%s playerBones=%d bodyModel=%s",
		tostring(fpb ~= nil), tostring(active), tostring(IsValid(body)), tostring(IsValid(hands)),
		tostring(disabled and disabled:GetBool() or false), boneCount,
		tostring(IsValid(body) and body:GetModel() or "nil")))
	if not IsValid(player) then return end
	if fpb and fpb.IsBodyBoneHidden and fpb.IsHandBoneMappable then
		local hidden, staticHidden, mapped, mappedStatic = {}, {}, {}, {}
		for i = 0, boneCount - 1 do
			local name = player:GetBoneName(i)
			if fpb:IsBodyBoneHidden(player, i) then hidden[#hidden + 1] = name end
			if fpb.IsBodyBoneHiddenStatic and fpb:IsBodyBoneHiddenStatic(player, i) then
				staticHidden[#staticHidden + 1] = name
			end
			if fpb:IsHandBoneMappable(player, i) then mapped[#mapped + 1] = name end
			if fpb.IsHandBoneMappableStatic and fpb:IsHandBoneMappableStatic(player, i) then
				mappedStatic[#mappedStatic + 1] = name
			end
		end
		print("[GHMPB][FPB] hidden(" .. #hidden .. "): " .. table.concat(hidden, ", "))
		print("[GHMPB][FPB] hiddenStatic(" .. #staticHidden .. "): " .. table.concat(staticHidden, ", "))
		print("[GHMPB][FPB] mappable(" .. #mapped .. "): " .. table.concat(mapped, ", "))
		print("[GHMPB][FPB] mappableStatic(" .. #mappedStatic .. "): " .. table.concat(mappedStatic, ", "))
	end
	local W = GHMPB and GHMPB.Wounds
	for _, slot in ipairs({ { "player", player }, { "body", body }, { "hands", hands } }) do
		local ent = slot[2]
		local b = IsValid(ent) and W and W.bodies and W.bodies[ent]
		if b then
			local bones = {}
			for _, w in ipairs(b.wounds) do
				local name = ent.GetBoneName and ent:GetBoneName(w.bone) or "?"
				bones[#bones + 1] = name .. "(" .. string.format("%.1f", w.S or 0) .. ")"
			end
			print(string.format("[GHMPB][FPB] %s wounds=%d emitters=%d %s", slot[1], #b.wounds, #b.emitters,
				table.concat(bones, ", ")))
		else
			print(string.format("[GHMPB][FPB] %s no blood body", slot[1]))
		end
	end
end, nil, "Diagnose GHM PhysBlood FPB hidden/mappable APIs and wound locations")

concommand.Add("ghmpb_fpb_trace", function(_, _, args)
	local arg = args and args[1]
	if arg == "on" then
		diagHits = true
	elseif arg == "off" then
		diagHits = false
	else
		diagHits = not diagHits
	end
	print("[GHMPB][FPB] hit trace " .. (diagHits and "ON" or "OFF"))
end, nil, "Trace GHM PhysBlood FPB hit bone and target decisions")
