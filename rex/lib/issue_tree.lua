-- Issue trees -------------------------------------------------------------------
-- Opens an issue-tree (tools/issue-tree) as a Rex session named after the tree
-- folder: a shell in the issue folder on the left and `claude` in the session
-- folder on the right, as issue-tree's list --json describes. Everything runs on the
-- host of the session the keys are pressed in.
--   cmd+i         issue tree list, most recently worked on first
--   shift+cmd+i   new issue tree
--   alt+cmd+i     clean up a tree, then close its session

local host_action = require("lib.host").action

-- For an issue-tree whose list --json has no right_cmd or ratio.
local ISSUE_TREE_RIGHT_CMD = "claude"
local ISSUE_TREE_RATIO = 0.65

local function sh_quote(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local where_name
local function where()
	if not where_name then
		local os_name = rex.exec({ "uname", "-s" })
		local host = rex.exec({ "hostname", "-s" })
		if os_name and os_name.ok and os_name.stdout:match("^Darwin") then
			where_name = "this Mac"
		else
			where_name = host and host.ok and host.stdout:gsub("%s+$", "") or "this host"
		end
	end
	return where_name
end

-- Interactive, because WORKTREE and WORKSPACE come from .zshrc.
local function it_sh(cmdline)
	local r = rex.exec({ "zsh", "-ic", cmdline })
	if not r or not r.ok then
		local msg = r and (r.stderr ~= "" and r.stderr or ("exit " .. tostring(r.code))) or "command failed"
		error(where() .. ": " .. msg:gsub("%s+$", ""))
	end
	return r.stdout
end

local function it_call(method, args)
	local result, err = rex.call(method, args)
	if not result then
		error(where() .. ": " .. method .. ": " .. tostring(err))
	end
	return result
end

local function it_trees()
	return rex.json.decode(it_sh("issue-tree list --json")) or {}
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

local function it_open(tree)
	local sid
	for _, s in ipairs(it_call("session.list", {}).sessions or {}) do
		if s.label == tree.name then
			sid = s.session_id
		end
	end
	if not sid then
		local shell = "com.superlogical.terminal.shell"
		local right_cmd = tree.right_cmd or ISSUE_TREE_RIGHT_CMD
		-- Typed into a shell, so the shell stays when the program exits.
		local right = { cwd = tree.session_cwd or tree.dir }
		if right_cmd ~= "" then
			right.initial_input = right_cmd .. "\n"
		end
		sid = it_call("session.create", {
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
	rex.client.queue("session.select", { session_id = sid })
end

local function it_tree_items(trees)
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
		items[1] = { id = "none", title = "No issue trees on " .. where(), subtitle = "shift+cmd+i makes one" }
	end
	return items
end

host_action({
	name = "issue_tree_pick",
	title = "Issue Trees…",
	run = function()
		local trees = it_trees()
		local choice =
			rex.ui.pick({ title = "Issue trees on " .. where(), placeholder = "Open a tree", items = it_tree_items(trees) })
		for _, t in ipairs(trees) do
			if t.name == choice then
				it_open(t)
			end
		end
	end,
})

host_action({
	name = "issue_tree_new",
	title = "New Issue Tree…",
	run = function()
		local issue = rex.ui.input({ title = "New issue tree on " .. where(), placeholder = "Issue number or link" })
		if not issue or issue == "" then
			return
		end
		local tag = rex.ui.input({
			title = "Tag",
			placeholder = "Appended to the folder and branch, such as auth (empty for none)",
		})
		if not tag then
			return
		end

		local names = {}
		for name in it_sh('for d in "$WORKSPACE"/*/.git; do d=${d%/.git}; echo ${d##*/}; done'):gmatch("[^\n]+") do
			names[#names + 1] = { id = name, title = name, icon = "folder" }
		end
		local repos = rex.ui.pick({
			title = "Repositories",
			placeholder = "Tick the repositories for this tree",
			items = names,
			multiple = true,
		})
		if not repos or #repos == 0 then
			return
		end

		local places = { { id = "issue", title = "Issue folder", icon = "folder" } }
		for _, r in ipairs(repos) do
			places[#places + 1] = { id = "main:" .. r, title = r .. " (main checkout)", icon = "folder" }
		end
		local place =
			rex.ui.pick({ title = "Session folder", placeholder = "Where claude runs", items = places })
		if not place then
			return
		end

		-- An older issue-tree opens a herdr workspace on setup without --no-open.
		local cmd =
			{ "issue-tree setup", sh_quote(issue), "--tag", sh_quote(tag), "--session", sh_quote(place), "--no-open" }
		for _, r in ipairs(repos) do
			cmd[#cmd + 1] = "--repo " .. sh_quote(r)
		end
		it_sh(table.concat(cmd, " "))

		local num = issue:match("(%d+)%s*$")
		for _, t in ipairs(it_trees()) do
			if t.num == num and (t.tag or "") == tag then
				it_open(t)
				return
			end
		end
	end,
})

local IT_PLAN_SEP = "@@issue_tree_plan@@"
local function it_clean_plans(name)
	local q = sh_quote(name)
	local out = it_sh(
		("issue-tree clean %s --dry-run --json --remote keep && echo %s && issue-tree clean %s --dry-run --json --remote delete"):format(
			q,
			IT_PLAN_SEP,
			q
		)
	)
	local at = out:find(IT_PLAN_SEP, 1, true)
	local keep = at and rex.json.decode(out:sub(1, at - 1))
	local delete = at and rex.json.decode(out:sub(at + #IT_PLAN_SEP))
	if not keep or not delete then
		error(where() .. ": couldn't read the cleanup plan: " .. out:sub(1, 200))
	end
	return keep, delete
end

local function it_plan_note(plan)
	if #(plan.warnings or {}) == 0 then
		return "Nothing is lost"
	end
	return "⚠ " .. table.concat(plan.warnings, " · ")
end

local function it_close_session(name)
	for _, s in ipairs(it_call("session.list", {}).sessions or {}) do
		if s.label == name then
			it_call("session.destroy", { session_id = s.session_id })
		end
	end
end

-- Claude panes in the tree's session, and how many are mid-task, from the status
-- Claude reports to Rex.
local function it_claude_panes(name)
	local panes, busy = 0, 0
	for _, s in ipairs(it_call("session.list", {}).sessions or {}) do
		if s.label == name then
			local sid = s.session_id
			local blocks = rex.call("session.list_blocks", { session_id = sid })
			for _, b in ipairs(blocks and blocks.blocks or {}) do
				local args = { session_id = sid, block_id = b.block_id, method = "program_status" }
				local st = b.block_id and rex.call("block.method", args)
				for _, r in ipairs(st and st.records or {}) do
					if r.effective_app == "claude-code" then
						panes = panes + 1
						if r.state == "working" or r.state == "blocked" then
							busy = busy + 1
						end
						break
					end
				end
			end
		end
	end
	return panes, busy
end

host_action({
	name = "issue_tree_clean",
	title = "Clean Up Issue Tree…",
	run = function()
		local trees = it_trees()
		local name = rex.ui.pick({
			title = "Clean up an issue tree on " .. where(),
			placeholder = "Remove its worktrees, branches and folder, and close its session",
			items = it_tree_items(trees),
		})
		if not name or name == "none" then
			return
		end

		local keep, delete = it_clean_plans(name)
		local panes, busy = it_claude_panes(name)
		local summary = ("%d worktrees · its session closes"):format(#(keep.worktrees or {}))
		if busy > 0 then
			summary = ("%s · ⚠ %d of %d Claude panes still working"):format(summary, busy, panes)
		elseif panes > 0 then
			summary = ("%s with %d Claude panes"):format(summary, panes)
		end
		local mode = rex.ui.pick({
			title = "Clean up " .. name,
			placeholder = summary,
			items = {
				{
					id = "delete",
					title = "Clean up, deleting origin/" .. (delete.branch or "?"),
					subtitle = it_plan_note(delete),
					icon = "trash",
				},
				{
					id = "keep",
					title = "Clean up, keeping the remote branch",
					subtitle = it_plan_note(keep),
					icon = "trash",
				},
				{ id = "cancel", title = "Cancel" },
			},
		})
		if mode ~= "delete" and mode ~= "keep" then
			return
		end
		-- Asks when issue-tree would ask for y. Cancel comes first, so a stray return
		-- changes nothing.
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

		it_sh(("issue-tree clean %s --remote %s --yes"):format(sh_quote(name), mode))
		it_close_session(name)
	end,
})

rex.bind("cmd+i", "issue_tree_pick")
rex.bind("shift+cmd+i", "issue_tree_new")
rex.bind("alt+cmd+i", "issue_tree_clean")
