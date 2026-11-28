-- Refreshes views when the repository changes outside of kiln: the git
-- directory is watched for index and ref updates, and files written from
-- Neovim refresh the status of their repository. (Edits made by other
-- programs in the worktree are picked up on FocusGained instead, since
-- recursive file watching is not available on every platform.)
local git = require("kiln.git")

local M = {}

local DEBOUNCE_MS = 200

---@class kiln.Watcher
---@field handles table<string, uv.uv_fs_event_t> by directory
---@field timer uv.uv_timer_t
---@field status_only boolean pending refresh only concerns the index
---@field rescan boolean the directories of refs may have changed
---@field gitdir string
---@field common string

---@type table<string, kiln.Watcher>
local watchers = {}

---@param repo kiln.Repo
local function has_views(repo)
  for _, view in pairs(repo.views) do
    if view:valid() then
      return true
    end
  end
  return false
end

---@param repo kiln.Repo
---@param w kiln.Watcher
local function flush(repo, w)
  if w.status_only then
    local status = repo.views.status
    if status then
      status:changed()
    end
  else
    repo:refresh_views()
  end
end

---`dir` and every directory below it.
---@param dir string
---@param out string[]
local function tree(dir, out)
  if vim.fn.isdirectory(dir) == 0 then
    return
  end
  table.insert(out, dir)
  for name, type in vim.fs.dir(dir, { depth = math.huge }) do
    if type == "directory" then
      table.insert(out, vim.fs.joinpath(dir, name))
    end
  end
end

---The git directory and the common directory of `repo` (they differ in a
---linked worktree).
---@param repo kiln.Repo
---@return string? gitdir, string? common
local function git_dirs(repo)
  local res = git.exec_sync(repo.root, { "rev-parse", "--absolute-git-dir", "--git-common-dir" })
  if res.code ~= 0 then
    return nil
  end
  local lines = vim.split(vim.trim(res.stdout), "\n", { plain = true })
  local gitdir, common = lines[1], lines[2]
  if not vim.startswith(common, "/") then
    common = vim.fs.normalize(vim.fs.joinpath(repo.root, common))
  end
  return gitdir, common
end

---@param w kiln.Watcher
---@return string[] directories to watch
local function dirs(w)
  local out = { w.gitdir }
  if w.common ~= w.gitdir then
    table.insert(out, w.common)
  end
  -- Watches are not recursive, so every directory of the refs shown in the
  -- views is listed: branches named like feature/x live in a directory of
  -- their own. The reftable backend keeps all refs in one directory.
  local refs = vim.fs.joinpath(w.common, "refs")
  -- refs itself, for refs/remotes appearing with the first remote branch.
  table.insert(out, refs)
  tree(vim.fs.joinpath(refs, "heads"), out)
  tree(vim.fs.joinpath(refs, "tags"), out)
  tree(vim.fs.joinpath(refs, "remotes"), out)
  tree(vim.fs.joinpath(w.common, "reftable"), out)
  return out
end

---@param repo kiln.Repo
---@param w kiln.Watcher
local function sync(repo, w)
  local want = {}
  for _, dir in ipairs(dirs(w)) do
    want[dir] = true
  end
  for dir, handle in pairs(w.handles) do
    if not want[dir] then
      handle:stop()
      handle:close()
      w.handles[dir] = nil
    end
  end
  for dir in pairs(want) do
    if not w.handles[dir] then
      local handle = vim.uv.new_fs_event()
      if handle then
        local ok = handle:start(dir, {}, function(err, filename)
          -- A watch stopped meanwhile has closed its timer.
          if err or watchers[repo.root] ~= w then
            return
          end
          -- The index alone only affects the status; anything else may move HEAD.
          local index_only = filename == "index" or filename == "index.lock"
          w.status_only = w.status_only and index_only
          -- A new or removed directory of refs (a branch feature/x, a new
          -- remote) changes what has to be watched.
          w.rescan = w.rescan or not index_only
          w.timer:stop()
          w.timer:start(DEBOUNCE_MS, 0, function()
            vim.schedule(function()
              -- The watch may have stopped, and another one started for a
              -- view opened again, since the timer fired.
              if watchers[repo.root] ~= w then
                return
              end
              if w.rescan then
                w.rescan = false
                sync(repo, w)
              end
              flush(repo, w)
              w.status_only = true
            end)
          end)
        end)
        if ok then
          w.handles[dir] = handle
        else
          handle:close()
        end
      end
    end
  end
end

---Start watching `repo` if it has views and is not watched yet.
---@param repo kiln.Repo
function M.ensure(repo)
  if watchers[repo.root] or not has_views(repo) then
    return
  end
  local gitdir, common = git_dirs(repo)
  if not gitdir or not common then
    return
  end
  local w = {
    gitdir = gitdir,
    common = common,
    handles = {},
    timer = assert(vim.uv.new_timer()),
    status_only = true,
    rescan = false,
  }
  watchers[repo.root] = w
  sync(repo, w)
end

---Stop watching `repo` once it has no views left.
---@param repo kiln.Repo
function M.release(repo)
  local w = watchers[repo.root]
  if not w or has_views(repo) then
    return
  end
  watchers[repo.root] = nil
  for _, h in pairs(w.handles) do
    h:stop()
    h:close()
  end
  w.timer:stop()
  w.timer:close()
end

---@param root string
---@return boolean
function M.is_watching(root)
  return watchers[root] ~= nil
end

-- Files saved in Neovim refresh the status view of their repository.
vim.api.nvim_create_autocmd("BufWritePost", {
  group = vim.api.nvim_create_augroup("kiln.watch", { clear = true }),
  callback = function(ev)
    local name = vim.api.nvim_buf_get_name(ev.buf)
    -- Roots have their symlinks resolved; so must the file.
    local file = vim.fs.normalize(vim.uv.fs_realpath(name) or name)
    for _, repo in ipairs(require("kiln.repo").all()) do
      local status = repo.views.status
      if status and vim.startswith(file, repo.root .. "/") then
        status:changed()
      end
    end
  end,
})

return M
