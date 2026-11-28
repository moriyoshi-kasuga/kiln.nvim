-- Tiny test runner: `nvim --headless --clean -l tests/run.lua [filter]`.
local root =
  vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.runtimepath:prepend(root)
package.path = root .. "/tests/?.lua;" .. package.path
vim.cmd.runtime("plugin/kiln.lua")

-- The git configuration of the machine must not change the results. Tests
-- that need a configuration set it in their repository.
vim.env.GIT_CONFIG_GLOBAL = "/dev/null"
vim.env.GIT_CONFIG_SYSTEM = "/dev/null"
vim.env.GIT_CONFIG_NOSYSTEM = "1"
-- Relative dates ("2 days ago") are computed from this time instead of now,
-- so that snapshots do not change over time: 2024-01-10 12:00 UTC, shortly
-- after the commits of helpers.fixture().
vim.env.GIT_TEST_DATE_NOW = "1704888000"
-- git reports the real path of a repository, so the temporary directories of
-- the tests are made under the real path too. On macOS TMPDIR is under /var,
-- a symbolic link to /private/var, and /tmp one to /private/tmp. Neovim may
-- create its temporary directory before this runs, so TMPDIR cannot be
-- changed; the names tempname() returns are resolved instead.
local tempname = vim.fn.tempname
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.tempname = function()
  local name = tempname()
  local dir = vim.uv.fs_realpath(vim.fs.dirname(name))
  return dir and vim.fs.joinpath(dir, vim.fs.basename(name)) or name
end

local filter = _G.arg[1]
local files = vim.fn.glob(root .. "/tests/*_spec.lua", false, true)
table.sort(files)

-- Notifications would mix into the lines of the results. They are kept and
-- shown only under a case that fails. One that arrives after its case has
-- finished is kept with the next case.
local notes = {}
local function keep_note(msg)
  table.insert(notes, tostring(msg))
end

local passed, failed = 0, 0
for _, file in ipairs(files) do
  local cases = dofile(file)
  local name = vim.fn.fnamemodify(file, ":t:r")
  for _, case in ipairs(cases) do
    local title = name .. ": " .. case[1]
    if not filter or title:find(filter, 1, true) then
      vim.notify = keep_note
      local ok, err = xpcall(case[2], debug.traceback)
      if ok then
        passed = passed + 1
        io.stdout:write("ok   " .. title .. "\n")
      else
        failed = failed + 1
        io.stdout:write("FAIL " .. title .. "\n" .. tostring(err) .. "\n")
        for _, note in ipairs(notes) do
          io.stdout:write("  notified: " .. note .. "\n")
        end
      end
      notes = {}
      -- Isolate cases from each other.
      vim.cmd("silent! %bwipeout!")
    end
  end
end
io.stdout:write(("\n%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
