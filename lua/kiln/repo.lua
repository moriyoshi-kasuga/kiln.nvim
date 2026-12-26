-- Repository detection, the per-repository registry of views, and the
-- per-repository operation queue.
local async = require("kiln.async")
local git = require("kiln.git")

---@class kiln.Repo
---@field root string
---@field views table<string, any> the views by kiln.View.key_of
---@field queue (fun())[]
---@field running boolean
---@field busy integer rebases running without showing their todo list; views
---  wait for them before acting on a key, and other rewrites are refused
---@field rewrites_path? string where the rebases of kiln leave the commits they
---  replaced, see Repo:rewrites_file()
local Repo = {}
Repo.__index = Repo

local M = {}

---@type table<string, kiln.Repo>
local registry = {}

---The root of the repository that holds `dir`. When there is none, git's
---error is returned unless it is that `dir` is not in a repository: an error
---such as the dubious ownership of the repository has to be seen to be fixed.
---@param dir string
---@return string? root, string? err
local function toplevel(dir)
  if vim.fn.isdirectory(dir) == 0 then
    return nil
  end
  local res = git.exec_sync(dir, { "rev-parse", "--show-toplevel" })
  if res.code ~= 0 then
    local err = vim.trim(res.stderr)
    if err == "" or err:find("not a git repository", 1, true) then
      return nil
    end
    -- Inside the git directory, such as .git/COMMIT_EDITMSG opened by a git
    -- commit run from a shell: the repository is the one around it. A bare
    -- repository has none, and the current directory is tried instead.
    if err:find("must be run in a work tree", 1, true) then
      local around = dir:match("^(.*)/%.git/") or dir:match("^(.*)/%.git$")
      if around then
        return toplevel(around)
      end
      return nil
    end
    return nil, err
  end
  return vim.fs.normalize(vim.trim(res.stdout))
end

---The file that `%` names in the current buffer, as an absolute path: the
---file of a normal buffer, or for a file kiln shows at a revision, that file
---in the worktree, as fugitive takes it. Nil for the other buffers, such as
---the views.
---@return string?
function M.current_file()
  if vim.bo.buftype == "" then
    local name = vim.api.nvim_buf_get_name(0)
    return name ~= "" and name or nil
  end
  local path, root = vim.b.kiln_path, vim.b.kiln_root
  if type(path) == "string" and type(root) == "string" then
    return vim.fs.joinpath(root, path)
  end
end

---Mark `buf`, a buffer of kiln, as belonging to the repository at `root`.
---@param buf integer
---@param root string
function M.mark(buf, root)
  vim.b[buf].kiln_root = root
end

---Find the repository for the current buffer, falling back to the cwd. A
---buffer of kiln (a view, a commit buffer) belongs to its repository, which
---may not be the one of the cwd.
---@return string? root, string? err
function M.detect()
  local marked = vim.b.kiln_root
  if type(marked) == "string" and marked ~= "" then
    return marked
  end
  local name = vim.api.nvim_buf_get_name(0)
  if name ~= "" and vim.bo.buftype == "" then
    local root, err = toplevel(vim.fs.dirname(vim.fs.normalize(name)))
    if root or err then
      return root, err
    end
  end
  local root, err = toplevel(vim.fn.getcwd())
  if root or err then
    return root, err
  end
  return nil, "not inside a git repository"
end

---The root of the repository that holds `dir`, or of the current buffer when
---`dir` is nil.
---@param dir? string
---@return string? root, string? err
function M.resolve(dir)
  if not dir then
    return M.detect()
  end
  local root, err = toplevel(vim.fs.normalize(dir))
  if root or err then
    return root, err
  end
  return nil, dir .. " is not inside a git repository"
end

---@param root string
---@return kiln.Repo
function M.get(root)
  local repo = registry[root]
  if not repo then
    repo = setmetatable({ root = root, views = {}, queue = {}, running = false, busy = 0 }, Repo)
    registry[root] = repo
  end
  return repo
end

---@return kiln.Repo[]
function M.all()
  return vim.tbl_values(registry)
end

function Repo:_pump()
  if self.running or #self.queue == 0 then
    return
  end
  self.running = true
  local fn = table.remove(self.queue, 1)
  async.run(fn, function()
    self.running = false
    self:_pump()
  end)
end

---Queue `fn` (run in a coroutine) after every operation already queued for this repository.
---@param fn fun()
function Repo:enqueue(fn)
  table.insert(self.queue, fn)
  self:_pump()
end

---Refresh the views of this repository that are shown, and the others once
---they are shown again (see kiln.View.changed).
function Repo:refresh_views()
  self:take_rewrites()
  for _, view in pairs(self.views) do
    view:changed()
  end
end

---The file a rebase of kiln copies the commits it replaced to, as its last
---step. It is in the temporary directory of this Neovim, so a rebase that
---finishes after Neovim has exited leaves nothing behind.
---@return string
function Repo:rewrites_file()
  self.rewrites_path = self.rewrites_path or (vim.fn.tempname() .. "-kiln-rewritten")
  return self.rewrites_path
end

---Keep what the views show expanded of the commits `map` replaced (old hash
---to new hash) on the commits that replace them. A view that is not shown
---loads what that needs once it is shown again.
---@param map table<string, string>
function Repo:carry(map)
  for _, view in pairs(self.views) do
    if view.details then
      require("kiln.commits").carry(view, map)
    end
  end
end

---Carry over the commits a rebase of kiln left in Repo:rewrites_file(), once:
---the file is removed. This is best effort: a file that is missing or that
---does not read as such a list changes nothing.
function Repo:take_rewrites()
  local path = self.rewrites_path
  if not path or not vim.uv.fs_stat(path) then
    return
  end
  local f = io.open(path, "r")
  local text = f and f:read("*a")
  if f then
    f:close()
  end
  os.remove(path)
  local map = text and require("kiln.parse").rewritten(text)
  if map then
    self:carry(map)
  end
end

---@param args string[]
---@param opts? kiln.GitOpts
---@return kiln.GitResult
function Repo:git(args, opts)
  return git.exec(self.root, args, opts)
end

return M
