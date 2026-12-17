-- In a session on another host, the Mac app runs these files in its own server, which
-- reaches the host only by relaying each call through the app, and whose files and
-- rex.exec are on this machine. M.action hands such an action to the session's server
-- with client.action, which runs its own copy there; pickers still show in the app.
-- It fails rather than run here if the host can't run it (say, an older copy there).

local M = {}

-- The caller performs what the action queued. The app would look a session.select's
-- session up on this machine's server, so that one goes through the session's server,
-- which needs Remote Control on; without it, the session list opens.
local function perform_returned(r)
	local me = type(r.result) == "table" and r.result.client_id
	for _, a in ipairs(r.client_actions or {}) do
		if a.action == "session.select" then
			local ok = me and rex.call("client.perform", { client_id = me, action = a.action, args = a.args })
			if not ok then
				rex.client.queue("session.switch")
			end
		else
			rex.client.queue(a.action, a.args)
		end
	end
end

function M.action(def)
	local run = def.run
	rex.action({
		name = def.name,
		title = def.title,
		run = function(ctx)
			if not ctx.server then
				run(ctx)
				-- For a caller that handed the action over: this client's ID on this server.
				return { client_id = ctx.client_id }
			end
			local origin = (ctx.origin == "key" or ctx.origin == "palette") and ctx.origin or nil
			local r, err = rex.call("client.action", {
				action = def.name,
				session_id = ctx.session_id,
				block_id = ctx.block_id,
				origin = origin,
			})
			if not r then
				error(("%s: %s (update the Rex config there)"):format(tostring(ctx.server), tostring(err)))
			end
			perform_returned(r)
		end,
	})
end

return M
