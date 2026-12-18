local wezterm = require("wezterm")

local M = {}

function M.basename(path)
	return path and path:match("([^/\\]+)$") or nil
end

function M.cwd_basename(pane)
	local ok, url = pcall(function()
		return pane:get_current_working_dir()
	end)
	if not ok or url == nil then
		return nil
	end
	local path = url.file_path or tostring(url)
	return path:gsub("/+$", ""):match("([^/]+)$")
end

-- Codex appends the configured usage fields after the thread and project.
function M.clean_title(title)
	if not title:find(" | ", 1, true) then
		return title
	end
	title = title:gsub(" | weekly %d+%% left$", "")
	title = title:gsub(" | 5h %d+%% left$", "")
	return (title:gsub(" | Context %d+%% used$", ""))
end

function M.tab_title(tab, pane)
	local title = tab:get_title()
	if title == nil or title == "" then
		title = M.clean_title(pane:get_title() or "")
	end
	return title
end

-- "<head>  [dir]  workspace: tab title", shared by selectors and toasts.
function M.label(entry, head)
	local parts = { head }
	if entry.dir then
		table.insert(parts, "[" .. entry.dir .. "]")
	end
	table.insert(parts, entry.workspace .. ": " .. entry.tab_title)
	return table.concat(parts, "  ")
end

function M.activate(window, entry)
	if window:active_workspace() ~= entry.workspace then
		wezterm.mux.set_active_workspace(entry.workspace)
	end
	entry.pane:activate()
end

-- Panes the user is looking at: the active pane of a focused GUI window.
function M.seen_panes()
	local seen = {}
	pcall(function()
		for _, window in ipairs(wezterm.gui.gui_windows()) do
			if window:is_focused() then
				seen[window:active_pane():pane_id()] = true
			end
		end
	end)
	return seen
end

return M
