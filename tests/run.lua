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

---@type { title: string, fn: fun() }[]
local selected = {}
local by_title = {} ---@type table<string, fun()>
for _, file in ipairs(files) do
  local name = vim.fn.fnamemodify(file, ":t:r")
  for _, case in ipairs(dofile(file)) do
    local title = name .. ": " .. case[1]
    by_title[title] = case[2]
    if not filter or title:find(filter, 1, true) then
      table.insert(selected, { title = title, fn = case[2] })
    end
  end
end

-- For dev/mutate.lua. KILN_CASES names a file with the titles of the cases
-- to run, one per line, in the order to run them; KILN_MAX_FAIL stops after
-- that many failures; KILN_COVERAGE names a file to write the lines of lua/
-- each case runs to, as JSON.
if vim.env.KILN_CASES then
  selected = {}
  for title in io.lines(vim.env.KILN_CASES) do
    if by_title[title] then
      table.insert(selected, { title = title, fn = by_title[title] })
    end
  end
end
local max_fail = tonumber(vim.env.KILN_MAX_FAIL)
local coverage ---@type table<string, table<string, true>>?
if vim.env.KILN_COVERAGE then
  coverage = {}
  -- Compiled code calls no hooks.
  jit.off()
end
local lua_dir = root .. "/lua/"
local sources = {} ---@type table<string, string|false>
---@param hits table<string, true>
local function cover(hits)
  debug.sethook(function(_, line)
    local src = debug.getinfo(2, "S").source
    local file = sources[src]
    if file == nil then
      file = src:sub(1, 1) == "@" and vim.startswith(src:sub(2), lua_dir) and src:sub(#lua_dir + 2)
        or false
      sources[src] = file
    end
    if file then
      hits[file .. ":" .. line] = true
    end
  end, "l")
end

-- Notifications would mix into the lines of the results. They are kept and
-- shown only under a case that fails. One that arrives after its case has
-- finished is kept with the next case.
local notes = {}
local function keep_note(msg)
  table.insert(notes, tostring(msg))
end

-- What modules run when they are loaded runs for every case that uses them,
-- so it is recorded apart, before the first case loads them.
if coverage then
  coverage["(load)"] = {}
  cover(coverage["(load)"])
  for _, path in ipairs(vim.fn.glob(lua_dir .. "kiln/**/*.lua", false, true)) do
    local mod = path:sub(#lua_dir + 1, -5):gsub("/init$", ""):gsub("/", ".")
    require(mod)
  end
  debug.sethook()
end

local passed, failed = 0, 0
for _, case in ipairs(selected) do
  local title = case.title
  vim.notify = keep_note
  if coverage then
    coverage[title] = {}
    cover(coverage[title])
  end
  local ok, err = xpcall(case.fn, debug.traceback)
  if coverage then
    debug.sethook()
  end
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
  if max_fail and failed >= max_fail then
    break
  end
end
if coverage then
  local out = {}
  for title, hits in pairs(coverage) do
    out[title] = vim.tbl_keys(hits)
  end
  vim.fn.writefile({ vim.json.encode(out) }, vim.env.KILN_COVERAGE)
end
io.stdout:write(("\n%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
