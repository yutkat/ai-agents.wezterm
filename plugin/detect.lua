local wezterm = require("wezterm")

-- Agent process and title-prefix state detection.
return function(deps)
	local pane_utils = deps.pane

	local function matches_name(agent, name)
		return name == agent.process or (agent.process_aliases and agent.process_aliases[name])
	end

	-- Versioned installs may keep the agent name only in comm or argv[0].
	local interpreters = { node = true, bun = true, bash = true }
	local function matches_process(agent, info)
		local argv = info.argv or {}
		local command = pane_utils.basename(argv[1])
		if
			matches_name(agent, pane_utils.basename(info.name))
			or matches_name(agent, command)
			or matches_name(agent, pane_utils.basename(info.executable))
		then
			return true
		end
		-- Only inspect the script and the first argument of an explicit wrapper.
		local i = 1
		if interpreters[command] then
			i = 2
			command = pane_utils.basename(argv[i])
			if command and matches_name(agent, command:gsub("%.[cm]?js$", "")) then
				return true
			end
		end
		return deps.config.wrappers[command] and matches_name(agent, pane_utils.basename(argv[i + 1]))
	end

	local function matches_tree(agent, info)
		if matches_process(agent, info) then
			return true
		end
		for _, child in pairs(info.children or {}) do
			if matches_tree(agent, child) then
				return true
			end
		end
		return false
	end

	local function find_agent(pane, foreground_only)
		local ok, info = pcall(function()
			return pane:get_foreground_process_info()
		end)
		if not ok or not info then
			return nil
		end
		local matches = foreground_only and matches_process or matches_tree
		for _, agent in ipairs(deps.config.agents) do
			if matches(agent, info) then
				return agent, info
			end
		end
	end

	-- A launcher and its child can have different working directories.
	local function agent_cwd(agent, info)
		for _, child in pairs(info.children or {}) do
			if matches_process(agent, child) then
				return agent_cwd(agent, child)
			end
		end
		return info.cwd
	end

	-- Never treat an editor or shell as an input target just because a child is an agent.
	local function foreground_agent(pane)
		local agent, info = find_agent(pane, true)
		if agent then
			return { name = agent.name, process = agent.process, pid = info.pid, cwd = agent_cwd(agent, info) }
		end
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
	local function hook_state(vars, pid)
		local value = vars.ai_agent_state or ""
		local owner, state = value:match("^(%d+):(%a+)$")
		if owner == tostring(pid) and hook_states[state] then
			return state
		end
	end

	local function title_state(title, agent)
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
		local agent, info = find_agent(pane)
		if agent == nil then
			return nil
		end
		local vars = pane:get_user_vars()
		local text = pane:get_title() or ""
		local state = hook_state(vars, info.pid)
		local title = title_state(text, agent)
		-- A question can appear mid-turn without firing a permission hook.
		if state == "busy" and title == "waiting" then
			state = "waiting"
		end
		-- A failed model request can be retried within the same turn.
		if state == "failed" and title == "busy" then
			state = "busy"
		end
		local usage
		if agent.name == "codex" then
			usage = deps.usage.from_title(text:sub(#pane_utils.clean_title(text) + 1))
		else
			usage = deps.usage.from_var(vars.ai_agent_usage, info.pid)
		end
		return agent.name, state or title, info.pid, usage
	end

	local function scan()
		local entries = {}
		for _, mux_win in ipairs(wezterm.mux.all_windows()) do
			local workspace = mux_win:get_workspace()
			for _, tab in ipairs(mux_win:tabs()) do
				for _, pane in ipairs(tab:panes()) do
					local ok, entry = pcall(function()
						local name, state, pid, usage = pane_state(pane)
						if name == nil then
							return nil
						end
						return {
							pane = pane,
							workspace = workspace,
							tab_title = pane_utils.tab_title(tab, pane),
							usage = usage,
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
		foreground_agent = foreground_agent,
		scan = scan,
	}
end
