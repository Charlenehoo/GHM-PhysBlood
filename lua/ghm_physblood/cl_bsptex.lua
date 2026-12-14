local G = GHMPB
G.BspTex = G.BspTex or {}
local B = G.BspTex

local function Norm(name) return string.lower(string.gsub(name or "", "\\", "/")) end
B.Norm = Norm

local SKIP = bit.bor(0x2, 0x4, 0x80, 0x100, 0x200, 0x40)
local BUDGET = 0.0012

local function Reader()
	local map = game.GetMap()
	local f = file.Open("maps/" .. map .. ".bsp", "rb", "GAME")
	if not f then error("the map file can not be opened") end
	if f:Read(4) ~= "VBSP" then f:Close() error("not a VBSP map file") end
	local version = f:ReadLong()
	local lumps = {}
	for i = 0, 63 do lumps[i] = { ofs = f:ReadLong(), len = f:ReadLong(), ver = f:ReadLong(), unc = f:ReadLong() } end
	local function lump(i, alt)
		local l = lumps[i]
		if (not l or l.len <= 0) and alt then l = lumps[alt] end
		if not l or l.len <= 0 then return nil end
		if l.unc ~= 0 then error("lump " .. i .. " is compressed") end
		return l
	end
	local t0 = SysTime()
	local function tick()
		if SysTime() - t0 > BUDGET then coroutine.yield() t0 = SysTime() end
	end

	local lp = lump(1) or error("no planes")
	local planes = {}
	f:Seek(lp.ofs)
	for i = 0, math.floor(lp.len / 20) - 1 do
		local nx, ny, nz, d = f:ReadFloat(), f:ReadFloat(), f:ReadFloat(), f:ReadFloat()
		f:ReadLong()
		planes[i] = { nx, ny, nz, d }
		if i % 512 == 0 then tick() end
	end
	local ls, lt = lump(43) or error("no texture names"), lump(44) or error("no texture name table")
	f:Seek(ls.ofs)
	local sdata = f:Read(ls.len) or ""
	f:Seek(lt.ofs)
	local nameAt = {}
	for i = 0, math.floor(lt.len / 4) - 1 do nameAt[i] = f:ReadLong() end
	local function name(id)
		local o = nameAt[id]
		if not o then return "" end
		local e = string.find(sdata, "\0", o + 1, true)
		return Norm(string.sub(sdata, o + 1, (e or (#sdata + 1)) - 1))
	end
	local ld = lump(2) or error("no texture data")
	local texdata = {}
	f:Seek(ld.ofs)
	for i = 0, math.floor(ld.len / 32) - 1 do
		f:Skip(12)
		local nid, w, h = f:ReadLong(), f:ReadLong(), f:ReadLong()
		f:Skip(8)
		texdata[i] = { name = name(nid), w = math.max(w, 1), h = math.max(h, 1) }
	end
	tick()
	local li = lump(6) or error("no texinfo")
	local texinfo = {}
	f:Seek(li.ofs)
	for i = 0, math.floor(li.len / 72) - 1 do
		local v = {}
		for k = 1, 16 do v[k] = f:ReadFloat() end
		local flags, td = f:ReadLong(), f:ReadLong()
		local tdd = texdata[td]
		if tdd and bit.band(flags, SKIP) == 0 then
			local w, h = tdd.w, tdd.h
			local l0 = math.sqrt(v[9] * v[9] + v[10] * v[10] + v[11] * v[11])
			local l1 = math.sqrt(v[13] * v[13] + v[14] * v[14] + v[15] * v[15])
			texinfo[i] = { name = tdd.name,
				s = Vector(v[1] / w, v[2] / w, v[3] / w), so = v[4] / w, t = Vector(v[5] / h, v[6] / h, v[7] / h), to = v[8] / h,
				l0 = { v[9], v[10], v[11], v[12] }, l1 = { v[13], v[14], v[15], v[16] },
				lu0 = l0 > 1e-6 and 1 / l0 or 16, lu1 = l1 > 1e-6 and 1 / l1 or 16 }
		end
		if i % 256 == 0 then tick() end
	end
	local lf = lump(7, 58) or error("no faces")
	local byTex = {}
	f:Seek(lf.ofs)
	local n = 0
	for i = 0, math.floor(lf.len / 56) - 1 do
		local pn = f:ReadShort()
		if pn < 0 then pn = pn + 65536 end
		local side = f:ReadByte()
		f:Skip(1)
		f:Skip(4)
		f:Skip(2)
		local ti = f:ReadShort()
		local disp = f:ReadShort()
		f:Skip(2 + 4 + 4 + 4)
		local m0, m1, s0, s1 = f:ReadLong(), f:ReadLong(), f:ReadLong(), f:ReadLong()
		f:Skip(4 + 2 + 2 + 4)
		local tinfo = texinfo[ti]
		local pl = planes[pn]
		if pl and side ~= 0 then pl = { -pl[1], -pl[2], -pl[3], -pl[4] } end
		if tinfo and pl then
			local list = byTex[tinfo.name]
			if not list then list = {} byTex[tinfo.name] = list end
			list[#list + 1] = { pl = pl, ti = tinfo, disp = disp >= 0, m0 = m0, m1 = m1, s0 = s0, s1 = s1 }
			n = n + 1
		end
		if i % 256 == 0 then tick() end
	end
	f:Close()
	B.byTex, B.faces, B.version, B.gridCache = byTex, n, version, {}
end

function B.Start()
	if B.state then return end
	B.state = "loading"
	B.co = coroutine.create(function()
		local ok, err = pcall(Reader)
		if ok then B.state = "ready" else B.state = "failed" B.err = tostring(err) end
		MsgN("[GHMPB] surface normal maps: " .. (ok and (B.faces .. " faces of the map read") or ("off on this map - " .. B.err)))
	end)
	hook.Add("Think", "ghmpb_bsptex", function()
		if not B.co or coroutine.status(B.co) == "dead" then hook.Remove("Think", "ghmpb_bsptex") B.co = nil return end
		local ok, err = coroutine.resume(B.co)
		if not ok then B.state = "failed" B.err = tostring(err) B.co = nil hook.Remove("Think", "ghmpb_bsptex") end
	end)
end
hook.Add("InitPostEntity", "ghmpb_bsptex", function() B.state, B.byTex, B.co, B.gridCache = nil, nil, nil, nil end)

local floor, min, max, abs = math.floor, math.min, math.max, math.abs
local CELL_SIZE = 256
local CELL_PAD = 48

local function CellKey(cx, cy, cz)
	if cx < -512 then cx = -512 elseif cx > 511 then cx = 511 end
	if cy < -512 then cy = -512 elseif cy > 511 then cy = 511 end
	if cz < -512 then cz = -512 elseif cz > 511 then cz = 511 end
	return (cx + 512) * 1024 * 1024 + (cy + 512) * 1024 + (cz + 512)
end

local function FaceAABB(fc)
	if fc.disp or (fc.s0 <= 0 and fc.s1 <= 0) then return nil end
	local pl, ti = fc.pl, fc.ti
	local l0, l1 = ti.l0, ti.l1
	local a1, a2, a3, r1 = pl[1], pl[2], pl[3], pl[4]
	local b1, b2, b3 = l0[1], l0[2], l0[3]
	local c1, c2, c3 = l1[1], l1[2], l1[3]
	local c00 = b2 * c3 - b3 * c2
	local c01 = c2 * a3 - c3 * a2
	local c02 = a2 * b3 - a3 * b2
	local c10 = b3 * c1 - b1 * c3
	local c11 = c3 * a1 - c1 * a3
	local c12 = a3 * b1 - a1 * b3
	local c20 = b1 * c2 - b2 * c1
	local c21 = c1 * a2 - c2 * a1
	local c22 = a1 * b2 - a2 * b1
	local det = a1 * c00 + a2 * c10 + a3 * c20
	if abs(det) < 1e-7 then return nil end
	local inv = 1 / det
	local u0, v0 = fc.m0 - l0[4], fc.m1 - l1[4]
	local x0 = (c00 * r1 + c01 * u0 + c02 * v0) * inv
	local y0 = (c10 * r1 + c11 * u0 + c12 * v0) * inv
	local z0 = (c20 * r1 + c21 * u0 + c22 * v0) * inv
	local dux, duy, duz = c01 * fc.s0 * inv, c11 * fc.s0 * inv, c21 * fc.s0 * inv
	local dvx, dvy, dvz = c02 * fc.s1 * inv, c12 * fc.s1 * inv, c22 * fc.s1 * inv
	return x0 + min(0, dux) + min(0, dvx) - 4, x0 + max(0, dux) + max(0, dvx) + 4,
		y0 + min(0, duy) + min(0, dvy) - 4, y0 + max(0, duy) + max(0, dvy) + 4,
		z0 + min(0, duz) + min(0, dvz) - 4, z0 + max(0, duz) + max(0, dvz) + 4
end

local function BuildGrid(list)
	local cells = {}
	local fallback = {}
	for k = 1, #list do
		local fc = list[k]
		local x0, x1, y0, y1, z0, z1 = FaceAABB(fc)
		if not x0 then
			fallback[#fallback + 1] = fc
		else
			local cx0, cx1 = floor(x0 / CELL_SIZE), floor(x1 / CELL_SIZE)
			local cy0, cy1 = floor(y0 / CELL_SIZE), floor(y1 / CELL_SIZE)
			local cz0, cz1 = floor(z0 / CELL_SIZE), floor(z1 / CELL_SIZE)
			if (cx1 - cx0 + 1) * (cy1 - cy0 + 1) * (cz1 - cz0 + 1) > 128 then
				fallback[#fallback + 1] = fc
			else
				for cx = cx0, cx1 do
					for cy = cy0, cy1 do
						for cz = cz0, cz1 do
							local key = CellKey(cx, cy, cz)
							local bucket = cells[key]
							if not bucket then bucket = {} cells[key] = bucket end
							bucket[#bucket + 1] = fc
						end
					end
				end
			end
		end
	end
	return { cells = cells, fallback = fallback }
end

local function EvalList(list, px, py, pz, nx, ny, nz, best, bs)
	for k = 1, #list do
		local fc = list[k]
		local pl = fc.pl
		local dn = pl[1] * nx + pl[2] * ny + pl[3] * nz
		local dd = abs(pl[1] * px + pl[2] * py + pl[3] * pz - pl[4])
		if (fc.disp and dn > 0.2) or (not fc.disp and dn > 0.95 and dd < 4) then
			local ti = fc.ti
			local l0, l1 = ti.l0, ti.l1
			local a = l0[1] * px + l0[2] * py + l0[3] * pz + l0[4] - fc.m0
			local b = l1[1] * px + l1[2] * py + l1[3] * pz + l1[4] - fc.m1
			local out = (fc.s0 > 0 or fc.s1 > 0) and (max(0, -a, a - fc.s0) * ti.lu0 + max(0, -b, b - fc.s1) * ti.lu1) or 8
			local score = out + (fc.disp and 0 or dd)
			if not bs or score < bs then best, bs = fc, score end
		end
	end
	return best, bs
end

function B.Lookup(pos, n, texName)
	if B.state ~= "ready" or not B.byTex then return nil end
	local norm = Norm(texName)
	local list = B.byTex[norm]
	if not list then return nil end
	local px, py, pz = pos.x, pos.y, pos.z
	local nx, ny, nz = n.x, n.y, n.z
	local best, bs
	if #list <= 16 then
		best, bs = EvalList(list, px, py, pz, nx, ny, nz, nil, nil)
	else
		B.gridCache = B.gridCache or {}
		local g = B.gridCache[norm]
		if not g then
			g = BuildGrid(list)
			B.gridCache[norm] = g
		end
		local cells = g.cells
		local qx0, qx1 = floor((px - CELL_PAD) / CELL_SIZE), floor((px + CELL_PAD) / CELL_SIZE)
		local qy0, qy1 = floor((py - CELL_PAD) / CELL_SIZE), floor((py + CELL_PAD) / CELL_SIZE)
		local qz0, qz1 = floor((pz - CELL_PAD) / CELL_SIZE), floor((pz + CELL_PAD) / CELL_SIZE)
		for cx = qx0, qx1 do
			for cy = qy0, qy1 do
				for cz = qz0, qz1 do
					local bucket = cells[CellKey(cx, cy, cz)]
					if bucket then best, bs = EvalList(bucket, px, py, pz, nx, ny, nz, best, bs) end
				end
			end
		end
		if #g.fallback > 0 then
			best, bs = EvalList(g.fallback, px, py, pz, nx, ny, nz, best, bs)
		end
	end
	if not best or bs > 48 then return nil end
	return best.ti
end
