# ai-agents.wezterm

A WezTerm plugin for keeping track of panes that run AI coding agents
(Claude Code, Codex, Antigravity CLI, Rovo CLI) across all workspaces. It detects agent panes,
tracks each agent's state and shows it where you want it. Inspired by [herdr](https://herdr.dev/).

1. [Agent selector](#1-agent-selector): a popup listing every agent pane;
   pick one to jump to it.
2. [Status summary](#2-status-summary): show how many agents are
   waiting, failed, done, busy and idle in the status bar.
3. [Background tint](#3-background-tint): color the background of panes
   while an agent runs in them.
4. [Notifications and jump](#4-notifications-and-jump): get a toast when
   an agent you are not looking at finishes or needs you, and jump to it.
5. [Navigation history](#5-navigation-history): step back and forward
   across panes, tabs and workspaces, or pick from recent panes.
6. [Review changes](#6-review-changes) in an agent's Git working tree
   and send feedback to the original pane.

## Installation

```lua
local agents = wezterm.plugin.require("https://github.com/yutkat/ai-agents.wezterm")
```

Requiring the plugin registers an `update-status` handler that scans
the panes for agents. It does not touch your status bar; the features
below are opt-in. `agents.setup({ ... })` is optional (see the
[configuration reference](#configuration-reference)).

## Features

### 1. Agent selector

Opens a fuzzy popup that lists every agent pane in all workspaces,
ordered waiting, failed, done, busy, idle. Choosing an entry activates that
pane, switching workspace if needed.
The list is built from a fresh scan each time it opens; with no agent
panes, a toast says so.

```lua
config.keys = {
 { key = "g", mods = "ALT", action = agents.action.ShowAgentSelector },
}
```

Each entry shows the state, agent, time in that state, working directory
and workspace with the tab title (or the pane title if the tab is unnamed).
For example, `▲ claude  3m  [proj]  default: Fix bug` has been waiting
for input for three minutes. Time starts when the plugin observes the
state and resets on config reload. Reopen the selector to refresh it.
Also available as `agents.show_agent_selector(window, pane)`.

### 2. Status summary

`agents.summary()` returns the number of agents per state, e.g.
`"▲1 ●1 ○2"`, for use in the status bar, or `""` when there are no
agents.

```lua
wezterm.on("update-status", function(window, pane)
 window:set_right_status(agents.summary())
end)
```

| Icon | State                                                                                      |
| ---- | ------------------------------------------------------------------------------------------ |
| `▲`  | waiting for you (Codex's "Action Required")                                                |
| `✗`  | failed while you were not looking                                                         |
| `✓`  | done: finished while you were not looking (see [notifications](#4-notifications-and-jump)) |
| `●`  | busy                                                                                       |
| `○`  | idle, or the state is unknown (see [limits](#state-from-the-title))                        |

Options:

- `icons`: icon per state, merged with the defaults
  `{ waiting = "▲ ", failed = "✗ ", done = "✓ ", busy = "● ", idle = "○ " }`. Trailing whitespace is
  trimmed; the selector uses the same icons.
- `scan_interval`: background scans run at most once every `2` seconds
  by default. Increase the interval to reduce CPU use with many panes,
  or set it to `1` for faster status updates and notifications.

Icons can also be overridden per call:

```lua
agents.summary({ icons = { idle = "-" } })
```

#### Usage and resets

`agents.usage()` shows the percentage **used** per running agent, e.g.
`34% --% ✦6%`. `--%` means no current quota is available.
It prefers the 5-hour window and takes the highest reported usage across
open panes. Claude and OpenAI icons require Nerd Fonts 3.5 or later.
Pass a pane to include its context usage. The selector keeps all windows
and reset countdowns.

```lua
wezterm.on("update-right-status", function(window, pane)
 window:set_right_status(agents.usage(pane))
end)
```

`agents.usage_data(pane)` returns a snapshot for custom formatting.
`context` is the optional pane percentage. `agents` follows configuration
order and contains `{ name, icon, limits }` entries. Each `limits` list
contains `{ label, used, reset }` in display order, with expired windows
omitted. All data comes from local reports.

For Codex, append the following items at the end of `tui.terminal_title`
in `config.toml`. The plugin converts the remaining percentages in the
title to usage. Use `agents.clean_title(title)` in a custom tab formatter
to remove these fields from the displayed title.

```toml
[tui]
terminal_title = ["spinner", "thread-name", "project-name", "context-used", "five-hour-limit", "weekly-limit"]
```

For other agents, a status line script can set the WezTerm user variable
`ai_agent_usage` to JSON like the following. The string `pid` must match
the foreground job as described in [State from hooks](#state-from-hooks).
Context, individual limits and Unix reset timestamps in seconds are optional.

```json
{"pid":"1234","context":15,"limits":[{"label":"5h","used":32,"reset":1900000000}]}
```

### 3. Background tint

Sets the background color of a pane while it runs a given agent, and
resets it once the agent is gone. Off by default.

```lua
agents.setup({
 backgrounds = { claude = "#3b332e", codex = "#2d3838", antigravity = "#2d3346" },
})
```

- `backgrounds`: color per agent name, merged with the defaults (empty).
- Based on [process detection](#how-agents-and-states-are-detected), so
  no wrapper scripts are needed to tint the pane.
- Sent as OSC 11 (set) and OSC 111 (reset) with `pane:inject_output`,
  which only works for local panes.
- Applied by the scan, so it lags by up to `scan_interval`. Tinted panes
  are remembered across config reloads.

### 4. Notifications and jump

Each scan compares every agent's state with the previous one. When an
agent finishes, fails or starts waiting for you, and its pane is
not the active pane of a focused window, a toast like
`claude finished  [proj]  default: Fix bug` appears.

Unread results show as done (`✓`) or failed (`✗`) until you look at the
pane or it gets busy again. `agents.action.JumpToAttention` activates the
pane that needs you most: waiting first, then failed, then done, earliest first
among equals. With nothing to jump to, a toast says so.

```lua
config.keys = {
 { key = "g", mods = "ALT|SHIFT", action = agents.action.JumpToAttention },
}
```

- `notify` defaults to `true`. Set it to `false` to disable toasts while
  keeping unread results, or pass a function `notify(pane, message)` to
  replace the toast. It receives the agent's pane and the formatted text.
  Return promptly so scans can continue. If the callback raises an error,
  the plugin falls back to the default toast.
- Toasts and done lag by up to `scan_interval`. Agents already running
  when the config loads do not notify until their state changes.
- Without a hook, a Claude Code permission prompt can look like completion.
- It is also available as a function,
  `agents.jump_to_attention(window, pane)`.

### 5. Navigation history

Tracks focus transitions across panes, tabs and workspaces so you can
jump back to where you were (for example after `JumpToAttention` or
`ShowAgentSelector`), step forward again, or pick a pane from a fuzzy
history popup.

```lua
config.keys = {
 { key = "[", mods = "ALT", action = agents.action.GoBack },
 { key = "]", mods = "ALT", action = agents.action.GoForward },
 { key = "[", mods = "ALT|CTRL", action = agents.action.ShowHistory },
}
```

- `history_limit`: maximum entries kept (default `100`).
- History is stored in `wezterm.GLOBAL` and survives config reloads.
  Closed panes are pruned automatically when navigating.
- Only focused GUI windows record focus changes, so unfocused windows
  (such as scratchpads) do not pollute the stack.
- Also available as functions: `agents.go_back(window, pane)`,
  `agents.go_forward(window, pane)` and `agents.show_history(window, pane)`.

### 6. Review changes

Set `open_review(window, root)` to open your preferred review tool.
The callback receives a GUI window and the absolute Git working tree root.
Return a new WezTerm pane to enable feedback, or return nothing when
launching an external editor.

```lua
agents.setup({
 open_review = function(window, root)
  local _, pane = window:mux_window():spawn_tab({
   domain = { DomainName = "local" },
   cwd = root,
   args = { "lazygit" },
  })
  return pane
 end,
})
config.keys = {
 { key = "d", mods = "ALT", action = agents.action.ReviewCurrent },
 { key = "g", mods = "ALT|SHIFT", action = agents.action.ShowReviewSelector },
}
```

`agents.review_current(window, pane)` returns false if the pane has no
foreground agent or no callback is configured. Use this in a key callback
to pass the original key through. `agents.show_review_selector(window, pane)`
lists foreground agents across workspaces. It runs Git on demand and
shares counts among agents using the same working tree. File counts include
all uncommitted changes, `?N` counts untracked files and line counts compare
tracked files with `HEAD` when available.

To comment from a review pane, set the WezTerm user variable
`agent_review_line` to a location such as `src/main.lua:12-15`.
The plugin prompts for a comment and pastes the location and comment into
the original agent without pressing Enter. It checks the pane and foreground
PID again before pasting.

## How agents and states are detected

A pane is an agent pane when its foreground process, or one of its
descendants, matches an entry in [`agents`](#agent-entries) (claude,
codex, antigravity and rovo by default).

- The comm name, `argv[0]` or executable basename must match `process`
  or one of its aliases.
  The executable alone is not enough for version-managed installs, which
  resolve to paths like `.../versions/2.1.199`.
- Descendants are checked so agents started by wrapper scripts are found.
- Panes without process information (e.g. ssh or mux domains) are never
  agent panes.

`agents.foreground_agent(pane)` returns `{ name, process, pid, cwd }` for
the foreground job, or `nil`. An agent running under an editor can appear
in the status summary without making the editor a review or input target.
The plugin recognizes scripts launched by Node, Bun and Bash. For a
wrapper whose first argument names the agent, set
`agents.setup({ wrappers = { ["my-wrapper"] = true } })`.
The PID belongs to the foreground job and the working directory comes
from the matching agent inside the wrapper.

### State from hooks

An agent hook can set the WezTerm user variable `ai_agent_state` to
`<pid>:<state>`. Use the foreground process group leader's PID (on Unix,
usually the shell wrapper that starts the agent). Reports for other PIDs
and unknown states are ignored. Process detection still applies.

For example, export `WEZTERM_AGENT_PID=$$` and `WEZTERM_AGENT_TTY=$(tty)`
in a wrapper that runs the agent and waits for it. A permission hook can
then write:

```sh
printf '\033]1337;SetUserVar=ai_agent_state=%s\007' \
  "$(printf '%s:waiting' "$WEZTERM_AGENT_PID" | base64)" > "$WEZTERM_AGENT_TTY"
```

Report `busy` on prompt submission and when work resumes, `waiting` for
input, `done` on completion, `failed` on error, or `interrupted` on cancel
(idle without a completion toast). Reports persist until replaced. A
waiting title overrides `busy`, and a busy title delays `failed` while a
model request is being retried.

### State from the title

Without a valid report, the plugin checks `waiting_title`, `failed_title`,
then `busy_title`. Everything else is idle.

- Claude Code prefixes its title with `◐` / `◑` while working (`>` in
  its alternate mode); its idle prefixes `✳` / `*` count as idle.

- Codex starts its title with a braille spinner (`⠋`, `⠙`, ...) while
  working and with `[ ! ] Action Required` when it needs you (e.g. an
  approval). This needs `[tui] terminal_title` in Codex's config to
  include `"spinner"` or `"activity"` (the default does) and
  `tui.animations = true` for the spinner.

- The Antigravity CLI (`agy`) sets no title by itself. Its patterns expect
  a custom window title script whose output starts with `⠋` while working,
  `?` while authenticating (waiting) and `!` on failure. For example:

  ```sh
  #!/usr/bin/env bash
  jq -r '
    (.workspace.current_dir // .cwd // "" | split("/") | last) as $dir |
    (.agent_state // "idle") as $state |
    (if $state == "idle" then ""
     elif $state == "authenticating" then "? "
     elif $state == "error" then "! "
     else "⠋ " end) as $icon |
    "\($icon)agy:\($dir)"
  '
  ```

- Rovo CLI matches both `rovo` and its binary `atlassian_cli_rovodev`.
  It has no default title patterns, so it appears idle unless a hook
  reports a state.

- Without hooks, missing title patterns or a static title usually mean idle.

## Configuration reference

All options are optional.

| Option          | Default                                                     | Description                                                                                            |
| --------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| `icons`         | `{ waiting = "▲ ", failed = "✗ ", done = "✓ ", busy = "● ", idle = "○ " }` | Icon per state, merged per key. See [status summary](#2-status-summary).                               |
| `scan_interval` | `2`                                                         | Minimum seconds between background scans. The selector and the jump action always scan afresh.         |
| `backgrounds`   | `{}`                                                        | Background color per agent name, merged per key. See [background tint](#3-background-tint).            |
| `notify`        | `true`                                                      | Boolean or callback for [notifications](#4-notifications-and-jump) on completion, failure or input requests. |
| `history_limit` | `100`                                                       | Maximum pane focus transitions kept in navigation history. See [navigation history](#5-navigation-history). |
| `wrappers`      | `{}`                                                        | Wrapper names whose first argument identifies the agent. |
| `open_review`   | unset                                                       | Callback to [review changes](#6-review-changes) in a Git working tree. |
| `agents`        | claude, codex, antigravity, rovo                            | Agents to detect. Setting this **replaces** the whole list.                                            |

### Agent entries

| Field           | Description                                                                                                               |
| --------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `name`          | Shown in the selector; key for `backgrounds`.                                                                             |
| `icon`          | Optional usage icon. Falls back to the agent name.                                                                     |
| `process`       | Process name to match (see [detection](#how-agents-and-states-are-detected)).                                             |
| `process_aliases` | Optional map of additional process names to `true`. `foreground_agent` returns the primary `process` for all aliases. |
| `waiting_title` | Optional Lua pattern or list of patterns; a match on the pane title means waiting. Checked first.                         |
| `failed_title`  | Optional Lua pattern or list of patterns matching a failure.                                                             |
| `busy_title`    | Optional Lua pattern or list of patterns; checked after `waiting_title`, a match means busy. Otherwise the agent is idle. |

Lua patterns work on bytes, so put multibyte characters such as `◐` in
separate patterns rather than inside a `[]` class.

To track other agents, add them to `agents`. They are detected and
counted, but need title patterns or hooks to show activity.
Setting `agents` replaces the defaults, so copy the entries you want to
keep from [`plugin/init.lua`](plugin/init.lua).

Full example:

```lua
agents.setup({
 icons = { idle = "- " },
 scan_interval = 2,
 backgrounds = { claude = "#3b332e", codex = "#2d3838", antigravity = "#2d3346" },
 agents = {
  {
   name = "claude",
   process = "claude",
   busy_title = { "^◐ ", "^◑ ", "^> " },
  },
  { name = "opencode", process = "opencode" },
  { name = "myagent", process = "myagent" },
 },
})
```

## Development

The tests run the plugin against a fake `wezterm` module
([`test/fake_wezterm.lua`](test/fake_wezterm.lua)) and need only a
plain Lua interpreter (5.4, which WezTerm uses; LuaJIT works too):

```sh
lua5.4 test/run.lua
```

CI runs them along with `stylua --check plugin test` and
`selene plugin test`.
