local wezterm = require("wezterm")

-- Display order of states in summary() and the selector. "done" is an idle
-- agent that finished while its pane was not seen.
local STATES = { "waiting", "done", "busy", "idle" }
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
	-- Per pane_id from the previous scan: { state, unread, since }. since orders
	-- transitions for jump_to_attention().
	local tracked = {}
	local transitions = 0

	-- Toasts on the focused GUI window, else the first one. No timeout, so the
	-- notification daemon's default applies.
	local function notify(message)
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

	-- Compares each entry's state with the previous scan: busy -> idle is
	-- "finished" and anything -> waiting "needs you", notified unless the pane is
	-- seen. A pane that finished unseen stays "done" until it is seen or leaves
	-- idle. Panes new to the scan (e.g. right after loading) never notify.
	local function track(entries)
		local seen = pane_utils.seen_panes()
		local new_tracked = {}
		for _, entry in ipairs(entries) do
			local id = entry.pane:pane_id()
			local prev = tracked[id]
			local current = { state = entry.state, unread = prev and prev.unread, since = prev and prev.since }
			local event = nil
			if prev == nil or prev.state ~= entry.state then
				transitions = transitions + 1
				current.since = transitions
				if prev and entry.state == "waiting" then
					event = "needs you"
				elseif prev and prev.state == "busy" and entry.state == "idle" then
					event = "finished"
					current.unread = true
				end
			end
			if seen[id] or entry.state ~= "idle" then
				current.unread = false
			end
			if event and not seen[id] and deps.config.notify then
				notify(pane_utils.label(entry, entry.name .. " " .. event))
			end
			if current.unread then
				entry.state = "done"
			end
			entry.since = current.since
			new_tracked[id] = current
		end
		tracked = new_tracked
	end

	local function scan()
		local entries = deps.detect.scan()
		track(entries)
		counts = {}
		for _, entry in ipairs(entries) do
			counts[entry.state] = (counts[entry.state] or 0) + 1
		end
		last_scan = os.time()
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
