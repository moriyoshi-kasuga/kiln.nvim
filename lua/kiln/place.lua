-- Which file, at which revision and on which line, the line of a view stands
-- for. The keys that open a file, blame it or show its sides all read it from
-- here, so that they agree.
local git = require("kiln.git")
local parse = require("kiln.parse")
local ui = require("kiln.ui")

local M = {}

---@class kiln.Place a file on one side of a change
---@field path string
---@field rev? string "" is the index; nil the worktree
---@field label? string names `rev` when it is not to be shown as it is
---@field lnum? integer the line there, on a line of a diff

---@class kiln.Places
---@field old? kiln.Place before the change; nil when there is no such side to show
---@field new kiln.Place after it
---@field deleted? string the change deleted the file, so `new` has none: says so to the user
---@field removed? boolean the line was removed, and `new.lnum` is where it was

---The line a line of a view stands for in the version of the file its view
---lists: a removed line is the one that follows it there.
---@param n kiln.Node
---@return integer?
function M.lnum(n)
  -- A line of a conflict has the line of the worktree.
  return n.lnum or n.hunk and parse.new_side_lnum(n.hunk, n.index) or nil
end

---The two sides of the file on the line `n` of `view`; nil when it stands for
---no file.
---@param view kiln.View
---@param n? kiln.Node
---@return kiln.Places?
function M.at(view, n)
  if not n then
    return nil
  end
  local c, file, d = n.commit, n.file, n.diff
  local old, new, deleted ---@type kiln.Place?, kiln.Place?, string?
  if c and n.kind == "blame" then
    local before = n.previous or { hash = c.hash .. "^", path = n.path }
    old = { rev = before.hash, label = c.short .. "^", path = before.path }
    new = {
      rev = c.hash,
      label = c.short,
      path = n.path --[[@as string]],
      lnum = n.orig,
    }
  elseif c and file then
    local name = c.stash or c.short
    old = { rev = c.hash .. "^", label = name .. "^", path = file.old_path or file.path }
    new = { rev = c.hash, label = name, path = file.path }
    deleted = file.status == "D" and "was deleted in this commit" or nil
  elseif d and view.name == "diff" then
    local dv = view --[[@as kiln.DiffView]]
    local r, base = dv.range, dv.range.merge_base and dv.base or nil
    old = {
      rev = base and base.hash or dv.left or r.left,
      label = base and base.short or r.left,
      path = d.old_path or d.path,
    }
    new = { rev = r.right, path = d.path }
    deleted = d.deleted and "is deleted on the right side" or nil
  elseif file and n.section then
    local f = file --[[@as kiln.StatusFile]]
    if f.section == "staged" then
      old = { rev = "HEAD", path = f.entry.orig_path or f.path }
      new = { rev = "", label = "index", path = f.path }
    else
      old = f.section == "unstaged" and { rev = "", label = "index", path = f.path } or nil
      new = { path = f.path }
    end
    deleted = (f.letter == "D" or (f.diff and f.diff.deleted)) and "is deleted" or nil
  end
  if not new then
    return nil
  end
  new.lnum = new.lnum or M.lnum(n)
  local removed = false
  if n.hunk then
    if old then
      old.lnum = parse.old_side_lnum(n.hunk, n.index)
    end
    removed = n.index ~= nil and n.hunk.lines[n.index]:sub(1, 1) == "-"
  end
  return { old = old, new = new, deleted = deleted, removed = removed }
end

---Whether `place` is shown as the file in the worktree, which can be edited,
---instead of as what git has: in the index or in HEAD.
---@param place kiln.Place
---@return boolean
function M.is_worktree(place)
  return place.rev == nil or place.rev == "" or place.rev == "HEAD"
end

---Where the line of `place` is in the worktree, which the changes since may
---have moved it in. Inside kiln.async.run.
---@param repo kiln.Repo
---@param place kiln.Place
---@param path? string what the file is named in the worktree, when that is another name
---@return integer?
function M.worktree_lnum(repo, place, path)
  if not place.lnum or not place.rev then
    return place.lnum
  end
  local args = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
  vim.list_extend(args, { "-U0", "--find-renames" })
  if place.rev ~= "" then
    table.insert(args, place.rev)
  end
  vim.list_extend(args, { "--", place.path, path })
  local res = repo:git(args, { read = true, diff = true })
  local file = res.code == 0 and parse.diff(res.stdout)[1]
  return file and parse.map_lnum(file.hunks, place.lnum) or place.lnum
end

---Open the file of the line under the cursor as the view lists it: as it is
---in the commit or on the right side of the range, and the file in the
---worktree when that is the index or HEAD.
---@param ctx kiln.Ctx
function M.open(ctx)
  local view = ctx._view
  local at = M.at(view, view.nodes[ctx.range[1]])
  if not at then
    ui.notify("nothing to open under the cursor")
    return
  end
  local new = at.new
  if at.deleted then
    ui.notify(new.path .. " " .. at.deleted)
    return
  end
  if not M.is_worktree(new) then
    local rev = new.rev --[[@as string]]
    require("kiln.commits").show_file(view, rev, new.path, new.lnum, ctx._kind)
    return
  end
  local origin = view.origin_win
  require("kiln.async").run(function()
    ui.open_target({
      path = vim.fs.joinpath(view.repo.root, new.path),
      lnum = M.worktree_lnum(view.repo, new),
    }, origin, ctx._kind)
  end)
end

---Where the file of `place` and its line are in the worktree now, also when it
---was renamed since; nil when it is not there. Inside kiln.async.run.
---@param repo kiln.Repo
---@param place kiln.Place
---@return string? path, integer? lnum
function M.now(repo, place)
  if vim.uv.fs_lstat(vim.fs.joinpath(repo.root, place.path)) then
    return place.path, M.worktree_lnum(repo, place)
  end
  if not place.rev or place.rev == "" then
    return nil
  end
  -- The whole tree has to be compared: limited to its path, the file would
  -- be a deleted one.
  local res = repo:git(
    { "diff", "--find-renames", "--diff-filter=R", "--name-status", "-z", place.rev },
    { read = true }
  )
  for old, new in res.stdout:gmatch("R%d*%z(%Z+)%z(%Z+)%z") do
    if old == place.path then
      return new, M.worktree_lnum(repo, place, new)
    end
  end
end

---The name that the file `path` of `rev` has in the commit `base`: another one
---when it was renamed in between. Nil when `base` does not have it. Inside
---kiln.async.run.
---@param repo kiln.Repo
---@param base string
---@param what string[] what `git diff` compares with `base`
---@param path string
---@return string?
local function name_in(repo, base, what, path)
  local has = repo:git({ "cat-file", "-e", base .. ":" .. path }, { read = true })
  if has.code == 0 then
    return path
  end
  -- The whole tree has to be compared: limited to its path, the file would
  -- be a new one.
  local args = { "diff", "--find-renames", "--diff-filter=R", "--name-status", "-z" }
  local res = repo:git(vim.list_extend(args, what), { read = true })
  for old, new in res.stdout:gmatch("R%d*%z(%Z+)%z(%Z+)%z") do
    if new == path then
      return old
    end
  end
end

---@class kiln.Lines lines of a file on one side of a change
---@field path string
---@field rev? string "" is the index; nil the worktree
---@field first integer
---@field last integer
---@field stash? boolean `rev` is a stash entry, which is no history of the file

---The lines `first` to `last` of `buf` in its file as it was last written. Nil
---when it has none of them yet.
---@param buf integer
---@param first integer
---@param last integer
---@return integer? first, integer? last
function M.written(buf, first, last)
  if not vim.bo[buf].modified then
    return first, last
  end
  local ok, disk = pcall(vim.fn.readfile, vim.api.nvim_buf_get_name(buf))
  local old = ok and table.concat(disk, "\n") .. "\n" or ""
  if vim.bo[buf].fileformat == "dos" then
    old = old:gsub("\r\n", "\n")
  end
  local new = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
  local hunks = vim.text.diff(old, new, { result_type = "indices" }) --[[@as integer[][] ]]
  return parse.old_range(
    vim.tbl_map(function(h)
      return { old_start = h[1], old_count = h[2], new_start = h[3], new_count = h[4] }
    end, hunks),
    first,
    last
  )
end

---The lines `lines` stands for in the commit `base`, before the changes since.
---Nil when `base` has none of them. Inside kiln.async.run.
---@param repo kiln.Repo
---@param lines kiln.Lines
---@param base string
---@return kiln.Lines?
function M.lines_in(repo, lines, base)
  local what = { base, lines.rev }
  if lines.rev == "" then
    what = { "--cached", base }
  end
  local path = name_in(repo, base, what, lines.path)
  if not path then
    return nil
  end
  local args = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
  vim.list_extend(vim.list_extend(args, { "-U0", "--find-renames" }), what)
  vim.list_extend(args, { "--", path, lines.path })
  local res = repo:git(args, { read = true, diff = true })
  local file = res.code == 0 and parse.diff(res.stdout)[1]
  local first, last = parse.old_range(file and file.hunks or {}, lines.first, lines.last)
  return first and { path = path, rev = base, first = first, last = last } or nil
end

---The lines of a file that the lines `l1` to `l2` of `view` stand for: beside
---the blame, or when they hold lines of a diff, on its new side, or on the old
---one when all of them were removed. False, after saying why, when they are no
---lines of one file.
---@param view kiln.View
---@param l1 integer
---@param l2 integer
---@return kiln.Lines|false|nil
function M.selected(view, l1, l2)
  if view.name == "blame" then
    local bv = view --[[@as kiln.BlameView]]
    local first, last = l1, l2 ---@type integer?, integer?
    if not bv.rev then
      first, last = M.written(bv.file_buf, l1, l2)
    end
    if not first or not last then
      ui.notify("the lines are not committed yet")
      return false
    end
    return { path = bv.path, rev = bv.rev, first = first, last = last }
  end
  local new, old ---@type kiln.Lines?, kiln.Lines?
  local id ---@type string?
  ---@param lines? kiln.Lines
  ---@param at kiln.Place
  local function add(lines, at)
    lines = lines or { path = at.path, rev = at.rev, first = at.lnum, last = at.lnum }
    lines.first, lines.last = math.min(lines.first, at.lnum), math.max(lines.last, at.lnum)
    return lines
  end
  for l = l1, l2 do
    local n = view.nodes[l]
    if n and (n.hunk and n.index or n.kind == "conflict") then
      local at = assert(M.at(view, n))
      local file = ("%s:%s:%s"):format(n.section, at.new.rev, at.new.path)
      if id and id ~= file then
        ui.notify("select lines of one file", vim.log.levels.WARN)
        return false
      end
      id = file
      if not at.removed then
        new = add(new, at.new)
        new.stash = n.commit ~= nil and n.commit.stash ~= nil
      elseif at.old then
        old = add(old, at.old)
      end
    end
  end
  return new or old
end

---Open the file under the cursor as it is in the worktree now, at where the
---line under the cursor is there: where what replaced it is, when it changed
---or was removed since.
---@param ctx kiln.Ctx
function M.open_worktree(ctx)
  local view = ctx._view
  local n = view.nodes[ctx.range[1]]
  local place, win ---@type kiln.Place?, integer?
  if n and view.name == "blame" then
    -- The line beside it, in the file the blame is of.
    local bv = view --[[@as kiln.BlameView]]
    place = { rev = bv.rev, path = bv.path, lnum = ctx.range[1] }
    win = bv:file_win()
  else
    local at = M.at(view, n)
    place = at and (at.deleted and at.old or at.new)
  end
  if not place then
    ui.notify("no file under the cursor")
    return
  end
  local origin, kind = view.origin_win, ctx._kind
  require("kiln.async").run(function()
    local path, lnum = M.now(view.repo, place)
    if not path then
      ui.notify(place.path .. " is not in the worktree")
      return
    end
    if win and vim.api.nvim_win_is_valid(win) then
      -- What the blame opens takes the place of the file beside it.
      origin, kind = win, "replace"
    end
    ui.open_target({ path = vim.fs.joinpath(view.repo.root, path), lnum = lnum }, origin, kind)
  end)
end

return M
