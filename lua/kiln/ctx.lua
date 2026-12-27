-- The `ctx` given to actions and custom mappings. Its documented fields are
-- public: `mode`, `range`, `root`, `view` (only `name` and `refresh()`),
-- `commits`, `files` and `branches`. The last three are built when first
-- read. Fields that start with an underscore are internal.

local M = {}

---@class kiln.CtxCommit
---@field hash string
---@field short string
---@field subject string

---@class kiln.CtxFile
---@field path string
---@field old_path? string the path before a rename or copy
---@field status string status letter, such as "M", "A", "D", "R" or "?"
---@field source "unstaged"|"staged"|"untracked"|"unmerged"|"commit"|"diff"
---@field commit? string hash of the commit, when source is "commit"
---@field lnum? integer the line in the version of the file that is listed, on a line of a
---  diff or a conflict

---@class kiln.CtxBranch
---@field name string short name, such as "main" or "origin/main"
---@field ref string full ref name, such as "refs/heads/main", for git: unlike the name, it
---  cannot be taken for a tag
---@field remote? string remote name, for remote branches
---@field current boolean

---@class kiln.CtxView
---@field name kiln.ViewName
---@field refresh fun(self?: kiln.CtxView) redraw the view from what git reports

---@class kiln.Ctx
---@field mode "n"|"v"
---@field range { [1]: integer, [2]: integer } 1-based line range
---@field root string root of the repository
---@field view kiln.CtxView
---@field _view kiln.View internal: the view itself
---@field commits kiln.CtxCommit[] commits on the lines of the range, oldest first
---@field files kiln.CtxFile[] files on the lines of the range
---@field branches kiln.CtxBranch[] branches on the lines of the range
---@field _kind? kiln.Kind internal: where `open` opens a file, instead of `open_file.kind`
---@field _items table[] internal: the targets of the range, as each view sees them
---@field _register? string internal: the register given to the mapping
---@field _count? integer internal: the count given to the mapping, 0 without one

local STATUS_SOURCES = {
  unstaged = "unstaged",
  staged = "staged",
  untracked = "untracked",
  unmerged = "unmerged",
}

---@param d kiln.FileDiff
---@return string
local function diff_status(d)
  if d.new_file then
    return "A"
  elseif d.deleted then
    return "D"
  elseif d.rename then
    return "R"
  end
  return "M"
end

---@type table<string, fun(nodes: table<integer, kiln.Node>, l1: integer, l2: integer): table>
local BUILD = {}

function BUILD.commits(nodes, l1, l2)
  local list, seen = {}, {}
  -- Views list the newest commit first.
  for lnum = l2, l1, -1 do
    local n = nodes[lnum]
    local c = n and n.commit
    if c and not seen[c.hash] then
      seen[c.hash] = true
      table.insert(list, { hash = c.hash, short = c.short, subject = c.subject })
    end
  end
  return list
end

function BUILD.files(nodes, l1, l2)
  local list, seen = {}, {}
  local function add(f, n, deleted)
    local key = f.source .. ":" .. (f.commit or "") .. ":" .. f.path
    if not seen[key] then
      seen[key] = f
      table.insert(list, f)
    end
    -- The first of the lines selected that has one.
    if not seen[key].lnum and not deleted then
      seen[key].lnum = require("kiln.place").lnum(n)
    end
  end
  for lnum = l1, l2 do
    local n = nodes[lnum]
    if not n then
      goto continue
    end
    if n.commit and n.file then
      local f = n.file
      add({
        path = f.path,
        old_path = f.old_path,
        status = f.status,
        source = "commit",
        commit = n.commit.hash,
      }, n, f.status == "D")
    elseif n.diff then
      local d = n.diff --[[@as kiln.FileDiff]]
      add({
        path = d.path,
        old_path = d.rename and d.old_path or nil,
        status = diff_status(d),
        source = "diff",
      }, n, d.deleted)
    elseif n.file and STATUS_SOURCES[n.section] then
      local f = n.file --[[@as kiln.StatusFile]]
      add({
        path = f.path,
        old_path = f.entry and f.entry.orig_path or nil,
        status = f.letter,
        source = STATUS_SOURCES[n.section],
      }, n, f.letter == "D" or (f.diff and f.diff.deleted))
    end
    ::continue::
  end
  return list
end

function BUILD.branches(nodes, l1, l2)
  local list = {}
  for lnum = l1, l2 do
    local n = nodes[lnum]
    local b = n and n.kind == "branch" and n.branch
    if b then
      table.insert(list, { name = b.name, ref = b.ref, remote = b.remote, current = b.current })
    end
  end
  return list
end

---@param view kiln.View
---@param mode "n"|"v"
---@param l1 integer
---@param l2 integer
---@return kiln.Ctx
function M.new(view, mode, l1, l2)
  local ctx = {
    view = {
      name = view.name,
      refresh = function()
        (view --[[@as any]]):refresh()
      end,
    },
    _view = view,
    mode = mode,
    range = { l1, l2 },
    root = view.repo.root,
    _items = view:items(l1, l2, mode),
  }
  return setmetatable(ctx, {
    __index = function(t, key)
      local build = BUILD[key]
      if build then
        local value = build(view.nodes, l1, l2)
        rawset(t, key, value)
        return value
      end
    end,
  })
end

return M
