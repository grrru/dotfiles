-- sidekick.nvim session backend for Rex (https://www.superlogical.com/rex).
-- Agents running in Rex panes ("blocks" in the rex CLI) become sidekick sessions, text is
-- typed into their pane through the rex CLI, and new sessions open in a Rex split next to
-- Neovim. plugins/ai.lua registers it only when Neovim runs inside a Rex pane (REX_BLOCK
-- set) and not inside Herdr, whose backend wins when both are present.
--
-- Rex has no agent list: a pane counts as an agent when its foreground process is one of
-- sidekick's tools, matched by the basename of the tool's command (claude, codex, agy, ...).
local Config = require("sidekick.config")
local Util = require("sidekick.util")

---@class sidekick.cli.muxer.Rex: sidekick.cli.Session
---@field rex_block_id string
---@field rex_window_id? string
---@field rex_title? string
local M = {}
M.__index = M

local TIMEOUT = 5000

local function bin()
  return vim.env.REX_BIN or "rex"
end

---@param out string?
local function decode(out)
  local ok, res = pcall(vim.json.decode, out or "")
  return ok and type(res) == "table" and res or nil
end

---@param args string[]
---@param opts? {notify?:boolean}
---@return table|true|nil res decoded JSON output, true when there is none, nil on failure
local function rex(args, opts)
  local cmd = vim.list_extend({ bin() }, args)
  local res = vim.system(cmd, { text = true }):wait(TIMEOUT)
  if res.code ~= 0 then
    if opts and opts.notify then
      Util.error(("Command failed: `%s`\n%s"):format(table.concat(cmd, " "), res.stderr or ""))
    end
    return nil
  end
  return decode(res.stdout) or true
end

--- Runs several rex commands at once and returns their decoded outputs by key.
---@param cmds table<string,string[]>
---@return table<string,table>
local function rex_all(cmds)
  local jobs = {} ---@type table<string,vim.SystemObj>
  for key, args in pairs(cmds) do
    jobs[key] = vim.system(vim.list_extend({ bin() }, args), { text = true })
  end
  local ret = {} ---@type table<string,table>
  for key, job in pairs(jobs) do
    local res = job:wait(TIMEOUT)
    ret[key] = res.code == 0 and decode(res.stdout) or nil
  end
  return ret
end

--- Every terminal block on the server, with the label of the session it is in.
---@return {block_id:string, window_id?:string, session_label:string}[]
local function blocks()
  local res = rex({ "session", "ls", "--json" })
  local sessions = type(res) == "table" and res.sessions or {}
  local cmds, labels = {}, {} ---@type table<string,string[]>, table<string,string>
  for _, s in ipairs(sessions) do
    cmds[s.session_id] = { "block", "ls", "-s", s.session_id, "--json" }
    labels[s.session_id] = (s.label and s.label ~= "") and s.label or s.session_id
  end
  local ret = {}
  for sid, out in pairs(rex_all(cmds)) do
    for _, b in ipairs(out.blocks or {}) do
      if b.creator_name == "com.superlogical.terminal" then
        b.session_label = labels[sid]
        ret[#ret + 1] = b
      end
    end
  end
  return ret
end

--- The sidekick tool whose command the process runs, if any.
---@param tools table<string,sidekick.cli.Tool>
---@param fg table? `foreground` of the block's `process` method
---@return sidekick.cli.Tool?
local function match(tools, fg)
  if type(fg) ~= "table" then
    return
  end
  for _, path in ipairs({ fg.argv0, fg.invoked_path, fg.path, fg.name }) do
    if type(path) == "string" then
      local tool = tools[(vim.fs.basename(path):gsub("^%-", ""))]
      if tool then
        return tool
      end
    end
  end
end

--- Tools keyed by the basename of their command.
---@param list? sidekick.cli.Tool[]
---@return table<string,sidekick.cli.Tool>
local function tools_by_cmd(list)
  local ret = {} ---@type table<string,sidekick.cli.Tool>
  for _, tool in pairs(list or Config.tools()) do
    local cmd = tool.cmd and tool.cmd[1]
    if cmd then
      ret[vim.fs.basename(cmd)] = tool
    end
  end
  return ret
end

---@param id string
local function process(id)
  local res = rex({ "block", "call", "-s", id, "-b", id, "process" })
  return type(res) == "table" and res.foreground or nil
end

function M.enabled()
  return vim.env.REX_BLOCK ~= nil and vim.env.REX_BLOCK ~= ""
end

---@return sidekick.cli.session.State[]
function M.sessions()
  local list = vim.tbl_filter(function(b)
    return b.block_id ~= vim.env.REX_BLOCK
  end, blocks())
  local cmds = {} ---@type table<string,string[]>
  for _, b in ipairs(list) do
    cmds["p" .. b.block_id] = { "block", "call", "-s", b.block_id, "-b", b.block_id, "process" }
    cmds["t" .. b.block_id] = { "block", "call", "-s", b.block_id, "-b", b.block_id, "title" }
  end
  local out = rex_all(cmds)
  local tools = tools_by_cmd()
  local ret = {} ---@type sidekick.cli.session.State[]
  for _, b in ipairs(list) do
    local fg = out["p" .. b.block_id] and out["p" .. b.block_id].foreground
    local tool = match(tools, fg)
    if tool then
      local title = out["t" .. b.block_id] and out["t" .. b.block_id].title
      ret[#ret + 1] = {
        id = "rex " .. b.block_id,
        cwd = fg.cwd,
        tool = tool,
        mux_session = b.session_label,
        rex_block_id = b.block_id,
        rex_window_id = b.window_id,
        rex_title = (type(title) == "string" and title ~= "") and title or nil,
      }
    end
  end
  return ret
end

--- Id of the agent session in Neovim's own Rex tab, when there is exactly one.
---@return string?
function M.tab_session()
  local res = rex({ "block", "inspect", "-s", vim.env.REX_BLOCK, vim.env.REX_BLOCK, "--json" })
  local tab = type(res) == "table" and res.block and res.block.window_id
  local ids = {} ---@type string[]
  for _, s in ipairs(tab and M.sessions() or {}) do
    if s.rex_window_id == tab then
      ids[#ids + 1] = s.id
    end
  end
  return #ids == 1 and ids[1] or nil
end

function M:init()
  -- Rex panes live outside Neovim, so these sessions never open in a Neovim terminal.
  self.external = true
  self.priority = 10
end

---@return sidekick.cli.terminal.Cmd?
function M:start()
  local split = Config.cli.mux.split
  local me = vim.env.REX_BLOCK
  local args = { "split", "-s", me, "-b", me, "--split", split.vertical and "right" or "below" }
  if split.size <= 1 then
    -- rex's ratio is the new pane's share, in percent
    vim.list_extend(args, { "--ratio", tostring(math.floor(split.size * 100 + 0.5)) })
  end
  vim.list_extend(args, { "--cwd", self.cwd, "--focus=false", "--json" })
  local unset = {} ---@type string[]
  for key, value in pairs(self.tool.env or {}) do
    if value == false then
      vim.list_extend(unset, { "-u", key })
    else
      vim.list_extend(args, { "--env", ("%s=%s"):format(key, tostring(value)) })
    end
  end

  local res = rex(args, { notify = true })
  local block = type(res) == "table" and res.block_ids and res.block_ids[1]
  if not block then
    return
  end
  self.rex_block_id = block
  self.id = "rex " .. block

  -- Type the command into the new pane's shell, so the shell stays when the agent exits.
  local cmd = #unset > 0 and vim.list_extend({ "env" }, unset) or {}
  vim.list_extend(cmd, self.tool.cmd)
  rex({ "send", "-s", block, "-b", block, "--", table.concat(vim.tbl_map(vim.fn.shellescape, cmd), " ") })
  rex({ "send-key", "-s", block, "-b", block, "enter" }, { notify = true })

  self.started = true
  Util.info(("Started **%s** in a Rex split"):format(self.tool.name))

  -- Text typed before the agent is up would land in the shell, so wait until the agent is
  -- the pane's foreground process, then give it a moment to draw its prompt.
  if vim.wait(10000, function()
    return self:is_running()
  end, 200) then
    vim.wait(1500)
  end
end

function M:is_running()
  return self.rex_block_id ~= nil and match(tools_by_cmd({ self.tool }), process(self.rex_block_id)) ~= nil
end

---@param text string
function M:send(text)
  local id = self.rex_block_id
  -- "--" ends rex's flags, so text starting with "-" is sent as is
  local function send()
    rex({ "send", "-s", id, "-b", id, "--", text }, { notify = true })
  end
  if self.tool.mux_focus then
    -- focus-in event first; some TUI apps ignore input while unfocused
    rex({ "send", "-s", id, "-b", id, "--", "\27[I" })
    vim.defer_fn(send, 50)
  else
    send()
  end
end

function M:submit()
  rex({ "send-key", "-s", self.rex_block_id, "-b", self.rex_block_id, "enter" }, { notify = true })
end

function M:focus()
  rex({ "focus", "-s", self.rex_block_id, self.rex_block_id }, { notify = true })
end

return M
