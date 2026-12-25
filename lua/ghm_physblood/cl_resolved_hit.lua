local G = GHMPB
local U = G.U

---@class GHMPResolvedHit
---@field ent Entity Entity whose hitboxes and bone were resolved.
---@field bone integer Bone index on `ent`.
---@field boneName string Stable bone name; use this when mapping to another skeleton.
---@field pos Vector Hit position used for the surface.
---@field normal Vector|nil Approximate surface normal, derived from the damage direction.
---@field hitgroup integer Source hitgroup used for resolution.
---@field hitbox integer|nil Source hitbox index, when available.
---@field source "hitgroup"|"nearest" Which hitbox set produced the bone.

--- Resolve which bone a damage hit belongs to from the server's hit position and
--- hitgroup. This deliberately does not run util.TraceLine: damage position and
--- damage force are not guaranteed to reproduce the original bullet trace.
local R = {}
G.ResolvedHit = R

local function BoxScore(h, px, py, pz)
	local F = h[2]
	local dx, dy, dz = px - F[1], py - F[2], pz - F[3]
	local lx = dx * F[4] + dy * F[5] + dz * F[6]
	local ly = dx * F[7] + dy * F[8] + dz * F[9]
	local lz = dx * F[10] + dy * F[11] + dz * F[12]
	local cx = math.Clamp(lx, h[3], h[6]) - lx
	local cy = math.Clamp(ly, h[4], h[7]) - ly
	local cz = math.Clamp(lz, h[5], h[8]) - lz
	local ex, ey, ez = h[9] - lx, h[10] - ly, h[11] - lz
	return (cx * cx + cy * cy + cz * cz) + 0.02 * (ex * ex + ey * ey + ez * ez)
end

local function InwardNormal(dir)
	if not isvector(dir) then return nil end
	local length = dir:Length()
	if length <= 1e-8 then return nil end
	return Vector(-dir.x / length, -dir.y / length, -dir.z / length)
end

--- Resolve a GHMP hit from its damage position and hitgroup. Hitboxes matching
--- the hitgroup are preferred, even if another hitbox is closer. The resolver
--- falls back to the nearest hitbox only when no hitbox matches the hitgroup.
---@param ent Entity
---@param pos Vector
---@param dir Vector|nil
---@param hitgroup integer|nil
---@return GHMPResolvedHit|nil
function R.Resolve(ent, pos, dir, hitgroup)
	if not IsValid(ent) or not isvector(pos) then return nil end
	if U.EnsureBones then U.EnsureBones(ent) end
	local boxes = U.Hitboxes and U.Hitboxes(ent)
	if not boxes or #boxes == 0 then return nil end

	local group = tonumber(hitgroup) or 0
	local px, py, pz = pos.x, pos.y, pos.z
	local function Find(useGroup)
		local best, bestScore
		for i = 1, #boxes do
			local h = boxes[i]
			if not useGroup or h[12] == group then
				local score = BoxScore(h, px, py, pz)
				if not best or score < bestScore then
					best, bestScore = h, score
				end
			end
		end
		return best
	end

	local best
	local source = "nearest"
	if group > 0 then
		best = Find(true)
		if best then source = "hitgroup" end
	end
	if not best then best = Find(false) end
	if not best then return nil end

	local bone = best[1]
	local name = ent.GetBoneName and ent:GetBoneName(bone)
	if not name or name == "" or name == "__INVALIDBONE__" then return nil end

	return {
		ent = ent,
		bone = bone,
		boneName = name,
		pos = Vector(pos),
		normal = InwardNormal(dir),
		hitgroup = group,
		hitbox = best[13],
		source = source,
	}
end

return R
