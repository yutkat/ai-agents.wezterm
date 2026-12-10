local wezterm = require("wezterm")

-- Tints agent panes per config.backgrounds with OSC 11 and resets them with
-- OSC 111 once they stop being agent panes. Tinted panes are kept in
-- wezterm.GLOBAL so a config reload does not lose them, stored as a JSON
-- string to avoid iterating GLOBAL's table proxies.
return function(deps)
	local function update(entries)
		local ok, tinted = pcall(wezterm.json_parse, wezterm.GLOBAL.ai_agents_tinted)
		if not ok or type(tinted) ~= "table" then
			tinted = {}
		end
		local wanted = {}
		for _, entry in ipairs(entries) do
			local color = deps.config.backgrounds[entry.name]
			if color then
				local id = tostring(entry.pane:pane_id())
				wanted[id] = true
				if tinted[id] ~= color then
					pcall(function()
						entry.pane:inject_output("\27]11;" .. color .. "\27\\")
					end)
					tinted[id] = color
				end
			end
		end
		for id in pairs(tinted) do
			if not wanted[id] then
				pcall(function()
					local pane = wezterm.mux.get_pane(tonumber(id))
					if pane then
						pane:inject_output("\27]111\27\\")
					end
				end)
				tinted[id] = nil
			end
		end
		wezterm.GLOBAL.ai_agents_tinted = wezterm.json_encode(tinted)
	end

	return {
		update = update,
	}
end
