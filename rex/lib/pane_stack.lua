-- Pane stacks -------------------------------------------------------------------
-- Several terminals take turns in one pane slot, like herdr/plugins/pane-stack: the
-- rest of the tab stays put while the slot switches between them. Terminals that are
-- not shown are detached: they keep running, but no window shows them.
--   shift+cmd+o   add a shell (same directory) to this pane's stack and show it
--   shift+cmd+j   show the stack's next terminal, wrapping around
--   shift+cmd+k   show the stack's previous terminal
--   cmd+w         close this terminal and show the stack's next one; outside a
--                 stack, the app's usual Close (the palette also has "Pane Stack:
--                 Close and Show Next", which does nothing outside a stack)
--   shift+cmd+l   pick a terminal of this pane's stack. On a pane without a stack,
--                 pick a detached terminal of the session that no shown stack
--                 holds and bring it back: a terminal of a stack whose slot closed
--                 goes back to that slot, any other one goes beside this pane.
--   shift+cmd+m   pick a terminal of this session (another pane in any tab, or any
--                 terminal of another stack) and take just that one into this stack
--   shift+cmd+u   take this terminal out of its stack into a pane of its own beside
--                 the stack
-- The shown terminal's label reads "⧉ 2/3 nvim". Stacks are saved per session in
-- ~/.local/state/rex/pane-stack.json on the session's host; a stack left with one
-- terminal dissolves.
--
-- shift+cmd+o starts its shell with exit.on_completion = false: after an exit the
-- finished terminal keeps the slot until shift+cmd+j/k or cmd+w closes it. Other
-- members close with their slot, and shift+cmd+l from another pane puts a terminal
-- back there. Rex sends events only to `rex do` scripts, so nothing moves on by itself.

local collect = require("lib.tree").collect
local host_action = require("lib.host").action

-- REX_PANE_STACK_DIR moves the state for tests.
local STATE_DIR = os.getenv("REX_PANE_STACK_DIR") or (os.getenv("HOME") .. "/.local/state/rex")
local STACK_STATE = STATE_DIR .. "/pane-stack.json"
local STACK_LOCK = STACK_STATE .. ".lock"
local LOCK_STALE_SECS = 10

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
	local tmp = STACK_STATE .. ".tmp"
	local f = io.open(tmp, "w")
	if not f then
		rex.exec({ "mkdir", "-p", STATE_DIR })
		f = assert(io.open(tmp, "w"))
	end
	f:write(text)
	f:close()
	assert(os.rename(tmp, STACK_STATE))
end

-- A directory as a lock (mkdir either creates it or fails), holding the time it was
-- taken, so a lock left by an action that died is taken over after LOCK_STALE_SECS.
local function lock_take()
	for attempt = 1, 60 do
		local r = rex.exec({ "mkdir", STACK_LOCK })
		if r and r.ok then
			local f = io.open(STACK_LOCK .. "/time", "w")
			if f then
				f:write(tostring(os.time()))
				f:close()
			end
			return true
		end
		if attempt == 1 then
			rex.exec({ "mkdir", "-p", STATE_DIR })
		end
		local f = io.open(STACK_LOCK .. "/time", "r")
		local taken = f and tonumber(f:read("*a"))
		if f then
			f:close()
		end
		if taken and os.time() - taken > LOCK_STALE_SECS then
			os.remove(STACK_LOCK .. "/time")
			os.remove(STACK_LOCK)
		else
			rex.exec({ "sleep", "0.05" })
		end
	end
	return false
end

local function lock_release()
	os.remove(STACK_LOCK .. "/time")
	os.remove(STACK_LOCK)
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

	-- Detached blocks included.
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

	-- Only a terminal started with exit.on_completion = false stays open once its program exits.
	function api.finished(id)
		local ok, r = pcall(call, "block.method", { block_id = id, method = "process" })
		return ok and r.last_exit ~= nil and r.child == nil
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

	-- The terminal stays open when its shell exits, so the stack's slot doesn't close.
	function api.new_shell(cwd)
		local options = { exit = { on_completion = false } }
		options.cwd = cwd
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

	-- `to` takes the slot of `from`, which stays in view on its right.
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

	function api.view()
		return call("session.view", {})
	end

	-- Tiled blocks only.
	function api.tabs()
		local tabs = {}
		for _, window in ipairs(api.view().windows or {}) do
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

	-- Puts the detached terminal `id` back where a closed slot was (see slot_of): beside
	-- the slot's sibling block, or, when the sibling is a split, in a stand-in block
	-- split off that split and then closed. Returns false when the sibling is gone.
	function api.restore(id, slot, blocks)
		local args = { direction = slot.direction, side = slot.side, ratio = slot.ratio }
		if slot.sibling_block then
			local b = blocks[slot.sibling_block]
			if not b or b.placement ~= "placed" then
				return false
			end
			args.block_id, args.anchor_block_id = id, slot.sibling_block
			call("session.move_block", args)
		elseif slot.sibling_split then
			args.anchor_id = slot.sibling_split
			args.layout = {
				block = {
					flavor = "com.superlogical.terminal.shell",
					options = { shell = "none", login = false, command = { "/bin/cat" } },
				},
			}
			local ok, r = pcall(call, "session.new_split", args)
			if not ok or not r.block_ids or not r.block_ids[1] then
				return false
			end
			local stand_in = r.block_ids[1]
			call("session.move_block", { block_id = id, anchor_block_id = stand_in, direction = "horizontal", side = "after" })
			call("block.close", { block_id = stand_in })
		else
			return false
		end
		call("session.focus_block", { block_id = id })
		return true
	end

	function api.close(id)
		call("block.close", { block_id = id })
	end

	function api.label(id, text)
		call("session.set_block_label", { block_id = id, label = text })
	end

	return api
end

-- Where block `id` sits in a layout tree: its parent split's direction and ratio,
-- which side of it the block is on, and the other side (a block or a split).
local function slot_in(node, id)
	local s = node.split
	if not s then
		return nil
	end
	for _, side in ipairs({ "before", "after" }) do
		local child = s[side]
		if child.block_id == id then
			local other = s[side == "before" and "after" or "before"]
			return {
				direction = s.direction,
				side = side,
				ratio = s.ratio,
				sibling_block = other.block_id,
				sibling_split = other.split and other.split.split_id,
			}
		end
		local found = slot_in(child, id)
		if found then
			return found
		end
	end
end

-- nil when the block is alone in its tab (no split to put a terminal back into).
local function slot_of(view, id)
	for _, window in ipairs(view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			if layer.kind == "tiled" and layer.layout then
				local found = slot_in(layer.layout, id)
				if found then
					return found
				end
			end
		end
	end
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

local function shown_member(st, blocks)
	for _, m in ipairs(st.members) do
		local b = blocks[m.id]
		if b and b.placement == "placed" then
			return m.id
		end
	end
end

-- Detached terminals a pane without a stack can bring back, mapped to whether they
-- belong to a stack whose slot closed. Hidden members of a stack still shown in its
-- slot are left out: placing one elsewhere would show two terminals of that stack.
local function returnable(stacks, blocks)
	local found = {}
	for id, b in pairs(blocks) do
		if b.placement == "detached" and b.creator_name == "com.superlogical.terminal" then
			local st = stack_of(stacks, id)
			if not st then
				found[id] = false
			elseif st.slot and not shown_member(st, blocks) then
				found[id] = true
			end
		end
	end
	return found
end

-- Drops terminals that closed, and dissolves stacks left with fewer than two, giving
-- the last terminal its own label back. A stack whose slot closed (no member shown)
-- is kept while it remembers the slot, even with one terminal, so shift+cmd+l can put
-- it back there.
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
		local orphaned = #alive >= 1 and st.slot and not shown_member(st, blocks)
		if #alive >= 2 or orphaned then
			kept[#kept + 1] = st
		elseif #alive == 1 then
			pcall(api.label, alive[1].id, alive[1].label)
		end
	end
	return kept
end

local function stack_record_slots(stacks, api, blocks)
	local ok, view = pcall(api.view)
	if not ok then
		return
	end
	for _, st in ipairs(stacks) do
		local shown = shown_member(st, blocks)
		if shown then
			st.slot = slot_of(view, shown)
		end
	end
end

local function stack_relabel(api, st, id)
	for i, m in ipairs(st.members) do
		if m.id == id then
			pcall(api.label, id, ("⧉ %d/%d %s"):format(i, #st.members, api.name(id)))
		end
	end
end

-- Holds the lock from reading the stacks to saving them. The body isn't wrapped in
-- pcall, because pick and add wait in rex.ui.pick there; if it fails, the lock is
-- left behind and taken over once stale.
local function stack_run(ctx, fn)
	local sid = ctx.session_id
	local api = stack_api(sid)
	if not lock_take() then
		error("pane stack: " .. STACK_LOCK .. " is held")
	end
	local state = stack_load()
	local stacks = stack_prune(state[sid] or {}, api, api.blocks())
	fn(api, stacks, api.blocks(), ctx.block_id)
	local blocks = api.blocks()
	stacks = stack_prune(stacks, api, blocks)
	stack_record_slots(stacks, api, blocks)
	state[sid] = #stacks > 0 and stacks or nil
	stack_save(state)
	lock_release()
end

-- The next terminal of `st` after member `i`, `step` at a time, that is still
-- running. Finished terminals passed on the way are closed (they are detached, so
-- no pane moves) and left out of the stack.
local function next_running(api, st, i, step)
	local cur = st.members[i].id
	local n = #st.members
	local dead = {}
	local to
	for k = 1, n - 1 do
		local id = st.members[(i - 1 + k * step) % n + 1].id
		if api.finished(id) then
			dead[#dead + 1] = id
		else
			to = id
			break
		end
	end
	for _, id in ipairs(dead) do
		pcall(api.close, id)
	end
	local keep = {}
	for _, m in ipairs(st.members) do
		local gone = false
		for _, id in ipairs(dead) do
			gone = gone or m.id == id
		end
		if not gone then
			keep[#keep + 1] = m
		end
	end
	st.members = keep
	return to, cur
end

local function remove_member(st, id)
	for k, m in ipairs(st.members) do
		if m.id == id then
			return table.remove(st.members, k)
		end
	end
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

-- Moves on, closing the terminal it leaves when that one has finished.
local function stack_step(step)
	return function(api, stacks, _, cur)
		local st, i = stack_of(stacks, cur)
		if not st then
			return
		end
		local to = next_running(api, st, i, step)
		if not to then
			return
		end
		api.show(cur, to)
		if api.finished(cur) then
			pcall(api.close, cur)
			remove_member(st, cur)
		end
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
	local to = next_running(api, st, i, 1)
	if to then
		api.show(cur, to)
	end
	api.close(cur)
	remove_member(st, cur)
	if to then
		stack_relabel(api, st, to)
	end
end

-- A terminal shown in another stack's slot leaves that slot to that stack's next
-- terminal, as herdr's pane-stack adopt does.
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
		for id, orphaned in pairs(returnable(stacks, blocks)) do
			items[#items + 1] = {
				id = id,
				title = ("%s  (%s)"):format(api.name(id), blocks[id].label),
				subtitle = api.cwd(id),
				detail = orphaned and "back to its closed slot" or nil,
				icon = "terminal",
			}
		end
		if #items == 0 then
			rex.ui.pick({
				title = "Pane stack",
				items = { { id = "none", title = "No pane stack here" } },
			})
			return
		end
	end
	local choice = rex.ui.pick({
		title = st and "Pane stack" or "Detached terminals",
		placeholder = st and "Show a terminal of this stack" or "Bring a terminal back",
		items = items,
	})
	if not choice or choice == cur then
		return
	end
	if st then
		api.show(cur, choice)
		stack_relabel(api, st, choice)
		return
	end
	local other = stack_of(stacks, choice)
	local restored = other
		and other.slot
		and not shown_member(other, blocks)
		and api.restore(choice, other.slot, blocks)
	if not restored then
		api.place_beside(choice, cur)
	end
	if other then
		stack_relabel(api, other, choice)
	end
end

for _, a in ipairs({
	{ name = "stack_new", title = "Pane Stack: New Shell", fn = "new", key = "shift+cmd+o" },
	{ name = "stack_next", title = "Pane Stack: Next", fn = "next", key = "shift+cmd+j" },
	{ name = "stack_prev", title = "Pane Stack: Previous", fn = "prev", key = "shift+cmd+k" },
	{ name = "stack_close", title = "Pane Stack: Close and Show Next", fn = "close" },
	{ name = "stack_pick", title = "Pane Stack: List…", fn = "pick", key = "shift+cmd+l" },
	{ name = "stack_add", title = "Pane Stack: Add Pane…", fn = "add", key = "shift+cmd+m" },
	{ name = "stack_pop", title = "Pane Stack: Pop Out", fn = "pop", key = "shift+cmd+u" },
}) do
	-- On the session's own server, so the stacks are in that host's file.
	host_action({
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

-- Outside a stack, or when the stacks can't be read, the app's usual Close. Once a
-- stack close has started, a failure closes nothing more: the app's Close would hit
-- whichever pane has focus by then.
host_action({
	name = "stack_close_or_close",
	title = "Pane Stack: Close (cmd+w)",
	run = function(ctx)
		local started = false
		local ok, err = pcall(stack_run, ctx, function(api, stacks, blocks, cur)
			if stack_of(stacks, cur) then
				started = true
				stack_actions.close(api, stacks, blocks, cur)
			end
		end)
		-- Any failure but a held lock happened while this action held it.
		if not ok and not tostring(err):find(" is held", 1, true) then
			lock_release()
		end
		if started then
			if not ok then
				error(err, 0)
			end
		else
			rex.client.queue("client.close")
		end
	end,
})
rex.bind("cmd+w", "stack_close_or_close")

-- For `rex do` scripts, such as rex/tests/pane_stack_test.sh.
return { stack_api = stack_api, stack_load = stack_load, slot_of = slot_of, returnable = returnable }
