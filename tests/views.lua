-- Scenarios that bring each view of helpers.fixture() into a known state, shared
-- by the snapshot tests and the tests with a hostile git configuration.
local h = require("helpers")

local M = {}

local function find(text)
  for i, l in ipairs(h.lines()) do
    if l == text then
      return i
    end
  end
end

local function wait_for(text)
  h.wait(function()
    return find(text) ~= nil
  end, text)
  return find(text)
end

---Put the cursor on the line `text` and press `keys`.
local function on(text, keys)
  vim.api.nvim_win_set_cursor(0, { wait_for(text), 0 })
  vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end

local function open(dir, opts)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open(vim.tbl_extend("force", { kind = "replace" }, opts))
end

---@type { name: string, run: fun(dir: string) }[]
M.scenarios = {
  {
    name = "status",
    run = function(dir)
      open(dir, { view = "status" })
      wait_for("Stashes (1)")
      on("Unstaged (2)", "=")
      on("Staged (2)", "=")
      on("bd3c26d (HEAD -> main) Extend the lines", ">")
      on("stash@{0} On main: wip", ">")
      wait_for("  +ten")
      wait_for("  +new")
      wait_for("  +no newline, changed")
      wait_for("  M lines.txt")
      wait_for("  M renamed-from.txt")
      h.settle()
    end,
  },
  {
    name = "log",
    run = function(dir)
      open(dir, { view = "log", revs = { "--all" } })
      on("bd3c26d (HEAD -> main) Extend the lines", ">")
      on("  M lines.txt", ">")
      wait_for("    +13")
      h.settle()
    end,
  },
  {
    name = "branch",
    run = function(dir)
      open(dir, { view = "branch" })
      wait_for("Remote origin (1)")
      -- main, the current branch, comes first; feature is the line after it.
      local line = h.lines()[wait_for("Local (2)") + 2]
      on(line, ">")
      wait_for("    Only in feature (1)")
      h.settle()
    end,
  },
  {
    name = "diff",
    run = function(dir)
      open(dir, { view = "diff", range = "main...feature" })
      on("A feature.txt  +1 -0", ">")
      wait_for("  +f")
      h.settle()
    end,
  },
}

return M
