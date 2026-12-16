-- Rex config. ~/.config/rex/init.lua links here (see link_rex_config in install.sh).

-- Pane presets ---------------------------------------------------------------
-- Rearrange the panes of the focused pane's tab, like herdr/scripts/pane-layout.sh:
--   even           every pane side by side, equal widths
--   two            2 panes side by side, the focused one 65%, the other 35%
--   three [size]   3 panes: left top and bottom, plus one on the right (65:35).
--                  size is the bottom-left height: a percentage ("30") or "Nlines"
-- Panes keep their layout order (top left first) and focus stays where it was.
-- A layout that already has the preset's shape only gets its ratios changed.

local function collect(node, out)
	if node.split then
		collect(node.split.before, out)
		collect(node.split.after, out)
	elseif node.block_id then
		out[#out + 1] = node.block_id
	end
	return out
end

-- "h(v(P,P),P)" style shape string of a layout tree.
local function shape_of(node)
	if not node.split then
		return "P"
	end
	local d = node.split.direction == "horizontal" and "h" or "v"
	return d .. "(" .. shape_of(node.split.before) .. "," .. shape_of(node.split.after) .. ")"
end

local function first_leaf(node)
	return node.split and first_leaf(node.split.before) or node.block_id
end

local function last_leaf(node)
	return node.split and last_leaf(node.split.after) or node.block_id
end

local function preset_api(sid)
	local function call(method, args)
		args.session_id = sid
		local result, err = rex.call(method, args)
		if not result then
			error(method .. ": " .. tostring(err))
		end
		return result
	end

	local api = {}

	-- The tiled layout tree holding block_id, or nil when it is floating.
	function api.layout_of(block_id)
		local view = call("session.view", {})
		for _, window in ipairs(view.windows or {}) do
			for _, layer in ipairs(window.layers or {}) do
				if layer.kind == "tiled" and layer.layout then
					for _, id in ipairs(collect(layer.layout, {})) do
						if id == block_id then
							return layer.layout
						end
					end
				end
			end
		end
	end

	-- Place block beside anchor: "horizontal" puts it on the right, "vertical" below.
	function api.move(block_id, anchor_id, direction)
		call("session.move_block", {
			block_id = block_id,
			anchor_block_id = anchor_id,
			direction = direction,
			side = "after",
		})
	end

	-- ratio is the share of the left (or top) side of the split between the two blocks.
	function api.resize(before_id, after_id, direction, ratio)
		call("session.resize_pane", {
			before_block_id = before_id,
			after_block_id = after_id,
			direction = direction,
			ratio = ratio,
		})
	end

	function api.rows(block_id)
		return call("block.method", { block_id = block_id, method = "size" }).rows
	end

	function api.focus(block_id)
		call("session.focus_block", { block_id = block_id })
	end

	return api
end

local presets = {}

function presets.even(api, layout, panes)
	local n = #panes
	if n < 2 then
		return
	end
	if shape_of(layout):find("v") then
		for i = 2, n do
			api.move(panes[i], panes[i - 1], "horizontal")
		end
		layout = api.layout_of(panes[1])
	end
	-- Each split gets the share of the panes on its left.
	local function even_out(node)
		if not node.split then
			return 1
		end
		local left, right = even_out(node.split.before), even_out(node.split.after)
		api.resize(last_leaf(node.split.before), first_leaf(node.split.after), "horizontal", left / (left + right))
		return left + right
	end
	even_out(layout)
end

function presets.two(api, layout, panes, focused)
	if #panes ~= 2 then
		error("the two preset needs exactly 2 panes in the tab")
	end
	if shape_of(layout) ~= "h(P,P)" then
		api.move(panes[2], panes[1], "horizontal")
	end
	api.resize(panes[1], panes[2], "horizontal", focused == panes[1] and 0.65 or 0.35)
end

function presets.three(api, layout, panes, focused, size)
	if #panes ~= 3 then
		error("the three preset needs exactly 3 panes in the tab")
	end
	local p1, p2, p3 = panes[1], panes[2], panes[3]
	if shape_of(layout) ~= "h(v(P,P),P)" then
		api.move(p3, p1, "horizontal") -- p1 | p3
		api.move(p2, p1, "vertical") -- p2 below p1
	end
	api.resize(p1, p3, "horizontal", 0.65)

	local top
	local lines = tostring(size or "30"):match("^(%d+)lines$")
	if lines then
		-- The left column's rows are the two panes' rows together.
		local total = api.rows(p1) + api.rows(p2)
		top = (total - tonumber(lines)) / total
	else
		top = 1 - tonumber((tostring(size or "30"):gsub("%%$", ""))) / 100
	end
	top = math.max(0.01, math.min(0.99, top))
	api.resize(p1, p2, "vertical", top)
end

local function arrange(ctx, name, size)
	local api = preset_api(ctx.session_id)
	local layout = api.layout_of(ctx.block_id)
	if not layout then
		return -- a floating pane has no tiled layout to arrange
	end
	presets[name](api, layout, collect(layout, {}), ctx.block_id, size)
	api.focus(ctx.block_id)
end

-- One action per preset, so each shows in the command palette (shift+cmd+p) by name.
-- No keys are bound; add rex.bind lines here to give one a shortcut.
local layouts = {
	{ name = "layout_even", title = "Layout: Even", preset = "even" },
	{ name = "layout_two", title = "Layout: Two (65:35)", preset = "two" },
	{ name = "layout_three", title = "Layout: Three (bottom-left 30%)", preset = "three", size = "30" },
	{ name = "layout_three_1line", title = "Layout: Three (bottom-left 1 line)", preset = "three", size = "1lines" },
}

for _, l in ipairs(layouts) do
	rex.action({
		name = l.name,
		title = l.title,
		run = function(ctx)
			arrange(ctx, l.preset, l.size)
		end,
	})
end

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

-- Layout presets on the herdr keys (they also stay in the command palette):
--   ctrl+a alt+1   even
--   ctrl+a alt+2   two (65:35)
--   ctrl+a alt+3   three, bottom-left 30%
--   ctrl+a alt+#   three, bottom-left 1 line
rex.bind("ctrl+a>alt+1", "layout_even")
rex.bind("ctrl+a>alt+2", "layout_two")
rex.bind("ctrl+a>alt+3", "layout_three")
rex.bind("ctrl+a>alt+shift+3", "layout_three_1line")

-- Pane stacks -------------------------------------------------------------------
-- Several terminals take turns in one pane slot, like herdr/plugins/pane-stack: the
-- rest of the tab stays put while the slot switches between them. Terminals that are
-- not shown are detached: they keep running, but no window shows them.
--   shift+cmd+o   add a shell (same directory) to this pane's stack and show it
--   shift+cmd+j   show the stack's next terminal, wrapping around
--   shift+cmd+k   show the stack's previous terminal
--   shift+cmd+x   close this terminal and show the stack's next one
--   shift+cmd+l   pick a terminal of this pane's stack. On a pane without a stack,
--                 pick a detached terminal of the session (say, from a stack whose
--                 shown terminal exited) and bring it back beside this pane.
-- The shown terminal's label reads "⧉ 2/3 nvim". Stacks are saved per session in
-- ~/.local/state/rex/pane-stack.json; a stack left with one terminal dissolves.

local STACK_STATE = os.getenv("HOME") .. "/.local/state/rex/pane-stack.json"

local function stack_load()
	local f = io.open(STACK_STATE, "r")
	if not f then
		return {}
	end
	local text = f:read("*a")
	f:close()
	return rex.json.decode(text) or {}
end

local function stack_save(state)
	local text = assert(rex.json.encode(state))
	local f = io.open(STACK_STATE, "w")
	if not f then
		rex.exec({ "mkdir", "-p", (STACK_STATE:gsub("/[^/]*$", "")) })
		f = assert(io.open(STACK_STATE, "w"))
	end
	f:write(text)
	f:close()
end

local function stack_api(sid)
	local function call(method, args)
		args.session_id = sid
		local result, err = rex.call(method, args)
		if not result then
			error(method .. ": " .. tostring(err))
		end
		return result
	end

	local api = {}

	-- Every block of the session by ID, detached ones included.
	function api.blocks()
		local map = {}
		for _, b in ipairs(call("session.list_blocks", {}).blocks or {}) do
			map[b.block_id] = b
		end
		return map
	end

	-- The program in the foreground, such as zsh, nvim or claude.
	function api.name(id)
		local ok, r = pcall(call, "block.method", { block_id = id, method = "process" })
		local fg = ok and r.foreground
		if not fg then
			return "shell"
		end
		return ((fg.argv0 or fg.name or "shell"):gsub("^%-", ""):gsub("^.*/", ""))
	end

	function api.cwd(id)
		local ok, r = pcall(call, "block.method", { block_id = id, method = "pwd" })
		if not ok or not r.pwd then
			return nil
		end
		local path = r.pwd:gsub("^file://[^/]*", "")
		return (path:gsub("%%(%x%x)", function(h)
			return string.char(tonumber(h, 16))
		end))
	end

	-- A new shell, detached.
	function api.new_shell(cwd)
		local options = cwd and { cwd = cwd } or nil
		return call("session.new_block", { flavor = "com.superlogical.terminal.shell", options = options }).block_id
	end

	-- Put the detached terminal `to` in the slot of `from`, and detach `from`. Placing
	-- `to` beside `from` splits the slot, and detaching `from` removes that split again,
	-- so `to` gets the slot's exact place and size and no other pane moves.
	function api.show(from, to)
		call("session.move_block", { block_id = to, anchor_block_id = from, direction = "horizontal", side = "after" })
		call("session.detach_block", { block_id = from })
		call("session.focus_block", { block_id = to })
	end

	function api.place_beside(id, anchor)
		call("session.move_block", { block_id = id, anchor_block_id = anchor, direction = "horizontal", side = "after" })
		call("session.focus_block", { block_id = id })
	end

	function api.close(id)
		call("block.close", { block_id = id })
	end

	function api.label(id, text)
		call("session.set_block_label", { block_id = id, label = text })
	end

	return api
end

local function stack_of(stacks, id)
	for _, st in ipairs(stacks) do
		for i, m in ipairs(st.members) do
			if m.id == id then
				return st, i
			end
		end
	end
end

-- Drops terminals that closed, and dissolves stacks left with fewer than two,
-- giving the last terminal its own label back.
local function stack_prune(stacks, api, blocks)
	local kept = {}
	for _, st in ipairs(stacks) do
		local alive = {}
		for _, m in ipairs(st.members) do
			if blocks[m.id] then
				alive[#alive + 1] = m
			end
		end
		st.members = alive
		if #alive >= 2 then
			kept[#kept + 1] = st
		elseif #alive == 1 then
			pcall(api.label, alive[1].id, alive[1].label)
		end
	end
	return kept
end

local function stack_relabel(api, st, id)
	for i, m in ipairs(st.members) do
		if m.id == id then
			pcall(api.label, id, ("⧉ %d/%d %s"):format(i, #st.members, api.name(id)))
		end
	end
end

-- Runs fn(api, stacks, blocks, focused) with this session's stacks, then saves them.
local function stack_run(ctx, fn)
	local sid = ctx.session_id
	local api = stack_api(sid)
	local state = stack_load()
	local stacks = stack_prune(state[sid] or {}, api, api.blocks())
	fn(api, stacks, api.blocks(), ctx.block_id)
	stacks = stack_prune(stacks, api, api.blocks())
	state[sid] = #stacks > 0 and stacks or nil
	stack_save(state)
end

local stack_actions = {}

function stack_actions.new(api, stacks, blocks, cur)
	if not blocks[cur] or blocks[cur].placement == "detached" then
		return
	end
	local st, i = stack_of(stacks, cur)
	if not st then
		st, i = { members = { { id = cur, label = blocks[cur].label } } }, 1
		stacks[#stacks + 1] = st
	end
	local new = api.new_shell(api.cwd(cur))
	table.insert(st.members, i + 1, { id = new, label = "shell" })
	api.show(cur, new)
	stack_relabel(api, st, new)
end

local function stack_step(step)
	return function(api, stacks, _, cur)
		local st, i = stack_of(stacks, cur)
		if not st then
			return
		end
		local to = st.members[(i - 1 + step) % #st.members + 1].id
		api.show(cur, to)
		stack_relabel(api, st, to)
	end
end

stack_actions.next = stack_step(1)
stack_actions.prev = stack_step(-1)

function stack_actions.close(api, stacks, _, cur)
	local st, i = stack_of(stacks, cur)
	if not st then
		return
	end
	local to = st.members[i % #st.members + 1].id
	api.show(cur, to)
	api.close(cur)
	table.remove(st.members, i)
	stack_relabel(api, st, to)
end

-- The shell of a stack's shown terminal is exiting (the zshexit hook in
-- zsh/zsh_config.sh runs this): hand the slot to the stack's next terminal while the
-- pane still exists, so the slot stays and the rest of the stack stays in view.
function stack_actions.exiting(api, stacks, blocks, cur)
	local st, i = stack_of(stacks, cur)
	if not st or not blocks[cur] or blocks[cur].placement ~= "placed" then
		return
	end
	local to = st.members[i % #st.members + 1].id
	api.show(cur, to)
	table.remove(st.members, i)
	stack_relabel(api, st, to)
end

function stack_actions.pick(api, stacks, blocks, cur)
	local st = stack_of(stacks, cur)
	local items = {}
	if st then
		for i, m in ipairs(st.members) do
			items[#items + 1] = {
				id = m.id,
				title = ("%d: %s"):format(i, api.name(m.id)),
				subtitle = api.cwd(m.id),
				detail = m.id == cur and "shown" or nil,
				icon = "terminal",
			}
		end
	else
		for id, b in pairs(blocks) do
			if b.placement == "detached" and b.creator_name == "com.superlogical.terminal" then
				items[#items + 1] = {
					id = id,
					title = ("%s  (%s)"):format(api.name(id), b.label),
					subtitle = api.cwd(id),
					icon = "terminal",
				}
			end
		end
		if #items == 0 then
			return
		end
	end
	local choice = rex.ui.pick({
		title = st and "Pane stack" or "Detached terminals",
		placeholder = st and "Show a terminal of this stack" or "Bring a terminal back beside this pane",
		items = items,
	})
	if not choice or choice == cur then
		return
	end
	if st then
		api.show(cur, choice)
		stack_relabel(api, st, choice)
	else
		api.place_beside(choice, cur)
		local other = stack_of(stacks, choice)
		if other then
			stack_relabel(api, other, choice)
		end
	end
end

for _, a in ipairs({
	{ name = "stack_new", title = "Pane Stack: New Shell", fn = "new", key = "shift+cmd+o" },
	{ name = "stack_next", title = "Pane Stack: Next", fn = "next", key = "shift+cmd+j" },
	{ name = "stack_prev", title = "Pane Stack: Previous", fn = "prev", key = "shift+cmd+k" },
	{ name = "stack_close", title = "Pane Stack: Close and Show Next", fn = "close", key = "shift+cmd+x" },
	{ name = "stack_pick", title = "Pane Stack: List…", fn = "pick", key = "shift+cmd+l" },
	{ name = "stack_exiting", title = "Pane Stack: Hand Slot to Next Terminal", fn = "exiting" },
}) do
	rex.action({
		name = a.name,
		title = a.title,
		run = function(ctx)
			stack_run(ctx, stack_actions[a.fn])
		end,
	})
	if a.key then
		rex.bind(a.key, a.name)
	end
end

-- Issue trees -------------------------------------------------------------------
-- The issue-tree CLI (herdr/plugins/issue-tree) keeps the trees; here a tree opens as
-- a Rex session instead of a herdr workspace: a shell in the issue folder on the left
-- and `claude agents` in the tree's session folder on the right (65:35). The session
-- is named after the tree folder, so opening a tree again goes back to its session.
-- Everything happens on the host of the session the keys are pressed in: this Mac's
-- trees from a local session, a remote host's from a session on that host.
--   cmd+i         issue tree list, most recently worked on first
--   shift+cmd+i   new issue tree: issue, tag, repositories and session folder
--   alt+cmd+i     clean up a tree (issue-tree clean), then close its session
-- issue-tree itself only makes and cleans up trees; the session layout (right pane folder,
-- its command, the split) comes from its list --json, the same values herdr opens with.
-- On a remote host issue-tree runs the first way that works, fastest first:
--   1. over ssh through a master connection kept open at IT_SSH_CONTROL (it_sh_ssh),
--      about 0.4 s for the list; only where that connection is, such as one Mac
--   2. with rex.exec.session (it_sh_session), about 0.6 s; Rex 1.0.2 on, from any client
--   3. in a hidden terminal made by hand and read back (it_sh_remote), about 0.9 s
-- For a host behind a login that needs a person (a 2FA push, an expiring ticket), keep
-- one ssh master connection open for Rex, and add the host at the local end of an
-- ssh -L forward of its server socket over it, so neither the app nor this logs in again.

-- The layout for an issue-tree too old to put it in list --json.
local ISSUE_TREE_RIGHT_CMD = "claude agents"
local ISSUE_TREE_RATIO = 0.65
-- ssh ControlPath of the master connection to a host, by its Rex host label, which is
-- also its ssh host name.
local IT_SSH_CONTROL = (os.getenv("HOME") or "~") .. "/.ssh/cm-rex-%s"

local function sh_quote(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- The Rex host label of the session the action runs in, or nil for this Mac.
local function it_host(ctx)
	if not ctx.server then
		return nil
	end
	local server = tostring(ctx.server)
	for _, label in ipairs(rex.servers() or {}) do
		if server == label or server:find(label, 1, true) then
			return label
		end
	end
	return server
end

local function it_where(host)
	return host or "this Mac"
end

-- An API call to the remote host of the session the action ran in. rex.call goes to
-- the server that owns the action's session; rex.server(host) is the fallback. For an
-- ssh:// host that one makes its own ssh login, which fails when the login needs a
-- person.
local function it_remote_call(host, method, args)
	local result, err = rex.call(method, args)
	if result then
		return result
	end
	local result2, err2 = rex.server(host).call(method, args)
	if result2 then
		return result2
	end
	return nil, tostring(err) .. " / " .. tostring(err2)
end

-- On a remote host, runs the command line with rex.exec.session in the session the
-- action runs for, which Rex runs in a hidden terminal on that session's host. Returns
-- nil, having run nothing, where Rex doesn't have it (before 1.0.2).
local function it_sh_session(host, cmdline)
	if type(rex.exec.session) ~= "function" then
		return nil
	end
	-- Long enough for setup, which runs git; the default is 10 seconds.
	local r = rex.exec.session({ "sh", "-c", cmdline }, { timeout = 120 })
	if not r then
		return nil
	end
	if r.ok then
		return r.output
	end
	if r.timed_out then
		error(host .. ": issue-tree didn't finish in 120 seconds")
	end
	error(host .. ": " .. (r.output ~= "" and r.output or ("exit " .. tostring(r.code))):gsub("%s+$", ""))
end

-- On a remote host, runs the command line in a hidden terminal of the session the keys
-- were pressed in, and reads its screen back between two markers, for a Rex without
-- rex.exec.session. The terminal is made over a connection of its own, attached to that
-- session, so nothing here touches the app's connection to it.
local function it_sh_remote(host, sid, cmdline)
	local server = rex.server(host)
	local function call(method, args)
		args.session_id = sid
		local result, err = server.call(method, args)
		if not result then
			error(host .. ": " .. method .. ": " .. tostring(err))
		end
		return result
	end
	-- Only a connection attached to the session can make a block in it.
	call("session.attach", {})
	local BEGIN, FINISH = "@@issue_tree_out@@", "@@issue_tree_end@@"
	local block = call("session.new_block", {
		flavor = "com.superlogical.terminal.shell",
		label = "issue-tree",
		-- Through the user's login shell, which sets WORKTREE and PATH. Running
		-- `zsh -ic` directly instead leaves the screen empty on some hosts.
		options = {
			command = { "sh", "-c", ("printf '\\n%s\\n'; (%s); printf '\\n%s %%s\\n' $?"):format(BEGIN, cmdline, FINISH) },
			exit = { on_completion = false },
		},
	}).block_id
	local body, code, text
	local deadline = os.time() + 25
	repeat
		rex.exec({ "sleep", "0.3" })
		local ok, r = pcall(call, "block.method", { block_id = block, method = "format", args = { format = "text", unwrap = true } })
		text = ok and r.content or ""
		-- The screen may start with BEGIN: the blank line printed before it is dropped
		-- when nothing came before it.
		local _, b = text:find(BEGIN .. "\n", 1, true)
		local f = b and text:find(FINISH .. " ", b, true)
		if f then
			body = text:sub(b + 1, f - 1):gsub("\n$", "")
			code = tonumber(text:match("(%d+)", f + #FINISH))
		end
	until body or os.time() > deadline
	pcall(call, "block.close", { block_id = block })
	if not body then
		local tail = (text or ""):gsub("%s+$", ""):sub(-300)
		error(host .. ": issue-tree didn't finish in 25 seconds. Screen: " .. (tail ~= "" and tail or "(empty)"))
	end
	if code ~= 0 then
		error(host .. ": " .. body:gsub("%s+$", ""))
	end
	return body
end

-- On a remote host, runs the command line over ssh through the master connection at
-- IT_SSH_CONTROL, so it logs in to nothing. Returns nil, having run nothing, when that
-- connection isn't there. The remote login shell runs it, so WORKTREE and WORKSPACE have
-- to come from what a non-interactive shell there reads.
local function it_sh_ssh(host, cmdline)
	local control = IT_SSH_CONTROL:format(host)
	local ssh = { "ssh", "-S", control, "-o", "ControlMaster=no", "-o", "BatchMode=yes" }
	-- A time limit, so a connection that stopped answering can't hang the action. The
	-- command's is long because setup runs git, and cutting it off would leave a tree
	-- half made.
	local function argv(seconds, ...)
		local a = { "timeout", tostring(seconds) }
		for _, v in ipairs(ssh) do
			a[#a + 1] = v
		end
		for _, v in ipairs({ ... }) do
			a[#a + 1] = v
		end
		return a
	end
	local check = rex.exec(argv(5, "-O", "check", host))
	if not check or not check.ok then
		return nil
	end
	local r = rex.exec(argv(120, host, cmdline))
	if r and r.ok then
		return r.stdout
	end
	local code = r and r.code
	-- 124 is timeout's, 255 ssh's own failure: a connection left from before the Mac
	-- slept still answers the check above.
	if code == 124 or code == 255 then
		error(host .. ": the ssh connection at " .. control .. " isn't answering; open it again")
	end
	local msg = r and (r.stderr ~= "" and r.stderr or ("exit " .. tostring(code))) or "command failed"
	error(host .. ": " .. msg:gsub("%s+$", ""))
end

-- Runs a shell command line in an interactive zsh, which sets WORKTREE and WORKSPACE:
-- here on this Mac, or on the remote host of the session the action ran in. Returns
-- stdout, or raises with the error output.
local function it_sh(ctx, host, cmdline)
	if host then
		return it_sh_ssh(host, cmdline) or it_sh_session(host, cmdline) or it_sh_remote(host, ctx.session_id, cmdline)
	end
	local r = rex.exec({ "zsh", "-ic", cmdline })
	if not r or not r.ok then
		local msg = r and (r.stderr ~= "" and r.stderr or ("exit " .. tostring(r.code))) or "command failed"
		error(it_where(host) .. ": " .. msg:gsub("%s+$", ""))
	end
	return r.stdout
end

local function it_call(host, method, args)
	local result, err
	if host then
		result, err = it_remote_call(host, method, args)
	else
		result, err = rex.call(method, args)
	end
	if not result then
		error(it_where(host) .. ": " .. method .. ": " .. tostring(err))
	end
	return result
end

local function it_trees(ctx, host)
	return rex.json.decode(it_sh(ctx, host, "issue-tree list --json")) or {}
end

local function it_ago(t)
	local d = os.time() - (t or 0)
	if d < 3600 then
		return ("%d분 전"):format(math.max(1, math.floor(d / 60)))
	elseif d < 86400 then
		return ("%d시간 전"):format(math.floor(d / 3600))
	end
	return ("%d일 전"):format(math.floor(d / 86400))
end

local function it_repos(tree)
	local parts = {}
	for _, r in ipairs(tree.repos or {}) do
		local mark = ""
		if (r.dirty or 0) > 0 then
			mark = mark .. " ✎" .. r.dirty
		end
		if (r.ahead or 0) > 0 then
			mark = mark .. " ↑" .. r.ahead
		end
		parts[#parts + 1] = r.repo:gsub("^.*/", "") .. (mark ~= "" and mark or " ✓")
	end
	return table.concat(parts, "   ")
end

-- Asks this app, through the host's server, to show a session of that host. Returns
-- false when the app refuses (Remote Control off) or can't be found there.
local function it_select_remote(ctx, host, sid)
	local me = rex.call("client.inspect", { client_id = ctx.client_id })
	local label = me and me.client and me.client.info and me.client.info.label
	local list = rex.server(host).call("client.list", {})
	local target
	for _, c in ipairs(list and list.clients or {}) do
		local info = c.info or {}
		if info.kind == "app" and (label == nil or info.label == label) then
			target = c.client_id
		end
	end
	if not target then
		return false
	end
	local ok = rex.server(host).call("client.perform", {
		client_id = target,
		action = "session.select",
		args = { session_id = sid },
	})
	return ok ~= nil
end

-- Goes to the tree's session, creating it first.
local function it_open(ctx, host, tree)
	local sid
	for _, s in ipairs(it_call(host, "session.list", {}).sessions or {}) do
		if s.label == tree.name then
			sid = s.session_id
		end
	end
	if not sid then
		local shell = "com.superlogical.terminal.shell"
		local right_cmd = tree.right_cmd or ISSUE_TREE_RIGHT_CMD
		-- Typed into a shell, as herdr's `pane run` does, so the shell stays when the program
		-- exits. An empty right_cmd leaves just the shell.
		local right = { cwd = tree.session_cwd or tree.dir }
		if right_cmd ~= "" then
			right.initial_input = right_cmd .. "\n"
		end
		sid = it_call(host, "session.create", {
			label = tree.name,
			initial_windows = {
				{
					layout = rex.layout.horizontal(
						tonumber(tree.ratio) or ISSUE_TREE_RATIO,
						rex.layout.block({ flavor = shell, options = { cwd = tree.dir } }),
						rex.layout.block({ flavor = shell, options = right })
					),
				},
			},
		}).session_id
	end
	if not host then
		rex.client.queue("session.select", { session_id = sid })
		return
	end
	-- The app runs these actions from this Mac's server and looks a session up there,
	-- so a session on another host can only be selected by asking the app through that
	-- host's server, which it accepts only with Remote Control on (Settings > General).
	-- Without it, open the session list instead, where the tree's session now is.
	if not it_select_remote(ctx, host, sid) then
		rex.client.queue("session.switch")
	end
end

-- The trees as pick items, most recently worked on first; one note item when there are none.
local function it_tree_items(trees, host)
	local items = {}
	for _, t in ipairs(trees) do
		items[#items + 1] = {
			id = t.name,
			title = ("#%s  %s"):format(t.num or "?", t.tag ~= "" and t.tag or t.name),
			subtitle = it_repos(t),
			detail = it_ago(t.latest),
			icon = "branch",
		}
	end
	if #items == 0 then
		items[1] = { id = "none", title = "No issue trees on " .. it_where(host), subtitle = "shift+cmd+i makes one" }
	end
	return items
end

rex.action({
	name = "issue_tree_pick",
	title = "Issue Trees…",
	run = function(ctx)
		local host = it_host(ctx)
		local trees = it_trees(ctx, host)
		local items = it_tree_items(trees, host)
		local choice = rex.ui.pick({ title = "Issue trees on " .. it_where(host), placeholder = "Open a tree", items = items })
		for _, t in ipairs(trees) do
			if t.name == choice then
				it_open(ctx, host, t)
			end
		end
	end,
})

rex.action({
	name = "issue_tree_new",
	title = "New Issue Tree…",
	run = function(ctx)
		local host = it_host(ctx)
		local issue = rex.ui.input({ title = "New issue tree on " .. it_where(host), placeholder = "Issue number or link" })
		if not issue or issue == "" then
			return
		end
		local tag = rex.ui.input({ title = "Tag", placeholder = "Appended to the folder and branch, such as auth (empty for none)" })
		if not tag then
			return
		end

		local names = {}
		for name in it_sh(ctx, host, 'for d in "$WORKSPACE"/*/.git; do d=${d%/.git}; echo ${d##*/}; done'):gmatch("[^\n]+") do
			names[#names + 1] = { id = name, title = name, icon = "folder" }
		end
		local repos = rex.ui.pick({ title = "Repositories", placeholder = "Tick the repositories for this tree", items = names, multiple = true })
		if not repos or #repos == 0 then
			return
		end

		local places = { { id = "issue", title = "Issue folder", icon = "folder" } }
		for _, r in ipairs(repos) do
			places[#places + 1] = { id = "main:" .. r, title = r .. " (main checkout)", icon = "folder" }
		end
		local place = rex.ui.pick({ title = "Session folder", placeholder = "Where claude agents runs", items = places })
		if not place then
			return
		end

		-- --no-open is for an issue-tree from before setup stopped opening a herdr workspace
		-- by itself; a newer one takes it and does nothing.
		local cmd = { "issue-tree setup", sh_quote(issue), "--tag", sh_quote(tag), "--session", sh_quote(place), "--no-open" }
		for _, r in ipairs(repos) do
			cmd[#cmd + 1] = "--repo " .. sh_quote(r)
		end
		it_sh(ctx, host, table.concat(cmd, " "))

		local num = issue:match("(%d+)%s*$")
		for _, t in ipairs(it_trees(ctx, host)) do
			if t.num == num and (t.tag or "") == tag then
				it_open(ctx, host, t)
				return
			end
		end
	end,
})

-- issue-tree clean's plans for keeping and for deleting the remote branch, from one run.
local IT_PLAN_SEP = "@@issue_tree_plan@@"
local function it_clean_plans(ctx, host, name)
	local q = sh_quote(name)
	local out = it_sh(ctx, host, ("issue-tree clean %s --dry-run --json --remote keep && echo %s && issue-tree clean %s --dry-run --json --remote delete"):format(q, IT_PLAN_SEP, q))
	local at = out:find(IT_PLAN_SEP, 1, true)
	local keep = at and rex.json.decode(out:sub(1, at - 1))
	local delete = at and rex.json.decode(out:sub(at + #IT_PLAN_SEP))
	if not keep or not delete then
		error(it_where(host) .. ": couldn't read the cleanup plan: " .. out:sub(1, 200))
	end
	return keep, delete
end

local function it_plan_note(plan)
	if #(plan.warnings or {}) == 0 then
		return "Nothing is lost"
	end
	return "⚠ " .. table.concat(plan.warnings, " · ")
end

-- Closes the tree's session on its host, when there is one.
local function it_close_session(host, name)
	for _, s in ipairs(it_call(host, "session.list", {}).sessions or {}) do
		if s.label == name then
			it_call(host, "session.destroy", { session_id = s.session_id })
		end
	end
end

rex.action({
	name = "issue_tree_clean",
	title = "Clean Up Issue Tree…",
	run = function(ctx)
		local host = it_host(ctx)
		local trees = it_trees(ctx, host)
		local name = rex.ui.pick({
			title = "Clean up an issue tree on " .. it_where(host),
			placeholder = "Remove its worktrees, branches, folder and Claude sessions",
			items = it_tree_items(trees, host),
		})
		if not name or name == "none" then
			return
		end

		local keep, delete = it_clean_plans(ctx, host, name)
		local summary = ("%d worktrees · %d Claude sessions · its session closes"):format(#(keep.worktrees or {}), #(keep.sessions or {}))
		local mode = rex.ui.pick({
			title = "Clean up " .. name,
			placeholder = summary,
			items = {
				{ id = "delete", title = "Clean up, deleting origin/" .. (delete.branch or "?"), subtitle = it_plan_note(delete), icon = "trash" },
				{ id = "keep", title = "Clean up, keeping the remote branch", subtitle = it_plan_note(keep), icon = "trash" },
				{ id = "cancel", title = "Cancel" },
			},
		})
		if mode ~= "delete" and mode ~= "keep" then
			return
		end
		-- As issue-tree asks for y: always when deleting the remote branch, otherwise only
		-- when something is lost. Cancel comes first, so a stray return changes nothing.
		local plan = mode == "delete" and delete or keep
		if plan.confirm then
			local lines = {}
			for _, w in ipairs(plan.warnings or {}) do
				lines[#lines + 1] = w
			end
			if mode == "delete" then
				lines[#lines + 1] = "deletes origin/" .. (plan.branch or "?")
			end
			local sure = rex.ui.pick({
				title = "Clean up " .. name .. "? This can't be undone",
				placeholder = table.concat(lines, " · "),
				items = {
					{ id = "no", title = "Cancel" },
					{ id = "yes", title = "Clean up " .. name, subtitle = table.concat(lines, " · "), icon = "trash" },
				},
			})
			if sure ~= "yes" then
				return
			end
		end

		it_sh(ctx, host, ("issue-tree clean %s --remote %s --yes"):format(sh_quote(name), mode))
		it_close_session(host, name)
	end,
})

rex.bind("cmd+i", "issue_tree_pick")
rex.bind("shift+cmd+i", "issue_tree_new")
rex.bind("alt+cmd+i", "issue_tree_clean")
