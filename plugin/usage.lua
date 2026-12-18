local wezterm = require("wezterm")
local M = {}

-- Codex reports quota remaining, but context used.
function M.from_title(suffix)
	if suffix == "" then
		return
	end
	local limits = {}
	for label, remaining in suffix:gmatch(" | (%w+) (%d+)%% left") do
		table.insert(limits, { label = label == "weekly" and "7d" or label, used = 100 - tonumber(remaining) })
	end
	return { context = tonumber(suffix:match("Context (%d+)%% used")), limits = limits }
end

function M.from_var(value, pid)
	if value and pid then
		local ok, data = pcall(wezterm.json_parse, value)
		if ok and type(data) == "table" and data.pid == tostring(pid) then
			return data
		end
	end
end

local function percentage(n)
	if type(n) == "number" and n >= 0 and n <= 100 then
		return math.floor(n + 0.5)
	end
end

local function countdown(seconds)
	local minutes = math.ceil(seconds / 60)
	if minutes < 60 then
		return minutes .. "m"
	elseif minutes < 1440 then
		return string.format("%dh%02dm", math.floor(minutes / 60), minutes % 60)
	end
	return string.format("%dd%02dh", math.floor(minutes / 1440), math.floor(minutes / 60) % 24)
end

local function format_limits(limits, now)
	local labels, parts = {}, {}
	for label in pairs(limits) do
		table.insert(labels, label)
	end
	table.sort(labels)
	for _, label in ipairs(labels) do
		local limit = limits[label]
		local text = label .. ":" .. limit.used .. "%"
		if limit.reset then
			text = text .. "(" .. countdown(limit.reset - now) .. ")"
		end
		table.insert(parts, text)
	end
	return table.concat(parts, " ")
end

local function read_limits(data, shared, now)
	local limits = {}
	if type(data.limits) ~= "table" then
		return limits
	end
	for _, limit in ipairs(data.limits) do
		if type(limit) == "table" then
			local label, used = limit.label, percentage(limit.used)
			local reset = type(limit.reset) == "number" and limit.reset or nil
			if type(label) == "string" and label:match("^[%w_.-]+$") and used and (not reset or reset > now) then
				limits[label] = { used = used, reset = reset }
				if not shared[label] or used > shared[label].used then
					shared[label] = limits[label]
				end
			end
		end
	end
	return limits
end

local summary, contexts = "", {}

-- Concurrent panes often report the same account. Show the highest
-- observed use per window once, and keep context usage per pane.
function M.update(entries, agents, now)
	local by_agent = {}
	contexts = {}
	for _, entry in ipairs(entries) do
		local data = entry.usage
		if data then
			local shared = by_agent[entry.name] or {}
			by_agent[entry.name] = shared
			local limits = read_limits(data, shared, now)
			local context = percentage(data.context)
			entry.usage = format_limits(limits, now)
			if context then
				local text = "ctx:" .. context .. "%"
				contexts[entry.pane:pane_id()] = text
				entry.usage = entry.usage == "" and text or entry.usage .. " " .. text
			end
		end
	end
	local parts = {}
	for _, agent in ipairs(agents) do
		local limits = by_agent[agent.name]
		if limits and next(limits) then
			table.insert(parts, agent.name .. " " .. format_limits(limits, now))
		end
	end
	summary = table.concat(parts, " │ ")
end

function M.summary(pane)
	local context = pane and contexts[pane:pane_id()]
	if context then
		return summary == "" and context or summary .. " │ " .. context
	end
	return summary
end

return M
