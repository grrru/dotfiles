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
--   shift+cmd+m   pick a terminal of this session (another pane in any tab, or any
--                 terminal of another stack) and take just that one into this stack
--   shift+cmd+u   take this terminal out of its stack into a pane of its own beside
--                 the stack
-- The shown terminal's label reads "⧉ 2/3 nvim". Stacks are saved per session in
-- ~/.local/state/rex/pane-stack.json on the session's host (see the actions below); a
-- stack left with one terminal dissolves.

local collect = require("lib.tree").collect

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
		call(
			"session.move_block",
			{ block_id = id, anchor_block_id = anchor, direction = "horizontal", side = "after" }
		)
		call("session.focus_block", { block_id = id })
	end

	-- Put the stack's next terminal `to` where `from` is, and keep `from` in view beside
	-- it, on the right.
	function api.pop(from, to)
		call("session.move_block", { block_id = to, anchor_block_id = from, direction = "horizontal", side = "before" })
		call("session.focus_block", { block_id = from })
	end

	function api.detach(id)
		call("session.detach_block", { block_id = id })
	end

	function api.focus(id)
		call("session.focus_block", { block_id = id })
	end

	-- The session's tabs, in order, each with the blocks of its tiled layout.
	function api.tabs()
		local tabs = {}
		for _, window in ipairs(call("session.view", {}).windows or {}) do
			local ids = {}
			for _, layer in ipairs(window.layers or {}) do
				if layer.kind == "tiled" and layer.layout then
					collect(layer.layout, ids)
				end
			end
			tabs[#tabs + 1] = { label = window.label, blocks = ids }
		end
		return tabs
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

-- Pick a terminal of this session and take it into this pane's stack after the shown
-- terminal. The list has the other panes of every tab and, for a pane that shows a
-- stack, every terminal of that stack, hidden ones included. Only the chosen terminal
-- moves: if it was shown in another stack's slot, that stack's next terminal takes the
-- slot, as herdr's pane-stack adopt does.
function stack_actions.add(api, stacks, blocks, cur)
	if not blocks[cur] or blocks[cur].placement ~= "placed" then
		return
	end
	local mine = stack_of(stacks, cur)
	local items = {}
	local function item(id, detail)
		items[#items + 1] = { id = id, title = api.name(id), subtitle = api.cwd(id), detail = detail, icon = "terminal" }
	end
	for n, tab in ipairs(api.tabs()) do
		for _, id in ipairs(tab.blocks) do
			local b = blocks[id]
			if id ~= cur and b and b.creator_name == "com.superlogical.terminal" then
				local other = stack_of(stacks, id)
				if not other then
					item(id, ("tab %d"):format(n))
				elseif other ~= mine then
					for k, m in ipairs(other.members) do
						if blocks[m.id] then
							item(m.id, ("tab %d · stack %d/%d%s"):format(n, k, #other.members, m.id == id and " shown" or ""))
						end
					end
				end
			end
		end
	end
	if #items == 0 then
		return
	end
	local choice = rex.ui.pick({
		title = "Add to pane stack",
		placeholder = "Take a terminal into this pane's stack",
		items = items,
	})
	if not choice or choice == cur or not blocks[choice] then
		return
	end
	local st, i = stack_of(stacks, cur)
	if not st then
		st, i = { members = { { id = cur, label = blocks[cur].label } } }, 1
		stacks[#stacks + 1] = st
	end
	local incoming = { id = choice, label = blocks[choice].label }
	local other, j = stack_of(stacks, choice)
	if other then
		incoming = table.remove(other.members, j)
		if blocks[choice].placement == "placed" and #other.members > 0 then
			-- It was shown: the other stack's next terminal takes its slot.
			local to = other.members[(j - 1) % #other.members + 1].id
			api.show(choice, to)
			stack_relabel(api, other, to)
		end
	end
	if blocks[choice].placement == "placed" and not (other and #other.members > 0) then
		api.detach(choice)
	end
	table.insert(st.members, i + 1, incoming)
	api.focus(cur)
	stack_relabel(api, st, cur)
end

-- Take the shown terminal out of its stack: the stack's next terminal takes the slot,
-- and this one stays in view beside it as a pane of its own.
function stack_actions.pop(api, stacks, _, cur)
	local st, i = stack_of(stacks, cur)
	if not st then
		return
	end
	local to = st.members[i % #st.members + 1].id
	api.pop(cur, to)
	local m = table.remove(st.members, i)
	pcall(api.label, cur, m.label)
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
	{ name = "stack_add", title = "Pane Stack: Add Pane…", fn = "add", key = "shift+cmd+m" },
	{ name = "stack_pop", title = "Pane Stack: Pop Out", fn = "pop", key = "shift+cmd+u" },
	{ name = "stack_exiting", title = "Pane Stack: Hand Slot to Next Terminal", fn = "exiting" },
}) do
	rex.action({
		name = a.name,
		title = a.title,
		run = function(ctx)
			-- In a session on another host, the Mac app runs this file in its own server,
			-- which reaches the host only by asking the app to relay each call, and keeps
			-- the stacks in this machine's file, where the host's zshexit hook can't see
			-- them. Hand the action to the host's server, which runs its own copy of this
			-- file there, with the host's file and no relay. Pickers still show here: the
			-- host asks the client that sent the action. If the host can't run it (say,
			-- its copy of this file is older), fail rather than run it here against this
			-- machine's file.
			if ctx.server then
				local origin = (ctx.origin == "key" or ctx.origin == "palette") and ctx.origin or nil
				local ok, err = rex.call("client.action", {
					action = a.name,
					session_id = ctx.session_id,
					block_id = ctx.block_id,
					origin = origin,
				})
				if not ok then
					error(("%s: %s (update rex/init.lua there)"):format(tostring(ctx.server), tostring(err)))
				end
				return
			end
			stack_run(ctx, stack_actions[a.fn])
		end,
	})
	if a.key then
		rex.bind(a.key, a.name)
	end
end
