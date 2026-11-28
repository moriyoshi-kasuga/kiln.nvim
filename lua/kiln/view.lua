-- Shared drawing core: a view always redraws its whole buffer from state.
local config = require("kiln.config")
local ui = require("kiln.ui")

local ns = vim.api.nvim_create_namespace("kiln.view")

---@alias kiln.TextChunk { [1]: string, [2]?: string }

---@alias kiln.ViewName "status"|"log"|"branch"|"diff"

---@class kiln.Line
---@field chunks kiln.TextChunk[]
---@field node? kiln.Node
---@field marks? { [1]: integer, [2]: integer, [3]: string, [4]?: integer }[] extra highlights: col range (0-based), group, priority
---@field line_hl? string highlight for the whole line
---@field virt? kiln.TextChunk[] shown at the right edge of the window, outside the text

---@class kiln.Node
---@field kind string "section"|"file"|"hunk"|"line"|"info"|"commit"|"meta" and so on
---@field id string stable identifier used to restore the cursor
---@field section? string status: key of the section the line belongs to
---@field files? kiln.StatusFile[] status: the files of a section heading
---@field foldable? boolean status: a heading of commits, which `=` folds
---@field file? any the file of the line: kiln.StatusFile in the status view, a file of
---  kiln.CommitDetail on commit lines
---@field hunk? kiln.Hunk
---@field index? integer line within `hunk`
---@field lnum? integer status: line in the worktree file of a conflict line
---@field hunk_header? boolean
---@field commit? kiln.Commit
---@field branch? kiln.Branch
---@field parent? string branch view: id of the branch line a compare line belongs to
---@field diff? kiln.FileDiff diff view: the file of the line

---@class kiln.View
---@field name kiln.ViewName
---@field repo kiln.Repo
---@field buf integer
---@field nodes table<integer, kiln.Node> line number to node
---@field expanded table<string, boolean>
---@field origin_win? integer base window for opening files (float views only)
---@field replaced? integer buffer the window showed before the view took it over
---@field replaced_win? integer
---@field origin_tab? integer tab page a "tab" view was opened from, which closing it goes back to
---@field generation integer
---@field stale? boolean the repository changed and the view has not drawn since
---@field next_cursor? fun(view: kiln.View): integer? where the next drawing puts the cursor, once
---@field refresh fun(self: kiln.View) re-fetch and redraw; implemented by each view
---@field build_lines fun(self: kiln.View): kiln.Line[] implemented by each view
---@field items fun(self: kiln.View, l1: integer, l2: integer, mode?: "n"|"v"): table[] implemented by each view
local View = {}
View.__index = View

---@param cls table subclass with build_lines() and items(l1, l2)
---@param name kiln.ViewName
---@param repo kiln.Repo
---@return kiln.View
function View.new(cls, name, repo)
  local self = setmetatable({
    name = name,
    repo = repo,
    nodes = {},
    expanded = {},
    generation = 0,
  }, cls)
  local buf = vim.api.nvim_create_buf(false, true)
  self.buf = buf
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  -- A new view is made only when the one of the repository is gone, so a
  -- buffer with its name is a leftover.
  ui.take_name(buf, ("kiln://%s/%s"):format(name, repo.root))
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
      if repo.views[name] == self then
        repo.views[name] = nil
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

---Show the view, reusing a window that already displays it.
---@param kind? kiln.Kind
---@param from? kiln.View the view being switched from, shown in the current window
function View:show(kind, from)
  if ui.focus_buf(self.buf) then
    return
  end
  kind = kind or config.kind_for(self.name)
  local cur = vim.api.nvim_get_current_win()
  if kind == "replace" and from and vim.api.nvim_win_get_buf(cur) == from.buf then
    -- Take over from the other view in its window: keep the window files open
    -- from, and the buffer it replaced, so that closing goes back past both.
    self.origin_win = from.origin_win
    self.origin_tab = from.origin_tab
    self.replaced = from.replaced_win == cur and from.replaced or from.buf
    self.replaced_win = ui.open_buf(self.buf, kind)
    return
  end
  -- Files opened from a float go to the window the view came from.
  self.origin_win = kind == "float" and cur or nil
  -- With "tab", closing it goes back to the tab page it was opened from.
  self.origin_tab = kind == "tab" and vim.api.nvim_get_current_tabpage() or nil
  -- Closing the view brings back the buffer it replaced, if any.
  local win, replaced = ui.open_buf(self.buf, kind)
  self.replaced = replaced
  self.replaced_win = replaced and win or nil
end

function View:close()
  ui.close_buf(self.buf, { win = self.replaced_win, buf = self.replaced, tab = self.origin_tab })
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
---matches `pred`. Stays put when there is none.
---@param pred fun(node: kiln.Node): boolean
---@param dir 1|-1
---@param from? integer line to start from (the cursor by default)
---@return boolean moved
function View:jump(pred, dir, from)
  local win = self:win()
  if not win then
    return false
  end
  local lnum = from or vim.api.nvim_win_get_cursor(win)[1]
  local last = vim.api.nvim_buf_line_count(self.buf)
  local l = lnum + dir
  while l >= 1 and l <= last do
    local n = self.nodes[l]
    if n and pred(n) then
      vim.api.nvim_win_set_cursor(win, { l, 0 })
      return true
    end
    l = l + dir
  end
  return false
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
  vim.api.nvim_buf_set_lines(self.buf, 0, -1, false, texts)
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
  if not target and pick then
    self.next_cursor = nil
    target = pick(self)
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
end

return View
