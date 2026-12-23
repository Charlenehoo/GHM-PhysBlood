-- Check the shaders bundled with the Workshop build. Older manual installs may override them.
-- Run ghmpb_shader_check for details.
local G = GHMPB
G.ShaderCheck = G.ShaderCheck or {}
local SC = G.ShaderCheck
local NOTE_DIR, NOTE_FILE = "ghm_physblood", "ghm_physblood/shader_notice.txt"

local function Size(rel)
	local s = file.Size(rel, "GAME")
	if (not s or s < 0) and file.Exists("garrysmod/" .. rel, "BASE_PATH") then s = file.Size("garrysmod/" .. rel, "BASE_PATH") end
	return (s and s >= 0) and s or nil
end

function SC.Run(yieldCheck)
	local pack, pre = G.ShaderPack, G.ShaderPrefix or ""
	local r = { state = "ok", missing = {}, outdated = {}, old = {}, total = 0, present = 0,
		version = pack and pack.version or "?", prefix = pre }
	if not pack or not pack.files then r.state = "unknown" SC.result = r return r end
	local dx11 = G.GPU and G.GPU.isDX11
	local need, have, missingNeeded = 0, 0, 0
	for name, size in SortedPairs(pack.files) do
		if yieldCheck then yieldCheck() end
		r.total = r.total + 1
		local needed = (string.sub(name, -2) == "30") or dx11
		if needed then need = need + 1 end
		local sz = Size("shaders/fxc/" .. pre .. name .. ".vcs")
		if not sz then
			r.missing[#r.missing + 1] = name
			if needed then missingNeeded = missingNeeded + 1 end
		else
			r.present = r.present + 1
			if needed then have = have + 1 end
			if sz ~= size then r.outdated[#r.outdated + 1] = name end
		end
	end
	if have == 0 then r.state = "missing"
	elseif missingNeeded > 0 then r.state = "incomplete"
	elseif #r.outdated > 0 then r.state = "outdated" end
	r.need, r.have = need, have
	-- shader sets of earlier versions (unused by this one)
	if yieldCheck then yieldCheck() end
	local seen = {}
	for _, f in ipairs(file.Find("shaders/fxc/ghmpb*surface_ps30.vcs", "GAME") or {}) do
		local p = string.match(string.lower(f), "^(ghmpb[%w]-_)surface_ps30%.vcs$")
		if p and p ~= string.lower(pre) and not seen[p] then seen[p] = true r.old[#r.old + 1] = p end
	end
	table.sort(r.old)
	SC.result = r
	return r
end

function SC.Summary(r)
	r = r or SC.result or SC.Run()
	if r.state == "ok" then return "installed (" .. r.version .. " pack)"
	elseif r.state == "outdated" then return "outdated - " .. #r.outdated .. " file(s) from an older pack (update to " .. r.version .. ")"
	elseif r.state == "incomplete" then return "incomplete - " .. (r.need - r.have) .. " of " .. r.need .. " missing"
	elseif r.state == "missing" then return "not installed"
	end
	return "unknown"
end

local function Dismissed(r)
	local s = file.Read(NOTE_FILE, "DATA")
	return s ~= nil and string.Trim(s) == (r.version .. ":" .. r.state)
end
local function Dismiss(r)
	if not file.IsDir(NOTE_DIR, "DATA") then file.CreateDir(NOTE_DIR) end
	file.Write(NOTE_FILE, r.version .. ":" .. r.state)
end

function SC.Text(r)
    local text = "GHM PhysBlood " .. r.version .. "\n" .. SC.Summary(r)
    if r.state ~= "ok" then
        text = text .. "\n\nThis update includes its shaders. Close GMod and let Steam finish the Workshop download. If files are missing, resubscribe to the addon and restart GMod."
        if #r.outdated > 0 then
            text = text .. "\n\nCheck for older files with the " .. r.prefix .. " prefix in garrysmod/shaders/fxc. Back up those loose files outside the game folder to let the Workshop copies load."
        end
        text = text .. "\n\nThe optional performance DLLs do not supply these shaders."
    end
    if #r.old > 0 then
        text = text .. "\n\nOther shader sets are unused (" .. table.concat(r.old, ", ") .. ")."
    end
    return text
end

function SC.Popup(r)
	r = r or SC.Run()
	local pack = G.ShaderPack or {}
	if IsValid(SC.frame) then SC.frame:Remove() end
	local fr = vgui.Create("DFrame")
	SC.frame = fr
	fr:SetTitle(r.state == "ok" and "GHM PhysBlood - shaders" or (r.state == "outdated" and "GHM PhysBlood - shader update" or "GHM PhysBlood - shaders not installed"))
	if file.Exists("materials/ghm_physblood/icon64.png", "GAME") then fr:SetIcon("ghm_physblood/icon64.png") end
	fr:SetSize(math.min(600, ScrW() - 40), 300)
	fr:Center()
	fr:MakePopup()
	local txt = vgui.Create("RichText", fr)
	txt:Dock(FILL)
	txt:DockMargin(4, 4, 4, 4)
	txt:InsertColorChange(235, 235, 235, 255)
	txt:AppendText(SC.Text(r))
	function txt:PerformLayout() if self.SetFontInternal then self:SetFontInternal("DermaDefault") end end
	local row = vgui.Create("DPanel", fr)
	row:Dock(BOTTOM)
	row:SetTall(28)
	row:DockMargin(0, 4, 0, 0)
	row:SetPaintBackground(false)
	local function Btn(text, fn, right)
		local b = vgui.Create("DButton", row)
		b:SetText(text)
		b:SizeToContentsX(20)
		b:Dock(right and RIGHT or LEFT)
		b:DockMargin(right and 6 or 0, 0, right and 0 or 6, 0)
		b.DoClick = fn
		return b
	end
	if pack.page then Btn("Workshop page", function() gui.OpenURL(pack.page) end) end
	if r.state ~= "ok" then
		Btn("Don't remind me for " .. r.version, function() Dismiss(r) fr:Close() end, true)
		Btn("Later", function() fr:Close() end, true)
	else
		Btn("Close", function() fr:Close() end, true)
	end
end

function SC.Report(r)
	r = r or SC.Run()
	MsgC(Color(255, 180, 80), "[GHM PhysBlood] ", color_white, "shader files (" .. r.prefix .. ", pack " .. r.version .. "): " .. SC.Summary(r) .. "\n")
	if #r.outdated > 0 then MsgN("  older than this version's pack: " .. table.concat(r.outdated, ", ")) end
	if #r.missing > 0 and r.state ~= "missing" then MsgN("  missing: " .. table.concat(r.missing, ", ")) end
	if #r.old > 0 then MsgN("  shader sets of earlier versions (unused): " .. table.concat(r.old, ", ")) end
end

concommand.Add("ghmpb_shader_check", function()
	local r = SC.Run()
	SC.Report(r)
	SC.Popup(r)
end, nil, "GHM PhysBlood: check the installed shader files against this version's shader pack")

hook.Add("InitPostEntity", "ghmpb_shadercheck", function()
	timer.Simple(8, function()
        if G.Lite and G.Lite.remix then return end
		local deadline
		local check=coroutine.create(function()
			return SC.Run(function()
				if SysTime()>=deadline then coroutine.yield() end
			end)
		end)
		local function step()
			deadline=SysTime()+.00065
			local ok,r=coroutine.resume(check)
			if not ok then return end
			if coroutine.status(check)~="dead" then timer.Simple(.001,step) return end
			if not r then return end
			SC.Report(r)
			if r.state == "ok" or r.state == "unknown" then return end
			if not G.cv.enable:GetBool() then return end
			-- a player who picked the Lite renderer on purpose is not asked to install the shaders
			if r.state == "missing" and G.cv.rendermode and G.cv.rendermode:GetInt() == 2 then return end
			if (G.Lite and G.Lite.remix) or Dismissed(r) then return end
			chat.AddText(Color(255, 180, 80), "[GHM PhysBlood] ", color_white, "Shader files: " .. SC.Summary(r) .. " - ghmpb_shader_check for details.")
			SC.Popup(r)
		end
		step()
	end)
end)
