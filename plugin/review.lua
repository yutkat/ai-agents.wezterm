local wezterm = require("wezterm")
local act = wezterm.action

-- Git runs only on explicit review actions. The caller chooses the editor.
return function(deps)
	local foreground_agent = deps.detect.foreground_agent
	local pane_utils = deps.pane

	local function notify(window, message)
		window:toast_notification("Agent review", message, nil, 3000)
	end

	-- get_pane raises if the pane has closed since the selector opened.
	local function live_pane(id)
		local ok, pane = pcall(wezterm.mux.get_pane, tonumber(id))
		return ok and pane or nil
	end

	local function worktree(agent)
		if not agent or not agent.cwd or agent.cwd == "" then
			return
		end
		local ok, root = wezterm.run_child_process({ "git", "-C", agent.cwd, "rev-parse", "--show-toplevel" })
		if ok then
			return (root:gsub("\n$", ""))
		end
	end

	local function changes(root)
		local ok, status = wezterm.run_child_process({
			"git",
			"--no-optional-locks",
			"-C",
			root,
			"status",
			"--porcelain",
			"--untracked-files=all",
		})
		if not ok then
			return "status unavailable"
		end
		if status == "" then
			return "clean"
		end
		local files, untracked = 0, 0
		for line in status:gmatch("[^\n]+") do
			files = files + 1
			if line:sub(1, 2) == "??" then
				untracked = untracked + 1
			end
		end
		local summary = files == 1 and "1 file" or files .. " files"
		local diff_ok, diff =
			wezterm.run_child_process({ "git", "-C", root, "diff", "--no-ext-diff", "--numstat", "HEAD", "--" })
		if diff_ok then
			local added, removed = 0, 0
			for a, d in diff:gmatch("(%d+)\t(%d+)\t") do
				added, removed = added + tonumber(a), removed + tonumber(d)
			end
			summary = string.format("+%d -%d  %s", added, removed, summary)
		end
		if untracked > 0 then
			summary = summary .. "  ?" .. untracked
		end
		return summary
	end

	local function open(window, pane, agent, root)
		local review = deps.config.open_review(window, root)
		if not review then
			return
		end
		-- Bind feedback to the original job, even if the user switches tabs.
		local targets = wezterm.GLOBAL.ai_agents_reviews or {}
		for id in pairs(targets) do
			if not live_pane(id) then
				targets[id] = nil
			end
		end
		targets[tostring(review:pane_id())] = { pane = pane:pane_id(), pid = agent.pid }
		wezterm.GLOBAL.ai_agents_reviews = targets
	end

	local function current(window, pane)
		local agent = foreground_agent(pane)
		if not agent or not deps.config.open_review then
			return false
		end
		local root = worktree(agent)
		if not root then
			notify(window, "Agent is outside a Git worktree")
		else
			open(window, pane, agent, root)
		end
		return true
	end

	local function select_review(window, pane)
		if not deps.config.open_review then
			return notify(window, "Configure open_review to review changes")
		end
		local choices, jobs, stats = {}, {}, {}
		for _, win in ipairs(wezterm.mux.all_windows()) do
			for _, tab in ipairs(win:tabs()) do
				for _, p in ipairs(tab:panes()) do
					local agent = foreground_agent(p)
					local root = worktree(agent)
					if root then
						stats[root] = stats[root] or changes(root)
						local id = tostring(p:pane_id())
						local dir = root
						local home = wezterm.home_dir
						if home and root:sub(1, #home + 1) == home .. "/" then
							dir = "~" .. root:sub(#home + 1)
						end
						local label = pane_utils.label({
							dir = dir,
							workspace = win:get_workspace(),
							tab_title = pane_utils.tab_title(tab, p),
						}, agent.name .. "  " .. stats[root])
						table.insert(choices, { id = id, label = label })
						jobs[id] = agent.pid
					end
				end
			end
		end
		if #choices == 0 then
			return notify(window, "No agents in Git worktrees")
		end
		window:perform_action(
			act.InputSelector({
				title = "Review uncommitted changes",
				fuzzy = true,
				choices = choices,
				action = wezterm.action_callback(function(w, _, id)
					if not id then
						return
					end
					local target = live_pane(id)
					local agent = target and foreground_agent(target)
					local root = worktree(agent)
					if not root or agent.pid ~= jobs[id] then
						return notify(w, "Agent is no longer available")
					end
					open(w, target, agent, root)
				end),
			}),
			pane
		)
	end

	wezterm.on("user-var-changed", function(window, pane, name, value)
		if name ~= "agent_review_line" or not deps.config.open_review then
			return
		end
		local target = (wezterm.GLOBAL.ai_agents_reviews or {})[tostring(pane:pane_id())]
		if not target or value:find("%c") then
			return
		end
		window:perform_action(
			act.PromptInputLine({
				description = "Review " .. value,
				action = wezterm.action_callback(function(w, _, comment)
					if not comment or not comment:find("%S") then
						return
					end
					local dest = live_pane(target.pane)
					local agent = dest and foreground_agent(dest)
					if not agent or agent.pid ~= target.pid then
						return notify(w, "Original agent exited. Nothing pasted.")
					end
					dest:send_paste(value .. " " .. comment:gsub("%c", " "))
					pane_utils.activate(w, { pane = dest, workspace = dest:window():get_workspace() })
				end),
			}),
			pane
		)
	end)

	return { current = current, select = select_review }
end
