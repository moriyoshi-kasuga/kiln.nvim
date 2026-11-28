-- Property-based tests of staging, unstaging and discarding selected lines
-- (docs/testing.md, layer 4).
--
-- Each case writes random contents for HEAD, the index and the worktree,
-- selects random lines of a hunk in the status view and presses the key. The
-- expected index and worktree are computed from the hunk as shown, with plain
-- string operations independent of lua/kiln/patch.lua (tests/property.lua).
--
-- KILN_PROPERTY_RUNS sets the number of cases per operation (15 by default).
-- A failing case prints its seed; replay it with
--   KILN_SEED=<seed> KILN_PROPERTY_RUNS=1 mise run test -- lines_property
local h = require("helpers")

local p = require("property")

local OPS = {
  stage = { key = "s", section = "Unstaged", reverse = false, changes = "index" },
  unstage = { key = "u", section = "Staged", reverse = true, changes = "index" },
  discard = { key = "x", section = "Unstaged", reverse = true, changes = "worktree" },
}

---@param op_name string
---@param seed integer
local function run_case(op_name, seed, refused)
  math.randomseed(seed)
  local op = OPS[op_name]
  local name = p.NAMES[math.random(#p.NAMES)]
  local head = p.random_content()
  local index, work
  if op_name == "unstage" then
    index = p.mutate(head)
    work = math.random() < 0.5 and index or p.mutate(index)
  else
    index = math.random() < 0.5 and head or p.mutate(head)
    work = p.mutate(index)
  end

  local dir = h.repo()
  local path = vim.fs.joinpath(dir, name)
  p.write(path, p.text(head))
  h.sh(dir, "git add -A && git commit -qm head")
  p.write(path, p.text(index))
  h.sh(dir, "git add -A")
  p.write(path, p.text(work))
  local function index_text()
    return h.sh(dir, "git cat-file blob " .. vim.fn.shellescape(":" .. name))
  end
  local before = { index = index_text(), worktree = p.read(path) }

  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "status", kind = "replace" })
  local heading = op.section .. " (1)"
  h.wait(function()
    return vim.tbl_contains(h.lines(), heading)
  end, heading)
  local lnum = vim.fn.index(h.lines(), "M " .. p.shown(name), vim.fn.index(h.lines(), heading)) + 1
  assert(lnum > 0, "file line")
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  vim.cmd("normal >")
  h.wait(function()
    return #p.shown_hunks(lnum, 2) > 0
  end, "hunks shown")
  h.settle()

  local hunks = p.shown_hunks(lnum, 2)
  local hunk = hunks[math.random(#hunks)]
  local selected = p.press_on(hunk, op.key)

  local side = op.changes == "index" and index or work
  local want = p.text(p.expected(side, hunk, selected, op.reverse))
  local function actual()
    return op.changes == "index" and index_text() or p.read(path)
  end
  h.wait(function()
    -- git apply removes a file before it writes the file again, so the
    -- worktree may have no file at this moment.
    local ok, text = pcall(actual)
    return ok and text ~= before[op.changes] or #refused > 0
  end, op_name .. " applied")
  h.settle()
  if #refused > 0 then
    -- Refusing a selection it cannot express is allowed, as long as nothing changed.
    h.eq(before.index, index_text(), "refused: index must not change")
    h.eq(before.worktree, p.read(path), "refused: worktree must not change")
    return
  end
  local context = ("%s of %s\nindex: %s\nworktree: %s\nhunk -%d,%d +%d,%d:\n%s\nselected: %s\n"):format(
    op_name,
    name,
    vim.inspect(before.index),
    vim.inspect(before.worktree),
    hunk.old_start,
    hunk.old_count,
    hunk.new_start,
    hunk.new_count,
    table.concat(hunk.body, "\n"),
    vim.inspect(vim.tbl_keys(selected))
  )
  h.eq(want, actual(), context .. op.changes)
  if op.changes == "index" then
    h.eq(before.worktree, p.read(path), context .. "worktree must not change")
  else
    h.eq(before.index, index_text(), context .. "index must not change")
  end
end

local cases = {}
for _, op_name in ipairs({ "stage", "unstage", "discard" }) do
  for k = 0, p.RUNS - 1 do
    local seed = p.BASE_SEED + k
    table.insert(cases, {
      ("%s selected lines (seed %d)"):format(op_name, seed),
      function()
        local refused = {}
        local notify = vim.notify
        vim.notify = function(msg, ...)
          if msg:find("cannot express this selection", 1, true) then
            table.insert(refused, msg)
          end
          return notify(msg, ...)
        end
        -- Discarding asks first; the answer is yes.
        local ok, err = pcall(h.confirming, 1, function()
          run_case(op_name, seed, refused)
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
