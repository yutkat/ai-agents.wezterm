-- Runs the plugin against a fake wezterm module: lua test/run.lua
local root = (arg and arg[0] or ""):match("^(.*)/test/run%.lua$") or "."
local fake = dofile(root .. "/test/fake_wezterm.lua")

local tests = {}
local function test(name, fn)
	table.insert(tests, { name = name, fn = fn })
end

local function show(value)
	if type(value) == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

local function eq(actual, expected, what)
	if actual ~= expected then
		error(string.format("%s: expected %s, got %s", what or "value", show(expected), show(actual)), 2)
	end
end

local function same(actual, expected, what)
	for key, value in pairs(expected) do
		if actual[key] ~= value then
			error(string.format("%s[%s]: expected %s, got %s", what, show(key), show(value), show(actual[key])), 2)
		end
	end
	for key, value in pairs(actual) do
		if expected[key] == nil then
			error(string.format("%s[%s]: unexpected %s", what, show(key), show(value)), 2)
		end
	end
end

-- Loads a fresh plugin instance; windows as in fake.new.
local function load_plugin(windows, globals)
	local wezterm = fake.new(windows, globals)
	package.loaded.wezterm = nil
	package.preload.wezterm = function()
		return wezterm
	end
	local plugin = dofile(root .. "/plugin/init.lua")
	return plugin, wezterm
end

-- One window in the "default" workspace with one tab per pane.
local function tab_per_pane(panes)
	local tabs = {}
	for _, pane in ipairs(panes) do
		table.insert(tabs, { id = pane.id, panes = { pane } })
	end
	return { { workspace = "default", tabs = tabs } }
end

-- Distinct icons so the selector label reveals each pane's state.
local STATE_ICONS = { waiting = "W ", failed = "F ", done = "D ", busy = "B ", idle = "I " }
local STATE_BY_ICON = { W = "waiting", F = "failed", D = "done", B = "busy", I = "idle" }

-- Runs a fresh scan through the selector; returns pane_id -> "state:name".
local function states(plugin)
	plugin.setup({ icons = STATE_ICONS })
	local window = fake.window()
	plugin.show_agent_selector(window, nil)
	local result = {}
	local action = window.actions[1]
	if action then
		for _, choice in ipairs(action.action.InputSelector.choices) do
			local icon, name = choice.label:match("^(%S+) (%S+)")
			result[tonumber(choice.id)] = STATE_BY_ICON[icon] .. ":" .. name
		end
	end
	return result
end

local function selector_labels(plugin)
	local window = fake.window()
	plugin.show_agent_selector(window, nil)
	local labels = {}
	for _, choice in ipairs(window.actions[1].action.InputSelector.choices) do
		labels[tonumber(choice.id)] = choice.label
	end
	return labels, window
end

local VERSIONED = "/home/u/.local/share/claude/versions/2.1.199"

-- Process detection

test("matches the comm name of a version-managed install", function()
	local info = fake.process("claude", { VERSIONED })
	info.executable = VERSIONED
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = info }) }))
	same(states(plugin), { [1] = "idle:claude" }, "states")
end)

test("matches argv[0] when comm differs", function()
	local info = fake.process("2.1.199", { "claude", "--resume" })
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = info }) }))
	same(states(plugin), { [1] = "idle:claude" }, "states")
end)

test("matches an agent running as a descendant of a wrapper", function()
	local wrapper = fake.process(
		"bash",
		{ "bash", "/home/u/.local/bin/agent-run", "claude" },
		{ [42] = fake.process("claude") }
	)
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = wrapper }) }))
	same(states(plugin), { [1] = "idle:claude" }, "states")
end)

test("detects the Antigravity CLI by its agy command", function()
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = fake.process("agy"), title = "agy" }) }))
	same(states(plugin), { [1] = "idle:antigravity" }, "states")
end)

test("detects Rovo CLI and its running binary as one agent", function()
	local plugin, wezterm = load_plugin(tab_per_pane({
		fake.pane({ id = 1, info = fake.process("rovo") }),
		fake.pane({ id = 2, info = fake.process("atlassian_cli_rovodev") }),
		fake.pane({ id = 3, info = fake.process("acli", { "acli", "jira" }) }),
		fake.pane({ id = 4, info = fake.process("nvim", { "nvim", "atlassian_cli_rovodev" }) }),
		fake.pane({ id = 5, info = fake.process("rovo-helper") }),
	}))
	same(states(plugin), { [1] = "idle:rovo", [2] = "idle:rovo" }, "states")
	wezterm.emit("update-status")
	eq(plugin.usage(), "rovo --%")
end)

test("uses the Rovo launcher PID and the running binary's directory", function()
	local child = fake.process("atlassian_cli_rovodev")
	child.pid, child.cwd = 11, "/work/repo"
	local launcher = fake.process("rovo", nil, { [11] = child })
	launcher.pid, launcher.cwd = 10, "/work"
	local pane = fake.pane({ id = 1, info = launcher })
	local plugin = load_plugin(tab_per_pane({ pane }))
	same(plugin.foreground_agent(pane), { name = "rovo", process = "rovo", pid = 10, cwd = "/work/repo" }, "job")
	pane.info = child
	same(plugin.foreground_agent(pane), { name = "rovo", process = "rovo", pid = 11, cwd = "/work/repo" }, "binary")
end)

test("does not match an agent name in an editor's arguments", function()
	local nvim = fake.process("nvim", { "nvim", "codex.md" })
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = nvim }) }))
	same(states(plugin), {}, "states")
end)

test("ignores panes without process information", function()
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, title = "✳ Claude Code" }) }))
	same(states(plugin), {}, "states")
end)

test("foreground agent follows configured wrappers and uses the agent directory with the job PID", function()
	local child = fake.process("codex")
	child.cwd = "/work/repo"
	local node = fake.process("node", { "node", "/bin/codex.js" }, { [12] = child })
	local wrapper = fake.process("bash", { "bash", "/bin/agent-run", "codex" }, { [11] = node })
	wrapper.pid, wrapper.cwd = 10, "/work"
	local pane = fake.pane({ id = 1, info = wrapper })
	local plugin = load_plugin(tab_per_pane({ pane }))
	eq(plugin.foreground_agent(pane), nil, "unknown wrapper")
	plugin.setup({ wrappers = { ["agent-run"] = true } })
	same(plugin.foreground_agent(pane), { name = "codex", process = "codex", pid = 10, cwd = "/work/repo" }, "job")
	pane.info = node
	eq(plugin.foreground_agent(pane).name, "codex", "npm script")
	pane.info = fake.process("nvim", { "nvim", "codex" }, { [12] = child })
	eq(states(plugin)[1], "idle:codex", "descendant is tracked")
	eq(plugin.foreground_agent(pane), nil, "editor is not a target")
end)

test("foreground agent respects custom process names", function()
	local pane = fake.pane({ id = 1, info = fake.process("agy") })
	local plugin = load_plugin(tab_per_pane({ pane }))
	eq(plugin.foreground_agent(pane).name, "antigravity")
	plugin.setup({ agents = { { name = "custom", process = "other" } } })
	eq(plugin.foreground_agent(pane), nil)
	pane.info = fake.process("other")
	eq(plugin.foreground_agent(pane).name, "custom")
end)

-- Title states

local function claude_pane(id, title)
	return fake.pane({ id = id, info = fake.process("claude"), title = title })
end

local function codex_pane(id, title)
	return fake.pane({ id = id, info = fake.process("codex"), title = title })
end

test("reads claude's busy title prefixes; anything else is idle", function()
	local titles = { "◐ x", "◑ x", "> x", "✳ x", "* x", "plain title" }
	local panes = {}
	for i, title in ipairs(titles) do
		table.insert(panes, claude_pane(i, title))
	end
	local plugin = load_plugin(tab_per_pane(panes))
	same(states(plugin), {
		[1] = "busy:claude",
		[2] = "busy:claude",
		[3] = "busy:claude",
		[4] = "idle:claude",
		[5] = "idle:claude",
		[6] = "idle:claude",
	}, "states")
end)

test("reads codex's spinner and Action Required title prefixes", function()
	local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
	local panes = {}
	local expected = {}
	for i, frame in ipairs(frames) do
		table.insert(panes, codex_pane(i, frame .. " my-thread | proj"))
		expected[i] = "busy:codex"
	end
	table.insert(panes, codex_pane(11, "[ ! ] Action Required | proj"))
	table.insert(panes, codex_pane(12, "[ . ] Action Required"))
	table.insert(panes, codex_pane(13, "my-thread | proj"))
	expected[11] = "waiting:codex"
	expected[12] = "waiting:codex"
	expected[13] = "idle:codex"
	local plugin = load_plugin(tab_per_pane(panes))
	same(states(plugin), expected, "states")
end)

test("reads the antigravity title script's prefixes", function()
	local titles = { "⠋ agy:proj", "? agy:proj", "! agy:proj", "agy:proj" }
	local panes = {}
	for i, title in ipairs(titles) do
		table.insert(panes, fake.pane({ id = i, info = fake.process("agy"), title = title }))
	end
	local plugin = load_plugin(tab_per_pane(panes))
	same(states(plugin), {
		[1] = "busy:antigravity",
		[2] = "waiting:antigravity",
		[3] = "failed:antigravity",
		[4] = "idle:antigravity",
	}, "states")
end)

test("checks waiting_title before busy_title on any agent", function()
	local plugin = load_plugin(tab_per_pane({
		fake.pane({ id = 1, info = fake.process("myagent"), title = "! busy" }),
	}))
	plugin.setup({
		agents = { { name = "myagent", process = "myagent", busy_title = "busy", waiting_title = "^!" } },
	})
	same(states(plugin), { [1] = "waiting:myagent" }, "states")
end)

test("detects custom agents and counts them as idle without title patterns", function()
	local plugin = load_plugin(tab_per_pane({
		fake.pane({ id = 1, info = fake.process("opencode"), title = "⠋ working" }),
		fake.pane({ id = 2, info = fake.process("gemini"), title = "◐ x" }),
	}))
	same(states(plugin), {}, "not detected by default")
	plugin.setup({ agents = { { name = "opencode", process = "opencode" } } })
	same(states(plugin), { [1] = "idle:opencode" }, "states")
end)

-- Status summary

local function summary_windows()
	return tab_per_pane({
		claude_pane(1, "◐ x"),
		codex_pane(2, "[ ! ] Action Required"),
		claude_pane(3, "✳ x"),
		codex_pane(4, "my-thread"),
		fake.pane({ id = 5, info = fake.process("zsh") }),
	})
end

test("summarizes every non-zero state count in order", function()
	local plugin, wezterm = load_plugin(summary_windows())
	wezterm.emit("update-status")
	eq(plugin.summary(), "▲1 ●1 ○2", "summary")
end)

test("applies icon overrides per call and via setup", function()
	local plugin, wezterm = load_plugin(summary_windows())
	wezterm.emit("update-status")
	eq(plugin.summary({ icons = { busy = "B  " } }), "▲1 B1 ○2", "per-call override is trimmed")
	plugin.setup({ icons = { waiting = "!" } })
	eq(plugin.summary(), "!1 ●1 ○2", "setup override merged with the defaults")
end)

test("returns an empty summary before any scan or without agents", function()
	local plugin, wezterm = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = fake.process("zsh") }) }))
	eq(plugin.summary(), "", "summary before scan")
	wezterm.emit("update-status")
	eq(plugin.summary(), "", "summary without agents")
end)

-- Usage

test("converts Codex limits to used percentages and keeps task and action titles", function()
	local pane = codex_pane(1, "⠋ Fix login | proj | Context 18% used | 5h 75% left | weekly 0% left")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	wezterm.emit("update-status")
	eq(plugin.usage(pane), "25% │ ctx:18%")
	local data = plugin.usage_data(pane)
	eq(data.context, 18)
	eq(data.agents[1].name, "codex")
	eq(data.agents[1].icon, "")
	same(data.agents[1].limits[1], { label = "5h", used = 25 }, "primary")
	same(data.agents[1].limits[2], { label = "7d", used = 100 }, "weekly")
	data.agents[1].limits[1].used = 99
	eq(plugin.usage(), "25%", "custom formatters cannot change the cached limits")
	eq(plugin.clean_title(pane.title), "⠋ Fix login | proj")
	eq(plugin.clean_title("project | weekly check"), "project | weekly check")
	eq(plugin.summary(), "●1")
	pane.title = "[ ! ] Action Required | proj | weekly 100% left"
	local labels = selector_labels(plugin)
	eq(labels[1], "▲ codex  0s  7d:0%  default: [ ! ] Action Required | proj")
	eq(plugin.usage(pane), "0%")
	pane.title = "proj | Context 0% used"
	selector_labels(plugin)
	eq(plugin.usage(pane), "--% │ ctx:0%")
	eq(plugin.usage(), "--%")
	eq(#plugin.usage_data().agents, 0)
	eq(plugin.usage_data(pane).context, 0)
	eq(plugin.usage_data().context, nil)
end)

test("shows one placeholder until a quota arrives and removes it when the last agent exits", function()
	local first = codex_pane(1, "project")
	local second = codex_pane(2, "project | Context 45% used")
	local windows = tab_per_pane({ first, second })
	local plugin, wezterm = load_plugin(windows)
	wezterm.emit("update-status")
	eq(plugin.usage(), "--%")
	eq(plugin.usage(second), "--% │ ctx:45%")
	second.title = "project | 5h 100% left"
	selector_labels(plugin)
	eq(plugin.usage(), "0%")
	table.remove(windows[1].tabs, 2)
	selector_labels(plugin)
	eq(plugin.usage(), "--%")
	first.info = fake.process("zsh")
	plugin.show_agent_selector(fake.window(), nil)
	eq(plugin.usage(), "")
end)

test("combines shared windows once, keeping context and selector usage per pane", function()
	local a = codex_pane(1, "x | Context 12% used | 5h 80% left | weekly 55% left")
	local b = codex_pane(2, "y | Context 34% used | 5h 70% left")
	local windows = tab_per_pane({ a, b })
	windows[1].tabs[2].title = "manual"
	local plugin = load_plugin(windows)
	local labels = selector_labels(plugin)
	eq(plugin.usage(a), "30% │ ctx:12%")
	eq(plugin.usage(b), "30% │ ctx:34%")
	eq(#plugin.usage_data().agents, 1)
	eq(plugin.usage_data().agents[1].limits[2].used, 45)
	eq(labels[1], "○ codex  0s  5h:20% 7d:45% ctx:12%  default: x")
	eq(labels[2], "○ codex  0s  5h:30% ctx:34%  default: manual")
	table.remove(windows[1].tabs, 2)
	selector_labels(plugin)
	eq(plugin.usage(b), "20%")
end)

test("orders usage by configured agent and prefers 5h over earlier labels", function()
	local agy = fake.pane({ id = 1, info = fake.process("agy") })
	local codex = codex_pane(2, "x | 5h 80% left")
	local claude = claude_pane(3, "session")
	local plugin, wezterm = load_plugin(tab_per_pane({ agy, codex, claude }))
	eq(#plugin.usage_data().agents, 0)
	agy.info.pid, claude.info.pid = 11, 12
	agy.user_vars.ai_agent_usage, claude.user_vars.ai_agent_usage = "agy", "claude"
	local parse = wezterm.json_parse
	wezterm.json_parse = function(raw)
		if raw == "agy" then
			return { pid = "11", limits = { { label = "gemini-weekly", used = 6 } } }
		elseif raw == "claude" then
			return { pid = "12", limits = { { label = "1h", used = 55 }, { label = "5h", used = 34 } } }
		end
		return parse(raw)
	end
	wezterm.emit("update-status")
	eq(plugin.usage(), "34% 20% ✦6%")
	eq(plugin.usage_data().agents[1].limits[2].label, "1h")
	codex.title = "x | Context 45% used"
	selector_labels(plugin)
	eq(plugin.usage(), "34% --% ✦6%")
	codex.title = "x | 5h 80% left"
	plugin.setup({
		agents = { { name = "custom", process = "agy" }, { name = "codex", process = "codex", icon = "X" } },
	})
	selector_labels(plugin)
	eq(plugin.usage(), "custom 6% X20%")
end)

test("expires reported windows and rejects stale jobs and malformed usage", function()
	local now = 1000
	-- selene: allow(incorrect_standard_library_use)
	os.time = function()
		return now
	end
	local pane = claude_pane(1, "✳ session")
	pane.info.pid = 42
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	plugin.setup({ scan_interval = 1 })
	local parse = wezterm.json_parse
	wezterm.json_parse = function(raw)
		if raw == "usage" then
			return {
				pid = "42",
				context = 21.8,
				limits = {
					{ label = "5h", used = 42.3, reset = 5200 },
					{ label = "7d", used = 0, reset = 181000 },
					{ label = "bad", used = 500 },
					{ label = "bad\nlabel", used = 50 },
					"invalid",
				},
			}
		end
		return parse(raw)
	end
	pane.user_vars.ai_agent_usage = "usage"
	wezterm.emit("update-status")
	eq(plugin.usage(pane), "42% │ ctx:22%")
	local limits = plugin.usage_data().agents[1].limits
	eq(#limits, 2)
	same(limits[1], { label = "5h", used = 42, reset = 5200 }, "reported limit")
	eq(selector_labels(plugin)[1], "○ claude  0s  5h:42%(1h10m) 7d:0%(2d02h) ctx:22%  default: ✳ session")
	now = 5199
	wezterm.emit("update-status")
	eq(plugin.usage(), "42%")
	eq(selector_labels(plugin)[1], "○ claude  1h  5h:42%(1m) 7d:0%(2d00h) ctx:22%  default: ✳ session")
	now = 5200
	wezterm.emit("update-status")
	eq(plugin.usage(), "0%")
	eq(#plugin.usage_data().agents[1].limits, 1)
	eq(plugin.usage_data().agents[1].limits[1].reset, 181000)
	now = 181000
	wezterm.emit("update-status")
	eq(plugin.usage(), "--%")
	pane.info.pid = 43
	selector_labels(plugin)
	eq(plugin.usage(pane), "--%")
	eq(#plugin.usage_data(pane).agents, 0)
	pane.user_vars.ai_agent_usage = "invalid"
	selector_labels(plugin)
	eq(plugin.usage(pane), "--%")
	eq(plugin.summary(), "○1")
end)

-- update-status throttling

test("throttles update-status scans by scan_interval", function()
	local now = 100
	-- The plugin calls os.time() at scan time; the runner restores it.
	-- selene: allow(incorrect_standard_library_use)
	os.time = function()
		return now
	end
	local windows = tab_per_pane({ fake.pane({ id = 1, info = fake.process("claude"), title = "◐ x" }) })
	local plugin, wezterm = load_plugin(windows)
	wezterm.emit("update-status")
	eq(plugin.summary(), "●1", "first scan")

	table.insert(windows[1].tabs, {
		id = 2,
		panes = { fake.pane({ id = 2, info = fake.process("claude"), title = "◐ x" }) },
	})
	wezterm.emit("update-status")
	eq(plugin.summary(), "●1", "same second: throttled")
	now = 101
	wezterm.emit("update-status")
	eq(plugin.summary(), "●1", "one second: still throttled")
	now = 102
	wezterm.emit("update-status")
	eq(plugin.summary(), "●2", "two seconds: rescanned")

	plugin.setup({ scan_interval = 5 })
	windows[1].tabs[2].panes[1].title = "✳ x"
	now = 106
	wezterm.emit("update-status")
	eq(plugin.summary(), "●2", "within scan_interval = 5")
	now = 107
	wezterm.emit("update-status")
	eq(plugin.summary(), "✓1 ●1", "after scan_interval = 5 (finished unseen)")
end)

-- Background tint

local TINT = "\27]11;#111111\27\\"
local RESET = "\27]111\27\\"

test("tints agent panes once and resets them when the agent leaves", function()
	local claude = fake.pane({ id = 1, info = fake.process("claude") })
	local codex = fake.pane({ id = 2, info = fake.process("codex") })
	local shell = fake.pane({ id = 3, info = fake.process("zsh") })
	local plugin, wezterm = load_plugin(tab_per_pane({ claude, codex, shell }))
	plugin.setup({ backgrounds = { claude = "#111111" } })

	wezterm.emit("update-status")
	eq(#claude.injected, 1, "claude injections")
	eq(claude.injected[1], TINT, "claude tint")
	eq(#codex.injected, 0, "codex has no color")
	eq(#shell.injected, 0, "shell is not an agent")
	eq(wezterm.GLOBAL.ai_agents_tinted, '{"1":"#111111"}', "GLOBAL is a JSON string")

	states(plugin)
	eq(#claude.injected, 1, "no re-inject while the color is unchanged")

	plugin.setup({ backgrounds = { claude = "#222222" } })
	states(plugin)
	eq(claude.injected[2], "\27]11;#222222\27\\", "re-inject after a color change")

	claude.info = fake.process("zsh")
	states(plugin)
	eq(claude.injected[3], RESET, "reset once the agent is gone")
	eq(wezterm.GLOBAL.ai_agents_tinted, "[]", "forgotten after reset")
end)

test("forgets closed panes without injecting", function()
	local claude = fake.pane({ id = 1, info = fake.process("claude") })
	local windows = tab_per_pane({ claude })
	local plugin, wezterm = load_plugin(windows)
	plugin.setup({ backgrounds = { claude = "#111111" } })
	states(plugin)
	windows[1].tabs = {}
	plugin.show_agent_selector(fake.window(), nil)
	eq(#claude.injected, 1, "only the initial tint")
	eq(wezterm.GLOBAL.ai_agents_tinted, "[]", "closed pane forgotten")
end)

test("keeps tint tracking across a config reload", function()
	local claude = fake.pane({ id = 1, info = fake.process("claude") })
	local windows = tab_per_pane({ claude })
	local globals = {}
	local plugin = load_plugin(windows, globals)
	plugin.setup({ backgrounds = { claude = "#111111" } })
	states(plugin)

	local reloaded = load_plugin(windows, globals)
	reloaded.setup({ backgrounds = { claude = "#111111" } })
	states(reloaded)
	eq(#claude.injected, 1, "no re-inject after reload")
end)

test("recovers from a corrupt GLOBAL value", function()
	local claude = fake.pane({ id = 1, info = fake.process("claude") })
	local plugin, wezterm = load_plugin(tab_per_pane({ claude }), { ai_agents_tinted = "not json" })
	plugin.setup({ backgrounds = { claude = "#111111" } })
	same(states(plugin), { [1] = "idle:claude" }, "states")
	eq(claude.injected[1], TINT, "tinted from scratch")
	eq(wezterm.GLOBAL.ai_agents_tinted, '{"1":"#111111"}', "GLOBAL rewritten")
end)

-- Selector

test("labels selector entries and jumps to the chosen pane", function()
	local busy = fake.pane({
		id = 1,
		info = fake.process("claude"),
		title = "◐ Fix bug",
		cwd = "/home/u/proj/",
	})
	local idle = fake.pane({ id = 2, info = fake.process("codex"), title = "codex" })
	local plugin, wezterm = load_plugin({
		{ workspace = "default", tabs = { { id = 1, title = "work tab", panes = { busy } } } },
		{ workspace = "other", tabs = { { id = 2, panes = { idle } } } },
	})
	local labels, window = selector_labels(plugin)
	same(labels, {
		[1] = "● claude  0s  [proj]  default: work tab",
		[2] = "○ codex  0s  other: codex",
	}, "labels")

	local selector = window.actions[1].action.InputSelector
	eq(selector.title, "Agents", "selector title")
	selector.action(fake.window("default"), nil, "2", labels[2])
	eq(wezterm.active_workspace, "other", "switched workspace")
	eq(idle.activated, 1, "pane activated")
	selector.action(fake.window("default"), nil, nil, nil)
	eq(idle.activated, 1, "cancel does nothing")
end)

test("times visible states independently of title changes and foreground job reuse", function()
	local now = 100
	-- selene: allow(incorrect_standard_library_use)
	os.time = function()
		return now
	end
	local pane = codex_pane(1, "⠋ fix")
	pane.info.pid = 41
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	wezterm.emit("update-status")
	now = 159
	pane.title = "⠙ fix"
	eq(selector_labels(plugin)[1], "● codex  59s  default: ⠙ fix")
	now = 160
	eq(selector_labels(plugin)[1], "● codex  1m  default: ⠙ fix")
	pane.user_vars.ai_agent_state = "41:waiting"
	eq(selector_labels(plugin)[1], "▲ codex  0s  default: ⠙ fix")
	now = now + 3600
	eq(selector_labels(plugin)[1], "▲ codex  1h  default: ⠙ fix")
	pane.user_vars.ai_agent_state = "41:done"
	now = now + plugin.config.scan_interval
	wezterm.emit("update-status")
	now = now + 86400
	eq(selector_labels(plugin)[1], "✓ codex  1d  default: ⠙ fix")
	wezterm.gui_window_list = { fake.window("default", true, pane) }
	eq(selector_labels(plugin)[1], "○ codex  0s  default: ⠙ fix")
	now = now + 20
	pane.title = "fix"
	pane.info.pid = 42
	eq(selector_labels(plugin)[1], "○ codex  0s  default: fix")
end)

test("shows a toast when there are no agents", function()
	local plugin = load_plugin(tab_per_pane({ fake.pane({ id = 1, info = fake.process("zsh") }) }))
	local window = fake.window()
	plugin.show_agent_selector(window, nil)
	eq(#window.actions, 0, "no selector")
	eq(window.toasts[1] and window.toasts[1].message, "No agent panes found", "toast")
end)

-- Notifications and jump

-- One focused GUI window whose active pane is seen_pane (nil: nothing seen).
local function focus(wezterm, seen_pane)
	local window = fake.window("default", true, seen_pane or fake.pane({ id = 999 }))
	wezterm.gui_window_list = { window }
	return window
end

local function toast_messages(window)
	local messages = {}
	for _, toast in ipairs(window.toasts) do
		table.insert(messages, toast.message)
	end
	return table.concat(messages, " | ")
end

test("tracks permission requests and completion across a wrapper without title changes", function()
	local pane = claude_pane(1, "plain")
	pane.info = fake.process("bash", nil, { [42] = pane.info })
	pane.info.pid = 41
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	pane.user_vars.ai_agent_state = "41:busy"
	eq(states(plugin)[1], "busy:claude")
	pane.user_vars.ai_agent_state = "41:waiting"
	eq(states(plugin)[1], "waiting:claude")
	pane.user_vars.ai_agent_state = "41:done"
	eq(states(plugin)[1], "done:claude")
	eq(states(plugin)[1], "done:claude")
	gui.pane = pane
	eq(states(plugin)[1], "idle:claude")
	gui.focused = false
	eq(states(plugin)[1], "idle:claude")
	eq(toast_messages(gui), "claude needs you  default: plain | claude finished  default: plain")
end)

test("falls back to titles for malformed reports and new foreground jobs", function()
	local pane = claude_pane(1, "◐ task")
	pane.info.pid = 42
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	for _, value in ipairs({ "bad", "42:unknown", "1:waiting" }) do
		pane.user_vars.ai_agent_state = value
		eq(states(plugin)[1], "busy:claude")
	end
	pane.user_vars.ai_agent_state = "42:busy"
	pane.title = "✳ task"
	eq(states(plugin)[1], "busy:claude")
	pane.info.pid = 43
	eq(states(plugin)[1], "idle:claude")
	eq(#gui.toasts, 0)
end)

test("keeps mid-turn questions visible and does not report interruptions as completion", function()
	local pane = codex_pane(1, "⠋ working")
	pane.info.pid = 42
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	pane.user_vars.ai_agent_state = "42:failed"
	eq(states(plugin)[1], "busy:codex", "retry in progress")
	pane.user_vars.ai_agent_state = "42:busy"
	pane.title = "[ ! ] Action Required"
	eq(states(plugin)[1], "waiting:codex")
	pane.title = "⠋ working"
	eq(states(plugin)[1], "busy:codex")
	pane.user_vars.ai_agent_state = "42:interrupted"
	eq(states(plugin)[1], "idle:codex")
	eq(#gui.toasts, 1, "only the question notified")
end)

test("jumps to unread failures after waiting and before done", function()
	local pane = claude_pane(1, "plain")
	pane.info.pid = 42
	local asking = codex_pane(2, "[ ! ] Action Required")
	local finished = claude_pane(3, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane, asking, finished }))
	local gui = focus(wezterm)
	wezterm.emit("update-status")
	pane.user_vars.ai_agent_state = "42:failed"
	finished.title = "✳ x"
	plugin.jump_to_attention(gui, nil)
	eq(plugin.summary(), "▲1 ✗1 ✓1")
	eq(asking.activated, 1)
	asking.title = "idle"
	plugin.jump_to_attention(gui, nil)
	eq(pane.activated, 1)
	gui.pane = pane
	plugin.jump_to_attention(gui, nil)
	eq(finished.activated, 1)
	eq(plugin.summary(), "✓1 ○2")
	eq(toast_messages(gui), "claude failed  default: plain | claude finished  default: ✳ x")
end)

test("notifies and marks done when an unseen agent finishes", function()
	local pane = claude_pane(1, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	same(states(plugin), { [1] = "busy:claude" }, "busy")
	pane.title = "✳ x"
	same(states(plugin), { [1] = "done:claude" }, "done")
	eq(toast_messages(gui), "claude finished  default: ✳ x", "toast")
	eq(gui.toasts[1].title, "ai-agents", "toast title")
	eq(gui.toasts[1].timeout, nil, "no timeout: the notification daemon decides")
	plugin.setup({ icons = { done = "✓ " } })
	eq(plugin.summary(), "✓1", "summary counts done")
	eq(selector_labels(plugin)[1]:match("^✓ claude  %d+s  (.*)$"), "default: ✳ x", "selector label")
end)

test("routes identical notifications to their own panes without duplicate toasts", function()
	local first, second = claude_pane(1, "◐ x"), claude_pane(2, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ first, second }))
	local gui = focus(wezterm)
	local messages = {}
	plugin.setup({
		notify = function(pane, message)
			messages[pane] = message
		end,
	})
	states(plugin)
	first.title, second.title = "✳ x", "✳ x"
	states(plugin)
	eq(messages[first], "claude finished  default: ✳ x")
	eq(messages[second], messages[first])
	eq(#gui.toasts, 0)
	eq(plugin.summary(), "D2")
end)

test("falls back to a toast if the notification callback fails", function()
	local pane = codex_pane(1, "my-thread")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	plugin.setup({
		notify = function()
			error("unavailable")
		end,
	})
	states(plugin)
	pane.title = "[ ! ] Action Required"
	states(plugin)
	eq(toast_messages(gui), "codex needs you  default: [ ! ] Action Required")
end)

test("does not notify or mark done while the pane is seen", function()
	local pane = claude_pane(1, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm, pane)
	states(plugin)
	pane.title = "✳ x"
	same(states(plugin), { [1] = "idle:claude" }, "idle")
	eq(#gui.toasts, 0, "no toast")
	gui.focused = false
	pane.title = "◐ x"
	states(plugin)
	pane.title = "✳ x"
	same(states(plugin), { [1] = "done:claude" }, "unfocused window does not count as seen")
end)

test("notifies when an unseen agent starts waiting", function()
	local pane = codex_pane(1, "my-thread")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	states(plugin)
	pane.title = "[ ! ] Action Required"
	same(states(plugin), { [1] = "waiting:codex" }, "waiting")
	eq(toast_messages(gui), "codex needs you  default: [ ! ] Action Required", "toast")
end)

test("never notifies about panes new to the scan", function()
	local plugin, wezterm = load_plugin(tab_per_pane({
		claude_pane(1, "✳ x"),
		codex_pane(2, "[ ! ] Action Required"),
	}))
	local gui = focus(wezterm)
	same(states(plugin), { [1] = "idle:claude", [2] = "waiting:codex" }, "states")
	eq(#gui.toasts, 0, "no toast on the first scan")
end)

test("clears done when seen, busy again or gone", function()
	local panes = { claude_pane(1, "◐ x"), claude_pane(2, "◐ x"), claude_pane(3, "◐ x") }
	local windows = tab_per_pane(panes)
	local plugin, wezterm = load_plugin(windows)
	local gui = focus(wezterm)
	states(plugin)
	for _, pane in ipairs(panes) do
		pane.title = "✳ x"
	end
	same(states(plugin), { [1] = "done:claude", [2] = "done:claude", [3] = "done:claude" }, "all done")

	gui.pane = panes[1]
	panes[2].title = "◐ x"
	table.remove(windows[1].tabs, 3)
	same(states(plugin), { [1] = "idle:claude", [2] = "busy:claude" }, "seen and busy again")

	table.insert(windows[1].tabs, { id = 3, panes = { panes[3] } })
	same(states(plugin), { [1] = "idle:claude", [2] = "busy:claude", [3] = "idle:claude" }, "gone pane forgotten")
end)

test("tracks done without toasts when notify is false", function()
	local pane = claude_pane(1, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ pane }))
	local gui = focus(wezterm)
	plugin.setup({ notify = false })
	states(plugin)
	pane.title = "✳ x"
	same(states(plugin), { [1] = "done:claude" }, "done")
	eq(#gui.toasts, 0, "no toast")
end)

test("jumps to waiting first, then the earliest done pane", function()
	local first = claude_pane(1, "◐ x")
	local second = claude_pane(2, "◐ x")
	local asking = codex_pane(3, "my-thread")
	local plugin, wezterm = load_plugin({
		{ workspace = "other", tabs = { { id = 1, panes = { first } } } },
		{ workspace = "default", tabs = { { id = 2, panes = { second } }, { id = 3, panes = { asking } } } },
	})
	focus(wezterm)
	states(plugin)
	first.title = "✳ x"
	states(plugin)
	second.title = "✳ x"
	states(plugin)
	asking.title = "[ ! ] Action Required"
	states(plugin)

	local window = fake.window("default")
	plugin.jump_to_attention(window, nil)
	eq(asking.activated, 1, "waiting pane first")
	eq(wezterm.active_workspace, nil, "same workspace: no switch")

	asking.title = "my-thread"
	plugin.jump_to_attention(window, nil)
	eq(first.activated, 1, "earliest done pane next")
	eq(second.activated, 0, "later done pane not yet")
	eq(wezterm.active_workspace, "other", "switched workspace")
end)

test("shows a toast when no agent needs attention", function()
	local plugin = load_plugin(tab_per_pane({ claude_pane(1, "◐ x") }))
	local window = fake.window()
	plugin.jump_to_attention(window, nil)
	eq(toast_messages(window), "No agents need attention", "toast")
	eq(window.toasts[1].timeout, 3000, "short timeout")
end)

test("orders selector entries waiting, done, busy, idle", function()
	local finishing = claude_pane(6, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({
		claude_pane(1, "✳ x"),
		claude_pane(2, "◐ x"),
		codex_pane(3, "[ ! ] Action Required"),
		claude_pane(4, "✳ x"),
		claude_pane(5, "◐ x"),
		finishing,
	}))
	focus(wezterm)
	states(plugin)
	finishing.title = "✳ x"
	local window = fake.window()
	plugin.show_agent_selector(window, nil)
	local ids = {}
	for _, choice in ipairs(window.actions[1].action.InputSelector.choices) do
		table.insert(ids, choice.id)
	end
	eq(table.concat(ids, ","), "3,6,2,5,1,4", "order")
end)

-- Review

local function review_fixture()
	local agent = codex_pane(1, "Fix bug")
	agent.info.pid, agent.info.cwd = 101, "/work/app/sub"
	local second = claude_pane(2, "Check tests")
	second.info.pid, second.info.cwd = 102, "/work/app"
	local editor = fake.pane({ id = 3, info = fake.process("nvim") })
	local windows = tab_per_pane({ agent, second, editor })
	local plugin, wezterm = load_plugin(windows)
	local gui = fake.window("other")
	local calls = { status = 0 }
	function wezterm.run_child_process(args)
		local cmd = table.concat(args, " ")
		if cmd:find("rev-parse", 1, true) then
			return true, "/work/app\n"
		elseif cmd:find("status") then
			calls.status = calls.status + 1
			return true, " M file\n?? new\n"
		elseif cmd:find("--numstat", 1, true) then
			return true, "8\t3\tfile\n"
		end
		error("unexpected command " .. cmd)
	end
	plugin.setup({
		open_review = function(window, root_dir)
			eq(window, gui)
			calls.root = root_dir
			return editor
		end,
	})
	return plugin, wezterm, gui, calls, agent, editor, windows
end

test("review is on demand, shares stats per worktree and rechecks the selected job", function()
	local plugin, wezterm, gui, calls, agent, editor = review_fixture()
	wezterm.emit("update-status")
	eq(calls.status, 0)
	eq(plugin.review_current(gui, editor), false)
	plugin.action.ShowReviewSelector(gui, editor)
	eq(calls.status, 1)
	local picker = gui.actions[1].action.InputSelector
	eq(#picker.choices, 2)
	eq(picker.choices[1].label, "codex  +8 -3  2 files  ?1  [/work/app]  default: Fix bug")
	agent.info.pid = 201
	picker.action(gui, editor, "1")
	eq(calls.root, nil)
	picker.action(gui, editor, "2")
	eq(calls.root, "/work/app")
end)

test("feedback is limited to the review pane and original agent job", function()
	local plugin, wezterm, gui, calls, agent, editor, windows = review_fixture()
	eq(plugin.review_current(gui, agent), true)
	eq(calls.root, "/work/app")
	wezterm.emit("user-var-changed", gui, agent, "agent_review_line", "src/a:2")
	wezterm.emit("user-var-changed", gui, editor, "agent_review_line", "unsafe\n")
	eq(#gui.actions, 0)
	wezterm.emit("user-var-changed", gui, editor, "agent_review_line", "src/a:2-4")
	local prompt = gui.actions[1].action.PromptInputLine
	prompt.action(gui, editor, nil)
	eq(agent.pasted, nil)
	prompt.action(gui, editor, "please\ncheck")
	eq(agent.pasted, "src/a:2-4 please check")
	eq(agent.activated, 1)
	eq(wezterm.active_workspace, "default")
	agent.info.pid = 333
	prompt.action(gui, editor, "wrong job")
	eq(agent.activated, 1)
	table.remove(windows[1].tabs, 1)
	prompt.action(gui, editor, "closed")
	eq(#gui.toasts, 2)
end)

test("review without a worktree does not launch the editor", function()
	local plugin, wezterm, gui, calls, agent = review_fixture()
	wezterm.run_child_process = function()
		return false, ""
	end
	eq(plugin.review_current(gui, agent), true)
	plugin.show_review_selector(gui, agent)
	eq(#gui.toasts, 2)
	eq(calls.root, nil)
end)

-- Navigation history

test("reads pane details only when building history choices", function()
	local panes = { claude_pane(1, "one"), claude_pane(2, "two"), claude_pane(3, "unused") }
	local plugin = load_plugin(tab_per_pane(panes), { ai_agents_history = "3:1,2,1" })
	local win = fake.window("default", true, panes[1])
	local reads = 0
	for _, pane in ipairs(panes) do
		for _, method in ipairs({ "get_foreground_process_info", "get_title", "get_current_working_dir" }) do
			local original = pane[method]
			pane[method] = function(self)
				reads = reads + 1
				return original(self)
			end
		end
	end

	plugin.go_back(win, panes[1])
	plugin.go_forward(win, panes[2])
	eq(reads, 0, "back and forward")
	plugin.show_history(win, panes[1])
	eq(reads, 6, "three reads per distinct history pane")
	local selector = win.actions[1].action.InputSelector
	selector.action(win, panes[1], "2")
	eq(reads, 6, "selecting a pane does not rebuild labels")
	eq(panes[2].activated, 2, "back and selection")
end)

test("records focused panes and navigates back and forward across workspaces", function()
	local p1 = fake.pane({ id = 1, info = fake.process("zsh"), title = "zsh:home", cwd = "/home/u" })
	local p2 = claude_pane(2, "◐ Fix bug")
	local p3 = fake.pane({ id = 3, info = fake.process("nvim"), title = "nvim" })
	local plugin, wezterm = load_plugin({
		{ workspace = "default", tabs = { { id = 1, panes = { p1 } }, { id = 3, panes = { p3 } } } },
		{ workspace = "work", tabs = { { id = 2, panes = { p2 } } } },
	})

	local unfocused = fake.window("default", false, p3)
	wezterm.emit("update-status", unfocused, p3)
	eq(wezterm.GLOBAL.ai_agents_history, nil, "unfocused window does not record")

	local win = fake.window("default", true, p1)
	wezterm.emit("update-status", win, p1)
	wezterm.emit("update-status", win, p2)
	wezterm.emit("update-status", win, p3)
	eq(wezterm.GLOBAL.ai_agents_history, "3:1,2,3", "recorded history")

	plugin.go_back(win, p3)
	eq(p2.activated, 1, "back to p2")
	eq(wezterm.active_workspace, "work", "switched to work workspace")
	eq(wezterm.GLOBAL.ai_agents_history, "2:1,2,3", "cursor moved back")

	-- Arriving at p2 clears the guard without clobbering forward entry p3.
	win.workspace = "work"
	wezterm.emit("update-status", win, p2)
	eq(wezterm.GLOBAL.ai_agents_history, "2:1,2,3", "forward stack kept")

	plugin.go_back(win, p2)
	eq(p1.activated, 1, "back to p1")
	eq(wezterm.active_workspace, "default", "switched back to default")
	win.workspace = "default"
	wezterm.emit("update-status", win, p1)

	plugin.go_forward(win, p1)
	eq(p2.activated, 2, "forward to p2")
	win.workspace = "work"
	wezterm.emit("update-status", win, p2)

	-- Visiting a new pane from the middle truncates the forward stack.
	local p4 = fake.pane({ id = 4, info = fake.process("zsh"), title = "zsh" })
	wezterm.emit("update-status", win, p4)
	eq(wezterm.GLOBAL.ai_agents_history, "3:1,2,4", "forward entry truncated")
end)

test("skips closed panes and collapses duplicates when navigating history", function()
	local p1 = fake.pane({ id = 1, info = fake.process("zsh"), title = "one" })
	local p2 = fake.pane({ id = 2, info = fake.process("zsh"), title = "two" })
	local p3 = fake.pane({ id = 3, info = fake.process("zsh"), title = "three" })
	local windows = tab_per_pane({ p1, p2, p3 })
	local plugin, wezterm = load_plugin(windows)
	local win = fake.window("default", true, p1)

	wezterm.emit("update-status", win, p1)
	wezterm.emit("update-status", win, p2)
	wezterm.emit("update-status", win, p1)
	wezterm.emit("update-status", win, p3)
	eq(wezterm.GLOBAL.ai_agents_history, "4:1,2,1,3", "initial history")

	-- Close p2; adjacent duplicates of p1 collapse so back goes straight to p1.
	table.remove(windows[1].tabs, 2)
	plugin.go_back(win, p3)
	eq(p1.activated, 1, "skipped dead p2 to p1")
	eq(wezterm.GLOBAL.ai_agents_history, "1:1,3", "pruned and collapsed")
end)

test("records origin and target when jumping via attention or selector", function()
	local editor = fake.pane({ id = 1, info = fake.process("nvim"), title = "nvim" })
	local agent = claude_pane(2, "◐ x")
	local plugin, wezterm = load_plugin(tab_per_pane({ editor, agent }))
	focus(wezterm, editor)
	states(plugin)
	agent.title = "✳ x"

	local win = fake.window("default", true, editor)
	plugin.jump_to_attention(win, editor)
	eq(agent.activated, 1, "jumped to agent")
	eq(wezterm.GLOBAL.ai_agents_history, "2:1,2", "recorded origin and agent")

	plugin.go_back(win, agent)
	eq(editor.activated, 1, "returned to editor")

	wezterm.emit("update-status", win, editor)
	plugin.show_agent_selector(win, editor)
	local selector = win.actions[1].action.InputSelector
	selector.action(win, editor, "2", selector.choices[1].label)
	eq(agent.activated, 2, "selector jumped to agent")
	plugin.go_back(win, agent)
	eq(editor.activated, 2, "returned to editor after selector jump")
end)

test("lists deduplicated history entries and jumps on selection", function()
	local p1 = fake.pane({ id = 1, info = fake.process("zsh"), title = "zsh", cwd = "/home/u/proj" })
	local p2 = claude_pane(2, "◐ Fix bug")
	local p3 = fake.pane({ id = 3, info = fake.process("nvim"), title = "nvim" })
	local plugin, wezterm = load_plugin({
		{ workspace = "default", tabs = { { id = 1, panes = { p1 } }, { id = 3, panes = { p3 } } } },
		{ workspace = "work", tabs = { { id = 2, title = "agent tab", panes = { p2 } } } },
	})
	local win = fake.window("default", true, p1)

	plugin.show_history(win, p1)
	eq(#win.actions, 0, "no picker with only one pane")
	eq(toast_messages(win), "No navigation history", "toast")

	wezterm.emit("update-status", win, p2)
	wezterm.emit("update-status", win, p1)
	wezterm.emit("update-status", win, p3)
	plugin.go_back(win, p3)
	wezterm.emit("update-status", win, p1)

	-- History is 3:1,2,1,3 (cursor on second 1); dedup keeps 3 (→), second 1 (●), 2 (←).
	plugin.show_history(win, p1)
	local selector = win.actions[1].action.InputSelector
	eq(selector.title, "Navigation History", "title")
	eq(#selector.choices, 3, "deduped choice count")
	eq(selector.choices[1].label, "→  default: nvim", "forward entry")
	eq(selector.choices[2].label, "●  [proj]  default: zsh", "current entry")
	eq(selector.choices[3].label, "← claude  work: agent tab", "back agent entry")

	selector.action(win, p1, selector.choices[3].id, selector.choices[3].label)
	eq(p2.activated, 1, "activated chosen history entry")
	eq(wezterm.active_workspace, "work", "switched workspace")
	eq(wezterm.GLOBAL.ai_agents_history, "2:1,2,1,3", "cursor moved to chosen index")
end)

test("keeps history across a config reload, respects history_limit and recovers from corrupt GLOBAL", function()
	local p1 = fake.pane({ id = 1, info = fake.process("zsh"), title = "1" })
	local p2 = fake.pane({ id = 2, info = fake.process("zsh"), title = "2" })
	local p3 = fake.pane({ id = 3, info = fake.process("zsh"), title = "3" })
	local windows = tab_per_pane({ p1, p2, p3 })
	local globals = { ai_agents_history = "corrupt" }
	local plugin, wezterm = load_plugin(windows, globals)
	plugin.setup({ history_limit = 2 })
	local win = fake.window("default", true, p1)

	wezterm.emit("update-status", win, p1)
	wezterm.emit("update-status", win, p2)
	wezterm.emit("update-status", win, p3)
	eq(globals.ai_agents_history, "2:2,3", "trimmed to history_limit")

	local reloaded = load_plugin(windows, globals)
	reloaded.go_back(win, p3)
	eq(p2.activated, 1, "navigated back after reload")
end)

local real_time = os.time
local failed = 0
for _, t in ipairs(tests) do
	local ok, err = pcall(t.fn)
	-- selene: allow(incorrect_standard_library_use)
	os.time = real_time
	if ok then
		print("ok   " .. t.name)
	else
		failed = failed + 1
		print("FAIL " .. t.name .. "\n     " .. tostring(err))
	end
end
print(string.format("%d passed, %d failed", #tests - failed, failed))
if failed > 0 then
	os.exit(1)
end
