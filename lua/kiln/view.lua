-- Shared drawing core: a view always redraws its whole buffer from state.
local config = require("kiln.config")
local parse = require("kiln.parse")
local ui = require("kiln.ui")

local ns = vim.api.nvim_create_namespace("kiln.view")

---@alias kiln.TextChunk { [1]: string, [2]?: string }

---@alias kiln.ViewName "status"|"log"|"branch"|"diff"|"blame"

---@class kiln.Line
---@field chunks kiln.TextChunk[]
---@field node? kiln.Node
---@field marks? { [1]: integer, [2]: integer, [3]: string, [4]?: integer }[] extra highlights: col range (0-based), group, priority
---@field line_hl? string highlight for the whole line
---@field virt? kiln.TextChunk[] shown at the right edge of the window, outside the text

---@class kiln.CommitRange
---@field diff? string the range of the diff view of them all; nil when there is none to open
---@field revs string[] the revisions that list them in the log

---@class kiln.Node
---@field kind string "section"|"file"|"hunk"|"line"|"info"|"commit"|"meta" and so on
---@field id string stable identifier used to restore the cursor
---@field section? string status: key of the section the line belongs to
---@field files? kiln.StatusFile[] status: the files of a section heading
---@field foldable? boolean status: a heading of commits, which `=` folds
---@field range? kiln.CommitRange the commits a line stands for together, such as a heading
---@field file? any the file of the line: kiln.StatusFile in the status view, a file of
---  kiln.CommitDetail on commit lines
---@field hunk? kiln.Hunk
---@field index? integer line within `hunk`
---@field lnum? integer status: line in the worktree file of a conflict line
---@field hunk_header? boolean
---@field run_start? boolean blame view: the first of the lines of one commit, which `]c` moves to
---@field commit? kiln.Commit
---@field branch? kiln.Branch
---@field parent? string branch view: id of the branch line a compare line belongs to
---@field diff? kiln.FileDiff diff view: the file of the line
---@field path? string blame view: the path of the file in the commit of the line
---@field orig? integer blame view: the number of the line in that commit
---@field previous? { hash: string, path: string } blame view: the parent of that commit
---  and the path of the file there
---@field boundary? boolean blame view: git blamed no further back than that commit

---@class kiln.View
---@field name kiln.ViewName
---@field key string the key of the view in `repo.views`: a log or diff view has one for
---  each set of arguments
---@field repo kiln.Repo
---@field buf integer
---@field nodes table<integer, kiln.Node> line number to node
---@field expanded table<string, boolean>
---@field origin_win? integer base window for opening files (float views only)
---@field origin_tab? integer tab page a "tab" view was opened from, which closing it goes back to
---@field generation integer
---@field stale? boolean the repository changed and the view has not drawn since
---@field next_cursor? fun(view: kiln.View, old?: kiln.Node): integer?, boolean? where the next drawing puts the
---  cursor, once, and whether to scroll to show the hunk there whole
---@field expanding? { id: string, steps: integer, pick: function } the file `i` opened, until it is loaded
---@field refresh fun(self: kiln.View) re-fetch and redraw; implemented by each view
---@field build_lines fun(self: kiln.View): kiln.Line[] implemented by each view
---@field items fun(self: kiln.View, l1: integer, l2: integer, mode?: "n"|"v"): table[] implemented by each view
local View = {}
View.__index = View

-- The view of each buffer, to know which view a window shows.
---@type table<integer, kiln.View>
local by_buf = {}

---The key of a view in `repo.views`.
---@param name kiln.ViewName
---@param args? string what the view lists; nothing for the default
---@return string
function View.key_of(name, args)
  if args and args ~= "" then
    return name .. ":" .. args
  end
  return name
end

---`words` as one text, from which no other words give the same.
---@param words string[]
---@return string
function View.args_text(words)
  local out = {}
  for _, w in ipairs(words) do
    if not w:find('^[^%s"\\]+$') then
      w = ('"%s"'):format((w:gsub('[\\"]', "\\%0"):gsub("\n", "\\n")))
    end
    table.insert(out, w)
  end
  return table.concat(out, " ")
end

---@param cls table subclass with build_lines() and items(l1, l2)
---@param name kiln.ViewName
---@param repo kiln.Repo
---@param args? string what the view lists, for one of several views of the repository
---@param bufname? string name of the buffer, for a view that is not found by its name
---@return kiln.View
function View.new(cls, name, repo, args, bufname)
  local self = setmetatable({
    name = name,
    key = View.key_of(name, args),
    repo = repo,
    nodes = {},
    expanded = {},
    generation = 0,
  }, cls)
  local buf = vim.api.nvim_create_buf(false, true)
  self.buf = buf
  by_buf[buf] = self
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  if bufname then
    vim.api.nvim_buf_set_name(buf, bufname)
  else
    -- A new view is made only when the one of the repository is gone, so a
    -- buffer with its name is a leftover.
    local full = ("kiln://%s/%s"):format(name, repo.root)
    if args and args ~= "" then
      -- Neovim cuts a name off at the length of a path.
      full = full .. "//" .. (#args <= 1000 and args or vim.fn.sha256(args))
    end
    ui.take_name(buf, full)
  end
  require("kiln.repo").mark(buf, repo.root)
  vim.bo[buf].filetype = "kiln" .. name
  require("kiln.mappings").attach(buf, name, function(mode, l1, l2)
    return self:ctx(mode, l1, l2)
  end, function()
    return not self.stale and self.repo.busy == 0
  end, function(lnum)
    local n = self.nodes[lnum]
    return n and n.id
  end)
  vim.api.nvim_create_autocmd("BufWinEnter", {
    buffer = buf,
    callback = function()
      -- The repository changed while the view was not shown.
      if self.stale then
        self:refresh()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        require("kiln.watch").release(repo)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      by_buf[buf] = nil
      if repo.views[self.key] == self then
        repo.views[self.key] = nil
      end
      vim.schedule(function()
        require("kiln.watch").release(repo)
      end)
    end,
  })
  return self
end

---Whether the buffer of the view is still there. A buffer unloaded by
---:bdelete is not: it has lost its lines and mappings.
function View:valid()
  return vim.api.nvim_buf_is_valid(self.buf) and vim.api.nvim_buf_is_loaded(self.buf)
end

---The repository changed: refresh the view if a window shows it. A view
---that is not shown is left stale, and refreshes when it is shown again.
---Until it has drawn again, its keys wait (see kiln.mappings).
function View:changed()
  if not self:valid() then
    return
  end
  self.stale = true
  if #vim.fn.win_findbuf(self.buf) > 0 then
    self:refresh()
  end
end

---The view whose buffer is `buf`, if any.
---@param buf integer
---@return kiln.View?
function View.of_buf(buf)
  return by_buf[buf]
end

---The window to switch to this view in: one that shows the same kind of view
---with other arguments, the current one first, then one of this tab page.
---@return integer?
function View:sibling_win()
  local wins = { vim.api.nvim_get_current_win() }
  vim.list_extend(wins, vim.api.nvim_tabpage_list_wins(0))
  vim.list_extend(wins, vim.api.nvim_list_wins())
  for _, win in ipairs(wins) do
    local view = by_buf[vim.api.nvim_win_get_buf(win)]
    if view and view.name == self.name and view.repo == self.repo and not vim.wo[win].winfixbuf then
      return win
    end
  end
end

---Show the view, reusing a window that already displays it, or displays the
---same kind of view with other arguments.
---@param kind? kiln.Kind
---@param here? boolean show it in the current window even when another one displays it
function View:show(kind, here)
  if here then
    if vim.api.nvim_get_current_buf() == self.buf then
      return
    end
  elseif ui.focus_buf(self.buf) then
    return
  else
    local win = self:sibling_win()
    if win then
      vim.api.nvim_set_current_win(win)
      kind = "replace"
    end
  end
  -- The blame view opens beside its file, never through here with no kind.
  kind = kind or config.kind_for(self.name --[[@as "status"|"log"|"branch"|"diff"]])
  local cur = vim.api.nvim_get_current_win()
  local from = by_buf[vim.api.nvim_win_get_buf(cur)]
  if kind == "replace" and from then
    -- Take over from the view in the window, whether a key or :Kiln opened
    -- this one: keep the window files open from, and the tab page closing it
    -- goes back to.
    self.origin_win = from.origin_win
    self.origin_tab = from.origin_tab
    ui.open_buf(self.buf, kind)
    return
  end
  -- Files opened from a float go to the window the view came from.
  self.origin_win = kind == "float" and cur or nil
  -- With "tab", closing it goes back to the tab page it was opened from.
  self.origin_tab = kind == "tab" and vim.api.nvim_get_current_tabpage() or nil
  ui.open_buf(self.buf, kind)
end

function View:close()
  ui.quit_buf(self.buf, self.origin_tab)
end

---Open the file under the cursor as the view lists it.
---@param ctx kiln.Ctx
function View:open(ctx)
  require("kiln.place").open(ctx)
end

---@param mode "n"|"v"
---@param l1 integer
---@param l2 integer
---@return kiln.Ctx
function View:ctx(mode, l1, l2)
  return require("kiln.ctx").new(self, mode, l1, l2)
end

---@return integer? win
function View:win()
  local cur = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(cur) == self.buf then
    return cur
  end
  return vim.fn.win_findbuf(self.buf)[1]
end

---@param pred fun(node: kiln.Node, lnum: integer): boolean
---@return integer?
function View:find_line(pred)
  for lnum = 1, vim.api.nvim_buf_line_count(self.buf) do
    local node = self.nodes[lnum]
    if node and pred(node, lnum) then
      return lnum
    end
  end
end

---Move the cursor to the next (`dir` 1) or previous (`dir` -1) line whose node
---matches `pred`, or the `count`th of them. With fewer, it goes to the last
---one there is, as Vim's ]c does, and stays put when there is none.
---@param pred fun(node: kiln.Node): boolean
---@param dir 1|-1
---@param from? integer line to start from (the cursor by default)
---@param count? integer how many to go (1 by default)
---@return boolean moved
function View:jump(pred, dir, from, count)
  local win = self:win()
  if not win then
    return false
  end
  local lnum = from or vim.api.nvim_win_get_cursor(win)[1]
  local last = vim.api.nvim_buf_line_count(self.buf)
  local left = math.max(count or 1, 1)
  local found ---@type integer?
  local l = lnum + dir
  while left > 0 and l >= 1 and l <= last do
    local n = self.nodes[l]
    if n and pred(n) then
      found, left = l, left - 1
    end
    l = l + dir
  end
  if not found then
    return false
  end
  vim.api.nvim_win_set_cursor(win, { found, 0 })
  return true
end

---The line that shows a line of a file in the diff of that file: the line
---`lnum` of its new side, or `removed` of its old one, else the hunk around
---it, else the first line of the file.
---@param is_of fun(node: kiln.Node): boolean whether a line is of the file
---@param lnum? integer
---@param removed? integer
---@return integer?
function View:diff_line(is_of, lnum, removed)
  local hunk, file
  for l = 1, vim.api.nvim_buf_line_count(self.buf) do
    local n = self.nodes[l]
    if n and is_of(n) then
      file = file or l
      local h = n.hunk
      if h and n.index then
        local minus = h.lines[n.index]:sub(1, 1) == "-"
        if removed then
          if minus and parse.old_side_lnum(h, n.index) == removed then
            return l
          end
        elseif not minus and parse.new_side_lnum(h, n.index) == lnum then
          return l
        end
      elseif h and lnum then
        if lnum >= h.new_start and lnum < h.new_start + math.max(h.new_count, 1) then
          hunk = hunk or l
        end
      end
    end
  end
  return hunk or file
end

---What each line is matched by between two drawings: its node, or its text
---when it has none.
---@param texts string[]
---@param nodes table<integer, kiln.Node>
---@return string
local function line_keys(texts, nodes)
  local keys = {}
  for i, text in ipairs(texts) do
    local n = nodes[i]
    -- A path in an id may hold a newline.
    keys[i] = n and "n" .. n.id:gsub("\n", " ") or "t" .. text
  end
  return table.concat(keys, "\n") .. "\n"
end

---Make `texts` the lines of `buf`, writing only what differs. Replacing a
---line takes the jumps and marks on it away from it, so the lines that stay
---are left in place, for CTRL-O to find them.
---@param buf integer
---@param old_nodes table<integer, kiln.Node>
---@param texts string[]
---@param nodes table<integer, kiln.Node>
local function update_lines(buf, old_nodes, texts, nodes)
  local old = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local hunks =
    vim.text.diff(line_keys(old, old_nodes), line_keys(texts, nodes), { result_type = "indices" }) --[[@as integer[][] ]]
  -- From the bottom, so that the line numbers of the hunks above stay right.
  for i = #hunks, 1, -1 do
    local old_start, old_count, new_start, new_count = unpack(hunks[i])
    -- A hunk that removes nothing goes below the line it names.
    local first = old_count > 0 and old_start - 1 or old_start
    local new = vim.list_slice(texts, new_start, new_start + new_count - 1)
    vim.api.nvim_buf_set_lines(buf, first, first + old_count, false, new)
  end
  -- A line that stayed may read differently, such as a heading with a count or
  -- a commit a branch left. Setting its text keeps the jumps on it.
  for i, text in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if texts[i] and text ~= texts[i] then
      vim.api.nvim_buf_set_text(buf, i - 1, 0, i - 1, #text, { texts[i] })
    end
  end
end

---Replace the buffer contents with `lines`.
---@param lines kiln.Line[]
---@param cursor? fun(view: kiln.View): integer? picks the line to put the cursor on
function View:render(lines, cursor)
  if not self:valid() then
    return
  end
  self.stale = false
  local win = self:win()
  local saved = win and vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local old_lnum = saved and saved.lnum or 1
  local old_nodes = self.nodes
  local old_node = old_nodes[old_lnum]

  local texts, nodes, marks, line_hls, virts = {}, {}, {}, {}, {}
  for i, line in ipairs(lines) do
    local parts, col = {}, 0
    for _, chunk in ipairs(line.chunks) do
      table.insert(parts, chunk[1])
      if chunk[2] and #chunk[1] > 0 then
        table.insert(marks, { i - 1, col, col + #chunk[1], chunk[2] })
      end
      col = col + #chunk[1]
    end
    for _, m in ipairs(line.marks or {}) do
      table.insert(marks, { i - 1, m[1], m[2], m[3], m[4] })
    end
    if line.line_hl then
      line_hls[i - 1] = line.line_hl
    end
    virts[i - 1] = line.virt
    texts[i] = table.concat(parts)
    nodes[i] = line.node
  end

  vim.bo[self.buf].modifiable = true
  update_lines(self.buf, old_nodes, texts, nodes)
  vim.bo[self.buf].modifiable = false
  vim.bo[self.buf].modified = false
  vim.api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(
      self.buf,
      ns,
      m[1],
      m[2],
      { end_col = m[3], hl_group = m[4], priority = m[5] }
    )
  end
  for row, chunks in pairs(virts) do
    vim.api.nvim_buf_set_extmark(
      self.buf,
      ns,
      row,
      0,
      { virt_text = chunks, virt_text_pos = "right_align", hl_mode = "combine" }
    )
  end
  for row, group in pairs(line_hls) do
    vim.api.nvim_buf_set_extmark(self.buf, ns, row, 0, { line_hl_group = group, priority = 50 })
  end
  self.nodes = nodes

  if not win then
    return
  end
  local target = cursor and cursor(self)
  -- Taken before the call, so that it can set itself again to wait for a
  -- later drawing.
  local pick = self.next_cursor
  local reveal ---@type boolean?
  if not target and pick then
    self.next_cursor = nil
    target, reveal = pick(self, old_node)
  end
  if not target and old_node then
    target = self:find_line(function(n)
      return n.id == old_node.id
    end)
  end
  if not target then
    -- Nearest line that has a node.
    for d = 0, #texts do
      if nodes[old_lnum - d] then
        target = old_lnum - d
        break
      elseif nodes[old_lnum + d] then
        target = old_lnum + d
        break
      end
    end
  end
  target = math.max(1, math.min(target or old_lnum, #texts))
  -- Keep the lines on the screen where they were: the first one still drawn
  -- stays at its height, and the window scrolls only to show the cursor.
  -- The cursor is not the anchor, as it may follow what moved (rj).
  local topline = saved.topline
  local height = vim.api.nvim_win_get_height(win)
  local at = {}
  for l = #texts, 1, -1 do
    if nodes[l] then
      at[nodes[l].id] = l
    end
  end
  for l = saved.topline, saved.topline + height - 1 do
    local n = old_nodes[l]
    local now = n and at[n.id]
    if now then
      topline = now - (l - saved.topline)
      break
    end
  end
  -- Fill the window instead of leaving empty space below the last line.
  topline = math.max(1, math.min(topline, #texts - height + 1))
  vim.api.nvim_win_call(win, function()
    vim.fn.winrestview({
      lnum = target,
      col = saved.col,
      curswant = saved.curswant,
      topline = topline,
    })
  end)
  if reveal then
    self:show_hunk()
  end
end

---The lines of the hunk or conflict that line `lnum` is in.
---@param lnum integer
---@return integer? first, integer? last
function View:hunk_lines(lnum)
  local n = self.nodes[lnum]
  local function same(m)
    return m ~= nil
      and (
        (n.hunk ~= nil and m.hunk == n.hunk)
        or (n.kind == "conflict" and m.kind == "conflict" and m.file == n.file)
      )
  end
  if not n or not same(n) then
    return nil
  end
  local first, last = lnum, lnum
  while not self.nodes[first].hunk_header and same(self.nodes[first - 1]) do
    first = first - 1
  end
  while same(self.nodes[last + 1]) and not self.nodes[last + 1].hunk_header do
    last = last + 1
  end
  return first, last
end

---Scroll the window as little as it takes to show the hunk under the cursor
---whole. One that is higher than the window starts at its top, when that
---keeps the cursor line in it.
function View:show_hunk()
  local win = self:win()
  if not win then
    return
  end
  vim.api.nvim_win_call(win, function()
    local lnum = vim.fn.line(".")
    local first, last = self:hunk_lines(lnum)
    if not first or not last then
      return
    end
    local top = vim.fn.line("w0")
    if top <= first and vim.fn.line("w$") >= last then
      return
    end
    local height = vim.fn.getwininfo(win)[1].height
    ---Screen lines from line `from` to line `to`, wrapped ones counted.
    local function span(from, to)
      return vim.api.nvim_win_text_height(win, { start_row = from - 1, end_row = to - 1 }).all
    end
    if first < top or span(first, last) > height then
      if span(first, lnum) > height then
        return
      end
      top = first
    else
      while span(top, last) > height do
        top = top + 1
      end
    end
    vim.fn.winrestview({ topline = top })
  end)
end

return View
