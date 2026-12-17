-- Rex config. ~/.config/rex/init.lua links here (see link_rex_config in install.sh).

-- Each feature lives in lib/ next to this file (~/.config/rex/lib links to rex/lib, see
-- link_rex_config in install.sh). Rex's require looks only in this file's directory.
--   lib/presets.lua      pane layout presets (Layout: … actions, ctrl+a alt+1/2/3/#)
--   lib/pane_stack.lua   several terminals taking turns in one pane slot (shift+cmd+…)
--   lib/issue_tree.lua   issue-tree trees as Rex sessions (cmd+i, shift+cmd+i, alt+cmd+i)

-- ctrl+a prefix, as in tmux and herdr -------------------------------------------
--   ctrl+a h/j/k/l   focus the pane in that direction
--   ctrl+a H/J/K/L   move the pane in that direction
--   ctrl+a -         split below
--   ctrl+a |         split right
--   ctrl+a ctrl+a    send ctrl+a to the program (start of line in the shell)
local vim_dirs = { h = "left", j = "down", k = "up", l = "right" }

for key, dir in pairs(vim_dirs) do
	rex.bind("ctrl+a>" .. key, "pane.focus", { direction = dir })
	rex.bind("ctrl+a>shift+" .. key, "pane.move", { direction = dir })
end
rex.bind("ctrl+a>-", "pane.split", { direction = "down" })
rex.bind("ctrl+a>shift+\\", "pane.split", { direction = "right" })
rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })

require("lib.presets")
require("lib.pane_stack")
require("lib.issue_tree")
