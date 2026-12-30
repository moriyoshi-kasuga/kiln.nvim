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
---@field wanted? string hash of the commit to put the cursor on once it is listed
---@field follow boolean the log goes on past the renames of its file
---@field names table<string, string> the path of its file in the commits, by hash, once it is
---  known to have had several
local Log = setmetatable({}, { __index = View })
Log.__index = Log

local M = {}

local LOAD_AHEAD = 20

-- How far down Log:focus() looks for its commit. Drawing this many commits
-- still takes no time to speak of.
local REACH = 10000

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

---What tells the log of `args` from the other logs of the repository: nothing
---for the log of HEAD.
---@param args kiln.LogArgs
---@return string
function M.args_text(args)
  local words = vim.list_extend({}, args.revs)
  if #args.paths > 0 then
    table.insert(words, "--")
    vim.list_extend(words, args.paths)
  end
  return View.args_text(words)
end

---The revision a log of `revs` starts at, when they name one.
---@param revs string[]
---@return string?
local function start_of(revs)
  for _, rev in ipairs(revs) do
    if not rev:find("^[-^]") then
      local right = rev:match("%.%.%.?(.*)$") or rev
      return right ~= "" and right or "HEAD"
    end
  end
end

---Open the log of the commits that changed `lines`, as `git log -L` lists
---them: from the revision the lines are of, or from the one `opts.revs` names,
---or HEAD, in which git has them.
---@param repo kiln.Repo
---@param lines kiln.Lines
---@param opts { revs?: string[], kind?: kiln.Kind, focus?: kiln.LogFocus }
function M.open_lines(repo, lines, opts)
  local win = vim.api.nvim_get_current_win()
  async.run(function()
    local revs = vim.list_extend({}, opts.revs or {})
    local from = start_of(revs)
    local at = lines ---@type kiln.Lines?
    if from or not lines.rev or lines.rev == "" or lines.stash then
      at = require("kiln.place").lines_in(repo, lines, from or "HEAD")
    end
    if not at then
      ui.notify(from and from .. " has none of the lines" or "the lines are not committed yet")
      return
    end
    if not from then
      table.insert(revs, 1, at.rev)
    end
    table.insert(revs, ("-L%d,%d:%s"):format(at.first, at.last, at.path))
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_set_current_win(win)
    end
    require("kiln").open({
      view = "log",
      root = repo.root,
      kind = opts.kind,
      revs = revs,
      focus = opts.focus,
    })
  end)
end

---@param repo kiln.Repo
---@param args kiln.LogArgs
---@return kiln.LogView
function M.new(repo, args)
  local self = View.new(Log, "log", repo, M.args_text(args)) --[[@as kiln.LogView]]
  self.args = args
  self.follow = false
  self.names = {}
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

---The path of the file the log is limited to, or to lines of.
---@return string?
function Log:file()
  if #self.args.paths == 1 then
    return self.args.paths[1]
  end
  for _, rev in ipairs(self.args.revs) do
    local path = rev:match("^%-L%d+,%d+:(.+)$")
    if path then
      return path
    end
  end
end

---The path of that file in the commit `hash`, where it may have had another
---name.
---@param hash string
---@return string?
function Log:file_in(hash)
  return self.names[hash] or self:file()
end

---Whether to follow the file of the log through its renames. The options
---given to the log decide, else it is done for one path that is no directory,
---which git cannot follow.
---@return boolean
function Log:follows()
  if #self.args.paths ~= 1 then
    return false
  end
  for _, rev in ipairs(self.args.revs) do
    if rev == "--follow" or rev == "--no-follow" then
      return rev == "--follow"
    end
  end
  local stat = vim.uv.fs_lstat(vim.fs.joinpath(self.repo.root, self.args.paths[1]))
  return not (stat and stat.type == "directory")
end

---Learn the names the file of the log had, when the oldest commit listed does
---not have it by the name it has now. The log does not tell them: git takes
---no --name-status next to -L. Inside kiln.async.run.
function Log:learn_names()
  local path, oldest = self:file(), self.commits[#self.commits]
  if not path or not oldest or self.names[oldest.hash] then
    return
  end
  if not self.follow and self.args.paths[1] then
    return
  end
  local has = self.repo:git({ "cat-file", "-e", oldest.hash .. ":" .. path }, { read = true })
  if has.code == 0 then
    return
  end
  local res = self.repo:git({
    "log",
    "--no-show-signature",
    "--follow",
    "--format=%x00%H",
    "--name-status",
    start_of(self.args.revs) or "HEAD",
    "--",
    path,
  }, { read = true })
  self.names = vim.tbl_extend("force", self.names, parse.log_names(res.stdout))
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
    commits.load_carried(self)
    self.follow = self:follows()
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
    self:draw()
  end)
end

---@class kiln.LogFocus
---@field hash string full hash of a commit

---Put the cursor on the commit of `focus` once the log lists it, loading the
---pages down to it. A commit that is not listed, or only further down than
---REACH, leaves the cursor where it is.
---@param focus kiln.LogFocus
function Log:focus(focus)
  self.wanted = focus.hash
end

---Finds the line of the commit `hash`.
---@param hash string
---@return fun(view: kiln.View): integer?
local function commit_line(hash)
  return function(view)
    return view:find_line(function(n)
      return n.kind == "commit" and n.commit.hash == hash
    end)
  end
end

---Draw the log, with the cursor on the commit Log:focus() asked for. Inside
---kiln.async.run.
function Log:draw()
  local line = self.wanted and commit_line(self.wanted)
  self:render(self:build_lines(), line)
  if line and not self.done and not line(self) then
    self:reach(self.wanted)
  else
    self.wanted = nil
  end
  self:learn_names()
end

---Load the pages down to the commit `hash` and put the cursor on it, unless
---it was moved meanwhile. Inside kiln.async.run.
---@param hash string
function Log:reach(hash)
  local gen, loaded = self.generation, #self.commits
  local win = self:win()
  local cursor = win and vim.api.nvim_win_get_cursor(win)
  self.loading = true
  local res = self.repo:git(self:log_args(0, REACH, "%H"), { read = true })
  local position = 0
  for i, line in ipairs(vim.split(res.stdout, "\n", { plain = true })) do
    if line == hash then
      position = i
      break
    end
  end
  local n = position - loaded + LOAD_AHEAD
  local page = position > loaded and self:fetch_page(loaded, n)
  -- Listed again meanwhile: that listing looks for the commit itself.
  if gen ~= self.generation or not self:valid() then
    return
  end
  self.loading = false
  self.wanted = nil
  if not page or #self.commits ~= loaded then
    return
  end
  self:append(page, n)
  local stays = win
    and vim.api.nvim_win_is_valid(win)
    and vim.deep_equal(cursor, vim.api.nvim_win_get_cursor(win))
  self:render(self:build_lines(), stays and commit_line(hash) or nil)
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
    local hash, parent = rev:match("^(%x+)(%^?)$")
    local short = hash and #hash == 40 and read({ "rev-parse", "--short", hash })
    table.insert(parts, short and short.code == 0 and vim.trim(short.stdout) .. parent or rev)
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

---The git command that lists `n` commits after the first `skip`.
---@param skip integer
---@param n integer
---@param format string
---@return string[]
function Log:log_args(skip, n, format)
  local args = {
    "log",
    "--no-show-signature",
    "--format=" .. format,
    "--decorate=full",
    "--date=format:%Y-%m-%d %H:%M",
    "--skip=" .. skip,
    "-n",
    tostring(n),
  }
  -- Given either way: `log.follow` would follow a file without the log
  -- knowing it, and pages of such a log are not taken with --skip.
  table.insert(args, self.follow and "--follow" or "--no-follow")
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
  return vim.list_extend(args, self.args.paths)
end

---@param skip integer
---@param n? integer number of commits (a page by default)
---@return kiln.Commit[]|string|nil result # commits, an error message, or nil on an unborn branch
function Log:fetch_page(skip, n)
  n = n or config.options.log.page_size
  -- With --follow, --skip counts the commits git goes past, not those it
  -- lists, and misses the renames in them: the page is cut out here instead.
  local cut = self.follow and skip or 0
  local args = self:log_args(skip - cut, n + cut, parse.LOG_FORMAT)
  local res = self.repo:git(args, { read = true })
  if res.code ~= 0 then
    -- No commits yet (unborn branch) is the common reason.
    local head = self.repo:git({ "rev-parse", "--verify", "-q", "HEAD" }, { read = true })
    if head.code ~= 0 and #self.args.revs == 0 then
      return nil
    end
    return git.summary(res)
  end
  return vim.list_slice(parse.log(res.stdout), cut + 1)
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
    self:learn_names()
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

return M
