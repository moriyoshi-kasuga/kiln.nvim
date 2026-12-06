-- The checks the status view makes before it hands changes to git: what it
-- refuses because git cannot apply it or would apply it wrongly, and what it
-- asks because git would throw work away without a word (docs/adr/0003).
local patch = require("kiln.patch")
local ui = require("kiln.ui")

local M = {}

---Paths among `paths` that still contain conflict markers. Must run inside
---the repository queue.
---@param repo kiln.Repo
---@param paths string[]
---@return string[]
local function with_conflict_markers(repo, paths)
  local args = { "diff", "--check", "--no-ext-diff", "--no-color", "--" }
  local res = repo:git(vim.list_extend(args, paths), { read = true })
  local found, seen = {}, {}
  -- Whitespace errors are reported too; only the markers matter here.
  for line in vim.gsplit(res.stdout, "\n", { plain = true }) do
    local path = line:match("^(.*):%d+: leftover conflict marker$")
    if path and not seen[path] then
      seen[path] = true
      table.insert(found, path)
    end
  end
  return found
end

---@param paths string[]
---@return boolean
local function confirm_markers(paths)
  local what = #paths == 1 and (paths[1] .. " still has") or (#paths .. " files still have")
  local msg = what .. " conflict markers. Mark resolved anyway?"
  return vim.fn.confirm(msg, "&Yes\n&No", 2) == 1
end

---Ask, when staging unmerged `paths` would mark files resolved that still
---have conflict markers, whether to go on. Must run inside the repository
---queue.
---@param repo kiln.Repo
---@param paths string[]
---@return boolean
function M.confirm_resolved(repo, paths)
  local marked = with_conflict_markers(repo, paths)
  return #marked == 0 or confirm_markers(marked)
end

---Ask before throwing work away, unless `confirm_discard` is off: kiln cannot
---bring it back.
---@param whole kiln.StatusFile[]
---@param partials table[]
---@return boolean
function M.confirm_discard(whole, partials)
  local parts = {}
  if #whole > 0 then
    table.insert(parts, #whole == 1 and whole[1].path or (#whole .. " files"))
  end
  if #partials > 0 then
    table.insert(parts, "selected changes in " .. #partials .. " file(s)")
  end
  local msg = "Discard " .. table.concat(parts, " and ")
  for _, f in ipairs(whole) do
    -- A staged file goes back to HEAD in the worktree too.
    if f.section == "staged" then
      msg = msg .. " (staged and unstaged changes)"
      break
    end
  end
  msg = msg .. "?"
  return ui.confirm_discard(msg)
end

---Why hunks or lines of a file cannot take `op`, whatever the repository
---holds: known from what the view shows, so it is told before asking.
---@param op "stage"|"unstage"|"discard"
---@param p { file: kiln.StatusFile, hunks: table<kiln.Hunk, false|table<integer, boolean>> }
---@return string? reason
function M.refuse_partial(op, p)
  local d = p.file.diff
  if not d then
    return "no diff"
  end
  local what = patch.whole_only(d)
  if what then
    local done = ({ stage = "staged", unstage = "unstaged", discard = "discarded" })[op]
    return ("hunks and lines of %s cannot be %s; use its file line instead"):format(what, done)
  elseif op == "discard" and p.file.section ~= "unstaged" then
    return "discarding hunks or lines only works on unstaged changes"
  elseif d.deleted and op ~= "stage" then
    -- No file is there for the lines to go back into.
    local done = op == "unstage" and "unstaged" or "discarded"
    return ("a deleted file is %s only as a whole; select all of it or use its file line"):format(
      done
    )
  end
  for h, sel in pairs(p.hunks) do
    if not sel then
      return nil
    end
    for i in pairs(sel) do
      local c = h.lines[i]:sub(1, 1)
      if c == "+" or c == "-" then
        return nil
      end
    end
  end
  return "only context lines are selected; select added or removed lines"
end

local GITLINK = "160000"

---The paths that discarding the whole of `f` puts back into the worktree, and
---which of them the index holds as displayed, with their mode. The old path
---of a staged rename and a staged deletion are no longer in the index. The
---source of a staged copy is left as it is.
---@param f kiln.StatusFile
---@return string[] paths, table<string, string> index
local function restored_paths(f)
  local paths, index = { f.path }, {}
  if not (f.section == "staged" and f.letter == "D") then
    index[f.path] = f.entry.submodule and GITLINK or "100644"
  end
  if f.section == "staged" and f.letter == "R" and f.entry.orig_path then
    table.insert(paths, f.entry.orig_path)
  end
  return paths, index
end

---What restoring `paths` would overwrite in the worktree that git does not
---track: a file where a file deleted from the index goes back, a directory
---where a file goes back, or a file in place of one of its directories. git
---restore replaces these without a word, and git has no copy of them.
---@param root string
---@param paths string[]
---@param index table<string, string> the paths among them in the index, with their mode
---@return string? path what is in the way
local function untracked_in_the_way(root, paths, index)
  for _, p in ipairs(paths) do
    local st = vim.uv.fs_lstat(vim.fs.joinpath(root, p))
    if st then
      if not index[p] or (st.type == "directory" and index[p] ~= GITLINK) then
        return p
      end
    else
      local dir = vim.fs.dirname(p)
      while dir ~= "." and dir ~= "" do
        local dst = vim.uv.fs_lstat(vim.fs.joinpath(root, dir))
        if dst and dst.type ~= "directory" then
          return dir
        end
        dir = vim.fs.dirname(dir)
      end
    end
  end
end

---Why the whole of `f` cannot take `op`, if it cannot.
---@param root string
---@param op "stage"|"unstage"|"discard"
---@param f kiln.StatusFile
---@param no_head boolean the repository has no commit yet
---@return string? reason # naming the path
function M.refuse_whole(root, op, f, no_head)
  if op ~= "discard" or f.section == "untracked" then
    return nil
  elseif no_head and f.section == "staged" then
    -- There is nothing to restore a staged file from.
    return f.path .. ": discarding staged files is not supported before the first commit"
  end
  local way = untracked_in_the_way(root, restored_paths(f))
  if way then
    return ("not discarded %s: it would overwrite untracked %s"):format(f.path, way)
  end
end

return M
