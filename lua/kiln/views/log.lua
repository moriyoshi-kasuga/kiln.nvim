local View = require("kiln.view")
local async = require("kiln.async")
local config = require("kiln.config")
local git = require("kiln.git")
local parse = require("kiln.parse")
local commits = require("kiln.commits")
local ui = require("kiln.ui")

---@class kiln.LogArgs
---@field revs string[] revisions (and git log options) to list; HEAD when empty
---@field paths string[] limit to commits touching these paths (relative to the root)

---@class kiln.LogView: kiln.CommitOwner
---@field args kiln.LogArgs
---@field error? string why the log could not be listed
---@field commits kiln.Commit[]
---@field done boolean all pages loaded
---@field loading boolean
---@field unborn boolean
---@field search? string commit messages are limited to those matching it
---@field label? string what the heading says is listed, as of the last refresh
local Log = setmetatable({}, { __index = View })
Log.__index = Log

local M = {}

local LOAD_AHEAD = 20

-- Options of git log that change the shape of its output, which kiln parses,
-- where it goes, or the order of its pages: kiln would list nothing, or list
-- it wrongly. A --skip after the one of kiln would repeat the same page.
local UNSUPPORTED = {
  "--output",
  "--skip",
  "--oneline",
  "--format",
  "--pretty",
  "--graph",
  "--reverse",
  "--patch",
  "-p",
  "-u",
  "--stat",
  "--shortstat",
  "--numstat",
  "--name-only",
  "--name-status",
  "--raw",
  "-z",
  "--walk-reflogs",
  "-g",
  "--left-right",
  "--source",
  "--show-signature",
  "--log-size",
  "--show-linear-break",
  "--line-prefix",
  "--encoding",
}

---The first of `revs` that the log view cannot list, if any.
---@param revs string[]
---@return string?
function M.unsupported(revs)
  for _, rev in ipairs(revs) do
    for _, opt in ipairs(UNSUPPORTED) do
      if rev == opt or vim.startswith(rev, opt .. "=") then
        return rev
      end
    end
  end
end

---@param repo kiln.Repo
---@return kiln.LogView
function M.new(repo)
  local self = View.new(Log, "log", repo) --[[@as kiln.LogView]]
  self.args = { revs = {}, paths = {} }
  self:reset()
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = self.buf,
    callback = function()
      if vim.fn.line(".") > vim.api.nvim_buf_line_count(self.buf) - LOAD_AHEAD then
        self:load_more()
      end
    end,
  })
  return self
end

---Switch to listing `args`. What was expanded is forgotten when they change.
---@param args? kiln.LogArgs
function Log:set_args(args)
  args = args or {}
  local new = { revs = args.revs or {}, paths = args.paths or {} }
  if not vim.deep_equal(new, self.args) then
    self.args = new
    self.search = nil
    self.label = nil
    self.expanded = {}
    self.commits = {}
    self.generation = self.generation + 1
  end
end

---List only the commits whose message matches `pattern` (a regular
---expression, ignoring case), or all of them again when it is nil.
---@param pattern? string
function Log:set_search(pattern)
  self.search = pattern
  self.commits = {}
  self:refresh()
end

function Log:reset()
  self.error = nil
  self.commits = {}
  self.details = {}
  self.diffs = {}
  self.done = false
  self.loading = false
  self.unborn = false
end

---Reload from the first page, keeping what was expanded.
function Log:refresh()
  self.generation = self.generation + 1
  local gen = self.generation
  -- Reload as many commits as are loaded now so the position is kept.
  local count = math.max(config.options.log.page_size, #self.commits)
  async.run(function()
    local page = self:fetch_page(0, count)
    local label = self:fetch_label()
    if gen ~= self.generation or not self:valid() then
      return
    end
    self.label = label
    -- Details and diffs are keyed by commit hash, so they stay valid.
    local expanded, details, diffs = self.expanded, self.details, self.diffs
    self:reset()
    self.expanded, self.details, self.diffs = expanded, details, diffs
    self:append(page, count)
    self:render(self:build_lines())
  end)
end

---What the heading says is listed: the revisions, with full hashes, as a
---log opened from a commit has, shortened as git shortens them, and for HEAD
---the branch a rebase in progress rewrites. Inside kiln.async.run.
---@return string
function Log:fetch_label()
  local function read(args)
    return self.repo:git(args, { read = true })
  end
  local parts = {}
  for _, rev in ipairs(self.args.revs) do
    local short = #rev == 40 and rev:match("^%x+$") and read({ "rev-parse", "--short", rev })
    table.insert(parts, short and short.code == 0 and vim.trim(short.stdout) or rev)
  end
  local what = #parts > 0 and table.concat(parts, " ") or "HEAD"
  local ops = require("kiln.ops")
  if #parts == 0 and ops.operation(self.repo.root, read) == "rebase" then
    local gd = read({ "rev-parse", "--absolute-git-dir" })
    local branch = gd.code == 0 and ops.progress(vim.trim(gd.stdout), "rebase").branch
    what = what .. (branch and (" (rebasing %s)"):format(branch) or " (rebasing)")
  end
  if #self.args.paths > 0 then
    what = what .. " -- " .. table.concat(self.args.paths, " ")
  end
  return what
end

---@param skip integer
---@param n? integer number of commits (a page by default)
---@return kiln.Commit[]|string|nil result # commits, an error message, or nil on an unborn branch
function Log:fetch_page(skip, n)
  n = n or config.options.log.page_size
  local args = {
    "log",
    "--no-show-signature",
    "--format=" .. parse.LOG_FORMAT,
    "--decorate=full",
    "--date=format:%Y-%m-%d %H:%M",
    "--skip=" .. skip,
    "-n",
    tostring(n),
  }
  -- Revisions may include options such as --all or --author=. The commits a
  -- stash entry is made of are no history of their own: the options that
  -- list every ref leave them out.
  local grep = false
  for _, rev in ipairs(#self.args.revs > 0 and self.args.revs or { "HEAD" }) do
    if rev == "--all" or rev == "--glob" or vim.startswith(rev, "--glob=") then
      table.insert(args, "--exclude=refs/stash")
    end
    grep = grep or rev == "--grep" or vim.startswith(rev, "--grep=")
    table.insert(args, rev)
  end
  -- Options not refused above that still add to what git prints, such as
  -- -L, --summary or --decorate=short, are undone by giving these again last.
  vim.list_extend(args, { "--no-patch", "--decorate=full" })
  if self.search then
    vim.list_extend(args, { "--regexp-ignore-case", "--grep=" .. self.search })
    -- Several --grep match any of them: the search narrows the log instead.
    if grep then
      table.insert(args, "--all-match")
    end
  end
  table.insert(args, "--")
  vim.list_extend(args, self.args.paths)
  local res = self.repo:git(args, { read = true })
  if res.code ~= 0 then
    -- No commits yet (unborn branch) is the common reason.
    local head = self.repo:git({ "rev-parse", "--verify", "-q", "HEAD" }, { read = true })
    if head.code ~= 0 and #self.args.revs == 0 then
      return nil
    end
    return git.summary(res)
  end
  return parse.log(res.stdout)
end

---@param page kiln.Commit[]|string|nil
---@param requested? integer how many commits were asked for
function Log:append(page, requested)
  if page == nil then
    self.unborn = true
    self.done = true
    return
  end
  if type(page) == "string" then
    self.error = page
    self.done = true
    return
  end
  vim.list_extend(self.commits, page)
  if #page < (requested or config.options.log.page_size) then
    self.done = true
  end
end

function Log:load_more()
  if self.done or self.loading then
    return
  end
  self.loading = true
  local gen = self.generation
  local skip = #self.commits
  async.run(function()
    local page = self:fetch_page(skip)
    self.loading = false
    -- A refresh that started before and finished meanwhile has the same
    -- generation, and may have listed this page already.
    if gen ~= self.generation or #self.commits ~= skip or not self:valid() then
      return
    end
    self:append(page)
    self:render(self:build_lines())
  end)
end

---@return kiln.Line[]
function Log:build_lines()
  local lines = {} ---@type kiln.Line[]
  local function add(chunks, node)
    table.insert(lines, { chunks = chunks, node = node })
  end
  local what = self.label
  if not what then
    what = #self.args.revs > 0 and table.concat(self.args.revs, " ") or "HEAD"
    if #self.args.paths > 0 then
      what = what .. " -- " .. table.concat(self.args.paths, " ")
    end
  end
  add({ { "Log: ", "KilnHeaderLabel" }, { what, "KilnRefLocal" } }, { kind = "head", id = "head" })
  if self.search then
    add({
      { "Search: ", "KilnHeaderLabel" },
      { self.search },
      {
        ("  (%s with nothing lists every commit)"):format(ui.key("log_search", nil, "log")),
        "KilnInfo",
      },
    })
  end
  add({ { "" } })
  if self.unborn then
    add({ { "No commits yet", "KilnInfo" } })
    return lines
  end
  if self.error then
    add({ { self.error, "KilnOutputError" } })
    return lines
  end
  for _, c in ipairs(self.commits) do
    commits.add_lines(self, lines, c)
  end
  if not self.done then
    add({ { "Loading more commits", "KilnInfo" } })
  end
  return lines
end

---@param l1 integer
---@param l2 integer
---@return kiln.CommitItem[]
function Log:items(l1, l2)
  return commits.items(self.nodes, l1, l2)
end

---@param ctx kiln.Ctx
function Log:expand(ctx)
  commits.expand(self, ctx._items)
end

---@param ctx kiln.Ctx
function Log:collapse(ctx)
  commits.collapse(self, ctx._items)
end

---Whether toggling `item` expands it (kiln.actions.toggle).
---@param item kiln.CommitItem
---@return boolean
function Log:opens(item)
  return commits.opens(self, item)
end

---@param ctx kiln.Ctx
function Log:open(ctx)
  local item = ctx._items[1]
  if item then
    commits.open(self, item, ctx._kind)
  end
end

return M
