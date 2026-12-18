local wezterm = require("wezterm")
local act = wezterm.action

local function duration(seconds)
	if seconds < 60 then
		return seconds .. "s"
	elseif seconds < 3600 then
		return math.floor(seconds / 60) .. "m"
	elseif seconds < 86400 then
		return math.floor(seconds / 3600) .. "h"
	end
	return math.floor(seconds / 86400) .. "d"
end

-- Interactive agent selector popup and jump-to-attention action.
return function(deps)
	local pane_utils = deps.pane
	local tracker = deps.tracker
	local history = deps.history

	local function show_agent_selector(window, pane)
		local entries = tracker.scan()
		if #entries == 0 then
			window:toast_notification("wezterm", "No agent panes found", nil, 3000)
			return
		end
		for i, entry in ipairs(entries) do
			entry.index = i
		end
		table.sort(entries, function(a, b)
			if tracker.RANK[a.state] ~= tracker.RANK[b.state] then
				return tracker.RANK[a.state] < tracker.RANK[b.state]
			end
			return a.index < b.index
		end)
		local choices = {}
		local by_id = {}
		for _, entry in ipairs(entries) do
			local id = tostring(entry.pane:pane_id())
			by_id[id] = entry
			local head = tracker.icon_for(entry.state) .. " " .. entry.name .. "  " .. duration(entry.elapsed)
			if entry.usage and entry.usage ~= "" then
				head = head .. "  " .. entry.usage
			end
			table.insert(choices, { id = id, label = pane_utils.label(entry, head) })
		end
		window:perform_action(
			act.InputSelector({
				title = "Agents",
				choices = choices,
				fuzzy = true,
				action = wezterm.action_callback(function(inner_window, _inner_pane, id, _label)
					local entry = id and by_id[id]
					if entry then
						history.record(pane)
						pane_utils.activate(inner_window, entry)
						history.record(entry.pane)
					end
				end),
			}),
			pane
		)
	end

	-- Activates the agent pane needing attention: waiting, failed, then done; the
	-- earliest transition first among equals.
	local function jump_to_attention(window, pane)
		local best = nil
		for _, entry in ipairs(tracker.scan()) do
			if entry.state == "waiting" or entry.state == "failed" or entry.state == "done" then
				if
					best == nil
					or tracker.RANK[entry.state] < tracker.RANK[best.state]
					or (entry.state == best.state and entry.since < best.since)
				then
					best = entry
				end
			end
		end
		if best == nil then
			window:toast_notification("ai-agents", "No agents need attention", nil, 3000)
			return
		end
		history.record(pane)
		pane_utils.activate(window, best)
		history.record(best.pane)
	end

	return {
		show_agent_selector = show_agent_selector,
		jump_to_attention = jump_to_attention,
	}
end
