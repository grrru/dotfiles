-- Rex config. ~/.config/rex/init.lua links here (see link_rex_config in install.sh).

-- Rex's require looks only in this file's directory, so ~/.config/rex/lib links to
-- rex/lib too.

-- ctrl+a prefix, as in tmux and herdr -------------------------------------------
--   ctrl+a h/j/k/l   focus the pane in that direction
--   ctrl+a H/J/K/L   move the pane in that direction
--   ctrl+a -         split below
--   ctrl+a |         split right
--   ctrl+a ctrl+a    send ctrl+a to the program (start of line in the shell)
--   ctrl+a r         resize mode: h/j/k/l move the divider, enter leaves
local vim_dirs = { h = "left", j = "down", k = "up", l = "right" }

-- Exclusive, so keys the mode doesn't bind don't reach the program.
rex.mode("resize", { exclusive = true })

for key, dir in pairs(vim_dirs) do
	rex.bind("ctrl+a>" .. key, "pane.focus", { direction = dir })
	rex.bind("ctrl+a>shift+" .. key, "pane.move", { direction = dir })
	rex.bind("resize/" .. key, "pane.resize", { direction = dir })
end
rex.bind("ctrl+a>-", "pane.split", { direction = "down" })
rex.bind("ctrl+a>shift+\\", "pane.split", { direction = "right" })
rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })
rex.bind("ctrl+a>r", "client.mode.enter", { name = "resize" })
rex.bind("resize/enter", "client.mode.exit")

require("lib.presets")
require("lib.pane_stack")
require("lib.issue_tree")
