-- Highlighting for diff hunks shown in views:
--  * word diff: the parts of a changed line that actually differ from the
--    line it replaced are emphasized;
--  * syntax: hunk contents get treesitter highlights of the file's language,
--    with changed lines marked by a background instead of a foreground color.
-- The hunk is parsed on its own, so code that starts mid-construct can be
-- colored imperfectly; that is accepted to stay cheap.
local config = require("kiln.config")

local M = {}

---@class kiln.LineHighlight
---@field marks { [1]: integer, [2]: integer, [3]: string, [4]?: integer }[] col range (0-based, end exclusive) in the line content after the +/- marker, group, priority
---@field line_hl? string

---@param s string
---@return string[] tokens, integer[] starts 0-based byte offset of each token
local function tokenize(s)
  local tokens, starts = {}, {}
  local i = 1
  while i <= #s do
    local tok = s:match("^[%w_]+", i)
      or s:match("^%s+", i)
      or s:match("^[\128-\255]+", i)
      or s:sub(i, i)
    table.insert(tokens, tok)
    table.insert(starts, i - 1)
    i = i + #tok
  end
  return tokens, starts
end

---Byte ranges of `a` and `b` that differ, by tokens. Nil when the lines are
---too different for emphasis to help.
---@param a string
---@param b string
---@return { [1]: integer, [2]: integer }[]? ranges_a, { [1]: integer, [2]: integer }[]? ranges_b
function M.word_diff(a, b)
  local ta, sa = tokenize(a)
  local tb, sb = tokenize(b)
  if #ta == 0 or #tb == 0 then
    return nil
  end
  local diff = vim.text.diff(table.concat(ta, "\n") .. "\n", table.concat(tb, "\n") .. "\n", {
    result_type = "indices",
  }) --[[@as integer[][] ]]
  local ra, rb = {}, {}
  local changed_a, changed_b = 0, 0
  local function add(ranges, toks, starts, start, count)
    if count == 0 then
      return 0
    end
    local from = starts[start]
    local last = start + count - 1
    local to = starts[last] + #toks[last]
    table.insert(ranges, { from, to })
    return to - from
  end
  for _, d in ipairs(diff) do
    changed_a = changed_a + add(ra, ta, sa, d[1], d[2])
    changed_b = changed_b + add(rb, tb, sb, d[3], d[4])
  end
  -- Mostly rewritten lines are clearer without emphasis.
  if changed_a + changed_b > 0.7 * (#a + #b) then
    return nil
  end
  return ra, rb
end

---Treesitter language for a path, if a parser is available.
---@param path string
---@return string?
local function language(path)
  local ft = vim.filetype.match({ filename = path })
  if not ft then
    return nil
  end
  local lang = vim.treesitter.language.get_lang(ft) or ft
  local ok, added = pcall(vim.treesitter.language.add, lang)
  if not ok or not added then
    return nil
  end
  local qok, query = pcall(vim.treesitter.query.get, lang, "highlights")
  if not qok or not query then
    return nil
  end
  return lang
end

---Add treesitter highlights of one side of the hunk to `out`.
---@param lines string[] hunk body lines
---@param side "old"|"new"
---@param lang string
---@param out kiln.LineHighlight[]
local function syntax_side(lines, side, lang, out)
  local text, rows = {}, {}
  for i, l in ipairs(lines) do
    local c = l:sub(1, 1)
    if c == " " or (side == "old" and c == "-") or (side == "new" and c == "+") then
      table.insert(text, l:sub(2))
      -- Context lines are colored from the new side only.
      rows[#text] = (c ~= " " or side == "new") and i or false
    end
  end
  if #text == 0 then
    return
  end
  local source = table.concat(text, "\n")
  local parser = vim.treesitter.get_string_parser(source, lang)
  local tree = parser:parse()[1]
  local query = vim.treesitter.query.get(lang, "highlights")
  if not tree or not query then
    return
  end
  for id, node, metadata in query:iter_captures(tree:root(), source, 0, -1) do
    local name = query.captures[id]
    if name ~= "spell" and name ~= "nospell" and not vim.startswith(name, "_") then
      local group = "@" .. name .. "." .. lang
      local priority = tonumber(metadata and metadata.priority) or 100
      local sr, sc, er, ec = node:range()
      for r = sr, er do
        local idx = rows[r + 1]
        if idx then
          local from = r == sr and sc or 0
          local to = r == er and ec or #text[r + 1]
          if to > from then
            table.insert(out[idx].marks, { from, to, group, priority })
          end
        end
      end
    end
  end
end

local cache = setmetatable({}, { __mode = "k" })

---A body line as shown: without the CR of a CRLF line ending, which the hunk
---keeps for the patches built from it, as `git diff` in a terminal shows it.
---@param l string
---@return string
local function shown(l)
  return (l:gsub("\r$", ""))
end

---Highlights for each body line of `hunk`.
---@param path string
---@param hunk kiln.Hunk
---@return kiln.LineHighlight[]
function M.hunk(path, hunk)
  local cached = cache[hunk]
  if cached then
    return cached
  end
  local opts = config.options.diff
  local lines = vim.tbl_map(shown, hunk.lines)
  local out = {}
  for i = 1, #lines do
    out[i] = { marks = {} }
  end

  -- Long hunks are drawn plain: highlighting them takes seconds.
  local small = #lines <= opts.max_highlight_lines
  local lang = opts.syntax and small and language(path)
  if lang then
    pcall(syntax_side, lines, "old", lang, out)
    pcall(syntax_side, lines, "new", lang, out)
    for i, l in ipairs(lines) do
      local c = l:sub(1, 1)
      out[i].line_hl = c == "+" and "KilnDiffAddLine" or c == "-" and "KilnDiffDeleteLine" or nil
    end
  end

  if opts.word_diff and small then
    -- Pair each run of removed lines with the run of added lines after it.
    local i = 1
    while i <= #lines do
      if lines[i]:sub(1, 1) == "-" then
        local del_start = i
        while i <= #lines and (lines[i]:sub(1, 1) == "-" or lines[i]:sub(1, 1) == "\\") do
          i = i + 1
        end
        local add_start = i
        while i <= #lines and (lines[i]:sub(1, 1) == "+" or lines[i]:sub(1, 1) == "\\") do
          i = i + 1
        end
        local dels, adds = {}, {}
        for j = del_start, add_start - 1 do
          if lines[j]:sub(1, 1) == "-" then
            table.insert(dels, j)
          end
        end
        for j = add_start, i - 1 do
          if lines[j]:sub(1, 1) == "+" then
            table.insert(adds, j)
          end
        end
        if #dels == #adds then
          for k = 1, #dels do
            local ra, rb = M.word_diff(lines[dels[k]]:sub(2), lines[adds[k]]:sub(2))
            for _, r in ipairs(ra or {}) do
              table.insert(out[dels[k]].marks, { r[1], r[2], "KilnDiffDeleteWord", 150 })
            end
            for _, r in ipairs(rb or {}) do
              table.insert(out[adds[k]].marks, { r[1], r[2], "KilnDiffAddWord", 150 })
            end
          end
        end
      else
        i = i + 1
      end
    end
  end
  cache[hunk] = out
  return out
end

---Build the view line for body line `index` of `hunk`.
---@param path string
---@param hunk kiln.Hunk
---@param index integer
---@param indent string
---@return kiln.TextChunk[] chunks, table[] marks, string? line_hl
function M.line(path, hunk, index, indent)
  local l = shown(hunk.lines[index])
  local c = l:sub(1, 1)
  local hl = M.hunk(path, hunk)[index]
  local base = c == "+" and "KilnDiffAdd" or c == "-" and "KilnDiffDelete" or "KilnDiffContext"
  local chunks
  if hl.line_hl or (c == " " and #hl.marks > 0) then
    -- Syntax colors the content; only the marker keeps the diff color.
    chunks = { { indent }, { c, base }, { l:sub(2) } }
  else
    chunks = { { indent }, { l, base } }
  end
  local offset = #indent + 1
  local marks = {}
  for _, m in ipairs(hl.marks) do
    table.insert(marks, { offset + m[1], offset + m[2], m[3], m[4] })
  end
  return chunks, marks, hl.line_hl
end

return M
