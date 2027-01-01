local wezterm = require("wezterm")

local M = {}

M.config = {
	agents = {
		{
			name = "claude",
			icon = "",
			process = "claude",
			-- Title prefix while working: a spinner, or > in the alternate mode
			-- (✳ / * when idle). Multibyte characters cannot go in a [] class.
			busy_title = { "^◐ ", "^◑ ", "^> " },
		},
		{
			name = "codex",
			icon = "",
			process = "codex",
			-- With [tui] terminal_title including "spinner"/"activity" and
			-- tui.animations on: a braille spinner frame while working, and
			-- "[ ! ] Action Required" (blinking with "[ . ]") when blocked on the
			-- user. There is no idle prefix.
			busy_title = { "^⠋", "^⠙", "^⠹", "^⠸", "^⠼", "^⠴", "^⠦", "^⠧", "^⠇", "^⠏" },
			waiting_title = "^%[ [!.] %] Action Required",
		},
		{
			-- Antigravity CLI. It sets no title by itself; these match a custom
			-- window title script that prefixes "⠋ " while working and "? " while
			-- authenticating (see README).
			name = "antigravity",
			icon = "✦",
			process = "agy",
			busy_title = "^⠋ ",
			waiting_title = "^%? ",
			failed_title = "^! ",
		},
		{ name = "rovo", process = "rovo", process_aliases = { atlassian_cli_rovodev = true } },
	},
	icons = { waiting = "▲ ", failed = "✗ ", done = "✓ ", busy = "● ", idle = "○ " },
	scan_interval = 2,
	notify = true,
	backgrounds = {},
	history_limit = 100,
	wrappers = {},
}

function M.setup(opts)
	opts = opts or {}
	if opts.agents then
		M.config.agents = opts.agents
	end
	if opts.wrappers then
		M.config.wrappers = opts.wrappers
	end
	if opts.open_review then
		M.config.open_review = opts.open_review
	end
	if opts.icons then
		for state, icon in pairs(opts.icons) do
			M.config.icons[state] = icon
		end
	end
	if opts.scan_interval then
		M.config.scan_interval = opts.scan_interval
	end
	if opts.notify ~= nil then
		M.config.notify = opts.notify
	end
	if opts.backgrounds then
		for name, color in pairs(opts.backgrounds) do
			M.config.backgrounds[name] = color
		end
	end
	if opts.history_limit then
		M.config.history_limit = opts.history_limit
	end
end

-- Lua 5.4 passes the module path to loaders even when WezTerm disables debug.
local _, module_path = ...

-- Loads a sibling file next to plugin/init.lua without touching package.path,
-- avoiding module-name collisions and keeping reload/test instances fresh.
local function load_sibling(name)
	local source = debug and debug.getinfo and debug.getinfo(1, "S").source
	local path = module_path or (source and source:sub(1, 1) == "@" and source:sub(2))
	local dir = path and path:match("^(.*[/\\])")
	if not dir and wezterm.plugin and wezterm.plugin.list then
		for _, entry in ipairs(wezterm.plugin.list()) do
			if entry.url and entry.url:find("ai%-agents%.wezterm") then
				local sep = entry.plugin_dir:find("\\") and "\\" or "/"
				dir = entry.plugin_dir .. sep .. "plugin" .. sep
				break
			end
		end
	end
	return dofile((dir or "") .. name)
end

local pane_utils = load_sibling("pane.lua")
local usage = load_sibling("usage.lua")
local detect = load_sibling("detect.lua")({ config = M.config, pane = pane_utils, usage = usage })
local review = load_sibling("review.lua")({ config = M.config, pane = pane_utils, detect = detect })
local tint = load_sibling("tint.lua")({ config = M.config })
local tracker = load_sibling("tracker.lua")({
	config = M.config,
	pane = pane_utils,
	detect = detect,
	tint = tint,
	usage = usage,
})
local history = load_sibling("history.lua")({
	config = M.config,
	pane = pane_utils,
	detect = detect,
})
local selector = load_sibling("selector.lua")({
	pane = pane_utils,
	tracker = tracker,
	history = history,
})

-- update-status fires once per window, so the scan is throttled. Nothing is
-- drawn here: the status bar belongs to the user, who calls summary().
wezterm.on("update-status", function(window, pane)
	history.record_focused(window, pane)
	tracker.maybe_scan()
end)

M.foreground_agent = detect.foreground_agent
M.review_current = review.current
M.show_review_selector = review.select
M.summary = tracker.summary
M.usage = usage.summary
M.usage_data = usage.data
M.clean_title = pane_utils.clean_title
M.show_agent_selector = selector.show_agent_selector
M.jump_to_attention = selector.jump_to_attention
M.go_back = history.go_back
M.go_forward = history.go_forward
M.show_history = history.show

M.action = {
	ReviewCurrent = wezterm.action_callback(M.review_current),
	ShowReviewSelector = wezterm.action_callback(M.show_review_selector),
	ShowAgentSelector = wezterm.action_callback(M.show_agent_selector),
	JumpToAttention = wezterm.action_callback(M.jump_to_attention),
	GoBack = wezterm.action_callback(M.go_back),
	GoForward = wezterm.action_callback(M.go_forward),
	ShowHistory = wezterm.action_callback(M.show_history),
}

return M
