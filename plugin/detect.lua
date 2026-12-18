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
				return agent, info.pid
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

	local hook_states = { busy = true, waiting = true, done = true, failed = true, interrupted = true }

	-- User variables outlive the foreground process, even across config reloads.
	local function hook_state(pane, pid)
		local value = pane:get_user_vars().ai_agent_state or ""
		local owner, state = value:match("^(%d+):(%a+)$")
		if owner == tostring(pid) and hook_states[state] then
			return state
		end
	end

	local function title_state(pane, agent)
		local title = pane:get_title() or ""
		if agent.waiting_title and matches_any(title, agent.waiting_title) then
			return "waiting"
		end
		if agent.failed_title and matches_any(title, agent.failed_title) then
			return "failed"
		end
		if agent.busy_title and matches_any(title, agent.busy_title) then
			return "busy"
		end
		return "idle"
	end

	local function pane_state(pane)
		local agent, pid = find_agent(pane)
		if agent == nil then
			return nil
		end
		local state = hook_state(pane, pid)
		local title = title_state(pane, agent)
		-- A question can appear mid-turn without firing a permission hook.
		if state == "busy" and title == "waiting" then
			state = "waiting"
		end
		-- A failed model request can be retried within the same turn.
		if state == "failed" and title == "busy" then
			state = "busy"
		end
		return agent.name, state or title, pid
	end

	local function scan()
		local entries = {}
		for _, mux_win in ipairs(wezterm.mux.all_windows()) do
			local workspace = mux_win:get_workspace()
			for _, tab in ipairs(mux_win:tabs()) do
				for _, pane in ipairs(tab:panes()) do
					local ok, entry = pcall(function()
						local name, state, pid = pane_state(pane)
						if name == nil then
							return nil
						end
						return {
							pane = pane,
							workspace = workspace,
							tab_title = pane_utils.tab_title(tab, pane),
							name = name,
							pid = pid,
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
