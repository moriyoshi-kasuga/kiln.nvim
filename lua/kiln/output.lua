-- Keeps a log of git commands that change state (and of every failure) per
-- repository, viewable with `:Kiln output`.
local M = {}

local MAX_ENTRIES = 200
-- Output kept per command: the rest is counted. A command that prints a whole
-- file would otherwise make every later redraw slow.
M.MAX_LINES = 1000
local MAX_BYTES = 256 * 1024

---@class kiln.OutputEntry
---@field time string
---@field args string[]
---@field code integer
---@field stdout string
---@field stderr string
---@field lines string[] as drawn, the command first

---@type table<string, kiln.OutputEntry[]>
local logs = {}
---@type table<string, integer> root to buffer
local bufs = {}
---Whether the buffer of a root shows every entry of its log; false once an
---entry came while no window showed it.
---@type table<string, boolean>
local drawn = {}

---@param root string
---@return string
local function buf_name(root)
  return "kiln://output/" .. root
end

---What a line of progress shows in a terminal: git rewrites progress in
---place with carriage returns, so the part after the last one.
---@param line string
---@return string
function M.last_state(line)
  return line:match("([^\r]*)\r*$") or line
end

---The lines of an entry: the command, then its output, cut at MAX_LINES.
---@param e kiln.OutputEntry
---@return string[]
local function entry_lines(e)
  local status = e.code == 0 and "" or ("  [exit " .. e.code .. "]")
  -- A newline in an argument (a message given with -m) is shown as \n: a
  -- line of a buffer cannot hold one.
  local args = table.concat(e.args, " "):gsub("\n", "\\n")
  local lines = { ("%s $ git %s%s"):format(e.time, args, status) }
  local more = 0
  for _, stream in ipairs({ e.stdout, e.stderr }) do
    local text = vim.trim(stream)
    if text ~= "" then
      for _, l in ipairs(vim.split(text, "\n", { plain = true })) do
        if #lines > M.MAX_LINES then
          more = more + 1
        else
          table.insert(lines, "  " .. M.last_state(l))
        end
      end
    end
  end
  if more > 0 then
    table.insert(lines, ("  (%d more lines)"):format(more))
  end
  return lines
end

---Keep at most MAX_BYTES of a stream; the lines cut are counted with the rest.
---@param s string
---@return string
local function cap(s)
  if #s <= MAX_BYTES then
    return s
  end
  local head = s:sub(1, MAX_BYTES)
  local _, cut = s:sub(MAX_BYTES + 1):gsub("\n", "")
  return head .. "\n" .. ("(%d more lines)"):format(cut + 1)
end

local ns = vim.api.nvim_create_namespace("kiln.output")

---@param buf integer
---@param row integer 0-based
---@param e kiln.OutputEntry
local function mark(buf, row, e)
  vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
    line_hl_group = e.code == 0 and "KilnOutputCommand" or "KilnOutputError",
  })
end

---@param buf integer
---@param fn fun()
local function edit(buf, fn)
  vim.bo[buf].modifiable = true
  fn()
  vim.bo[buf].modifiable = false
end

---@param root string
---@return integer?
local function shown_buf(root)
  local buf = bufs[root]
  if buf and vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) > 0 then
    return buf
  end
end

---Draw every entry of `root` again.
---@param root string
local function redraw(root)
  local buf = bufs[root]
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local lines, rows = {}, {}
  for _, e in ipairs(logs[root] or {}) do
    if #lines > 0 then
      table.insert(lines, "")
    end
    rows[e] = #lines
    vim.list_extend(lines, e.lines)
  end
  edit(buf, function()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, #lines > 0 and lines or { "No git output yet" })
  end)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for e, row in pairs(rows) do
    mark(buf, row, e)
  end
  drawn[root] = true
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
  end
end

---Add `e`, just recorded, to the buffer of `root`, and take the lines of
---`dropped` entries off its top. Windows at the last line follow.
---@param root string
---@param e kiln.OutputEntry
---@param dropped kiln.OutputEntry[]
local function append(root, e, dropped)
  local buf = shown_buf(root)
  if not buf or not drawn[root] then
    drawn[root] = false
    return
  end
  local first = #logs[root] == 1 and #dropped == 0
  local follow = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local last = vim.api.nvim_buf_line_count(buf)
    follow[win] = first or vim.api.nvim_win_get_cursor(win)[1] == last
  end
  edit(buf, function()
    local cut = 0
    for _, d in ipairs(dropped) do
      -- An entry and the blank line after it.
      cut = cut + #d.lines + 1
    end
    if cut > 0 then
      vim.api.nvim_buf_set_lines(buf, 0, cut, false, {})
    end
    if first then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, e.lines)
    else
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, vim.list_extend({ "" }, e.lines))
    end
  end)
  local count = vim.api.nvim_buf_line_count(buf)
  mark(buf, count - #e.lines, e)
  for win, yes in pairs(follow) do
    if yes then
      vim.api.nvim_win_set_cursor(win, { count, 0 })
    end
  end
end

---Record a finished git command. Safe to call from a fast event.
---@param root string
---@param args string[]
---@param res kiln.GitResult
function M.record(root, args, res)
  local entry = {
    time = os.date("%H:%M:%S"),
    args = args,
    code = res.code,
    stdout = cap(res.stdout),
    stderr = cap(res.stderr),
  }
  vim.schedule(function()
    entry.lines = entry_lines(entry)
    local list = logs[root] or {}
    logs[root] = list
    table.insert(list, entry)
    local dropped = {}
    while #list > MAX_ENTRIES do
      table.insert(dropped, table.remove(list, 1))
    end
    append(root, entry, dropped)
  end)
end

---@param root string
---@return kiln.OutputEntry[]
function M.entries(root)
  return logs[root] or {}
end

---Open the output buffer of a repository.
---@param root string
---@param kind kiln.Kind
function M.open(root, kind)
  local ui = require("kiln.ui")
  local buf = bufs[root]
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    buf = vim.api.nvim_create_buf(false, true)
    bufs[root] = buf
    drawn[root] = false
    vim.api.nvim_buf_set_name(buf, buf_name(root))
    require("kiln.repo").mark(buf, root)
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = "kilnoutput"
    -- Entries that came while no window showed it are drawn when one does.
    vim.api.nvim_create_autocmd("BufWinEnter", {
      buffer = buf,
      callback = function()
        if not drawn[root] then
          redraw(root)
        end
      end,
    })
  end
  if not ui.focus_buf(buf) then
    ui.open_buf(buf, kind)
  end
  if not drawn[root] then
    redraw(root)
  end
end

return M
