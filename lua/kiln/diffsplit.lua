-- Versions of a file side by side in Neovim's diff mode, in a new tab: two,
-- or the three of a conflict. A side in the worktree is the file itself, so
-- it can be edited and saved. The index side can be edited too, and writing
-- it stages its lines; the other sides are read-only buffers of what git has.
local async = require("kiln.async")
local ui = require("kiln.ui")

local M = {}

---@class kiln.DiffSide
---@field path string path in the repository
---@field rev? string revision to read the file from ("" is the index)
---@field stage? integer stage of the index to read the file from, in a conflict
---@field label? string names the revision in the buffer name
---@field worktree? boolean the file in the worktree

---Write the lines of `buf` to the index as the content of `path`, keeping its
---mode. Refused when the index entry is no longer the blob the buffer was
---loaded from (`b:kiln_index_blob`): writing would undo what was staged since.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param buf integer
---@param path string
local function write_index(repo, buf, path)
  local ls = repo:git({ "ls-files", "--stage", "-z", "--", path }, { read = true })
  local mode, blob, stage = ls.stdout:match("^(%d+) (%x+) (%d)\t")
  if not mode then
    ui.notify(path .. " is no longer in the index; nothing written", vim.log.levels.WARN)
    return
  end
  if stage ~= "0" or blob ~= vim.b[buf].kiln_index_blob then
    ui.notify(
      ("the index entry of %s changed since it was loaded; nothing written"):format(path),
      vim.log.levels.WARN
    )
    return
  end
  local nl = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local text = table.concat(lines, nl)
  -- A buffer of one empty line is an empty file, as Vim writes it.
  if (vim.bo[buf].eol or vim.bo[buf].fixeol) and not (#lines == 1 and lines[1] == "") then
    text = text .. nl
  end
  -- The buffer holds the file as the index does, after the filters: running
  -- them again, as git add would on the worktree file, can change it. With
  -- core.autocrlf, it would turn every CRLF the index holds into LF.
  local hash = repo:git({ "hash-object", "-w", "--stdin", "--no-filters" }, { stdin = text })
  if hash.code ~= 0 then
    ui.notify(
      "could not write " .. path .. " to the index: " .. vim.trim(hash.stderr),
      vim.log.levels.ERROR
    )
    return
  end
  local info = ("%s,%s,%s"):format(mode, vim.trim(hash.stdout), path)
  local res = repo:git({ "update-index", "--cacheinfo", info })
  if res.code ~= 0 then
    ui.notify(
      "could not write " .. path .. " to the index: " .. vim.trim(res.stderr),
      vim.log.levels.ERROR
    )
    return
  end
  if vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modified = false
    vim.b[buf].kiln_index_blob = vim.trim(hash.stdout)
  end
  ui.notify("wrote " .. path .. " to the index")
  repo:refresh_views()
end

---The buffer of a side that git holds, named after the side, filled with
---`lines`. A buffer already open for the side is filled again, so that it
---shows what git has now, unless it holds edits not written yet. The index
---side of a file in the index can be edited: writing it stages its lines.
---@param repo kiln.Repo
---@param side kiln.DiffSide
---@param lines string[]
---@param editable? boolean
---@param fileformat? "unix"|"dos" the line endings to write back
---@return integer
local function scratch(repo, side, lines, editable, fileformat)
  -- A side git holds has a revision; only the worktree side has none.
  local name = ui.show_name(repo.root, side.label or side.rev --[[@as string]], side.path)
  local buf = ui.buf_named(name)
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
    require("kiln.repo").mark(buf, repo.root)
    vim.b[buf].kiln_path = side.path
    -- Wiped once no window shows it, after the window is closed: a buffer
    -- wiped while its window closes makes Neovim update the diff in the
    -- middle of resizing the windows left, and a DiffUpdated autocommand
    -- that looks at the windows then crashes Neovim
    -- (https://github.com/neovim/neovim/issues/43015). Once kiln requires a
    -- Neovim with the fix, go back to bufhidden=wipe and drop the autocommand.
    -- Edits not written yet keep the buffer, hidden, until they are written
    -- or discarded.
    vim.bo[buf].bufhidden = "hide"
    vim.api.nvim_create_autocmd("BufWinLeave", {
      buffer = buf,
      callback = function()
        vim.schedule(function()
          if
            vim.api.nvim_buf_is_valid(buf)
            and not vim.bo[buf].modified
            -- Opened as a file since (kiln.show).
            and not vim.b[buf].kiln_keep
            and #vim.fn.win_findbuf(buf) == 0
          then
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end)
      end,
    })
    local ft = vim.filetype.match({ filename = side.path, buf = buf })
    if ft then
      vim.bo[buf].filetype = ft
    end
    -- :Kiln blame there blames the file at that revision, and the index
    -- as the buffer holds it.
    if side.rev and side.rev ~= "" then
      vim.b[buf].kiln_rev = side.rev
    end
    vim.b[buf].kiln_stage = side.stage
  elseif vim.bo[buf].modified then
    return buf
  end
  -- Not readonly while it is filled again, which would warn W10.
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].fileformat = fileformat or "unix"
  vim.bo[buf].modified = false
  if editable then
    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].readonly = false
    vim.api.nvim_clear_autocmds({ event = "BufWriteCmd", buffer = buf })
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = buf,
      callback = function()
        -- After the operations already queued, such as a stage, so that the
        -- check of the index entry and the write see the same index.
        repo:enqueue(function()
          write_index(repo, buf, side.path)
        end)
      end,
    })
  else
    vim.api.nvim_clear_autocmds({ event = "BufWriteCmd", buffer = buf })
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].modifiable = false
    vim.bo[buf].readonly = true
  end
  return buf
end

---Whether the lines of a file, split at LF, all end with CRLF, as Neovim
---decides for `fileformat` "dos". A last line without a final newline has no
---line ending to tell. Mixed line endings stay "unix", their CRs in the lines.
---@param lines string[]
---@param eol boolean the last line ends with a newline
---@return boolean
function M.dos(lines, eol)
  local last = eol and #lines or #lines - 1
  if last < 1 then
    return false
  end
  for i = 1, last do
    if lines[i]:sub(-1) ~= "\r" then
      return false
    end
  end
  return true
end

---The buffer of a side. A file missing on that side (added, deleted, or a
---root commit's parent) is an empty buffer. Inside kiln.async.run.
---@param repo kiln.Repo
---@param side kiln.DiffSide
---@return integer
local function load(repo, side)
  if side.worktree then
    local path = vim.fs.joinpath(repo.root, side.path)
    if vim.uv.fs_stat(path) then
      local buf = vim.fn.bufadd(path)
      vim.fn.bufload(buf)
      vim.bo[buf].buflisted = true
      return buf
    end
    return scratch(repo, { path = side.path, label = "worktree" }, {})
  end
  -- The blob is resolved first, so that the buffer holds exactly the blob
  -- recorded for the index side.
  -- The index as :0:, so that a path such as 1:x is not read as a stage.
  local rev = side.stage and ":" .. side.stage or side.rev == "" and ":0" or side.rev
  local rp = repo:git({ "rev-parse", "--verify", "-q", rev .. ":" .. side.path }, { read = true })
  local blob = rp.code == 0 and vim.trim(rp.stdout) or nil
  -- As bytes: in text mode the CR of CRLF line endings would be lost, and
  -- writing the index side would change every line.
  local res = blob and repo:git({ "cat-file", "blob", blob }, { read = true, binary = true })
  if not res or res.code ~= 0 then
    return scratch(repo, side, {})
  end
  local text, eol = res.stdout:gsub("\n$", "")
  local lines = vim.split(text, "\n", { plain = true })
  local dos = M.dos(lines, eol > 0)
  if dos then
    lines = vim.tbl_map(function(l)
      return (l:gsub("\r$", ""))
    end, lines)
  end
  local index = side.rev == ""
  -- Written back to the index, the file keeps its line endings.
  local buf = scratch(repo, side, lines, index, dos and "dos" or "unix")
  if not vim.bo[buf].modified then
    -- Written back to the index, a file without a final newline stays so.
    -- An empty file has no last line to end: lines added to it, as to a
    -- file added with git add -N, end with one.
    vim.bo[buf].eol = eol > 0 or text == ""
    vim.bo[buf].fixeol = eol > 0 or text == ""
    vim.bo[buf].modified = false
    -- Edits not written yet keep the blob they were made on.
    vim.b[buf].kiln_index_blob = index and blob or nil
  end
  return buf
end

local tabs = 0

---Go back to the tab page `from` once the tab page `tab` closes, not to the
---one next to it, as closing a view does. Closed from another tab page, it
---changes nothing.
---@param tab integer
---@param from integer
local function go_back(tab, from)
  tabs = tabs + 1
  local group = vim.api.nvim_create_augroup("kiln.diffsplit." .. tabs, { clear = true })
  -- Closing the current tab page leaves it before TabClosed, and enters the
  -- next one after.
  local leaving = false
  vim.api.nvim_create_autocmd({ "TabLeave", "TabEnter" }, {
    group = group,
    callback = function(ev)
      leaving = ev.event == "TabLeave" and vim.api.nvim_get_current_tabpage() == tab
    end,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      if vim.api.nvim_tabpage_is_valid(tab) then
        return
      end
      vim.api.nvim_del_augroup_by_id(group)
      if leaving and vim.api.nvim_tabpage_is_valid(from) then
        vim.api.nvim_set_current_tabpage(from)
      end
    end,
  })
end

---Open `sides` side by side in a new tab, left to right, the cursor in the
---window of `sides[focus]`, at line `lnum` of it when given, in the middle of
---the window.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param sides kiln.DiffSide[]
---@param focus integer
---@param lnum? integer
---@return integer[]? bufs, integer[]? wins of the sides, in their order
local function show(repo, sides, focus, lnum)
  local bufs = {} ---@type integer[]
  for i, side in ipairs(sides) do
    bufs[i] = load(repo, side)
    for j = 1, i - 1 do
      if bufs[j] == bufs[i] then
        ui.notify("both sides are the same buffer", vim.log.levels.WARN)
        return
      end
    end
  end
  local from = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabnew")
  go_back(vim.api.nvim_get_current_tabpage(), from)
  local placeholder = vim.api.nvim_get_current_buf()
  local wins = {} ---@type integer[]
  for i, buf in ipairs(bufs) do
    if i > 1 then
      vim.cmd("rightbelow vsplit")
    end
    vim.api.nvim_win_set_buf(0, buf)
    vim.cmd("diffthis")
    wins[i] = vim.api.nvim_get_current_win()
  end
  vim.cmd("wincmd =")
  vim.api.nvim_set_current_win(wins[focus])
  if vim.api.nvim_buf_is_valid(placeholder) and not vim.list_contains(bufs, placeholder) then
    vim.api.nvim_buf_delete(placeholder, { force = true })
  end
  if lnum then
    local last = vim.api.nvim_buf_line_count(bufs[focus])
    vim.api.nvim_win_set_cursor(0, { math.min(math.max(lnum, 1), last), 0 })
    vim.cmd("normal! zz")
  end
  return bufs, wins
end

local conflicts = 0

-- How many conflicts show each buffer of the worktree, which keeps its keys
-- until the last of them ends.
local shown = {} ---@type table<integer, integer>

---The conflicts marked in the lines of `buf`.
---@param buf integer
---@return kiln.Conflict[]
local function conflicts_in(buf)
  return require("kiln.parse").conflicts(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
end

---Move the cursor to the start of the `count`th conflict after the cursor
---line (`dir` 1) or before it (-1), or as far as there are conflicts.
---@param dir 1|-1
---@param count integer
local function jump_conflict(dir, count)
  local lnum = vim.fn.line(".")
  local starts = vim.tbl_map(function(c)
    return c.lnum
  end, conflicts_in(0))
  if dir < 0 then
    starts = vim.fn.reverse(starts)
  end
  local found ---@type integer?
  for _, l in ipairs(starts) do
    if count > 0 and (l - lnum) * dir > 0 then
      found, count = l, count - 1
    end
  end
  if found then
    vim.api.nvim_win_set_cursor(0, { found, 0 })
  end
end

---Take the hunk under the cursor from the buffer `side`, or within the lines
---`range` (":diffget" range syntax) when given.
---@param side integer
---@param range? string
local function get(side, range)
  if not range then
    -- linematch in 'diffopt', a default of Neovim, splits a conflict into
    -- pieces line by line, and :diffget would take one: inside the
    -- markers, it takes the conflict whole.
    local lnum = vim.fn.line(".")
    for _, c in ipairs(conflicts_in(0)) do
      local last = c.lnum + #c.lines - 1
      if lnum >= c.lnum and lnum <= last then
        range = ("%d,%d"):format(c.lnum, last)
        break
      end
    end
  end
  vim.cmd(("%sdiffget %d"):format(range or "", side))
  vim.cmd("diffupdate")
end

local DESCS = {
  ours = "take the hunk from ours",
  theirs = "take the hunk from theirs",
  next_conflict = "next conflict",
  prev_conflict = "previous conflict",
}

---Map the keys of `conflict.mappings` in `worktree`, the file between the
---sides `ours` and `theirs`.
---@param worktree integer
---@param ours integer
---@param theirs integer
local function map_keys(worktree, ours, theirs)
  local sides = { ours = ours, theirs = theirs }
  for _, m in pairs(require("kiln.config").options.conflict.mappings) do
    local side = sides[m.action]
    local opts = { buffer = worktree, desc = "kiln: " .. (m.desc or DESCS[m.action]) }
    for _, mode in ipairs(m.modes) do
      vim.keymap.set(mode, m.lhs, function()
        local range ---@type string?
        if mode == "x" then
          local a, b = vim.fn.line("v"), vim.fn.line(".")
          vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
          range = ("%d,%d"):format(math.min(a, b), math.max(a, b))
        end
        if side then
          get(side, range)
        else
          jump_conflict(m.action == "next_conflict" and 1 or -1, vim.v.count1)
        end
      end, opts)
    end
  end
end

---Remove the keys `map_keys` mapped in `worktree`.
---@param worktree integer
local function unmap_keys(worktree)
  if not vim.api.nvim_buf_is_valid(worktree) then
    return
  end
  for _, m in pairs(require("kiln.config").options.conflict.mappings) do
    for _, mode in ipairs(m.modes) do
      pcall(vim.keymap.del, mode, m.lhs, { buffer = worktree })
    end
  end
end

---Map the keys of the conflict in the buffer of the worktree, and remove them
---and the winbars once one of `wins` no longer shows its buffer of `bufs`: it
---is closed, with its tab page or alone, or shows another buffer.
---@param wins integer[]
---@param bufs integer[] ours, the worktree and theirs
local function watch_conflict(wins, bufs)
  local worktree = bufs[2]
  shown[worktree] = (shown[worktree] or 0) + 1
  map_keys(worktree, bufs[1], bufs[3])
  conflicts = conflicts + 1
  local group = vim.api.nvim_create_augroup("kiln.conflict." .. conflicts, { clear = true })
  local done = false
  local function check()
    if done then
      return
    end
    for i, win in ipairs(wins) do
      if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= bufs[i] then
        done = true
        vim.api.nvim_del_augroup_by_id(group)
        -- Off the windows left, which may show other buffers now.
        for _, w in ipairs(wins) do
          if vim.api.nvim_win_is_valid(w) then
            vim.api.nvim_set_option_value("winbar", "", { win = w, scope = "local" })
          end
        end
        shown[worktree] = shown[worktree] - 1
        if shown[worktree] == 0 then
          shown[worktree] = nil
          unmap_keys(worktree)
        end
        return
      end
    end
  end
  -- Scheduled: a window that is closing is still valid.
  vim.api.nvim_create_autocmd({ "WinClosed", "BufWinEnter" }, {
    group = group,
    callback = function()
      vim.schedule(check)
    end,
  })
end

---@param text string
---@return string
local function escape(text)
  return (text:gsub("%%", "%%%%"))
end

---What the sides of a conflict are, as 'winbar' text: ours is HEAD, with its
---branch; theirs is the commit the operation in progress applies, or for a
---revert the commit before the one it reverts. A side kiln cannot name, as
---in a conflict of git stash pop, has its label alone.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@return string ours, string theirs
local function side_bars(repo)
  local function read(args)
    local res = repo:git(args, { read = true })
    return res.code == 0 and vim.trim(res.stdout) or nil
  end
  local ops = require("kiln.ops")
  local op = ops.operation(repo.root, function(args)
    return repo:git(args, { read = true })
  end)
  local theirs ---@type string?
  local gitdir = op and read({ "rev-parse", "--absolute-git-dir" })
  if op == "merge" and gitdir then
    local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(gitdir, "MERGE_HEAD"), "", 1)
    theirs = ok and lines[1] or nil
  elseif gitdir then
    theirs = ops.progress(gitdir, op --[[@as string]]).commit
  end
  ---@param label string
  ---@param rev? string
  ---@param prefix? string said before the commit
  local function bar(label, rev, prefix)
    local out = rev and read({ "show", "-s", "--format=%H%x00%h%x00%s", rev, "--" })
    local hash, short, subject = (out or ""):match("^(%x+)%z(%x+)%z(.*)$")
    if not hash then
      return "%<" .. label
    end
    return ("%%<%s %s%%#%s#%s%%* %s"):format(
      label,
      prefix or "",
      ui.hash_group(hash),
      short,
      escape(subject)
    )
  end
  local branch = read({ "symbolic-ref", "--short", "-q", "HEAD" })
  local ours = bar("ours", "HEAD", branch and escape(branch) .. " " or nil)
  return ours, bar("theirs", theirs, op == "revert" and "before " or nil)
end

---Open the three sides of the conflicted file `path` in a new tab: ours, the
---file in the worktree, and theirs, the cursor in the worktree at line
---`lnum` when given, else at the first conflict. A side the conflict lacks, such as that of a side that
---deleted the file, is empty. Inside kiln.async.run.
---@param repo kiln.Repo
---@param path string
---@param lnum? integer
local function show_conflict(repo, path, lnum)
  -- Before the tab page opens, so that it opens with them.
  local ours, theirs = side_bars(repo)
  local bufs, wins = show(repo, {
    { stage = 2, label = "ours", path = path },
    { worktree = true, path = path },
    { stage = 3, label = "theirs", path = path },
  }, 2, lnum)
  if not bufs or not wins then
    return
  end
  -- Every window has a winbar, so that their lines stay beside each other.
  for i, bar in ipairs({ ours, "%<" .. escape(path), theirs }) do
    vim.api.nvim_set_option_value("winbar", bar, { win = wins[i], scope = "local" })
  end
  if not lnum then
    local first = conflicts_in(bufs[2])[1]
    if first then
      vim.api.nvim_win_set_cursor(wins[2], { first.lnum, 0 })
      vim.api.nvim_win_call(wins[2], function()
        vim.cmd("normal! zz")
      end)
    end
  end
  watch_conflict(wins, bufs)
end

---Open the three sides of the conflicted file `path`, as `show_conflict`.
---@param repo kiln.Repo
---@param path string
---@param lnum? integer
function M.open_conflict(repo, path, lnum)
  async.run(function()
    show_conflict(repo, path, lnum)
  end)
end

---Open `left` and `right` side by side in a new tab, the cursor on the right,
---at line `lnum` of it when given. A function for `lnum` is called first,
---inside kiln.async.run, to find the line.
---@param repo kiln.Repo
---@param left kiln.DiffSide
---@param right kiln.DiffSide
---@param lnum? integer|fun(): integer?
function M.open(repo, left, right, lnum)
  async.run(function()
    if type(lnum) == "function" then
      lnum = lnum()
    end
    show(repo, { left, right }, 2, lnum --[[@as integer?]])
  end)
end

---Whether git has the revision `rev`, after saying so when it does not: it
---would show as an empty side, the way a file the revision does not have is
---shown. Inside kiln.async.run.
---@param repo kiln.Repo
---@param rev string
---@return boolean
local function known(repo, rev)
  local res = repo:git({ "rev-parse", "--verify", "-q", rev .. "^{tree}" }, { read = true })
  if res.code ~= 0 then
    ui.notify("unknown revision " .. rev, vim.log.levels.ERROR)
  end
  return res.code == 0
end

---Open the file `place`, which kiln shows at a revision, beside the file in
---the worktree, wherever it was renamed to since, at the line of `place`; or
---its version at `rev` beside it.
---@param repo kiln.Repo
---@param place kiln.Place
---@param rev? string
function M.open_shown(repo, place, rev)
  async.run(function()
    local hash, short = require("kiln.show").resolve(repo, place.rev)
    if not hash then
      ui.notify("unknown revision " .. place.rev, vim.log.levels.ERROR)
      return
    end
    local side = { rev = hash, label = short, path = place.path }
    if rev then
      if known(repo, rev) then
        show(repo, { { rev = rev, path = place.path }, side }, 2, place.lnum)
      end
      return
    end
    local path, lnum = require("kiln.place").now(repo, place)
    if not path then
      ui.notify(place.path .. " is not in the worktree")
      return
    end
    show(repo, { side, { worktree = true, path = path } }, 2, lnum)
  end)
end

---Open the file at `path` in the worktree beside its version at `rev`, or in
---the index when `rev` is nil, as `:Kiln diffsplit` does. Without `rev`, a
---conflicted file opens with the sides of its conflict.
---@param repo kiln.Repo
---@param path string path in the repository
---@param rev? string
function M.open_file(repo, path, rev)
  async.run(function()
    if rev and not known(repo, rev) then
      return
    end
    if not rev then
      local res = repo:git({ "ls-files", "--unmerged", "--", path }, { read = true })
      if res.code == 0 and res.stdout ~= "" then
        show_conflict(repo, path)
        return
      end
    end
    local left = rev and { rev = rev, path = path } or { rev = "", label = "index", path = path }
    show(repo, { left, { worktree = true, path = path } }, 2)
  end)
end

return M
