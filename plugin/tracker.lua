local wezterm = require("wezterm")

local STATES = { "waiting", "failed", "done", "busy", "idle" }
local RANK = {}
for i, state in ipairs(STATES) do
	RANK[state] = i
end

-- Tracks state transitions across scans, dispatches notifications, updates
-- pane tints and builds status bar summaries.
return function(deps)
	local pane_utils = deps.pane
	-- Results of the last scan, read by summary().
	local counts = {}
	local last_scan = nil
	-- Keep transition order independent of wall time for jump_to_attention().
	local tracked = {}
	local transitions = 0

	-- Toasts on the focused GUI window, else the first one. No timeout, so the
	-- notification daemon's default applies.
	local function notify(pane, message)
		if type(deps.config.notify) == "function" and pcall(deps.config.notify, pane, message) then
			return
		end
		pcall(function()
			local windows = wezterm.gui.gui_windows()
			local target = windows[1]
			for _, window in ipairs(windows) do
				if window:is_focused() then
					target = window
				end
			end
			if target then
				target:toast_notification("ai-agents", message, nil)
			end
		end)
	end

	-- Keep raw state separate from unread results so a persistent hook
	-- value does not re-notify after the pane has been seen.
	local function track(entries, now)
		local seen = pane_utils.seen_panes()
		local new_tracked = {}
		for _, entry in ipairs(entries) do
			local id = entry.pane:pane_id()
			local prev = tracked[id]
			if prev and prev.pid ~= entry.pid then
				prev = nil
			end
			local current =
				{ pid = entry.pid, state = entry.state, unread = prev and prev.unread, since = prev and prev.since }
			local event = nil
			if prev == nil or prev.state ~= entry.state then
				transitions = transitions + 1
				current.since = transitions
				current.unread = nil
				if entry.state == "waiting" then
					event = "needs you"
				elseif entry.state == "failed" then
					event = "failed"
					current.unread = "failed"
				elseif prev and (entry.state == "done" or (prev.state == "busy" and entry.state == "idle")) then
					event = "finished"
					current.unread = "done"
				end
			end
			if seen[id] then
				current.unread = nil
			end
			if prev and event and not seen[id] and deps.config.notify then
				notify(entry.pane, pane_utils.label(entry, entry.name .. " " .. event))
			end
			if entry.state ~= "waiting" and entry.state ~= "busy" then
				entry.state = current.unread or "idle"
			end
			-- Reading a result changes the visible state without changing the hook.
			current.visible = entry.state
			current.started_at = prev and prev.visible == entry.state and prev.started_at or now
			entry.elapsed = math.max(0, now - current.started_at)
			entry.since = current.since
			new_tracked[id] = current
		end
		tracked = new_tracked
	end

	local function scan()
		local entries = deps.detect.scan()
		last_scan = os.time()
		track(entries, last_scan)
		deps.usage.update(entries, deps.config.agents, last_scan)
		counts = {}
		for _, entry in ipairs(entries) do
			counts[entry.state] = (counts[entry.state] or 0) + 1
		end
		deps.tint.update(entries)
		return entries
	end

	local function maybe_scan()
		if last_scan and os.time() - last_scan < deps.config.scan_interval then
			return
		end
		scan()
	end

	-- Icons are trimmed: summary() and the selector add their own spacing.
	local function icon_for(state, opts)
		local icons = opts and opts.icons
		local icon = (icons and icons[state]) or deps.config.icons[state]
		return (icon:gsub("%s+$", ""))
	end

	-- Returns the non-zero agent counts per state (e.g. "▲1 ●1 ○2") for use in a
	-- status bar, or "" when there are no agents.
	local function summary(opts)
		local parts = {}
		for _, state in ipairs(STATES) do
			if counts[state] then
				table.insert(parts, icon_for(state, opts) .. counts[state])
			end
		end
		return table.concat(parts, " ")
	end

	return {
		STATES = STATES,
		RANK = RANK,
		scan = scan,
		maybe_scan = maybe_scan,
		icon_for = icon_for,
		summary = summary,
	}
end
