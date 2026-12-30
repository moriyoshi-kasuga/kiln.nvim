-- The blame view: the commit that last changed each line of a file, in a
-- window to the left of the file, scrolling with it. Blaming again from the
-- line before its change (`-`) opens a blame buffer of its own in the same
-- window, with the file as it was on the right, so that CTRL-O goes back to
-- the previous one. What the view opens, such as the diff of a commit, takes
-- the place of the file on the right.
local View = require("kiln.view")
local async = require("kiln.async")
local git = require("kiln.git")
local parse = require("kiln.parse")
local show = require("kiln.show")
local ui = require("kiln.ui")

local M = {}

-- Width of the window until the lines are known.
local START_WIDTH = 40

local opened = 0

-- The blames open, to find the one of a window.
local sessions = {} ---@type table<kiln.BlameSession, true>

---A number for each blame opened, naming its autocommands.
---@return integer
local function v_count()
  opened = opened + 1
  return opened
end

---@class kiln.BlameSession
---@field repo kiln.Repo
---@field blame_win integer
---@field file_win integer
---@field origin_buf integer the buffer the file window showed before
---@field origin_view? vim.fn.winsaveview.ret where it was in that buffer
---@field own_win? boolean the file window was opened for the blame, and closes with it
---@field own_tab? integer the tab page opened for the blame, which closes with it
---@field origin_tab? integer the tab page `own_tab` was opened from, which comes back
---@field saved table<string, any> options of the file window, set back when it is unbound
---@field saved_winbar string the 'winbar' of the file window itself, set back when it is unbound
---@field views kiln.BlameView[] every blame opened in the window, the first one first
---@field shown? integer the blame buffer the blame window showed last
---@field bound boolean the windows scroll together
---@field group integer
---@field done? boolean

---@class kiln.BlameView: kiln.View
---@field session kiln.BlameSession
---@field path string path of the file, in `rev`
---@field rev? string commit the file is blamed at; nil for the file of the worktree
---@field label string `rev` short, or "worktree"
---@field flags string[] options for git blame
---@field file_buf integer the buffer shown on the right
---@field entries kiln.BlameLine[]
---@field commits table<string, kiln.Commit>
---@field loaded boolean
---@field error? string
---@field width? integer display width of the longest line
local Blame = setmetatable({}, { __index = View })
Blame.__index = Blame

-- Options of git blame that change what it prints or which lines it blames,
-- which kiln reads line by line.
local UNSUPPORTED = {
  "-L",
  "--reverse",
  "--contents",
  "--incremental",
  "--porcelain",
  "--no-porcelain",
  "--no-line-porcelain",
  "-p",
}

---The first of `flags` that the blame view cannot take, if any.
---@param flags string[]
---@return string?
function M.unsupported(flags)
  for _, f in ipairs(flags) do
    for _, opt in ipairs(UNSUPPORTED) do
      if f == opt or vim.startswith(f, opt .. "=") or (opt == "-L" and vim.startswith(f, "-L")) then
        return f
      end
    end
  end
end

---@param hash string
---@return boolean
local function uncommitted(hash)
  return hash:match("^0+$") ~= nil
end

---The text of `buf` as git would read it from the file Vim writes.
---@param buf integer
---@return string
local function buffer_text(buf)
  local nl = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local text = table.concat(lines, nl)
  if (vim.bo[buf].eol or vim.bo[buf].fixeol) and not (#lines == 1 and lines[1] == "") then
    text = text .. nl
  end
  if vim.bo[buf].bomb then
    text = "\u{feff}" .. text
  end
  -- Neovim holds the lines as UTF-8, and writes them in 'fileencoding'.
  local fenc = vim.bo[buf].fileencoding
  if fenc ~= "" and fenc ~= "utf-8" then
    text = vim.iconv(text, "utf-8", fenc) or text
  end
  return text
end

---The name of a new blame buffer: unique, since the same file at the same
---commit may be blamed in two windows.
---@param label string
---@param path string
---@return string
local function blame_name(label, path)
  local name = ("kiln://blame/%s:%s"):format(label, path)
  local n = 1
  while ui.buf_named(name) do
    n = n + 1
    name = ("kiln://blame/%s:%s#%d"):format(label, path, n)
  end
  return name
end

---@param session kiln.BlameSession
---@param buf integer
---@return kiln.BlameView?
local function view_of(session, buf)
  for _, v in ipairs(session.views) do
    if v.buf == buf then
      return v
    end
  end
end

---@param win integer
---@return boolean
local function valid_win(win)
  return vim.api.nvim_win_is_valid(win)
end

---Options the file window has while it scrolls with the blame: lines that
---wrap or fold would not stay beside their blame.
local FILE_OPTS = { scrollbind = true, wrap = false, foldenable = false }

---The 'winbar' of `win` itself, empty when it takes the global one.
---@param win integer
---@return string
local function get_winbar(win)
  return vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
end

---Set the 'winbar' of `win` itself. A winbar that comes or goes changes the
---height of the window, which Neovim follows by scrolling it: the lines it
---shows are kept instead.
---@param win integer
---@param value string
local function set_winbar(win, value)
  local resized = (get_winbar(win) == "") ~= (value == "")
  local view = resized and vim.api.nvim_win_call(win, vim.fn.winsaveview)
  vim.api.nvim_set_option_value("winbar", value, { win = win, scope = "local" })
  if view then
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview(view)
    end)
  end
end

---@param text string
---@return string
local function escape(text)
  return (text:gsub("%%", "%%%%"))
end

---Show above the blame which commit and file it blames, and above the file
---the subject of the commit of the cursor line, which the lines of the blame
---leave out to stay narrow. Both windows have a winbar while they scroll
---together, so that their lines stay beside each other.
---@param s kiln.BlameSession
local function show_bars(s)
  if s.done or not valid_win(s.blame_win) then
    return
  end
  local v = view_of(s, vim.api.nvim_win_get_buf(s.blame_win))
  if not v then
    return
  end
  set_winbar(s.blame_win, "%<" .. escape(v.label .. " " .. v.path))
  if not s.bound or not valid_win(s.file_win) then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(s.blame_win)[1]
  local n = v.nodes[lnum]
  local bar = " "
  local c = n and n.commit --[[@as kiln.Commit?]]
  if c then
    bar = ("%%<%%#%s#%s%%* %s"):format(ui.hash_group(c.hash), c.short, escape(c.subject))
  elseif n then
    bar = "Not committed yet"
  end
  set_winbar(s.file_win, bar)
end

---Put the blame window at the lines the file window shows, its cursor on the
---cursor line of the file.
---@param s kiln.BlameSession
local function align(s)
  if not s.bound then
    return
  end
  local fv = vim.api.nvim_win_call(s.file_win, vim.fn.winsaveview)
  local buf = vim.api.nvim_win_get_buf(s.blame_win)
  local last = vim.api.nvim_buf_line_count(buf)
  vim.wo[s.blame_win].scrollbind = false
  vim.wo[s.file_win].scrollbind = false
  vim.api.nvim_win_call(s.blame_win, function()
    vim.fn.winrestview({
      lnum = math.min(fv.lnum, last),
      topline = math.min(fv.topline, last),
      col = 0,
    })
  end)
  vim.wo[s.blame_win].scrollbind = true
  vim.wo[s.file_win].scrollbind = true
end

---Bind the two windows when the blame window shows a blame of the session
---and the file window its file; unbind them otherwise.
---@param s kiln.BlameSession
local function update(s)
  if s.done or not valid_win(s.blame_win) or not valid_win(s.file_win) then
    return
  end
  local bbuf = vim.api.nvim_win_get_buf(s.blame_win)
  local v = view_of(s, bbuf)
  -- Another blame came into the blame window, as CTRL-O brings one back:
  -- its file comes with it.
  if v and bbuf ~= s.shown and v.file_buf and vim.api.nvim_buf_is_valid(v.file_buf) then
    if vim.api.nvim_win_get_buf(s.file_win) ~= v.file_buf then
      vim.api.nvim_win_set_buf(s.file_win, v.file_buf)
    end
  end
  s.shown = v and bbuf or s.shown
  local bind = v ~= nil and vim.api.nvim_win_get_buf(s.file_win) == v.file_buf
  if bind == s.bound then
    if bind then
      align(s)
    end
    show_bars(s)
    return
  end
  s.bound = bind
  if bind then
    for opt, value in pairs(FILE_OPTS) do
      vim.wo[s.file_win][opt] = value
    end
    align(s)
  else
    vim.wo[s.blame_win].scrollbind = false
    for opt, value in pairs(s.saved) do
      vim.wo[s.file_win][opt] = value
    end
    set_winbar(s.file_win, s.saved_winbar)
  end
  show_bars(s)
end

---Close the blame: its window, its buffers, and on the right the file as it
---was before when the right shows a file the blame brought.
---@param s kiln.BlameSession
local function finish(s)
  if s.done then
    return
  end
  s.done = true
  sessions[s] = nil
  vim.api.nvim_del_augroup_by_id(s.group)
  local files = {} ---@type table<integer, boolean>
  for _, v in ipairs(s.views) do
    files[v.file_buf] = true
  end
  if valid_win(s.file_win) then
    local cur = vim.api.nvim_win_get_buf(s.file_win)
    if files[cur] and vim.api.nvim_buf_is_valid(s.origin_buf) and not s.own_win then
      vim.api.nvim_win_set_buf(s.file_win, s.origin_buf)
      if s.origin_view then
        vim.api.nvim_win_call(s.file_win, function()
          vim.fn.winrestview(s.origin_view)
        end)
      end
    end
    -- After the buffer: a buffer shown in the window before brings back the
    -- window options it had then.
    for opt, value in pairs(s.saved) do
      vim.wo[s.file_win][opt] = value
    end
    set_winbar(s.file_win, s.saved_winbar)
  end
  if valid_win(s.blame_win) and view_of(s, vim.api.nvim_win_get_buf(s.blame_win)) then
    if #vim.api.nvim_list_wins() > 1 then
      vim.api.nvim_win_close(s.blame_win, true)
    end
  end
  -- What was opened for the blame closes with it: the file window, or the
  -- tab page, which gives back the one it was opened from.
  if
    s.own_tab
    and vim.api.nvim_tabpage_is_valid(s.own_tab)
    and #vim.api.nvim_list_tabpages() > 1
  then
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(s.own_tab)) do
      if #vim.api.nvim_list_wins() > 1 then
        vim.api.nvim_win_close(win, true)
      end
    end
  elseif s.own_win and valid_win(s.file_win) and #vim.api.nvim_list_wins() > 1 then
    vim.api.nvim_win_close(s.file_win, false)
  end
  if
    s.origin_tab
    and vim.api.nvim_tabpage_is_valid(s.origin_tab)
    and not (s.own_tab and vim.api.nvim_tabpage_is_valid(s.own_tab))
  then
    vim.api.nvim_set_current_tabpage(s.origin_tab)
  end
  for _, v in ipairs(s.views) do
    if vim.api.nvim_buf_is_valid(v.buf) then
      vim.api.nvim_buf_delete(v.buf, { force = true })
    end
  end
end

---@param s kiln.BlameSession
local function watch(s)
  local function sync_cursor(from, to)
    if not s.bound or not valid_win(to) then
      return
    end
    -- Until its lines are drawn, the blame has one line, and the file would
    -- follow its cursor to the top; drawing puts the blame at the file.
    local v = view_of(s, vim.api.nvim_win_get_buf(s.blame_win))
    if not (v and v.loaded) then
      return
    end
    local lnum = vim.api.nvim_win_get_cursor(from)[1]
    local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(to))
    local col = vim.api.nvim_win_get_cursor(to)[2]
    pcall(vim.api.nvim_win_set_cursor, to, { math.min(lnum, last), col })
  end
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = s.group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if win == s.blame_win then
        sync_cursor(s.blame_win, s.file_win)
      elseif win == s.file_win then
        sync_cursor(s.file_win, s.blame_win)
      else
        return
      end
      show_bars(s)
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = s.group,
    callback = function()
      vim.schedule(function()
        update(s)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = s.group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win == s.blame_win or win == s.file_win then
        vim.schedule(function()
          finish(s)
        end)
      end
    end,
  })
  -- A file written from Neovim is blamed again; other changes of the
  -- repository refresh it as they refresh the other views. Edits are not
  -- followed as they are made, which would blame on a timer while the user
  -- types: R blames the buffer as it is.
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = s.group,
    callback = function(ev)
      for _, v in ipairs(s.views) do
        if not v.rev and v.file_buf == ev.buf then
          v:changed()
        end
      end
    end,
  })
end

---@param s kiln.BlameSession
---@param file_buf integer
---@param path string
---@param rev? string full hash
---@param label string
---@param flags string[]
---@return kiln.BlameView
local function new_view(s, file_buf, path, rev, label, flags)
  local self = View.new(Blame, "blame", s.repo, nil, blame_name(label, path)) --[[@as kiln.BlameView]]
  self.session = s
  self.path = path
  self.rev = rev
  self.label = label
  self.flags = flags
  self.file_buf = file_buf
  self.entries = {}
  self.commits = {}
  self.loaded = false
  -- Registered with the views of the repository, so that changes of the
  -- repository refresh it.
  self.key = "blame:" .. self.buf
  s.repo.views[self.key] = self
  table.insert(s.views, self)
  return self
end

---Set the options of the blame window.
---@param win integer
local function blame_window(win)
  local wo = vim.wo[win]
  wo.winfixwidth = true
  wo.wrap = false
  wo.number = false
  wo.relativenumber = false
  wo.foldenable = false
  wo.foldcolumn = "0"
  wo.signcolumn = "no"
  wo.list = false
  wo.spell = false
  wo.cursorline = true
end

---@class kiln.BlameTarget
---@field path string path in the repository
---@field rev? string what to blame the file at; the worktree (with the buffer) when nil
---@field flags? string[]

---How the file window of a blame came to be, when it was opened for it.
---@class kiln.BlameOpened
---@field origin_buf? integer the buffer the window showed before, which comes back
---@field origin_view? vim.fn.winsaveview.ret where it was in that buffer
---@field own_win? boolean the window was opened for the blame
---@field own_tab? integer the tab page was opened for the blame
---@field origin_tab? integer the tab page it was opened from

---Open the blame of the file of the current window, which takes the right
---side, with the blame to its left. Inside kiln.async.run.
---@param repo kiln.Repo
---@param target kiln.BlameTarget
---@param opened? kiln.BlameOpened
local function open(repo, target, opened)
  opened = opened or {}
  local file_win = vim.api.nvim_get_current_win()
  -- The file already has its blame beside it.
  for s in pairs(sessions) do
    if s.file_win == file_win and valid_win(s.blame_win) then
      vim.api.nvim_set_current_win(s.blame_win)
      return
    end
  end
  local origin_buf = vim.api.nvim_get_current_buf()
  local origin_view = vim.fn.winsaveview()
  local file_buf, rev, label = origin_buf, nil, "worktree"
  if target.rev then
    local hash, short = show.resolve(repo, target.rev)
    if not hash or not short then
      ui.notify("unknown revision " .. target.rev, vim.log.levels.ERROR)
      return
    end
    rev, label = hash, short
    -- The side of a diff names its revision as it was given, such as HEAD, so
    -- the two are compared as commits.
    local shown = vim.b[origin_buf].kiln_rev
    local same = false
    if shown and vim.b[origin_buf].kiln_path == target.path then
      local resolved = repo:git(
        { "rev-parse", "--verify", "-q", shown .. "^{commit}" },
        { read = true }
      )
      same = resolved.code == 0 and vim.trim(resolved.stdout) == rev
    end
    if not same then
      local buf, err = show.buffer(repo, rev, label, target.path)
      if not buf then
        ui.notify(err or ("%s has no %s"):format(label, target.path), vim.log.levels.ERROR)
        return
      end
      file_buf = buf
    end
  end
  if not valid_win(file_win) then
    return
  end
  -- The buffer that comes back when the blame closes, and where it was.
  local back_buf, back_view = origin_buf, origin_view ---@type integer, vim.fn.winsaveview.ret?
  local opened_buf = opened.origin_buf
  if opened_buf then
    back_buf, back_view = opened_buf, opened.origin_view
  end
  local saved = {}
  for opt in pairs(FILE_OPTS) do
    saved[opt] = vim.wo[file_win][opt]
  end
  ---@type kiln.BlameSession
  local s = {
    repo = repo,
    file_win = file_win,
    blame_win = -1,
    origin_buf = back_buf,
    origin_view = back_view,
    own_win = opened.own_win,
    own_tab = opened.own_tab,
    origin_tab = opened.origin_tab,
    saved = saved,
    saved_winbar = get_winbar(file_win),
    views = {},
    bound = false,
    group = vim.api.nvim_create_augroup("kiln.blame." .. v_count(), { clear = true }),
  }
  sessions[s] = true
  local v = new_view(s, file_buf, target.path, rev, label, target.flags or {})
  vim.api.nvim_set_current_win(file_win)
  if file_buf ~= origin_buf then
    vim.api.nvim_win_set_buf(file_win, file_buf)
    vim.api.nvim_win_set_cursor(
      file_win,
      { math.min(origin_view.lnum, vim.api.nvim_buf_line_count(file_buf)), 0 }
    )
  end
  vim.cmd("leftabove vsplit")
  s.blame_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(s.blame_win, v.buf)
  -- The split took the jumps of the file window: CTRL-O in the blame window
  -- goes back to the blames before only.
  vim.cmd("clearjumps")
  vim.api.nvim_win_set_width(s.blame_win, START_WIDTH)
  blame_window(s.blame_win)
  s.shown = v.buf
  watch(s)
  update(s)
  require("kiln.watch").ensure(repo)
  v:refresh()
end

---Blame `file` in the blame window of `s`, in a blame buffer of its own,
---with the file on the right at line `lnum`, `offset` lines below the top
---of the window.
---@param s kiln.BlameSession
---@param file { buf: integer, path: string, rev?: string, label: string }
---@param flags string[]
---@param lnum integer
---@param offset? integer
local function step(s, file, flags, lnum, offset)
  if s.done or not valid_win(s.blame_win) or not valid_win(s.file_win) then
    return
  end
  local v = new_view(s, file.buf, file.path, file.rev, file.label, flags)
  vim.api.nvim_win_set_buf(s.file_win, file.buf)
  lnum = math.max(1, math.min(lnum, vim.api.nvim_buf_line_count(file.buf)))
  vim.api.nvim_win_call(s.file_win, function()
    if offset then
      vim.fn.winrestview({ lnum = lnum, topline = math.max(1, lnum - offset), col = 0 })
    else
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      vim.cmd("normal! zz")
    end
  end)
  vim.api.nvim_set_current_win(s.blame_win)
  -- From the blame window itself, so that CTRL-O there comes back.
  vim.api.nvim_win_set_buf(s.blame_win, v.buf)
  blame_window(s.blame_win)
  s.shown = v.buf
  update(s)
  v:refresh()
end

---Open the blame of `target` beside the current window.
---@param repo kiln.Repo
---@param target kiln.BlameTarget
function M.open(repo, target)
  async.run(function()
    open(repo, target)
  end)
end

---The blame whose file window is `win`, whatever the window shows now.
---@param win integer
---@return kiln.BlameSession?
local function session_of_file_win(win)
  for s in pairs(sessions) do
    if s.file_win == win and not s.done and valid_win(s.blame_win) then
      return s
    end
  end
end

---Open the file of `target` at line `lnum` with its blame beside it, from a
---view: in a window of `kind`, as a view opens another view. In the window
---on the right of a blame, such as a diff view the blame opened, it is
---blamed in that blame instead, as `-` blames again.
---@param repo kiln.Repo
---@param target kiln.BlameTarget
---@param lnum? integer|fun(): integer? a function runs inside kiln.async.run
---@param kind kiln.Kind
function M.open_file(repo, target, lnum, kind)
  async.run(function()
    local buf, label = nil, "worktree" ---@type integer?, string
    if target.rev then
      local rev, short = show.resolve(repo, target.rev)
      if not rev or not short then
        ui.notify("unknown revision " .. target.rev, vim.log.levels.ERROR)
        return
      end
      label = short
      local err
      buf, err = show.buffer(repo, rev, label, target.path)
      if not buf then
        ui.notify(err or ("%s has no %s"):format(label, target.path), vim.log.levels.ERROR)
        return
      end
      target = vim.tbl_extend("force", target, { rev = rev })
    else
      buf = vim.fn.bufadd(vim.fs.joinpath(repo.root, target.path))
      vim.bo[buf].buflisted = true
      vim.fn.bufload(buf)
    end
    if type(lnum) == "function" then
      lnum = lnum()
    end
    lnum = lnum or 1 --[[@as integer]]
    local s = session_of_file_win(vim.api.nvim_get_current_win())
    if s then
      local shown = view_of(s, vim.api.nvim_win_get_buf(s.blame_win))
      local flags = target.flags or shown and shown.flags or {}
      step(s, { buf = buf, path = target.path, rev = target.rev, label = label }, flags, lnum)
      return
    end
    -- A blame needs a window beside the file, which a float cannot split.
    if kind == "float" then
      kind = "tab"
    end
    local opened = { origin_view = vim.fn.winsaveview() } ---@type kiln.BlameOpened
    local tab = vim.api.nvim_get_current_tabpage()
    local win, replaced = ui.open_buf(buf, kind)
    if kind == "tab" then
      opened.own_tab = vim.api.nvim_get_current_tabpage()
      opened.origin_tab = tab
    elseif replaced then
      opened.origin_buf = replaced
      if kind ~= "replace" then
        -- Another window than the view's: where it was is not known.
        opened.origin_view = nil
      end
    else
      opened.own_win = true
    end
    local last = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(lnum, last)), 0 })
    vim.cmd("normal! zz")
    open(repo, target, opened)
  end)
end

---Blame the file again, unless it is blamed at a commit and already was:
---that blame never changes.
function Blame:refresh()
  self.generation = self.generation + 1
  local gen = self.generation
  if self.rev and self.loaded then
    self:draw()
    return
  end
  local contents
  if not self.rev then
    if not vim.api.nvim_buf_is_loaded(self.file_buf) then
      return
    end
    -- What the buffer holds, so that lines not written yet are blamed as
    -- not committed instead of shifting the others.
    contents = buffer_text(self.file_buf)
  end
  async.run(function()
    local args = { "blame", "--porcelain" }
    vim.list_extend(args, self.flags)
    if contents then
      vim.list_extend(args, { "--contents", "-" })
    end
    if self.rev then
      table.insert(args, self.rev)
    end
    vim.list_extend(args, { "--", self.path })
    local res = self.repo:git(args, { read = true, stdin = contents })
    local entries = res.code == 0 and parse.blame(res.stdout) or {}
    local missing, seen = {}, {}
    for _, e in ipairs(entries) do
      if not uncommitted(e.hash) and not self.commits[e.hash] and not seen[e.hash] then
        seen[e.hash] = true
        table.insert(missing, e.hash)
      end
    end
    local found = {}
    if #missing > 0 then
      local log = self.repo:git({
        "log",
        "--no-walk=unsorted",
        "--stdin",
        "--no-show-signature",
        "--format=" .. parse.LOG_FORMAT,
        "--decorate=full",
        "--date=format:%Y-%m-%d %H:%M",
      }, { read = true, stdin = table.concat(missing, "\n") .. "\n" })
      if log.code == 0 then
        for _, c in ipairs(parse.log(log.stdout)) do
          found[c.hash] = c
        end
      end
    end
    if gen ~= self.generation or not self:valid() then
      return
    end
    -- A file git cannot blame, such as one it does not track, opens no blame.
    local s = self.session
    if res.code ~= 0 and not self.loaded and #s.views == 1 then
      ui.notify(git.summary(res), vim.log.levels.ERROR)
      finish(s)
      return
    end
    for hash, c in pairs(found) do
      self.commits[hash] = c
    end
    self.error = res.code ~= 0 and git.summary(res) or nil
    self.entries = entries
    self.loaded = true
    self:draw()
  end)
end

---@return kiln.Line[]
function Blame:build_lines()
  local lines = {} ---@type kiln.Line[]
  if self.error then
    table.insert(lines, { chunks = { { self.error, "KilnOutputError" } } })
    return lines
  end
  if not self.loaded then
    table.insert(lines, { chunks = { { "Loading", "KilnInfo" } } })
    return lines
  end
  -- Every line says which commit, when and who, even when the line above
  -- says the same: a line read alone, or found by a search, tells it all.
  -- The date has the same width on every line, as in fugitive, so that the
  -- authors start in one column.
  -- Each commit has a color of its own, as in fugitive, so that where one
  -- ends shows.
  local width = 0
  local prev ---@type string?
  for _, e in ipairs(self.entries) do
    local c = self.commits[e.hash]
    local chunks
    if uncommitted(e.hash) then
      chunks = { { "Not committed yet", "KilnInfo" } }
    elseif c then
      chunks = {
        { c.short, ui.hash_group(c.hash) },
        { " " },
        { c.author_date:sub(1, 10), "KilnInfo" },
        { " " },
        { c.author_name },
      }
    else
      chunks = { { e.hash:sub(1, 7), ui.hash_group(e.hash) } }
    end
    local text = table.concat(vim.tbl_map(function(ch)
      return ch[1]
    end, chunks))
    width = math.max(width, vim.fn.strdisplaywidth(text))
    table.insert(lines, {
      chunks = chunks,
      node = {
        kind = "blame",
        id = "l:" .. #lines + 1,
        commit = c,
        path = e.path or self.path,
        orig = e.orig,
        previous = e.previous,
        boundary = e.boundary,
        run_start = e.hash ~= prev or nil,
      },
    })
    prev = e.hash
  end
  self.width = width
  return lines
end

---Draw the lines and fit the window to them, beside the lines of the file.
function Blame:draw()
  self:render(self:build_lines())
  local s = self.session
  if valid_win(s.blame_win) and vim.api.nvim_win_get_buf(s.blame_win) == self.buf then
    local width = self.error and START_WIDTH or (self.width or START_WIDTH) + 1
    width = math.min(width, math.floor(vim.o.columns / 2))
    vim.api.nvim_win_set_width(s.blame_win, math.max(width, 10))
    align(s)
    show_bars(s)
  end
end

---@param l1 integer
---@param l2 integer
---@return table[]
function Blame:items(l1, l2)
  local items = {}
  for lnum = l1, l2 do
    local n = self.nodes[lnum]
    if n then
      table.insert(items, n)
    end
  end
  return items
end

---The window on the right, while it is there.
---@return integer?
function Blame:file_win()
  local s = self.session
  return not s.done and valid_win(s.file_win) and s.file_win or nil
end

---Open the diff view of the commit of the line under the cursor on the
---right, at the line in its diff; for a line not committed yet, the status
---view, at the line in the diff there.
---@param ctx kiln.Ctx
function Blame:open(ctx)
  local n = self.nodes[ctx.range[1]]
  if not n then
    return
  end
  local c = n.commit
  if not c then
    if vim.bo[self.file_buf].modified then
      ui.notify(("write %s first: the status shows the file as written"):format(self.path))
      return
    end
    local win = vim.api.nvim_get_current_win()
    async.run(function()
      local section, lnum = self:change_at(n.orig)
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      vim.api.nvim_set_current_win(win)
      require("kiln").open({
        view = "status",
        root = self.repo.root,
        focus = { path = self.path, section = section, lnum = section and lnum },
      })
    end)
    return
  end
  require("kiln").open({
    view = "diff",
    root = self.repo.root,
    range = c.short .. "^.." .. c.short,
    focus = { path = n.path, lnum = n.orig },
  })
end

---Where line `lnum` of the file after a change was before it: the line
---itself when the change left it, else where the lines the change replaced
---started. Inside kiln.async.run.
---@param repo kiln.Repo
---@param args string[] what to diff: revisions and paths
---@param lnum integer
---@return integer
local function before_change(repo, args, lnum)
  local diff = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
  vim.list_extend(diff, { "-U0", "--find-renames" })
  vim.list_extend(diff, args)
  local res = repo:git(diff, { read = true, diff = true })
  local file = res.code == 0 and parse.diff(res.stdout)[1]
  if not file then
    return lnum
  end
  local back = vim.tbl_map(function(h)
    return vim.tbl_extend("force", h, {
      old_start = h.new_start,
      old_count = h.new_count,
      new_start = h.old_start,
      new_count = h.old_count,
    })
  end, file.hunks)
  return parse.map_lnum(back, lnum)
end
M.before_change = before_change

---Where the change of a line not committed yet is: staged, or else in the
---worktree, which includes what is not written yet. Nil when it is in
---neither, as in a file with conflicts. Inside kiln.async.run.
---@param lnum integer line of the file as the buffer holds it
---@return "unstaged"|"staged"|nil section, integer lnum its line there
function Blame:change_at(lnum)
  if vim.bo[self.file_buf].modified then
    return "unstaged", lnum
  end
  ---Whether `git diff {args}` adds line `l`.
  local function adds(args, l)
    local diff = vim.list_extend({ "diff" }, git.DIFF_FLAGS)
    vim.list_extend(vim.list_extend(diff, { "-U0" }), args)
    vim.list_extend(diff, { "--", self.path })
    local res = self.repo:git(diff, { read = true, diff = true })
    local file = res.code == 0 and parse.diff(res.stdout)[1]
    for _, h in ipairs(file and file.hunks or {}) do
      if l >= h.new_start and l < h.new_start + h.new_count then
        return true
      end
    end
    return false
  end
  if adds({}, lnum) then
    return "unstaged", lnum
  end
  local staged = before_change(self.repo, { "--", self.path }, lnum)
  if adds({ "--cached" }, staged) then
    return "staged", staged
  end
  return nil, lnum
end

---Show the sides of the change of a line not committed yet, as `dv` does on
---it in the status view.
---@param n kiln.Node
function Blame:diff_split(n)
  local diffsplit = require("kiln.diffsplit")
  async.run(function()
    local section, lnum = self:change_at(n.orig)
    local index = { rev = "", label = "index", path = self.path }
    if section == "unstaged" then
      diffsplit.open(self.repo, index, { worktree = true, path = self.path }, lnum)
    elseif section == "staged" then
      -- Renamed in the index, the file has its old name in HEAD.
      local path = n.previous and n.previous.path or self.path
      diffsplit.open(self.repo, { rev = "HEAD", path = path }, index, lnum)
    else
      diffsplit.open_file(self.repo, self.path)
    end
  end)
end

---Blame the file again as it was before the change of the line under the
---cursor, in a buffer of its own in the same window, with that file on the
---right. A line not committed yet is blamed at HEAD.
---@param ctx kiln.Ctx
function Blame:reblame(ctx)
  local n = self.nodes[ctx.range[1]]
  local s = self.session
  local blame_win = self:win()
  local file_win = self:file_win()
  if not n or not blame_win or not file_win then
    return
  end
  local c = n.commit
  local offset = ctx.range[1]
    - vim.api.nvim_win_call(blame_win, function()
      return vim.fn.line("w0")
    end)
  local repo = self.repo
  async.run(function()
    if c and not n.previous then
      -- git stops at a root commit, but also at the oldest commit of a
      -- shallow clone or at the limit of --since, which have parents: their
      -- commit objects still name them.
      local stopped = n.boundary
        and repo:git({ "cat-file", "commit", c.hash }, { read = true }).stdout:find("\nparent ")
      if stopped then
        ui.notify(
          ("git blamed no further back than %s, as in a shallow clone or with --since"):format(
            c.short
          )
        )
      else
        ui.notify(("%s added %s; there is nothing before it"):format(c.short, n.path))
      end
      return
    end
    local rev, path, lnum
    if c then
      rev, path = n.previous.hash, n.previous.path
      lnum = before_change(repo, { rev, c.hash, "--", path, n.path }, n.orig)
    else
      local head = repo:git({ "rev-parse", "--verify", "-q", "HEAD" }, { read = true })
      if head.code ~= 0 then
        ui.notify("no commit at HEAD")
        return
      end
      rev, path = vim.trim(head.stdout), self.path
      lnum = before_change(repo, { "HEAD", "--", path }, n.orig)
    end
    local short = vim.trim(repo:git({ "rev-parse", "--short", rev }, { read = true }).stdout)
    local file_buf, err = show.buffer(repo, rev, short, path)
    if not file_buf then
      ui.notify(err or "", vim.log.levels.ERROR)
      return
    end
    step(s, { buf = file_buf, path = path, rev = rev, label = short }, self.flags, lnum, offset)
  end)
end

function Blame:close()
  finish(self.session)
end

return M
