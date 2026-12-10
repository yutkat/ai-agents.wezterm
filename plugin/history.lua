local wezterm = require("wezterm")
local act = wezterm.action

-- Guard window (seconds) so transient focus during workspace switches does not
-- clobber the forward stack before the target pane activates.
local NAV_GUARD_SEC = 1

-- Creates a pane navigation history tracker wired to init.lua's helpers.
-- History is stored in wezterm.GLOBAL as "<cursor>:<id>,<id>,..." so it
-- survives config reloads without touching GLOBAL's table proxies.
return function(deps)
	local pane_utils = deps.pane
	local detect = deps.detect
	local pending_target = nil
	local pending_until = 0

	local function load_history()
		local raw = wezterm.GLOBAL.ai_agents_history
		if type(raw) ~= "string" or raw == "" then
			return { entries = {}, cursor = 0 }
		end
		local cursor_str, list_str = raw:match("^(%d+):(.*)$")
		local cursor = tonumber(cursor_str)
		if not cursor then
			return { entries = {}, cursor = 0 }
		end
		local entries = {}
		for num in list_str:gmatch("%d+") do
			table.insert(entries, tonumber(num))
		end
		if cursor > #entries then
			cursor = #entries
		end
		return { entries = entries, cursor = cursor }
	end

	local function save_history(state)
		if #state.entries == 0 then
			wezterm.GLOBAL.ai_agents_history = ""
			return
		end
		local parts = {}
		for i, id in ipairs(state.entries) do
			parts[i] = tostring(id)
		end
		wezterm.GLOBAL.ai_agents_history = tostring(state.cursor) .. ":" .. table.concat(parts, ",")
	end

	local function record(pane)
		if not pane then
			return
		end
		local ok, pane_id = pcall(function()
			return pane:pane_id()
		end)
		if not ok or not pane_id then
			return
		end

		if pending_target ~= nil then
			if pane_id == pending_target then
				pending_target = nil
				pending_until = 0
				return
			end
			if os.time() <= pending_until then
				return
			end
			pending_target = nil
			pending_until = 0
		end

		local state = load_history()
		if state.cursor > 0 and state.entries[state.cursor] == pane_id then
			return
		end

		while #state.entries > state.cursor do
			table.remove(state.entries)
		end
		table.insert(state.entries, pane_id)
		local limit = deps.config.history_limit
		while #state.entries > limit do
			table.remove(state.entries, 1)
		end
		state.cursor = #state.entries
		save_history(state)
	end

	-- Only focused windows record into history so background windows (e.g.
	-- scratchpads) do not ping-pong entries on periodic update-status ticks.
	local function record_focused(window, pane)
		if not window or not pane then
			return
		end
		local ok, focused = pcall(function()
			return window:is_focused()
		end)
		if ok and not focused then
			return
		end
		record(pane)
	end

	local function collect_live_panes()
		local map = {}
		for _, mux_win in ipairs(wezterm.mux.all_windows()) do
			local workspace = mux_win:get_workspace()
			for _, tab in ipairs(mux_win:tabs()) do
				for _, pane in ipairs(tab:panes()) do
					local ok, entry = pcall(function()
						local agent = detect.find_agent(pane)
						return {
							pane = pane,
							workspace = workspace,
							tab_title = pane_utils.tab_title(tab, pane),
							name = agent and agent.name or nil,
							dir = pane_utils.cwd_basename(pane),
						}
					end)
					if ok and entry then
						map[pane:pane_id()] = entry
					end
				end
			end
		end
		return map
	end

	-- Remove closed panes and collapse adjacent duplicates created by their removal.
	local function prune(state, live_map)
		local new_entries = {}
		local new_cursor = 0
		for i, id in ipairs(state.entries) do
			if live_map[id] then
				if #new_entries == 0 or new_entries[#new_entries] ~= id then
					table.insert(new_entries, id)
				end
				if i <= state.cursor then
					new_cursor = #new_entries
				end
			end
		end
		if #new_entries > 0 and new_cursor == 0 then
			new_cursor = 1
		end
		state.entries = new_entries
		state.cursor = new_cursor
	end

	local function activate_target(window, target_id, entry)
		pending_target = target_id
		pending_until = os.time() + NAV_GUARD_SEC
		pane_utils.activate(window, entry)
	end

	local function step(window, pane, delta)
		-- Skip recording while a back/forward jump is in flight so rapid taps
		-- advance from the cursor without clobbering the forward stack.
		if pending_target == nil or os.time() > pending_until then
			record(pane)
		end

		local state = load_history()
		local live_map = collect_live_panes()
		prune(state, live_map)

		local target_idx = state.cursor + delta
		if target_idx < 1 or target_idx > #state.entries then
			save_history(state)
			return
		end

		local target_id = state.entries[target_idx]
		local entry = live_map[target_id]
		if not entry then
			save_history(state)
			return
		end

		state.cursor = target_idx
		save_history(state)
		activate_target(window, target_id, entry)
	end

	local function go_back(window, pane)
		step(window, pane, -1)
	end

	local function go_forward(window, pane)
		step(window, pane, 1)
	end

	local function show(window, pane)
		record(pane)

		local state = load_history()
		local live_map = collect_live_panes()
		prune(state, live_map)
		save_history(state)

		-- Deduplicate panes: keep the cursor entry for the current pane and the
		-- most recent occurrence for every other pane.
		local keep_idx = {}
		if state.cursor >= 1 and state.cursor <= #state.entries then
			keep_idx[state.entries[state.cursor]] = state.cursor
		end
		for i = #state.entries, 1, -1 do
			local id = state.entries[i]
			if not keep_idx[id] then
				keep_idx[id] = i
			end
		end

		local choices = {}
		for i = #state.entries, 1, -1 do
			local id = state.entries[i]
			if keep_idx[id] == i then
				local entry = live_map[id]
				if entry then
					local marker = "←"
					if i == state.cursor then
						marker = "●"
					elseif i > state.cursor then
						marker = "→"
					end
					local head = entry.name and (marker .. " " .. entry.name) or marker
					table.insert(choices, { id = tostring(i), label = pane_utils.label(entry, head) })
				end
			end
		end

		if #choices <= 1 then
			window:toast_notification("ai-agents", "No navigation history", nil, 3000)
			return
		end

		window:perform_action(
			act.InputSelector({
				title = "Navigation History",
				choices = choices,
				fuzzy = true,
				action = wezterm.action_callback(function(inner_window, _inner_pane, id, _label)
					local idx = id and tonumber(id)
					if not idx then
						return
					end
					local fresh_state = load_history()
					local fresh_map = collect_live_panes()
					local target_id = fresh_state.entries[idx]
					local entry = target_id and fresh_map[target_id]
					if not entry then
						return
					end
					fresh_state.cursor = idx
					save_history(fresh_state)
					activate_target(inner_window, target_id, entry)
				end),
			}),
			pane
		)
	end

	return {
		record = record,
		record_focused = record_focused,
		go_back = go_back,
		go_forward = go_forward,
		show = show,
	}
end
