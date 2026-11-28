-- Shared parts of the property-based tests of line operations
-- (docs/testing.md, layer 4): random file contents, the hunks a view shows,
-- and the expected result of applying selected lines of a hunk, computed with
-- plain string operations independent of lua/kiln/patch.lua.
--
-- KILN_PROPERTY_RUNS sets the number of cases per operation (15 by default)
-- and KILN_SEED the first seed.
local h = require("helpers")

local M = {}

M.RUNS = tonumber(vim.env.KILN_PROPERTY_RUNS) or 15
M.BASE_SEED = tonumber(vim.env.KILN_SEED) or os.time()

-- Lines that look like diff syntax are included on purpose.
local WORDS = { "a", "b", "c", "d", "e", "a", "b", "", "-", "+", " x", "\\ y", "-a", "+b" }
M.NAMES = { "f.txt", "sp ace.txt", "ファイル.txt", 't\tab "q" \\.txt' }

-- How the views show the names, quoted the way git quotes them.
local SHOWN = { ['t\tab "q" \\.txt'] = '"t\\tab \\"q\\" \\\\.txt"' }

---@param name string one of M.NAMES
---@return string
function M.shown(name)
  return SHOWN[name] or name
end

---@class Content
---@field lines string[]
---@field eol boolean the last line ends with a newline

---@param c Content
---@return string
function M.text(c)
  if #c.lines == 0 then
    return ""
  end
  return table.concat(c.lines, "\n") .. (c.eol and "\n" or "")
end

---The one representation of a text: a final empty line without a newline is
---the same text as a final newline.
---@param c Content
---@return Content
function M.normalize(c)
  while not c.eol and c.lines[#c.lines] == "" do
    table.remove(c.lines)
    c.eol = true
  end
  if #c.lines == 0 then
    c.eol = true
  end
  return c
end

local function random_line()
  if math.random() < 0.15 then
    return "u" .. math.random(1000)
  end
  return WORDS[math.random(#WORDS)]
end

---@return Content
function M.random_content()
  local lines = {}
  for _ = 1, math.random(0, 12) do
    table.insert(lines, random_line())
  end
  return M.normalize({ lines = lines, eol = math.random() > 0.2 })
end

---A few random edits of `c`, always different from it.
---@param c Content
---@return Content
function M.mutate(c)
  while true do
    local lines = vim.deepcopy(c.lines)
    for _ = 1, math.random(1, 4) do
      local r = math.random(3)
      if r == 1 or #lines == 0 then
        table.insert(lines, math.random(#lines + 1), random_line())
      elseif r == 2 then
        table.remove(lines, math.random(#lines))
      else
        lines[math.random(#lines)] = random_line()
      end
    end
    local eol = c.eol
    if math.random() < 0.2 then
      eol = not eol
    end
    local out = M.normalize({ lines = lines, eol = eol })
    if M.text(out) ~= M.text(c) then
      return out
    end
  end
end

---@param path string
---@param s string
function M.write(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

---@param path string
---@return string
function M.read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

---@class ShownHunk
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field body string[] the lines of the hunk without the indentation of the view
---@field lnum integer buffer line of the header

---@param s string
---@return integer start, integer count
local function range(s)
  local a, b = s:match("^(%d+),(%d+)$")
  if a then
    return tonumber(a), --[[@as integer]]
      tonumber(b) --[[@as integer]]
  end
  return tonumber(s), --[[@as integer]]
    1
end

---The hunks shown under the file line at `lnum`, whose diff lines are
---indented by `indent` spaces.
---@param lnum integer
---@param indent integer
---@return ShownHunk[]
function M.shown_hunks(lnum, indent)
  local pad = string.rep(" ", indent)
  local lines = h.lines()
  local hunks = {}
  local cur
  for i = lnum + 1, #lines do
    local l = lines[i]
    local o, n = l:match("^" .. pad .. "@@ %-(%S+) %+(%S+) @@")
    if o then
      cur = { body = {}, lnum = i }
      cur.old_start, cur.old_count = range(o)
      cur.new_start, cur.new_count = range(n)
      table.insert(hunks, cur)
    elseif cur and l:sub(1, indent) == pad and l:sub(indent + 1):match("^[ +%-\\]") then
      table.insert(cur.body, l:sub(indent + 1))
    else
      break
    end
  end
  return hunks
end

---Apply the selected changes of a hunk to `base`. Forward (staging) starts
---from the old side and takes the selected changes; reverse (unstaging,
---discarding) starts from the new side and undoes the selected changes.
---@param base Content
---@param hunk ShownHunk
---@param selected table<integer, boolean>
---@param reverse boolean
---@return Content
function M.expected(base, hunk, selected, reverse)
  local start, count
  if reverse then
    start, count = hunk.new_start, hunk.new_count
  else
    start, count = hunk.old_start, hunk.old_count
  end
  -- With a count of 0, the start is the line before the change.
  local first = count == 0 and start + 1 or start
  local out = {} ---@type { text: string, nonl: boolean }[]
  local function base_line(i)
    return { text = base.lines[i], nonl = i == #base.lines and not base.eol }
  end
  for i = 1, first - 1 do
    table.insert(out, base_line(i))
  end
  -- A "\" line marks the line before it as having no newline. It applies only
  -- when that line was kept.
  local keep_side = reverse and "+" or "-" -- kept unless selected
  local take_side = reverse and "-" or "+" -- taken only if selected
  local kept_prev = false
  for i, l in ipairs(hunk.body) do
    local c, t = l:sub(1, 1), l:sub(2)
    if c == "\\" then
      if kept_prev then
        out[#out].nonl = true
      end
    else
      local keep = c == " "
        or (c == keep_side and not selected[i])
        or (c == take_side and selected[i])
      if keep then
        table.insert(out, { text = t, nonl = false })
      end
      kept_prev = keep
    end
  end
  for i = first + count, #base.lines do
    table.insert(out, base_line(i))
  end
  local lines = {}
  for _, l in ipairs(out) do
    table.insert(lines, l.text)
  end
  return { lines = lines, eol = #out == 0 or not out[#out].nonl }
end

---Press `key` on random lines of `hunk`: in normal mode anywhere in the hunk
---(the whole hunk), or on a visual selection inside it that holds at least
---one change. Returns the indexes of the selected changes in `hunk.body`.
---@param hunk ShownHunk
---@param key string
---@return table<integer, boolean>
function M.press_on(hunk, key)
  local changes = {}
  for i, l in ipairs(hunk.body) do
    if l:match("^[+-]") then
      table.insert(changes, i)
    end
  end
  local selected = {}
  if math.random() < 0.25 then
    -- Normal mode on any line of the hunk acts on the whole hunk.
    for _, i in ipairs(changes) do
      selected[i] = true
    end
    vim.api.nvim_win_set_cursor(0, { hunk.lnum + math.random(0, #hunk.body), 0 })
    vim.cmd("normal " .. key)
  else
    -- A visual selection inside the hunk that holds at least one change.
    local anchor = changes[math.random(#changes)]
    local i1 = math.random(1, anchor)
    local i2 = math.random(anchor, #hunk.body)
    for i = i1, i2 do
      if hunk.body[i]:match("^[+-]") then
        selected[i] = true
      end
    end
    vim.api.nvim_win_set_cursor(0, { hunk.lnum + i1, 0 })
    -- "V0j" would be "V", "0", "j": leave the count out for a single line.
    local down = i2 > i1 and (i2 - i1 .. "j") or ""
    vim.cmd("normal V" .. down .. key)
  end
  return selected
end

return M
