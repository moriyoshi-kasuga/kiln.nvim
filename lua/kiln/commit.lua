-- Commits from the views: `git commit` runs through kiln.gitcmd, with kiln as
-- its editor (see kiln.editor), so the message buffer has exactly what git
-- would show. Closing it without writing aborts the commit, and the message
-- is gone, as with git alone.
local async = require("kiln.async")
local config = require("kiln.config")
local git = require("kiln.git")
local gitcmd = require("kiln.gitcmd")
local ui = require("kiln.ui")

local M = {}

---@class kiln.CommitOpts
---@field verbose? boolean
---@field amend? boolean
---@field no_edit? boolean amend without opening the message
---@field only? boolean amend the message only, leaving the staged changes out
---@field kind? kiln.Kind

---@param repo kiln.Repo
---@param opts kiln.CommitOpts
function M.open(repo, opts)
  if not gitcmd.idle(repo) then
    return
  end
  async.run(function()
    local args = { "commit" }
    if opts.verbose then
      table.insert(args, "-v")
    end
    local run_opts = { kind = opts.kind or config.kind_for("commit") }
    if opts.amend then
      table.insert(args, "--amend")
      if opts.no_edit then
        table.insert(args, "--no-edit")
      elseif opts.only then
        table.insert(args, "--only")
      end
      -- The way back from an amend is the HEAD it replaced.
      local old = vim.trim(repo:git({ "rev-parse", "HEAD" }, { read = true }).stdout)
      local before = vim.trim(repo:git({ "rev-parse", "--short", "HEAD" }, { read = true }).stdout)
      run_opts.on_exit = function(res, closed)
        if res.code == 0 then
          local log = repo:git(
            { "log", "-1", "--no-show-signature", "--format=%h %s" },
            { read = true }
          )
          ui.notify(("amended %s; HEAD was %s"):format(vim.trim(log.stdout), before))
          local new = vim.trim(repo:git({ "rev-parse", "HEAD" }, { read = true }).stdout)
          if old:match("^%x+$") and new:match("^%x+$") and old ~= new then
            repo:carry({ [old] = new })
          end
        elseif closed then
          ui.notify("git commit --amend aborted: the buffer was closed without writing")
        else
          ui.notify("git commit --amend failed: " .. git.summary(res), vim.log.levels.ERROR)
        end
      end
    end
    gitcmd.run(repo, args, run_opts)
  end)
end

return M
