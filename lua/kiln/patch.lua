-- Builds partial patches for hunk / line staging. Pure functions only.
local parse = require("kiln.parse")

local M = {}

---@class kiln.PatchHunk
---@field hunk kiln.Hunk
---@field selected? table<integer, boolean> indices into hunk.lines; nil selects the whole hunk

---What file `d` is when only the whole of it can be staged or taken, nil when
---its hunks and lines can. A symlink holds one line without a newline, and a
---type change replaces the whole file, so neither has parts git can apply.
---@param d kiln.FileDiff
---@return string? what such as "a symlink"
function M.whole_only(d)
  if d.rename then
    return "a renamed file"
  elseif d.binary then
    return "a binary file"
  elseif d.submodule then
    return "a submodule"
  elseif d.typechange then
    return "a type change"
  elseif d.old_mode == "120000" or d.new_mode == "120000" then
    return "a symlink"
  end
end

---Lines that belong to the old (preimage) or new (postimage) side.
local function on_side(c, side)
  if c == " " then
    return true
  end
  return (side == "old" and c == "-") or (side == "new" and c == "+")
end

---Filter one hunk down to the selected lines.
---When staging (`reverse` false) the old side is kept intact, so unselected
---"+" lines are dropped and unselected "-" lines become context.
---When unstaging (`reverse` true) the new side is kept intact instead.
---@param hunk kiln.Hunk
---@param selected? table<integer, boolean>
---@param reverse boolean
---@return string[]? lines, string? err
function M.filter_hunk(hunk, selected, reverse)
  local drop_kind = reverse and "-" or "+"
  local keep_kind = reverse and "+" or "-"
  local out = {}
  local dropped_prev = false
  local changed = false
  for i, line in ipairs(hunk.lines) do
    local c = line:sub(1, 1)
    if c == "\\" then
      -- "\ No newline at end of file" follows the fate of the previous line.
      if not dropped_prev then
        table.insert(out, line)
      end
    elseif c == " " then
      table.insert(out, line)
      dropped_prev = false
    elseif selected == nil or selected[i] then
      table.insert(out, line)
      changed = true
      dropped_prev = false
    elseif c == drop_kind then
      dropped_prev = true
    elseif c == keep_kind then
      table.insert(out, " " .. line:sub(2))
      dropped_prev = false
    end
  end
  if not changed then
    return nil, "nothing selected"
  end
  -- A line marked "no newline" must be the last line of every side it belongs to.
  for i, line in ipairs(out) do
    if line:sub(1, 1) == "\\" and i > 1 then
      local c = out[i - 1]:sub(1, 1)
      for _, side in ipairs({ "old", "new" }) do
        if on_side(c, side) then
          for j = i + 1, #out do
            local cj = out[j]:sub(1, 1)
            if cj ~= "\\" and on_side(cj, side) then
              return nil, "cannot express this selection around a missing newline at end of file"
            end
          end
        end
      end
    end
  end
  return out
end

---@param lines string[]
---@return integer old_count, integer new_count
local function count(lines)
  local o, n = 0, 0
  for _, line in ipairs(lines) do
    local c = line:sub(1, 1)
    if on_side(c, "old") then
      o = o + 1
    end
    if on_side(c, "new") then
      n = n + 1
    end
  end
  return o, n
end

---Start line for a side given how many lines precede the hunk on that side.
local function start_for(before, n)
  return n > 0 and before + 1 or before
end

---Build a patch for one file from a set of (partial) hunks.
---The returned text is meant for `git apply --cached` (with `--reverse` when `reverse`).
---@param path string
---@param hunks kiln.PatchHunk[] sorted by position
---@param reverse boolean
---@param new_file_mode? string the file is created by the patch, with this mode
---@return string? patch, string? err
function M.build(path, hunks, reverse, new_file_mode)
  -- Unquoted, git apply would read a tab as the end of the name.
  local a, b = parse.quote("a/" .. path), parse.quote("b/" .. path)
  local out = { "diff --git " .. a .. " " .. b }
  if new_file_mode then
    vim.list_extend(out, { "new file mode " .. new_file_mode, "--- /dev/null" })
  else
    table.insert(out, "--- " .. a)
  end
  table.insert(out, "+++ " .. b)
  -- The side that is kept intact is the one git apply matches against.
  -- The other side's start is recomputed from the accumulated size change.
  local delta = 0
  local any = false
  for _, ph in ipairs(hunks) do
    local lines, err = M.filter_hunk(ph.hunk, ph.selected, reverse)
    if lines then
      local o, n = count(lines)
      local h = ph.hunk
      local os, ns
      if not reverse then
        local before = h.old_count > 0 and h.old_start - 1 or h.old_start
        os = start_for(before, o)
        ns = start_for(before + delta, n)
        delta = delta + n - o
      else
        local before = h.new_count > 0 and h.new_start - 1 or h.new_start
        ns = start_for(before, n)
        os = start_for(before - delta, o)
        delta = delta + n - o
      end
      table.insert(out, ("@@ -%d,%d +%d,%d @@"):format(os, o, ns, n))
      vim.list_extend(out, lines)
      any = true
    elseif err ~= "nothing selected" then
      return nil, err
    end
  end
  if not any then
    return nil, "nothing selected"
  end
  return table.concat(out, "\n") .. "\n"
end

return M
