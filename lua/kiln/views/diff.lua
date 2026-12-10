-- The diff view: what changed between two revisions, the way a pull request
-- shows it. `A...B` (the default) compares B with the merge base of A and B,
-- `A..B` compares A and B directly. The commits of the range are commit lines
-- as in the log view; files expand into their diffs.
local View = require("kiln.view")
local async = require("kiln.async")
local commits = require("kiln.commits")
local diffhl = require("kiln.diffhl")
local git = require("kiln.git")
local parse = require("kiln.parse")
local ui = require("kiln.ui")

---@class kiln.DiffRange
---@field left string
---@field right string
---@field merge_base boolean three dots: compare with the merge base

---@class kiln.DiffView: kiln.CommitOwner
---@field range? kiln.DiffRange
---@field commits_list kiln.Commit[]
---@field overflow boolean
---@field files kiln.FileDiff[]
---@field error? string
---@field loaded boolean
---@field base? { hash: string, short: string } the merge base of a three-dot range
---@field left? string the left side as git takes it: the empty tree for the
---  parent of a root commit, as in `<root>^..<root>` from gd
---@field folded table<string, boolean> sections folded down to their heading
local Diff = setmetatable({}, { __index = View })
Diff.__index = Diff

local M = {}

---Parse "A...B", "A..B" or "A" (short for "A...HEAD"). An empty side is HEAD.
---@param s string
---@return kiln.DiffRange
function M.parse_range(s)
  local left, right = s:match("^(.-)%.%.%.(.*)$")
  local merge_base = true
  if not left then
    left, right = s:match("^(.-)%.%.(.*)$")
    merge_base = false
  end
  if not left then
    left, right, merge_base = s, "HEAD", true
  end
  return {
    left = left ~= "" and left or "HEAD",
    right = right ~= "" and right or "HEAD",
    merge_base = merge_base,
  }
end

---@param r kiln.DiffRange
---@return string
local function range_text(r)
  return r.left .. (r.merge_base and "..." or "..") .. r.right
end

---@param repo kiln.Repo
---@return kiln.DiffView
function M.new(repo)
  local self = View.new(Diff, "diff", repo) --[[@as kiln.DiffView]]
  self.commits_list = {}
  self.overflow = false
  self.files = {}
  self.details = {}
  self.diffs = {}
  self.loaded = false
  self.folded = {}
  return self
end

---@param range kiln.DiffRange
function Diff:set_range(range)
  if not vim.deep_equal(range, self.range) then
    self.range = range
    self.expanded = {}
    self.folded = {}
    self.base = nil
    self.loaded = false
    self.files = {}
    self.commits_list = {}
  end
end

function Diff:refresh()
  local r = self.range
  if not r then
    return
  end
  self.generation = self.generation + 1
  local gen = self.generation
  async.run(function()
    local text = range_text(r)
    local left = r.left
    local function verify(rev)
      return self.repo:git({ "rev-parse", "-q", "--verify", rev }, { read = true }).code == 0
    end
    if
      not r.merge_base
      and left:sub(-1) == "^"
      and not verify(left)
      and verify(left:sub(1, -2))
    then
      -- The parent of a root commit: what the root commit added is a change
      -- from the empty tree, and every commit up to the right side is listed.
      local empty = self.repo:git(
        { "hash-object", "-t", "tree", "--stdin" },
        { read = true, stdin = "" }
      )
      left = vim.trim(empty.stdout)
      text = left .. ".." .. r.right
    end
    local list, overflow =
      commits.fetch(self.repo, { left == r.left and (r.left .. ".." .. r.right) or r.right, "--" })
    local args = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
    vim.list_extend(args, { "--find-renames", text, "--" })
    local res = self.repo:git(args, { read = true, diff = true })
    local base
    if r.merge_base and res.code == 0 then
      local mb = self.repo:git({ "merge-base", r.left, r.right }, { read = true })
      local hash = mb.code == 0 and vim.trim(mb.stdout):match("^%x+")
      if hash then
        local short = self.repo:git({ "rev-parse", "--short", hash }, { read = true })
        base = { hash = hash, short = vim.trim(short.stdout) }
      end
    end
    if gen ~= self.generation or not self:valid() then
      return
    end
    self.base = base
    self.left = left
    self.error = res.code ~= 0 and git.summary(res) or nil
    self.files = res.code == 0 and parse.diff(res.stdout) or {}
    self.commits_list, self.overflow = list, overflow
    self.loaded = true
    self:render(self:build_lines())
  end)
end

---@param d kiln.FileDiff
---@return string
local function letter(d)
  if d.new_file then
    return "A"
  elseif d.deleted then
    return "D"
  elseif d.rename then
    return "R"
  elseif d.typechange then
    return "T"
  end
  return "M"
end

---@param path string
local function file_id(path)
  return "rf:" .. path
end

---How many lines the diff of `d` adds and removes.
---@param d kiln.FileDiff
---@return integer added, integer removed
local function count(d)
  local added, removed = 0, 0
  for _, h in ipairs(d.hunks) do
    for _, l in ipairs(h.lines) do
      local c = l:sub(1, 1)
      if c == "+" then
        added = added + 1
      elseif c == "-" then
        removed = removed + 1
      end
    end
  end
  return added, removed
end

---@param d kiln.FileDiff
---@return string
local function file_label(d)
  local path = parse.quote(d.path)
  return d.rename and ("%s (from %s)"):format(path, parse.quote(d.old_path)) or path
end

---@return kiln.Line[]
function Diff:build_lines()
  local lines = {} ---@type kiln.Line[]
  local function add(chunks, node, extra)
    table.insert(lines, vim.tbl_extend("force", { chunks = chunks, node = node }, extra or {}))
  end
  local r = self.range
  if not r then
    return lines
  end
  local head = { { "Diff: ", "KilnHeaderLabel" }, { range_text(r), "KilnRefLocal" } }
  if self.base then
    vim.list_extend(
      head,
      { { "  (base ", "KilnInfo" }, { self.base.short, "KilnHash" }, { ")", "KilnInfo" } }
    )
  end
  add(head, { kind = "head", id = "head" })
  if not self.loaded then
    return lines
  end
  if self.error then
    add({})
    add({ { self.error, "KilnOutputError" } })
    return lines
  end

  if #self.commits_list > 0 then
    add({})
    add({
      {
        ("Commits (%d%s)"):format(#self.commits_list, self.overflow and "+" or ""),
        "KilnSection",
      },
    }, { kind = "section", id = "s:commits", section = "commits" })
    for _, c in ipairs(not self.folded.commits and self.commits_list or {}) do
      commits.add_lines(self, lines, c)
    end
  end

  add({})
  add(
    { { ("Files (%d)"):format(#self.files), "KilnSection" } },
    { kind = "section", id = "s:files", section = "files" }
  )
  if #self.files == 0 then
    add({ { "No changes", "KilnInfo" } })
  end
  local label_w = 0
  for _, d in ipairs(self.files) do
    label_w = math.max(label_w, vim.fn.strdisplaywidth(file_label(d)))
  end
  for _, d in ipairs(self.files) do
    local id = file_id(d.path)
    local label = file_label(d)
    local chunks = { { letter(d), "KilnFileStatus" }, { " " }, { label, "KilnFile" } }
    local gap = string.rep(" ", label_w - vim.fn.strdisplaywidth(label) + 2)
    if d.binary then
      vim.list_extend(chunks, { { gap }, { "binary", "KilnInfo" } })
    elseif #d.hunks > 0 then
      local added, removed = count(d)
      vim.list_extend(chunks, {
        { gap },
        { "+" .. added, "KilnDiffAdd" },
        { " " },
        { "-" .. removed, "KilnDiffDelete" },
      })
    end
    add(chunks, { kind = "range_file", id = id, diff = d })
    if self.expanded[id] then
      if d.binary or #d.hunks == 0 then
        local info = d.binary and "Binary file" or "(no content changes)"
        add({ { "  " .. info, "KilnInfo" } }, { kind = "range_diff", id = id .. ":info", diff = d })
      end
      for hi, h in ipairs(d.hunks) do
        add({ { "  " }, { h.header, "KilnHunkHeader" } }, {
          kind = "range_diff",
          id = id .. ":h" .. hi,
          diff = d,
          hunk = h,
          hunk_header = true,
        })
        for li in ipairs(h.lines) do
          local chunks, marks, line_hl = diffhl.line(d.path, h, li, "  ")
          add(chunks, {
            kind = "range_diff",
            id = id .. (":h%d:%d"):format(hi, li),
            diff = d,
            hunk = h,
            index = li,
          }, { marks = marks, line_hl = line_hl })
        end
      end
    end
  end
  return lines
end

---@class kiln.RangeFileItem
---@field kind "range_file"
---@field diff kiln.FileDiff
---@field in_diff boolean

---@class kiln.DiffSectionItem
---@field kind "section"
---@field section "commits"|"files"

---@param l1 integer
---@param l2 integer
---@return (kiln.RangeFileItem|kiln.DiffSectionItem|kiln.CommitItem)[]
function Diff:items(l1, l2)
  local items, seen = {}, {}
  for lnum = l1, l2 do
    local n = self.nodes[lnum]
    local item
    if n and n.kind == "section" then
      item = { kind = "section", section = n.section }
    elseif n and (n.kind == "range_file" or n.kind == "range_diff") then
      item = { kind = "range_file", diff = n.diff, in_diff = n.kind == "range_diff" }
    elseif n then
      item = commits.item(n)
    end
    if item then
      local key = item.section and ("s:" .. item.section)
        or item.diff and ("rf:" .. item.diff.path)
        or (item.hash .. ":" .. (item.path or ""))
      if not seen[key] then
        seen[key] = true
        table.insert(items, item)
      end
    end
  end
  return items
end

---@param items table[]
---@return kiln.RangeFileItem[] files, kiln.CommitItem[] commit_items, kiln.DiffSectionItem[] sections
local function split_items(items)
  local fs, cs, ss = {}, {}, {}
  for _, item in ipairs(items) do
    table.insert(item.kind == "range_file" and fs or item.kind == "section" and ss or cs, item)
  end
  return fs, cs, ss
end

---Every file, as items, for the Files heading.
---@param self kiln.DiffView
---@return kiln.RangeFileItem[]
local function all_files(self)
  return vim.tbl_map(function(d)
    return { kind = "range_file", diff = d, in_diff = false }
  end, self.files)
end

---@param ctx kiln.Ctx
function Diff:expand(ctx)
  local fs, cs, ss = split_items(ctx._items)
  if #cs > 0 then
    commits.expand(self, cs)
  end
  local changed = false
  for _, item in ipairs(ss) do
    if item.section == "commits" then
      changed = changed or self.folded.commits == true
      self.folded.commits = nil
    else
      vim.list_extend(fs, all_files(self))
    end
  end
  for _, item in ipairs(fs) do
    self.expanded[file_id(item.diff.path)] = true
    changed = true
  end
  if changed then
    self:render(self:build_lines())
  end
end

---@param ctx kiln.Ctx
function Diff:collapse(ctx)
  local fs, cs, ss = split_items(ctx._items)
  if #cs > 0 then
    commits.collapse(self, cs)
  end
  local target = fs[1] and file_id(fs[1].diff.path)
  for _, item in ipairs(ss) do
    target = target or ("s:" .. item.section)
    if item.section == "commits" then
      self.folded.commits = true
    else
      vim.list_extend(fs, all_files(self))
    end
  end
  if #fs > 0 or #ss > 0 then
    for _, item in ipairs(fs) do
      self.expanded[file_id(item.diff.path)] = nil
    end
    self:render(self:build_lines(), function(view)
      return view:find_line(function(n)
        return n.id == target
      end)
    end)
  end
end

---Whether toggling `item` expands it (kiln.actions.toggle). On the Files
---heading every file is expanded, or collapsed when all of them already are.
---@param item table
---@return boolean
function Diff:opens(item)
  if item.kind == "section" then
    if item.section == "commits" then
      return self.folded.commits == true
    end
    for _, d in ipairs(self.files) do
      if not self.expanded[file_id(d.path)] then
        return true
      end
    end
    return false
  elseif item.kind ~= "range_file" then
    return commits.opens(self, item)
  end
  return not item.in_diff and not self.expanded[file_id(item.diff.path)]
end

---The parts of the files of the range under the cursor or selected, with the
---two sides they are a change between. Nil when the lines hold no file.
---@param ctx kiln.Ctx
---@return { from: string, to: string, label: string, picks: kiln.Pick[] }?
function Diff:parts(ctx)
  local r = self.range
  local picks =
    require("kiln.picks").collect_diffs(self.nodes, ctx.range[1], ctx.range[2], ctx.mode)
  if not r or #picks == 0 then
    return nil
  end
  local from = r.merge_base and self.base and self.base.hash or self.left or r.left
  return { from = from, to = r.right, label = range_text(r), picks = picks }
end

---Where line `lnum` of `path` in HEAD is in the worktree, which uncommitted
---changes may have moved it in. Inside kiln.async.run.
---@param path string
---@param lnum integer
---@return integer
function Diff:worktree_lnum(path, lnum)
  local args = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
  vim.list_extend(args, { "-U0", "HEAD", "--", path })
  local res = self.repo:git(args, { read = true, diff = true })
  local file = res.code == 0 and parse.diff(res.stdout)[1]
  return file and parse.map_lnum(file.hunks, lnum) or lnum
end

---Expand the file at `path` and put the cursor on its line `lnum` of the
---right side, once the view is drawn: the line the change added, or the hunk
---around it, or the file.
---@param path string
---@param lnum integer
function Diff:focus(path, lnum)
  self.expanded[file_id(path)] = true
  self.next_cursor = function(view)
    local hunk, file
    for l, n in pairs(view.nodes) do
      if n.diff and n.diff.path == path then
        if n.hunk and n.index then
          local first = n.hunk.lines[n.index]:sub(1, 1)
          if first ~= "-" and parse.new_side_lnum(n.hunk, n.index) == lnum then
            return l
          end
        elseif n.hunk_header and n.hunk then
          local h = n.hunk --[[@as kiln.Hunk]]
          if lnum >= h.new_start and lnum < h.new_start + math.max(h.new_count, 1) then
            hunk = hunk or l
          end
        elseif n.kind == "range_file" then
          file = l
        end
      end
    end
    return hunk or file
  end
end

---Open the file as it is on the right side of the range: the file in the
---worktree when that is HEAD. On a diff line the cursor goes to that line.
---@param ctx kiln.Ctx
function Diff:open(ctx)
  local n = self.nodes[ctx.range[1]]
  local citem = n and commits.item(n)
  if citem then
    commits.open(self, citem, ctx._kind)
    return
  end
  local d = n and n.diff
  local r = self.range
  if not d or not r then
    return
  end
  if d.deleted then
    ui.notify(d.path .. " is deleted on the right side")
    return
  end
  local lnum = n.hunk and parse.new_side_lnum(n.hunk, n.index)
  local right = r.right
  if right == "HEAD" then
    local path = vim.fs.joinpath(self.repo.root, d.path)
    local origin = self.origin_win
    async.run(function()
      lnum = lnum and self:worktree_lnum(d.path, lnum)
      ui.open_target({ path = path, lnum = lnum }, origin, ctx._kind)
    end)
  else
    commits.show_file(self, right, right, d.path, lnum, ctx._kind)
  end
end

return M
