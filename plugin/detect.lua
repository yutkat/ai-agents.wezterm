local wezterm = require("wezterm")

-- Agent process and title-prefix state detection.
return function(deps)
	local pane_utils = deps.pane

	-- Matches the agent's process name against the comm name, executable basename
	-- and argv[0] of a process, then of its descendants. The executable alone is
	-- not enough: version-managed installs resolve through symlinks (e.g.
	-- ~/.local/bin/claude -> .../versions/2.1.199), so only comm and argv[0] keep
	-- the invoked name. Descendants are checked because wrapper scripts that
	-- cannot exec (e.g. ones doing post-processing) leave the agent as a child.
	local function matches_process(agent, info)
		local candidates = { info.name, info.executable, info.argv and info.argv[1] }
		for _, candidate in pairs(candidates) do
			if pane_utils.basename(candidate) == agent.process then
				return true
			end
		end
		for _, child in pairs(info.children or {}) do
			if matches_process(agent, child) then
				return true
			end
		end
		return false
	end

	-- Returns the agent definition matching the pane's foreground process tree,
	-- or nil. Panes without process information (e.g. ssh/mux domains) have none.
	local function find_agent(pane)
		local ok, info = pcall(function()
			return pane:get_foreground_process_info()
		end)
		if not ok or info == nil then
			return nil
		end
		for _, agent in ipairs(deps.config.agents) do
			if matches_process(agent, info) then
				return agent
			end
		end
		return nil
	end

	-- patterns is a Lua pattern or a list of them.
	local function matches_any(text, patterns)
		if type(patterns) == "string" then
			patterns = { patterns }
		end
		for _, pattern in ipairs(patterns) do
			if text:find(pattern) then
				return true
			end
		end
		return false
	end

	-- The state comes from the title prefix only. Anything else (an idle prefix,
	-- titles disabled, tmux, or an agent without title patterns) means idle.
	local function title_state(pane, agent)
		local title = pane:get_title() or ""
		if agent.waiting_title and matches_any(title, agent.waiting_title) then
			return "waiting"
		end
		if agent.busy_title and matches_any(title, agent.busy_title) then
			return "busy"
		end
		return "idle"
	end

	local function pane_state(pane)
		local agent = find_agent(pane)
		if agent == nil then
			return nil
		end
		return agent.name, title_state(pane, agent)
	end

	local function scan()
		local entries = {}
		for _, mux_win in ipairs(wezterm.mux.all_windows()) do
			local workspace = mux_win:get_workspace()
			for _, tab in ipairs(mux_win:tabs()) do
				for _, pane in ipairs(tab:panes()) do
					local ok, entry = pcall(function()
						local name, state = pane_state(pane)
						if name == nil then
							return nil
						end
						return {
							pane = pane,
							workspace = workspace,
							tab_title = pane_utils.tab_title(tab, pane),
							name = name,
							state = state,
							dir = pane_utils.cwd_basename(pane),
						}
					end)
					if ok and entry then
						table.insert(entries, entry)
					end
				end
			end
		end
		return entries
	end

	return {
		find_agent = find_agent,
		scan = scan,
	}
end
