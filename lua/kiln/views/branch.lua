-- The branch view: local and remote branches, most recently committed first
-- (the current branch leads the local ones). Each section folds.
-- A branch expands into the commits only it has and the commits only HEAD has;
-- those are commit lines as in the log view.
local View = require("kiln.view")
local async = require("kiln.async")
local branch = require("kiln.branch")
local commits = require("kiln.commits")
local ui = require("kiln.ui")

---@class kiln.BranchCompare
---@field equivalent table<string, boolean> commits of either side whose change the other
---  side has too, by hash: cherry-picked, or applied by a rebase
---@field only_branch kiln.Commit[]
---@field only_branch_overflow boolean
---@field only_head kiln.Commit[]
---@field only_head_overflow boolean

---@class kiln.BranchView: kiln.CommitOwner
---@field branches kiln.Branch[]
---@field head string current branch name, or the hash of a detached HEAD
---@field detached boolean
---@field rebasing? string|false the branch a rebase in progress rewrites; false for a rebase
---  of a detached HEAD, nil when none is in progress
---@field compare table<string, kiln.BranchCompare> keyed by full ref name
---@field loaded boolean
---@field folded table<string, boolean> sections folded down to their heading
local Branch = setmetatable({}, { __index = View })
Branch.__index = Branch

local M = {}

---@param ref string
local function branch_id(ref)
  return "b:" .. ref
end

---@param repo kiln.Repo
---@return kiln.BranchView
function M.new(repo)
  local self = View.new(Branch, "branch", repo) --[[@as kiln.BranchView]]
  self.branches = {}
  self.compare = {}
  self.details = {}
  self.diffs = {}
  self.head = ""
  self.detached = false
  self.loaded = false
  self.folded = {}
  return self
end

---@param b kiln.Branch
---@return kiln.BranchCompare
function Branch:fetch_compare(b)
  local only_branch, ob = commits.fetch(self.repo, { "HEAD.." .. b.ref, "--" })
  local only_head, oh = commits.fetch(self.repo, { b.ref .. "..HEAD", "--" })
  -- git cherry marks with "-" the commits whose change the other side has.
  local equivalent = {}
  for _, args in ipairs({ { "cherry", "HEAD", b.ref }, { "cherry", b.ref, "HEAD" } }) do
    local res = self.repo:git(args, { read = true })
    for hash in res.stdout:gmatch("%- (%x+)") do
      equivalent[hash] = true
    end
  end
  return {
    equivalent = equivalent,
    only_branch = only_branch,
    only_branch_overflow = ob,
    only_head = only_head,
    only_head_overflow = oh,
  }
end

function Branch:refresh()
  self.generation = self.generation + 1
  local gen = self.generation
  async.run(function()
    local function exec(args)
      return self.repo:git(args, { read = true })
    end
    local list = branch.list(self.repo)
    local head = exec({ "symbolic-ref", "-q", "HEAD" })
    local detached = head.code ~= 0
    local head_name = branch.short_name(vim.trim(head.stdout))
    if detached then
      head_name = vim.trim(exec({ "rev-parse", "--short", "HEAD" }).stdout)
    end
    local ops = require("kiln.ops")
    local rebasing
    if ops.operation(self.repo.root, exec) == "rebase" then
      local gd = exec({ "rev-parse", "--absolute-git-dir" })
      rebasing = gd.code == 0 and ops.progress(vim.trim(gd.stdout), "rebase").branch or false
    end
    local compare = {}
    for _, b in ipairs(list) do
      if self.expanded[branch_id(b.ref)] then
        compare[b.ref] = self:fetch_compare(b)
      end
    end
    if gen ~= self.generation or not self:valid() then
      return
    end
    self.branches, self.head, self.detached = list, head_name, detached
    self.rebasing = rebasing
    self.compare = compare
    self.loaded = true
    self:render(self:build_lines())
  end)
end

---@param c kiln.Commit
---@return kiln.TextChunk[]
local function commit_format(c)
  local chunks = { { c.short, "KilnHash" }, { " " } }
  vim.list_extend(chunks, ui.ref_chunks(c.refs))
  table.insert(chunks, { c.subject })
  return chunks
end

---@return kiln.Line[]
function Branch:build_lines()
  local lines = {} ---@type kiln.Line[]
  local function add(chunks, node)
    table.insert(lines, { chunks = chunks, node = node })
  end
  local head = { { self.head, "KilnRefHead" } }
  if self.rebasing ~= nil then
    local what = self.rebasing and ("(rebasing %s) "):format(self.rebasing) or "(rebasing) "
    head = { { what, "KilnInfo" }, { self.head, "KilnHash" } }
  elseif self.detached then
    head = { { "(detached) ", "KilnInfo" }, { self.head, "KilnHash" } }
  end
  add(vim.list_extend({ { "Head: ", "KilnHeaderLabel" } }, head), { kind = "head", id = "head" })
  if not self.loaded then
    return lines
  end

  -- Local branches first, then one section per remote, in order of appearance.
  local groups, order = {}, {}
  for _, b in ipairs(self.branches) do
    local key = b.remote and ("Remote " .. b.remote) or "Local"
    if not groups[key] then
      groups[key] = {}
      table.insert(order, key)
    end
    table.insert(groups[key], b)
  end
  table.sort(order, function(a, b)
    if (a == "Local") ~= (b == "Local") then
      return a == "Local"
    end
    return a < b
  end)
  if #order == 0 then
    add({})
    add({ { "No branches yet", "KilnInfo" } })
  end

  for _, key in ipairs(order) do
    local list = groups[key]
    if key == "Local" then
      -- The current branch first, the others as listed (newest first).
      for i, b in ipairs(list) do
        if b.current then
          table.insert(list, 1, table.remove(list, i))
          break
        end
      end
    end
    add({})
    add(
      { { ("%s (%d)"):format(key, #list), "KilnSection" } },
      { kind = "section", id = "s:" .. key, section = key }
    )
    if not self.folded[key] then
      self:add_branches(lines, list)
    end
  end
  return lines
end

---The lines of the branches of one section, in columns: name, "merged",
---upstream with how far ahead and behind, then the tip. The subject of the
---tip ends the text, so that a long one runs into the edge of the window
---alone; its age and the worktree go at the right edge, as in the log.
---@param lines kiln.Line[]
---@param list kiln.Branch[]
function Branch:add_branches(lines, list)
  local name_w, merged_w, up_w = 0, 0, 0
  local ups = {}
  for _, b in ipairs(list) do
    name_w = math.max(name_w, vim.fn.strdisplaywidth(b.name))
    if b.merged then
      merged_w = #"merged"
    end
    local up = b.upstream and (b.upstream .. (b.track ~= "" and (" " .. b.track) or "")) or ""
    ups[b] = up
    up_w = math.max(up_w, vim.fn.strdisplaywidth(up))
  end
  for _, b in ipairs(list) do
    local id = branch_id(b.ref)
    local hl = b.current and "KilnRefHead" or b.remote and "KilnRefRemote" or "KilnRefLocal"
    -- As git branch marks them: * for the current branch, + for one that
    -- another worktree has checked out.
    local mark = b.current and "* " or b.worktree and "+ " or "  "
    local chunks = {
      { mark, b.current and "KilnRefHead" or b.worktree and "KilnInfo" or nil },
      { b.name, hl },
      { string.rep(" ", name_w - vim.fn.strdisplaywidth(b.name) + 2) },
    }
    if merged_w > 0 then
      table.insert(chunks, { b.merged and "merged" or "", "KilnInfo" })
      table.insert(chunks, { string.rep(" ", (b.merged and 0 or merged_w) + 2) })
    end
    if up_w > 0 then
      table.insert(chunks, { ups[b], "KilnInfo" })
      table.insert(chunks, { string.rep(" ", up_w - vim.fn.strdisplaywidth(ups[b]) + 2) })
    end
    vim.list_extend(chunks, { { b.short, "KilnHash" }, { " " .. b.subject } })
    local virt = { { b.date, "KilnInfo" } }
    if b.worktree then
      table.insert(virt, { ("  (in %s)"):format(vim.fn.fnamemodify(b.worktree, ":~")), "KilnInfo" })
    end
    table.insert(
      lines,
      { chunks = chunks, node = { kind = "branch", id = id, branch = b }, virt = virt }
    )
    if self.expanded[id] then
      self:add_compare(lines, b)
    end
  end
end

---@param lines kiln.Line[]
---@param b kiln.Branch
function Branch:add_compare(lines, b)
  local id = branch_id(b.ref)
  local function add(chunks, suffix)
    table.insert(
      lines,
      { chunks = chunks, node = { kind = "compare", id = id .. ":" .. suffix, parent = id } }
    )
  end
  local cmp = self.compare[b.ref]
  if not cmp then
    add({ { "    Loading", "KilnInfo" } }, "loading")
    return
  end
  if #cmp.only_branch == 0 and #cmp.only_head == 0 then
    add({ { "    Same commit as HEAD", "KilnInfo" } }, "same")
    return
  end
  ---@param other string the side the commits of the group are compared with
  local function group(title, list, overflow, suffix, other)
    if #list == 0 then
      return
    end
    add({
      { "    " },
      { ("%s (%d%s)"):format(title, #list, overflow and "+" or ""), "KilnHeaderLabel" },
    }, suffix)
    for _, c in ipairs(list) do
      commits.add_lines(self, lines, c, { parent = id }, function(commit)
        local chunks = commit_format(commit)
        if not cmp.equivalent[commit.hash] then
          return chunks
        end
        -- Its change is on the other side too: shown faded, and said so at
        -- the right edge, outside the text.
        chunks[#chunks][2] = "KilnInfo"
        return chunks, { { ("= also in %s"):format(other), "KilnInfo" } }
      end, "      ")
    end
  end
  group("Only in " .. b.name, cmp.only_branch, cmp.only_branch_overflow, "only-branch", "HEAD")
  group("Only in HEAD", cmp.only_head, cmp.only_head_overflow, "only-head", b.name)
end

---@class kiln.BranchItem
---@field kind "branch"
---@field branch kiln.Branch

---@class kiln.BranchSectionItem
---@field kind "section"
---@field section string "Local" or "Remote <name>"

---@param l1 integer
---@param l2 integer
---@return (kiln.BranchItem|kiln.BranchSectionItem|kiln.CommitItem)[]
function Branch:items(l1, l2)
  local items, seen = {}, {}
  for lnum = l1, l2 do
    local n = self.nodes[lnum]
    local item
    if n and n.kind == "branch" then
      item = { kind = "branch", branch = n.branch }
    elseif n and n.kind == "section" then
      item = { kind = "section", section = n.section }
    elseif n then
      item = commits.item(n)
      if item then
        item.parent = n.parent
      end
    end
    if item then
      local key = item.branch and item.branch.ref
        or item.section and ("s:" .. item.section)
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
---@return kiln.BranchItem[] branches, kiln.CommitItem[] commit_items, kiln.BranchSectionItem[] sections
local function split_items(items)
  local bs, cs, ss = {}, {}, {}
  for _, item in ipairs(items) do
    table.insert(item.kind == "branch" and bs or item.kind == "section" and ss or cs, item)
  end
  return bs, cs, ss
end

---@param ctx kiln.Ctx
function Branch:expand(ctx)
  local bs, cs, ss = split_items(ctx._items)
  if #cs > 0 then
    commits.expand(self, cs)
  end
  local changed = false
  for _, item in ipairs(ss) do
    if self.folded[item.section] then
      self.folded[item.section] = nil
      changed = true
    end
  end
  for _, item in ipairs(bs) do
    local id = branch_id(item.branch.ref)
    if not self.expanded[id] then
      self.expanded[id] = true
      changed = true
    end
  end
  if changed then
    self:render(self:build_lines())
    self:refresh()
  end
end

---Close the innermost open level. On a commit line that is not open, or a
---line that belongs to no commit, that is the branch the line is under.
---@param ctx kiln.Ctx
function Branch:collapse(ctx)
  local target
  local open_commits = {}
  for _, item in ipairs(ctx._items) do
    if item.kind == "section" then
      self.folded[item.section] = true
      target = target or ("s:" .. item.section)
    elseif item.kind == "branch" then
      local id = branch_id(item.branch.ref)
      self.expanded[id] = nil
      target = target or id
    elseif item.kind == "commit_file" or self.expanded["c:" .. item.hash] then
      table.insert(open_commits, item)
    elseif item.parent then
      self.expanded[item.parent] = nil
      target = target or item.parent
    end
  end
  local n = self.nodes[ctx.range[1]]
  if #ctx._items == 0 and n and n.parent then
    self.expanded[n.parent] = nil
    target = n.parent
  end
  if #open_commits > 0 then
    commits.collapse(self, open_commits)
    return
  end
  self:render(self:build_lines(), function(view)
    return target and view:find_line(function(node)
      return node.id == target
    end)
  end)
end

---@param ctx kiln.Ctx
function Branch:toggle(ctx)
  local item = ctx._items[1]
  if not item then
    return
  end
  if item.kind == "section" then
    if self.folded[item.section] then
      self:expand(ctx)
    else
      self:collapse(ctx)
    end
  elseif item.kind == "branch" then
    if self.expanded[branch_id(item.branch.ref)] then
      self:collapse(ctx)
    else
      self:expand(ctx)
    end
  else
    commits.toggle(self, item)
  end
end

---Open the file of a commit under the cursor. A branch line opens its log
---(kiln.actions.open).
---@param ctx kiln.Ctx
function Branch:open(ctx)
  local item = ctx._items[1]
  if item and item.kind ~= "section" and item.kind ~= "branch" then
    commits.open(self, item, ctx._kind)
  end
end

return M
