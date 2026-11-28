-- Branch operations: switching, creating, merging, rebasing, fast-forwarding,
-- renaming, deleting and setting upstreams. Used by the branch view and, with
-- branches picked through vim.ui.select (so any picker that replaces it is
-- used), by the status and log views.
local async = require("kiln.async")
local config = require("kiln.config")
local git = require("kiln.git")
local gitcmd = require("kiln.gitcmd")
local ops = require("kiln.ops")
local ui = require("kiln.ui")

local idle = gitcmd.idle

local M = {}

---@class kiln.Branch
---@field ref string full ref name, e.g. "refs/heads/main"; what operations give git
---@field name string name without "refs/heads/" or "refs/remotes/", e.g. "main" or
---  "origin/main"; shown, and given to git where it takes a branch name
---@field rev string the shortest name that is not ambiguous as a revision: the name, or
---  "heads/x" for a branch x when there is also a tag x
---@field remote? string remote name, for remote branches
---@field branch string name without the remote, e.g. "main" for "origin/main"
---@field upstream? string name of the upstream of a local branch, as `name`
---@field upstream_ref? string full ref name of the upstream
---@field track? string "[ahead 1, behind 2]", "[gone]" or ""
---@field current boolean
---@field hash string hash of the tip
---@field short string abbreviated hash of the tip
---@field subject string subject of the tip
---@field date string relative committer date of the tip
---@field worktree? string where another worktree has the local branch checked out
---@field merged? boolean a local branch whose commits HEAD has, other than the current one
---  and one at HEAD itself

local FORMAT = table.concat({
  "%(refname)",
  "%(refname:short)",
  "%(upstream:track)",
  "%(HEAD)",
  "%(symref)",
  "%(objectname:short)",
  "%(committerdate:relative)",
  "%(upstream)",
  "%(objectname)",
  "%(worktreepath)",
  "%(contents:subject)",
}, "%00")

---A ref without "refs/heads/" or "refs/remotes/". `%(refname:short)` is not
---used for this, as it keeps "heads/" when a tag has the same name.
---@param ref string
---@return string
function M.short_name(ref)
  return ref:match("^refs/heads/(.+)$") or ref:match("^refs/remotes/(.+)$") or ref
end

---@param stdout string output of for-each-ref with FORMAT
---@return kiln.Branch[]
function M.parse(stdout)
  local list = {}
  for line in vim.gsplit(stdout, "\n", { trimempty = true }) do
    local f = vim.split(line, "\0", { plain = true })
    if f[5] == "" then
      local name = M.short_name(f[1])
      local b = {
        ref = f[1],
        name = name,
        rev = f[2],
        branch = name,
        upstream = f[8] ~= "" and M.short_name(f[8]) or nil,
        track = f[3],
        current = f[4] == "*",
        short = f[6],
        date = f[7],
        upstream_ref = f[8] ~= "" and f[8] or nil,
        hash = f[9] or "",
        subject = f[11] or "",
      }
      -- The current branch is checked out here, its worktree this one.
      if f[10] and f[10] ~= "" and f[4] ~= "*" then
        b.worktree = f[10]
      end
      if vim.startswith(b.ref, "refs/remotes/") then
        b.remote, b.branch = name:match("^([^/]+)/(.*)$")
      end
      table.insert(list, b)
    end
  end
  return list
end

---@param repo kiln.Repo
---@param args string[]
---@return kiln.GitResult
local function read(repo, args)
  return repo:git(args, { read = true })
end

---Run a git command the user asked for and wait for it. Inside kiln.async.run.
---@param repo kiln.Repo
---@param args string[]
---@param opts? kiln.GitCmdOpts
---@return kiln.GitResult
local function run(repo, args, opts)
  return async.await(function(cb)
    gitcmd.run(repo, args, vim.tbl_extend("force", opts or {}, { on_exit = cb }))
  end)
end

---Local and remote branches, most recently committed first. Remote HEAD
---aliases (origin/HEAD) are left out. Inside kiln.async.run.
---@param repo kiln.Repo
---@return kiln.Branch[]
function M.list(repo)
  local res = read(repo, {
    "for-each-ref",
    "--sort=-committerdate",
    "--format=" .. FORMAT,
    "refs/heads",
    "refs/remotes",
  })
  local list = M.parse(res.stdout)
  local head = read(repo, { "rev-parse", "-q", "--verify", "HEAD" })
  if head.code == 0 then
    local merged = {}
    local m = read(repo, { "for-each-ref", "--merged=HEAD", "--format=%(refname)", "refs/heads" })
    for ref in vim.gsplit(m.stdout, "\n", { trimempty = true }) do
      merged[ref] = true
    end
    local hash = vim.trim(head.stdout)
    for _, b in ipairs(list) do
      b.merged = merged[b.ref] and not b.current and b.hash ~= hash or nil
    end
  end
  return list
end

---@param msg string
local function warn(msg)
  ui.notify(msg, vim.log.levels.WARN)
end

---@param b kiln.Branch
---@return string
local function format_branch(b)
  return b.remote and (b.name .. "  (remote)") or b.name
end

---Let the user pick one of `items`. Inside kiln.async.run.
---@param items kiln.Branch[]
---@param prompt string
---@return kiln.Branch?
local function pick(items, prompt)
  return async.await(function(cb)
    vim.ui.select(items, { prompt = prompt, format_item = format_branch, kind = "kiln.branch" }, cb)
  end)
end

---Branches other than the current one, or nil with a message when there are none.
---@param all kiln.Branch[]
---@return kiln.Branch[]?
local function others(all)
  local items = vim.tbl_filter(function(b)
    return not b.current
  end, all)
  if #items == 0 then
    ui.notify("no other branch")
    return nil
  end
  return items
end

---The current local branch in `all`, with a warning when HEAD is detached.
---@param all kiln.Branch[]
---@return kiln.Branch?
local function current_in(all)
  for _, b in ipairs(all) do
    if b.current and not b.remote then
      return b
    end
  end
  warn("HEAD is detached")
end

---Switch to `branch`. For a remote branch this is the local branch tracking
---it, created when there is none.
---@param repo kiln.Repo
---@param branch kiln.Branch
function M.switch(repo, branch)
  if not idle(repo) then
    return
  end
  async.run(function()
    local leaving = gitcmd.leaving(repo)
    if not branch.remote then
      gitcmd.run(repo, { "switch", branch.name }, { after = leaving })
      return
    end
    for _, b in ipairs(M.list(repo)) do
      if not b.remote and b.upstream == branch.name then
        gitcmd.run(repo, { "switch", b.name }, { after = leaving })
        return
      end
    end
    gitcmd.run(
      repo,
      { "switch", "--create", branch.branch, "--track", branch.ref },
      { after = leaving }
    )
  end)
end

---Pick a branch to switch to: local branches, and remote branches that no
---local branch tracks. The branch HEAD was on before (`git switch -`) comes
---first, the others follow most recently committed first.
---@param repo kiln.Repo
function M.select_switch(repo)
  if not idle(repo) then
    return
  end
  async.run(function()
    local all = M.list(repo)
    local tracked = {}
    for _, b in ipairs(all) do
      if b.upstream then
        tracked[b.upstream] = true
      end
    end
    local items = vim.tbl_filter(function(b)
      return not b.current and not (b.remote and tracked[b.name])
    end, all)
    if #items == 0 then
      ui.notify("no other branch")
      return
    end
    local prev = vim.trim(read(repo, { "rev-parse", "--symbolic-full-name", "@{-1}" }).stdout)
    for i, b in ipairs(items) do
      if b.ref == prev then
        table.insert(items, 1, table.remove(items, i))
        break
      end
    end
    local b = pick(items, "Switch to: ")
    if b then
      M.switch(repo, b)
    end
  end)
end

---@class kiln.BranchStart
---@field rev string
---@field label string shown in the prompt

---Ask for a name and create a branch at `start` (HEAD when nil), then switch to it.
---@param repo kiln.Repo
---@param start? kiln.BranchStart
function M.create(repo, start)
  if not idle(repo) then
    return
  end
  vim.ui.input(
    { prompt = ("New branch at %s: "):format(start and start.label or "HEAD") },
    function(name)
      name = name and vim.trim(name) or ""
      if name == "" then
        return
      end
      local args = { "switch", "--create", name }
      if start then
        table.insert(args, start.rev)
      end
      gitcmd.run(repo, args)
    end
  )
end

---Pick a branch and merge it into the current one.
---@param repo kiln.Repo
function M.select_merge(repo)
  if not idle(repo) then
    return
  end
  async.run(function()
    local items = others(M.list(repo))
    local b = items and pick(items, "Merge: ")
    if b then
      M.merge(repo, b)
    end
  end)
end

---Merge `branch` into the current branch.
---@param repo kiln.Repo
---@param branch kiln.Branch
function M.merge(repo, branch)
  if not idle(repo) then
    return
  end
  -- git names the branch in the message as it is given, so not as a full ref.
  gitcmd.run(repo, { "merge", branch.rev })
end

---Pick a branch and rebase the current one onto it.
---@param repo kiln.Repo
function M.select_rebase(repo)
  if not idle(repo) then
    return
  end
  async.run(function()
    local items = others(M.list(repo))
    local b = items and pick(items, "Rebase onto: ")
    if b then
      M.rebase(repo, b)
    end
  end)
end

---Rebase the current branch onto `branch`, setting uncommitted changes aside
---with --autostash.
---@param repo kiln.Repo
---@param branch kiln.Branch
function M.rebase(repo, branch)
  if not idle(repo) then
    return
  end
  async.run(function()
    local before = vim.trim(read(repo, { "rev-parse", "--short", "HEAD" }).stdout)
    local res = run(repo, { "rebase", "--autostash", branch.ref })
    if res.code == 0 then
      ui.notify(("rebased onto %s; HEAD was %s"):format(branch.name, before))
    else
      ops.say_stopped(repo, res, before, "the rebase onto " .. branch.name)
    end
  end)
end

---Move a local branch (the current one when nil) to its upstream when that
---only adds commits, without checking it out and without fetching: `pf`
---brings the remote branches up to date first.
---@param repo kiln.Repo
---@param branch? kiln.Branch
function M.fast_forward(repo, branch)
  if not idle(repo) then
    return
  end
  async.run(function()
    local b = branch or current_in(M.list(repo))
    if not b then
      return
    elseif b.remote then
      warn(
        ("only local branches are fast-forwarded; %s updates the remote ones"):format(
          ui.key("fetch", ":Kiln git fetch")
        )
      )
      return
    elseif not b.upstream then
      warn(
        ("%s has no upstream; pick one with %s"):format(
          b.name,
          ui.key("set_upstream", ":Kiln git branch --set-upstream-to")
        )
      )
      return
    end
    local args = b.current and { "merge", "--ff-only", b.upstream_ref }
      or { "fetch", ".", b.upstream_ref .. ":" .. b.ref }
    local res = run(repo, args)
    if res.code ~= 0 then
      ui.notify("fast-forward failed: " .. git.summary(res), vim.log.levels.ERROR)
      return
    end
    local now = vim.trim(read(repo, { "rev-parse", "--short", b.ref }).stdout)
    if now == b.short then
      ui.notify(("%s is already up to date with %s"):format(b.name, b.upstream))
      return
    end
    ui.notify(("fast-forwarded %s from %s to %s"):format(b.name, b.short, now))
  end)
end

---Ask for a new name for a local branch.
---@param repo kiln.Repo
---@param branch? kiln.Branch the current branch when nil
function M.rename(repo, branch)
  if not idle(repo) then
    return
  end
  async.run(function()
    branch = branch or current_in(M.list(repo))
    if not branch then
      return
    elseif branch.remote then
      warn("only local branches can be renamed")
      return
    end
    local name = async.await(function(cb)
      vim.ui.input({ prompt = "Rename to: ", default = branch.name }, cb)
    end)
    name = name and vim.trim(name) or ""
    if name ~= "" and name ~= branch.name then
      gitcmd.run(repo, { "branch", "--move", branch.name, name })
    end
  end)
end

---Pick a branch other than the current one and delete it.
---@param repo kiln.Repo
function M.select_delete(repo)
  if not idle(repo) then
    return
  end
  async.run(function()
    local items = others(M.list(repo))
    local b = items and pick(items, "Delete: ")
    if b then
      M.delete(repo, { b })
    end
  end)
end

---@param list string[]
---@return string
local function join(list)
  if #list <= 1 then
    return list[1] or ""
  end
  return table.concat(list, ", ", 1, #list - 1) .. " and " .. list[#list]
end

---The question before deleting `names`, of which `remote_names` are deleted
---on their remotes.
---@param names string[]
---@param remote_names string[]
---@return string
local function delete_question(names, remote_names)
  local q = ("Delete %s?"):format(join(names))
  local n = #remote_names
  if n == 0 then
    return q
  elseif n == #names then
    return q
      .. (n == 1 and " It is deleted on its remote." or " They are deleted on their remotes.")
  end
  return q
    .. (" %s %s deleted on %s."):format(
      join(remote_names),
      n == 1 and "is" or "are",
      n == 1 and "its remote" or "their remotes"
    )
end

---Delete `branches`, after one question unless `confirm_discard` is off. A
---remote branch, deleted on its remote, is always asked about. Unmerged
---local branches go too, and the notification gives
---the tip of each deleted branch, so it can be brought back.
---@param repo kiln.Repo
---@param branches kiln.Branch[]
function M.delete(repo, branches)
  if not idle(repo) then
    return
  end
  local locals, remotes = {}, {}
  for _, b in ipairs(branches) do
    table.insert(b.remote and remotes or locals, b)
  end
  local function names(list)
    return vim.tbl_map(function(b)
      return b.name
    end, list)
  end
  local asked = config.options.confirm_discard and vim.list_extend(names(locals), names(remotes))
    or names(remotes)
  if #asked > 0 and vim.fn.confirm(delete_question(asked, names(remotes)), "&Yes\n&No", 2) ~= 1 then
    return
  end
  async.run(function()
    if #locals > 0 then
      local res = run(repo, vim.list_extend({ "branch", "--delete", "--force" }, names(locals)))
      -- git deletes what it can and fails on the rest, so tell each apart.
      local done = {}
      for _, b in ipairs(locals) do
        if res.code == 0 or read(repo, { "rev-parse", "--verify", "-q", b.ref }).code ~= 0 then
          table.insert(done, ("deleted %s (was %s)"):format(b.name, b.short))
        end
      end
      if #done > 0 then
        ui.notify(table.concat(done, "\n"))
      end
      if res.code ~= 0 then
        ui.notify("delete failed: " .. git.summary(res), vim.log.levels.ERROR)
      end
    end
    local by_remote, order = {}, {}
    for _, b in ipairs(remotes) do
      if not by_remote[b.remote] then
        by_remote[b.remote] = {}
        table.insert(order, b.remote)
      end
      table.insert(by_remote[b.remote], { branch = b, src = "refs/heads/" .. b.branch })
    end
    for _, r in ipairs(order) do
      local list = by_remote[r]
      -- A branch is deleted only while the remote still has the tip the view
      -- listed, so that commits pushed since then are not deleted unseen,
      -- and by its full name, so that a tag of the same name is left alone.
      local args = { "push" }
      for _, e in ipairs(list) do
        table.insert(args, ("--force-with-lease=%s:%s"):format(e.src, e.branch.hash))
      end
      vim.list_extend(args, { r, "--delete" })
      local what = table.concat(
        vim.tbl_map(function(e)
          return ("%s (was %s)"):format(e.branch.name, e.branch.short)
        end, list),
        ", "
      )
      ops.run_remote(
        repo,
        vim.list_extend(
          args,
          vim.tbl_map(function(e)
            return e.src
          end, list)
        ),
        "deleting " .. what,
        -- The command, with its leases, is in :Kiln output.
        { done = "deleted " .. what }
      )
    end
  end)
end

---Pick the upstream of a local branch from the remote branches, or none.
---@param repo kiln.Repo
---@param branch? kiln.Branch the current branch when nil
function M.set_upstream(repo, branch)
  if not idle(repo) then
    return
  end
  async.run(function()
    local all = M.list(repo)
    branch = branch or current_in(all)
    if not branch then
      return
    end
    if branch.remote then
      warn("only local branches have an upstream")
      return
    end
    local items = vim.tbl_filter(function(b)
      return b.remote ~= nil
    end, all)
    local none = { name = "(none)" }
    if branch.upstream then
      table.insert(items, none)
    end
    if #items == 0 then
      ui.notify(
        ("no remote branches; %s or %s first"):format(
          ui.key("fetch", ":Kiln git fetch"),
          ui.key("push", ":Kiln git push")
        )
      )
      return
    end
    local b = async.await(function(cb)
      vim.ui.select(items, {
        prompt = ("Upstream of %s: "):format(branch.name),
        kind = "kiln.branch",
        format_item = function(b)
          return b.name
        end,
      }, cb)
    end)
    if not b then
      return
    elseif b == none then
      gitcmd.run(repo, { "branch", "--unset-upstream", branch.name })
    else
      gitcmd.run(repo, { "branch", "--set-upstream-to=" .. b.ref, branch.name })
    end
  end)
end

return M
