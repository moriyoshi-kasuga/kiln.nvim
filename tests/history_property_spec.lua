-- Property-based tests of taking selected lines out of a commit (u and x in
-- the log view; docs/testing.md, layer 4).
--
-- Each case makes a commit that changes a file with random contents, selects
-- random lines of one of its hunks in the log view and presses the key. The
-- expected contents of the rewritten commit, of HEAD and of the worktree are
-- computed from the hunk as shown (tests/property.lua).
--
-- The commit is HEAD, an older commit followed by one that changes another
-- file, a commit that adds the file, or the root commit. It may change a
-- second file, which has to stay as it was. When the selection is every
-- change of the commit, the commit itself goes.
--
-- KILN_PROPERTY_RUNS sets the number of cases per operation (15 by default).
-- A failing case prints its seed; replay it with
--   KILN_SEED=<seed> KILN_PROPERTY_RUNS=1 mise run test -- history_property
local h = require("helpers")
local p = require("property")

local OPS = {
  uncommit = { key = "u", success = "moved .* to the worktree; HEAD was" },
  discard = { key = "x", success = "discarded .*; HEAD was" },
}

-- Refusals that are allowed, as long as nothing changed.
local ALLOWED = {
  "cannot express this selection",
}

---@param path string
---@return string? content, or nil when the file is not there
local function read_file(path)
  return vim.uv.fs_stat(path) and p.read(path) or nil
end

---@param dir string
---@param rev string
---@param name string
---@return string? content, or nil when the file is not there
local function show(dir, rev, name)
  local res = vim
    .system({ "git", "cat-file", "blob", rev .. ":" .. name }, { cwd = dir, text = true })
    :wait()
  return res.code == 0 and res.stdout or nil
end

---@param op_name string
---@param seed integer
---@param msgs { msg: string, level?: integer }[]
local function run_case(op_name, seed, msgs)
  math.randomseed(seed)
  local op = OPS[op_name]
  local name = p.NAMES[math.random(#p.NAMES)]
  local shape = ({ "head", "older", "added", "root" })[math.random(4)]
  -- An added file has no parent content.
  local added = shape == "added" or shape == "root"
  local base = added and { lines = {}, eol = true } or p.random_content()
  local target = p.mutate(base)
  local side = math.random() < 0.5

  local dir = h.repo()
  local path = vim.fs.joinpath(dir, name)
  if shape ~= "root" then
    if added then
      p.write(vim.fs.joinpath(dir, "base.txt"), "base\n")
    else
      p.write(path, p.text(base))
    end
    h.sh(dir, "git add -A && git commit -qm base")
  end
  p.write(path, p.text(target))
  if side then
    p.write(vim.fs.joinpath(dir, "side.txt"), "side\n")
  end
  h.sh(dir, "git add -A && git commit -qm target")
  if shape == "older" then
    p.write(vim.fs.joinpath(dir, "later.txt"), "later\n")
    h.sh(dir, "git add -A && git commit -qm later")
  end
  local subjects = h.sh(dir, "git log --format=%s")
  local head_before = h.sh(dir, "git rev-parse HEAD")
  local target_rev = shape == "older" and "HEAD~1" or "HEAD"

  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "log", kind = "replace" })
  local commit_lnum
  h.wait(function()
    for i, l in ipairs(h.lines()) do
      if l:find(" target$") then
        commit_lnum = i
        return true
      end
    end
  end, "commit line")
  vim.api.nvim_win_set_cursor(0, { commit_lnum, 0 })
  vim.cmd("normal >")
  local file_line = ("  %s %s"):format(added and "A" or "M", p.shown(name))
  local lnum
  h.wait(function()
    lnum = vim.fn.index(h.lines(), file_line, commit_lnum) + 1
    return lnum > 0
  end, file_line)
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  vim.cmd("normal >")
  h.wait(function()
    return #p.shown_hunks(lnum, 4) > 0
  end, "hunks shown")
  h.settle()

  local hunks = p.shown_hunks(lnum, 4)
  local hunk = hunks[math.random(#hunks)]
  local selected = p.press_on(hunk, op.key)
  local want = p.text(p.expected(target, hunk, selected, true)) ---@type string?
  -- Taking every line out of an added file takes the file.
  if added and want == "" then
    want = nil
  end
  local parent_content = not added and p.text(base) or nil
  -- Nothing of the commit would be left: the commit itself goes.
  local whole = not side and want == parent_content

  local outcome
  h.wait(function()
    for _, m in ipairs(msgs) do
      if m.msg:find(op.success) then
        outcome = "done"
      elseif (m.level or 0) >= vim.log.levels.WARN then
        outcome = m.msg
      end
    end
    return outcome ~= nil
  end, op_name .. " finished")
  -- The rewrite may still be putting things back after a failure.
  local repo = require("kiln.repo").get(vim.uv.fs_realpath(dir) --[[@as string]])
  h.wait(function()
    return repo.busy == 0
  end, "the rewrite has ended")
  h.settle()

  local context = ("%s of %s in the %s commit (side file: %s)\nparent: %s\ncommit: %s\n"):format(
    op_name,
    name,
    shape,
    tostring(side),
    vim.inspect(p.text(base)),
    vim.inspect(p.text(target))
  ) .. ("hunk -%d,%d +%d,%d:\n%s\nselected: %s\n"):format(
    hunk.old_start,
    hunk.old_count,
    hunk.new_start,
    hunk.new_count,
    table.concat(hunk.body, "\n"),
    vim.inspect(vim.tbl_keys(selected))
  )

  if outcome ~= "done" then
    local allowed = false
    for _, a in ipairs(ALLOWED) do
      allowed = allowed or outcome:find(a, 1, true) ~= nil
    end
    -- The root commit at HEAD is the only commit of the branch: git finds
    -- no HEAD^ to reset to, and it stays.
    if whole and shape == "root" then
      allowed = allowed or outcome:find("ambiguous argument 'HEAD^'", 1, true) ~= nil
    end
    assert(allowed, context .. "refused: " .. outcome)
    h.eq(head_before, h.sh(dir, "git rev-parse HEAD"), context .. "refused: HEAD must not change")
    h.eq(p.text(target), read_file(path), context .. "refused: worktree must not change")
    return
  end

  assert(not (whole and shape == "root"), context .. "the root commit was taken out")
  -- u leaves the changes in the worktree; x throws them away.
  local worktree = op_name == "uncommit" and p.text(target) or want
  h.eq(worktree, read_file(path), context .. "worktree")
  h.eq("", h.sh(dir, "git diff --cached --name-only"), context .. "nothing staged")
  if whole then
    local left = subjects:gsub("target\n", "")
    h.eq(left, h.sh(dir, "git log --format=%s"), context .. "the commit goes")
    h.eq(parent_content, show(dir, "HEAD", name), context .. "HEAD")
    return
  end
  h.eq(subjects, h.sh(dir, "git log --format=%s"), context .. "the commits stay")
  h.eq(want, show(dir, target_rev, name), context .. "the rewritten commit")
  h.eq(want, show(dir, "HEAD", name), context .. "HEAD")
  if side then
    h.eq("side\n", show(dir, target_rev, "side.txt"), context .. "the other file of the commit")
  end
end

local cases = {}
for _, op_name in ipairs({ "uncommit", "discard" }) do
  for k = 0, p.RUNS - 1 do
    local seed = p.BASE_SEED + k
    table.insert(cases, {
      ("%s selected lines of a commit (seed %d)"):format(op_name, seed),
      function()
        local msgs = {}
        local notify = vim.notify
        vim.notify = function(msg, level, ...)
          table.insert(msgs, { msg = msg, level = level })
          return notify(msg, level, ...)
        end
        -- Discarding asks first; the answer is yes.
        local ok, err = pcall(h.confirming, 1, function()
          run_case(op_name, seed, msgs)
        end)
        vim.notify = notify
        if not ok then
          error(err, 0)
        end
      end,
    })
  end
end
return cases
