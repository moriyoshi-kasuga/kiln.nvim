-- Parts of a commit (or a stash entry) picked in a view, the way staging picks
-- them: a file line is the whole file, a diff line in normal mode its hunk,
-- and a visual selection in a diff the selected lines, the hunk headers in it
-- none.
local git = require("kiln.git")
local patch = require("kiln.patch")

local M = {}

---@class kiln.Pick
---@field file { path: string, old_path?: string }
---@field whole? boolean the whole file
---@field diff? kiln.FileDiff the diff the hunks were picked from
---@field hunks table<kiln.Hunk, false|table<integer, boolean>> false: the whole hunk

---@class kiln.Picked
---@field commit? kiln.Commit the commit the parts belong to
---@field picks kiln.Pick[] nil when the commit line itself was picked
---@field entries kiln.Commit[] commits whose own line is in the range, in view order
---@field several boolean parts of more than one commit are in the range

---Add what line node `n` picks of `file` to the pick keyed `key`.
---@param state { picks: kiln.Pick[], pick_of: table<string, kiln.Pick> }
---@param key string
---@param file { path: string, old_path?: string }
---@param diff? kiln.FileDiff
---@param n kiln.Node
---@param mode "n"|"v"
---@return boolean picked false for a hunk header in a visual selection, which
---  picks none of the lines below it
local function add_pick(state, key, file, diff, n, mode)
  if n.hunk_header and mode == "v" then
    return false
  end
  local pick = state.pick_of[key]
  if not pick then
    pick = { file = file, diff = diff, hunks = {} }
    state.pick_of[key] = pick
    table.insert(state.picks, pick)
  end
  if not n.hunk then
    pick.whole = true
  elseif mode == "n" or not n.index then
    pick.hunks[n.hunk] = false
  elseif pick.hunks[n.hunk] ~= false then
    local sel = pick.hunks[n.hunk] or {}
    sel[n.index] = true
    pick.hunks[n.hunk] = sel
  end
  return true
end

---Collect what the lines `l1` to `l2` of a commit owner pick.
---@param view kiln.CommitOwner
---@param l1 integer
---@param l2 integer
---@param mode "n"|"v"
---@param accept? fun(c: kiln.Commit): boolean commits to consider (all by default)
---@return kiln.Picked
function M.collect(view, l1, l2, mode, accept)
  local out = { picks = {}, entries = {}, several = false }
  local seen = {}
  local state = { picks = out.picks, pick_of = {} }
  for lnum = l1, l2 do
    local n = view.nodes[lnum]
    local c = n and n.commit
    if c and (not accept or accept(c)) then
      if n.kind == "commit" or n.kind == "meta" then
        if not seen[c.hash] then
          seen[c.hash] = true
          table.insert(out.entries, c)
        end
      elseif n.file then
        local key = c.hash .. ":" .. n.file.path
        if add_pick(state, key, n.file, view.diffs[key] or nil, n, mode) then
          if out.commit and out.commit.hash ~= c.hash then
            out.several = true
          end
          out.commit = c
        end
      end
    end
  end
  return out
end

---Collect what the lines `l1` to `l2` pick among lines whose node carries the
---diff of its file in `diff` and no commit (the files of the diff view).
---@param nodes table<integer, kiln.Node>
---@param l1 integer
---@param l2 integer
---@param mode "n"|"v"
---@return kiln.Pick[]
function M.collect_diffs(nodes, l1, l2, mode)
  local state = { picks = {}, pick_of = {} }
  for lnum = l1, l2 do
    local n = nodes[lnum]
    if n and n.diff and not n.commit then
      add_pick(state, n.diff.path, n.diff, n.diff, n, mode)
    end
  end
  return state.picks
end

---Whether `picks` take every file of `commit` whole, which is the commit itself.
---@param view kiln.CommitOwner
---@param commit kiln.Commit
---@param picks kiln.Pick[]
---@return boolean
function M.all_files(view, commit, picks)
  local d = view.details[commit.hash]
  if not d then
    return false
  end
  local whole = {}
  for _, p in ipairs(picks) do
    if p.whole then
      whole[p.file.path] = true
    end
  end
  for _, f in ipairs(d.files) do
    if not whole[f.path] then
      return false
    end
  end
  return true
end

---A short description of the parts, such as "a.txt" or "3 files".
---@param picks? kiln.Pick[]
---@return string
function M.describe(picks)
  if not picks then
    return "the commit"
  end
  return #picks == 1 and picks[1].file.path or ("%d files"):format(#picks)
end

---Whether `pick` selects every changed line of `d`.
---@param d kiln.FileDiff
---@param pick kiln.Pick
---@return boolean
function M.every_line(d, pick)
  for _, h in ipairs(d.hunks) do
    local sel = pick.hunks[h]
    if sel == nil then
      return false
    elseif sel then
      for i, line in ipairs(h.lines) do
        local c = line:sub(1, 1)
        if (c == "+" or c == "-") and not sel[i] then
          return false
        end
      end
    end
  end
  return true
end

---The patch from `from` to `to` limited to `picks` (every change when nil).
---Runs inside kiln.async.run. The patch may be empty. With `reverse` the
---selected lines are cut so that the patch applies backwards onto `to` (to
---take them out), otherwise forwards onto `from` (to bring them in).
---@param repo kiln.Repo
---@param from string
---@param to string
---@param picks? kiln.Pick[]
---@param reverse? boolean
---@return string? patch, string? err
function M.patch(repo, from, to, picks, reverse)
  local paths, patches = {}, {}
  for _, pick in ipairs(picks or {}) do
    local d = pick.diff
    if pick.whole or (d and d.new_file and M.every_line(d, pick)) then
      -- Every line of an added file is the whole file: it goes or comes as such.
      table.insert(paths, pick.file.path)
      table.insert(paths, pick.file.old_path)
    elseif d and patch.whole_only(d) then
      return nil,
        ("%s: hunks and lines of %s cannot be taken; use its file line"):format(
          pick.file.path,
          patch.whole_only(d)
        )
    elseif not d or d.deleted then
      return nil, ("%s: only the whole file can be taken; use its file line"):format(pick.file.path)
    else
      local list = {}
      for _, h in ipairs(d.hunks) do
        local sel = pick.hunks[h]
        if sel ~= nil then
          table.insert(list, { hunk = h, selected = sel or nil })
        end
      end
      -- Part of an added file: taking it out leaves the file with the other
      -- lines, bringing it in creates the file with the selected ones.
      local mode = d.new_file and not reverse and (d.new_mode or "100644") or nil
      local text, err = patch.build(d.path, list, reverse == true, mode)
      if not text then
        return nil, ("%s: %s; take the whole hunk instead"):format(d.path, err)
      end
      table.insert(patches, text)
    end
  end
  if not picks or #paths > 0 then
    local args = vim.list_extend({ "diff", "--binary" }, git.DIFF_FLAGS)
    vim.list_extend(args, { from, to, "--" })
    local d = repo:git(vim.list_extend(args, paths), { read = true, diff = true, binary = true })
    if d.code ~= 0 then
      return nil, git.summary(d)
    end
    table.insert(patches, 1, d.stdout)
  end
  return table.concat(patches)
end

return M
