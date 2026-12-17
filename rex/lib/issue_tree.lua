-- Issue trees -------------------------------------------------------------------
-- Opens an issue-tree (herdr/plugins/issue-tree) as a Rex session named after the tree
-- folder: a shell in the issue folder on the left and `claude agents` in the session
-- folder on the right, as issue-tree's list --json describes. Everything runs on the host
-- of the session the keys are pressed in.
--   cmd+i         issue tree list, most recently worked on first
--   shift+cmd+i   new issue tree
--   alt+cmd+i     clean up a tree, then close its session
-- On a remote host issue-tree runs the first way that works: over an ssh master
-- connection at IT_SSH_CONTROL (it_sh_ssh), with rex.exec.session (it_sh_session), or in
-- a hidden terminal read back (it_sh_remote). For a host whose login needs a person,
-- keep one ssh master connection open and reach the host's Rex server through it.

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
			command = {
				"sh",
				"-c",
				("printf '\\n%s\\n'; (%s); printf '\\n%s %%s\\n' $?"):format(BEGIN, cmdline, FINISH),
			},
			exit = { on_completion = false },
		},
	}).block_id
	local body, code, text
	local deadline = os.time() + 25
	repeat
		rex.exec({ "sleep", "0.3" })
		local ok, r = pcall(
			call,
			"block.method",
			{ block_id = block, method = "format", args = { format = "text", unwrap = true } }
		)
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
		local choice =
			rex.ui.pick({ title = "Issue trees on " .. it_where(host), placeholder = "Open a tree", items = items })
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
		local issue =
			rex.ui.input({ title = "New issue tree on " .. it_where(host), placeholder = "Issue number or link" })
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
		for name in
			it_sh(ctx, host, 'for d in "$WORKSPACE"/*/.git; do d=${d%/.git}; echo ${d##*/}; done'):gmatch("[^\n]+")
		do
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
			rex.ui.pick({ title = "Session folder", placeholder = "Where claude agents runs", items = places })
		if not place then
			return
		end

		-- --no-open is for an issue-tree from before setup stopped opening a herdr workspace
		-- by itself; a newer one takes it and does nothing.
		local cmd =
			{ "issue-tree setup", sh_quote(issue), "--tag", sh_quote(tag), "--session", sh_quote(place), "--no-open" }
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
	local out = it_sh(
		ctx,
		host,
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
		local summary = ("%d worktrees · %d Claude sessions · its session closes"):format(
			#(keep.worktrees or {}),
			#(keep.sessions or {})
		)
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
